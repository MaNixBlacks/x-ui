package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/mhsanaei/3x-ui/v3/internal/config"
	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/logger"
	"github.com/mhsanaei/3x-ui/v3/internal/util/netproxy"
)

// GitHubProxyCandidate describes one egress path attempted for GitHub requests.
type GitHubProxyCandidate struct {
	Label    string
	ProxyURL string // empty means direct connection
}

type nonRetryableGitHubError struct {
	err error
}

func (e *nonRetryableGitHubError) Error() string { return e.err.Error() }
func (e *nonRetryableGitHubError) Unwrap() error { return e.err }

// NonRetryableGitHubError marks an error that must stop outbound fallback
// immediately (for example HTTP 404 or SHA-256 verification failure).
func NonRetryableGitHubError(err error) error {
	if err == nil {
		return nil
	}
	return &nonRetryableGitHubError{err: err}
}

func isRetryableGitHubStatus(code int) bool {
	return code == http.StatusForbidden ||
		code == http.StatusTooManyRequests ||
		code >= http.StatusInternalServerError
}

// GitHubProxyCandidates builds the ordered list of egress paths to try when
// accessing GitHub:
//  1. Configured panelOutbound SOCKS bridge (if explicitly enabled)
//  2. Direct host connection
//  3. Every socks / http outbound configured in Xray (template + live config +
//     bin/config.json), in configured order (e.g. psiphon_1 -> psiphon_2 -> ...).
func (s *SettingService) GitHubProxyCandidates() []GitHubProxyCandidate {
	var out []GitHubProxyCandidate
	seen := make(map[string]struct{}, 8)
	add := func(label, proxyURL string) {
		norm := strings.TrimSpace(proxyURL)
		if strings.HasPrefix(norm, "socks5://") {
			norm = "socks5h://" + strings.TrimPrefix(norm, "socks5://")
		}
		if _, dup := seen[norm]; dup {
			return
		}
		seen[norm] = struct{}{}
		out = append(out, GitHubProxyCandidate{Label: label, ProxyURL: norm})
	}

	if database.GetDB() != nil {
		if egress, err := s.PanelEgressProxyURL(); err == nil && strings.TrimSpace(egress) != "" {
			add("panel-outbound", strings.TrimSpace(egress))
		}
	}
	add("direct", "")

	// Collect proxy outbounds from live Xray config, DB xrayTemplateConfig, and on-disk config.json.
	if proc := XrayProcess(); proc != nil && proc.IsRunning() {
		if cfg := proc.GetConfig(); cfg != nil && len(cfg.OutboundConfigs) > 0 {
			for _, cand := range parseProxyOutboundsJSON(cfg.OutboundConfigs) {
				add(cand.Label, cand.ProxyURL)
			}
		}
	}
	if database.GetDB() != nil {
		if tpl, err := s.GetXrayConfigTemplate(); err == nil && strings.TrimSpace(tpl) != "" {
			for _, cand := range parseProxyOutboundsFromConfigJSON([]byte(tpl)) {
				add(cand.Label, cand.ProxyURL)
			}
		}
	}
	if cfgPath := filepath.Join(config.GetBinFolderPath(), "config.json"); cfgPath != "" {
		if raw, err := os.ReadFile(cfgPath); err == nil && len(raw) > 0 {
			for _, cand := range parseProxyOutboundsFromConfigJSON(raw) {
				add(cand.Label, cand.ProxyURL)
			}
		}
	}
	return out
}

func parseProxyOutboundsFromConfigJSON(raw []byte) []GitHubProxyCandidate {
	var doc struct {
		Outbounds json.RawMessage `json:"outbounds"`
	}
	if err := json.Unmarshal(raw, &doc); err != nil || len(doc.Outbounds) == 0 {
		return nil
	}
	return parseProxyOutboundsJSON(doc.Outbounds)
}

func parseProxyOutboundsJSON(raw []byte) []GitHubProxyCandidate {
	var items []struct {
		Tag      string          `json:"tag"`
		Protocol string          `json:"protocol"`
		Settings json.RawMessage `json:"settings"`
	}
	if err := json.Unmarshal(raw, &items); err != nil {
		return nil
	}
	var out []GitHubProxyCandidate
	for idx, ob := range items {
		proto := strings.ToLower(strings.TrimSpace(ob.Protocol))
		var scheme string
		switch proto {
		case "socks":
			scheme = "socks5h"
		case "http":
			scheme = "http"
		default:
			continue
		}
		if len(ob.Settings) == 0 {
			continue
		}
		var settings struct {
			Address string `json:"address"`
			Port    int    `json:"port"`
			User    string `json:"user"`
			Pass    string `json:"pass"`
			Servers []struct {
				Address string `json:"address"`
				Port    int    `json:"port"`
				Users   []struct {
					User string `json:"user"`
					Pass string `json:"pass"`
				} `json:"users"`
			} `json:"servers"`
		}
		if err := json.Unmarshal(ob.Settings, &settings); err != nil {
			continue
		}
		baseLabel := strings.TrimSpace(ob.Tag)
		if baseLabel == "" {
			baseLabel = fmt.Sprintf("%s#%d", proto, idx+1)
		}
		buildURL := func(addr string, port int, user, pass string) (string, bool) {
			addr = strings.TrimSpace(addr)
			if addr == "" || port <= 0 || port > 65535 {
				return "", false
			}
			u := &url.URL{
				Scheme: scheme,
				Host:   net.JoinHostPort(addr, strconv.Itoa(port)),
			}
			if user != "" {
				if pass != "" {
					u.User = url.UserPassword(user, pass)
				} else {
					u.User = url.User(user)
				}
			}
			return u.String(), true
		}
		if len(settings.Servers) > 0 {
			for sIdx, srv := range settings.Servers {
				var user, pass string
				if len(srv.Users) > 0 {
					user, pass = srv.Users[0].User, srv.Users[0].Pass
				}
				if proxyURL, ok := buildURL(srv.Address, srv.Port, user, pass); ok {
					label := baseLabel
					if len(settings.Servers) > 1 {
						label = fmt.Sprintf("%s[%d]", baseLabel, sIdx)
					}
					out = append(out, GitHubProxyCandidate{Label: label, ProxyURL: proxyURL})
				}
			}
		} else if proxyURL, ok := buildURL(settings.Address, settings.Port, settings.User, settings.Pass); ok {
			out = append(out, GitHubProxyCandidate{Label: baseLabel, ProxyURL: proxyURL})
		}
	}
	return out
}

