package service

import (
	"encoding/json"
	"strconv"
	"strings"

	"gorm.io/gorm"

	"github.com/mhsanaei/3x-ui/v3/internal/util/json_util"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

func getBoolSettingOrDefault(db *gorm.DB, key string, fallback bool) bool {
	if db == nil {
		return fallback
	}
	raw, err := getStringSetting(db, key)
	if err != nil {
		return fallback
	}
	switch strings.TrimSpace(strings.ToLower(raw)) {
	case "true", "1":
		return true
	case "false", "0":
		return false
	default:
		return fallback
	}
}

func getStringSettingOrDefault(db *gorm.DB, key string, fallback string) string {
	if db == nil {
		return fallback
	}
	raw, err := getStringSetting(db, key)
	if err != nil {
		return fallback
	}
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return fallback
	}
	return trimmed
}

func getIntSettingOrDefault(db *gorm.DB, key string, fallback, minVal, maxVal int) int {
	if db == nil {
		return fallback
	}
	raw, err := getStringSetting(db, key)
	if err != nil {
		return fallback
	}
	n, err := strconv.Atoi(strings.TrimSpace(raw))
	if err != nil {
		return fallback
	}
	if n < minVal {
		return minVal
	}
	if n > maxVal {
		return maxVal
	}
	return n
}

func applyXrayPerformanceSettings(db *gorm.DB, cfg *xray.Config) {
	if cfg == nil {
		return
	}
	if getBoolSettingOrDefault(db, "xrayDnsCacheEnable", true) {
		cfg.DNSConfig = applyDefaultCachedDNS(cfg.DNSConfig)
		cfg.OutboundConfigs = applyFreedomCachedDNS(cfg.OutboundConfigs)
	}
	applyTorrentBlockerSettings(db, cfg)
}

func isAccessLogEnabledInRaw(logCfg json_util.RawMessage) bool {
	if len(logCfg) == 0 {
		return false
	}
	var parsed struct {
		Access string `json:"access"`
	}
	if err := json.Unmarshal(logCfg, &parsed); err != nil {
		return false
	}
	access := strings.TrimSpace(parsed.Access)
	return access != "" && !strings.EqualFold(access, "none")
}

func isTorrentBlockerActive(mode string, accessLogEnabled bool) bool {
	switch strings.ToLower(strings.TrimSpace(mode)) {
	case "on":
		return true
	case "off":
		return false
	default: // "auto"
		return accessLogEnabled
	}
}

func applyTorrentBlockerSettings(db *gorm.DB, cfg *xray.Config) {
	mode := strings.ToLower(getStringSettingOrDefault(db, "torrentBlockerMode", "auto"))
	duration := getIntSettingOrDefault(db, "torrentBlockerDuration", 300, 30, 86400)
	fanout := getBoolSettingOrDefault(db, "torrentBlockerFanoutEnable", false)
	whitelist := ""
	if db != nil {
		if raw, err := getStringSetting(db, "torrentBlockerWhitelist"); err == nil {
			whitelist = strings.TrimSpace(raw)
		}
	}

	active := isTorrentBlockerActive(mode, isAccessLogEnabledInRaw(cfg.LogConfig))
	enabledVal := "0"
	if active {
		enabledVal = "1"
	}
	fanoutVal := "0"
	if fanout {
		fanoutVal = "1"
	}

	cfg.ExtraEnv = []string{
		"XRAY_TORRENT_BLOCKER=" + enabledVal,
		"XRAY_TORRENT_BLOCKER_DURATION=" + strconv.Itoa(duration),
		"XRAY_TORRENT_BLOCKER_FANOUT=" + fanoutVal,
		"XRAY_TORRENT_BLOCKER_WHITELIST=" + whitelist,
	}

	if active {
		ensureTorrentSniffingOnInbounds(cfg.InboundConfigs)
	}
}

// ensureTorrentSniffingOnInbounds makes sure every user-facing inbound has sniffing
// enabled when the torrent blocker is active. Inbounds that already have sniffing
// enabled are left completely untouched; inbounds with sniffing disabled get
// routeOnly=true + destOverride=["bittorrent"] so normal HTTP/TLS routing is unaffected.
func ensureTorrentSniffingOnInbounds(inbounds []xray.InboundConfig) {
	defaultBitTorrentSniff := json_util.RawMessage(`{"enabled":true,"destOverride":["bittorrent"],"routeOnly":true}`)
	for i := range inbounds {
		ib := &inbounds[i]
		if ib.Tag == "api" || ib.TuicRelay {
			continue
		}
		if len(ib.Sniffing) > 0 {
			var parsed struct {
				Enabled bool `json:"enabled"`
			}
			if json.Unmarshal(ib.Sniffing, &parsed) == nil && parsed.Enabled {
				continue
			}
		}
		ib.Sniffing = defaultBitTorrentSniff
	}
}

func applyDefaultCachedDNS(dnsCfg json_util.RawMessage) json_util.RawMessage {
	if len(dnsCfg) > 0 {
		var parsed map[string]any
		if json.Unmarshal(dnsCfg, &parsed) == nil {
			if servers, ok := parsed["servers"].([]any); ok && len(servers) > 0 {
				return dnsCfg
			}
		}
	}
	return json_util.RawMessage(`{"disableCache":false,"servers":["1.1.1.1","8.8.8.8"]}`)
}

// applyFreedomCachedDNS switches freedom outbounds that have default/AsIs
// domainStrategy to UseIPv4v6 so direct connections actually use Xray's built-in
// in-memory DNS cache instead of hitting systemd-resolved (127.0.0.53) on every
// connection. Explicit non-AsIs domainStrategy/targetStrategy values are preserved.
func applyFreedomCachedDNS(outboundsRaw json_util.RawMessage) json_util.RawMessage {
	if len(outboundsRaw) == 0 {
		return outboundsRaw
	}
	var outbounds []map[string]any
	if err := json.Unmarshal(outboundsRaw, &outbounds); err != nil || len(outbounds) == 0 {
		return outboundsRaw
	}
	changed := false
	for _, ob := range outbounds {
		proto, _ := ob["protocol"].(string)
		if !strings.EqualFold(strings.TrimSpace(proto), "freedom") {
			continue
		}
		settings, _ := ob["settings"].(map[string]any)
		if settings == nil {
			settings = map[string]any{}
			ob["settings"] = settings
		}
		ts, _ := settings["targetStrategy"].(string)
		ds, _ := settings["domainStrategy"].(string)
		tsTrim := strings.TrimSpace(ts)
		dsTrim := strings.TrimSpace(ds)
		if tsTrim != "" && !strings.EqualFold(tsTrim, "AsIs") {
			continue
		}
		if dsTrim != "" && !strings.EqualFold(dsTrim, "AsIs") {
			continue
		}
		settings["domainStrategy"] = "UseIPv4v6"
		if tsTrim != "" {
			delete(settings, "targetStrategy")
		}
		changed = true
	}
	if !changed {
		return outboundsRaw
	}
	encoded, err := json.Marshal(outbounds)
	if err != nil {
		return outboundsRaw
	}
	return json_util.RawMessage(encoded)
}
