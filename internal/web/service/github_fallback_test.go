package service

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/mhsanaei/3x-ui/v3/internal/database/dbtest"
)

func TestParseProxyOutboundsJSON_FlatAndServers(t *testing.T) {
	cfg := []byte(`{
		"outbounds": [
			{"protocol": "freedom", "tag": "direct"},
			{"protocol": "blackhole", "tag": "blocked"},
			{"protocol": "socks", "settings": {"address": "172.17.0.1", "port": 1080}, "tag": "psiphon_1"},
			{"protocol": "socks", "settings": {"address": "172.17.0.1", "port": 1081, "user": "u1", "pass": "p1"}, "tag": "psiphon_2"},
			{"protocol": "http", "settings": {"servers": [{"address": "127.0.0.1", "port": 8080, "users": [{"user": "admin", "pass": "secret"}]}]}, "tag": "corp_http"},
			{"protocol": "socks", "settings": {"servers": [{"address": "172.17.0.1", "port": 1082}]}, "tag": "psiphon_3"}
		]
	}`)
	got := parseProxyOutboundsFromConfigJSON(cfg)
	want := []GitHubProxyCandidate{
		{Label: "psiphon_1", ProxyURL: "socks5h://172.17.0.1:1080"},
		{Label: "psiphon_2", ProxyURL: "socks5h://u1:p1@172.17.0.1:1081"},
		{Label: "corp_http", ProxyURL: "http://admin:secret@127.0.0.1:8080"},
		{Label: "psiphon_3", ProxyURL: "socks5h://172.17.0.1:1082"},
	}
	if len(got) != len(want) {
		t.Fatalf("got %d candidates (%+v), want %d (%+v)", len(got), got, len(want), want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("candidate[%d] = %+v, want %+v", i, got[i], want[i])
		}
	}
}

func TestDoGitHubRequest_FallsBackThroughConfiguredOutboundsInOrder(t *testing.T) {
	dbtest.InitDB(t, t.TempDir()+"/gh-fallback.db")

	var badProxyHits, goodProxyHits atomic.Int32
	badProxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		badProxyHits.Add(1)
		http.Error(w, "upstream blocked", http.StatusBadGateway)
	}))
	t.Cleanup(badProxy.Close)

	goodProxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		goodProxyHits.Add(1)
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("proxied-github-ok"))
	}))
	t.Cleanup(goodProxy.Close)

	badAddr := strings.TrimPrefix(badProxy.URL, "http://")
	goodAddr := strings.TrimPrefix(goodProxy.URL, "http://")
	badHost, badPort, _ := strings.Cut(badAddr, ":")
	goodHost, goodPort, _ := strings.Cut(goodAddr, ":")

	tpl := `{"outbounds":[` +
		`{"protocol":"freedom","tag":"direct"},` +
		`{"protocol":"http","tag":"out_bad","settings":{"address":"` + badHost + `","port":` + badPort + `}},` +
		`{"protocol":"http","tag":"out_good","settings":{"address":"` + goodHost + `","port":` + goodPort + `}}` +
		`]}`
	ss := &SettingService{}
	if err := ss.saveSetting("xrayTemplateConfig", tpl); err != nil {
		t.Fatalf("saveSetting xrayTemplateConfig: %v", err)
	}

	// Unreachable local closed port forces direct to fail immediately and fall
	// through out_bad (HTTP 502) -> out_good (HTTP 200).
	deadSrv := httptest.NewServer(http.NotFoundHandler())
	deadURL := deadSrv.URL + "/repos/MaNixBlacks/x-ui/releases/latest"
	deadSrv.Close()

	resp, usedProxy, err := ss.DoGitHubRequest(context.Background(), http.MethodGet, deadURL, 5*time.Second)
	if err != nil {
		t.Fatalf("DoGitHubRequest failed: %v", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if string(body) != "proxied-github-ok" {
		t.Fatalf("body = %q, want %q", string(body), "proxied-github-ok")
	}
	if usedProxy != goodProxy.URL {
		t.Fatalf("usedProxy = %q, want %q", usedProxy, goodProxy.URL)
	}
	if badProxyHits.Load() != 1 || goodProxyHits.Load() != 1 {
		t.Fatalf("hits bad=%d good=%d, want 1 and 1 (sequential fallback)", badProxyHits.Load(), goodProxyHits.Load())
	}
}