func newGitHubCandidateClient(proxyURL string, timeout time.Duration, hasFallbacks bool) (*http.Client, error) {
	client, err := netproxy.NewHTTPClient(proxyURL, timeout)
	if err != nil {
		return nil, err
	}
	if client.Transport == nil {
		if base, ok := http.DefaultTransport.(*http.Transport); ok {
			client.Transport = base.Clone()
		}
	}
	// When fallback outbounds exist, bound dial and header waits so a blocked
	// direct connection fails over quickly instead of stalling for minutes.
	if hasFallbacks {
		if tr, ok := client.Transport.(*http.Transport); ok && tr != nil {
			if tr.ResponseHeaderTimeout == 0 || tr.ResponseHeaderTimeout > 15*time.Second {
				tr.ResponseHeaderTimeout = 12 * time.Second
			}
			if proxyURL == "" {
				tr.DialContext = (&net.Dialer{
					Timeout:   8 * time.Second,
					KeepAlive: 30 * time.Second,
				}).DialContext
			}
		}
	}
	return client, nil
}

// DoGitHubRequest executes an HTTP request against GitHub, starting directly
// (or via configured panelOutbound) and falling back sequentially through all
// configured Xray socks/http outbounds on connection failure, timeout, or
// retryable HTTP status (403/429/5xx).
// Returns the open response, the ProxyURL that succeeded ("" for direct), and error.
func (s *SettingService) DoGitHubRequest(ctx context.Context, method, rawURL string, timeout time.Duration) (*http.Response, string, error) {
	candidates := s.GitHubProxyCandidates()
	hasFallbacks := len(candidates) > 1
	var lastErr error
	var lastResp *http.Response
	var lastProxy string

	for i, cand := range candidates {
		client, err := newGitHubCandidateClient(cand.ProxyURL, timeout, hasFallbacks && i < len(candidates)-1)
		if err != nil {
			logger.Warningf("GitHub fallback: skipping invalid outbound [%s]: %v", cand.Label, err)
			lastErr = err
			continue
		}
		req, err := http.NewRequestWithContext(ctx, method, rawURL, nil)
		if err != nil {
			return nil, "", err
		}
		resp, err := client.Do(req)
		if err != nil {
			lastErr = err
			if i+1 < len(candidates) {
				logger.Warningf("GitHub request %s failed via [%s]: %v; trying next outbound", rawURL, cand.Label, err)
			}
			continue
		}
		if isRetryableGitHubStatus(resp.StatusCode) && i+1 < len(candidates) {
			snippet, _ := io.ReadAll(io.LimitReader(resp.Body, 256))
			_ = resp.Body.Close()
			lastErr = fmt.Errorf("HTTP %d (%s): %s", resp.StatusCode, resp.Status, strings.TrimSpace(string(snippet)))
			logger.Warningf("GitHub request %s returned %d via [%s]; trying next outbound", rawURL, resp.StatusCode, cand.Label)
			continue
		}
		if i > 0 {
			logger.Infof("GitHub request %s succeeded via outbound [%s]", rawURL, cand.Label)
		}
		return resp, cand.ProxyURL, nil
	}
	if lastResp != nil {
		return lastResp, lastProxy, nil
	}
	if lastErr == nil {
		lastErr = errors.New("no GitHub egress candidates available")
	}
	return nil, "", lastErr
}

// WithGitHubFallbackClient runs a multi-step GitHub operation (such as
// downloading an archive + checksum sidecar, or resolving + downloading geofiles)
// sequentially across direct and all configured Xray socks/http outbounds until
// one succeeds or returns a NonRetryableGitHubError.
func (s *SettingService) WithGitHubFallbackClient(timeout time.Duration, fn func(client *http.Client, proxyURL string) error) error {
	candidates := s.GitHubProxyCandidates()
	hasFallbacks := len(candidates) > 1
	var lastErr error
	for i, cand := range candidates {
		client, err := newGitHubCandidateClient(cand.ProxyURL, timeout, hasFallbacks && i < len(candidates)-1)
		if err != nil {
			logger.Warningf("GitHub fallback: skipping invalid outbound [%s]: %v", cand.Label, err)
			lastErr = err
			continue
		}
		err = fn(client, cand.ProxyURL)
		if client.Transport != nil {
			client.CloseIdleConnections()
		}
		if err == nil {
			if i > 0 {
				logger.Infof("GitHub download succeeded via outbound [%s]", cand.Label)
			}
			return nil
		}
		var stop *nonRetryableGitHubError
		if errors.As(err, &stop) {
			return stop.err
		}
		lastErr = err
		if i+1 < len(candidates) {
			logger.Warningf("GitHub operation failed via [%s]: %v; trying next outbound", cand.Label, err)
		}
	}
	return lastErr
}
