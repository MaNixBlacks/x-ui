package service

import (
	"encoding/json"
	"path/filepath"
	"slices"
	"testing"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/dbtest"
	"github.com/mhsanaei/3x-ui/v3/internal/util/json_util"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

func TestXrayPerfSettings(t *testing.T) {
	dir := t.TempDir()
	dbtest.InitDB(t, filepath.Join(dir, "perf.db"))
	db := database.GetDB()
	ss := &SettingService{}

	// Defaults: clientIpTrackingEnable=false; xrayDnsCacheEnable=true.
	if enabled, err := ss.GetClientIpTrackingEnable(); err != nil || enabled {
		t.Fatalf("default clientIpTrackingEnable = (%v, %v), want (false, nil)", enabled, err)
	}

	origLog := `{"loglevel":"warning","access":"/var/log/access.log"}`
	origSniff := `{"enabled":true,"destOverride":["http","tls","quic"],"routeOnly":false}`
	origOutbounds := `[{"protocol":"freedom","tag":"direct","settings":{}},{"protocol":"freedom","tag":"v4only","settings":{"domainStrategy":"UseIPv4"}},{"protocol":"blackhole","tag":"blocked"}]`
	cfg := &xray.Config{
		LogConfig:       json_util.RawMessage(origLog),
		DNSConfig:       json_util.RawMessage(`{}`),
		OutboundConfigs: json_util.RawMessage(origOutbounds),
		InboundConfigs: []xray.InboundConfig{
			{Tag: "api"},
			{Tag: "inbound-443", Sniffing: json_util.RawMessage(origSniff)},
		},
	}
	applyXrayPerformanceSettings(db, cfg)

	if string(cfg.LogConfig) != origLog {
		t.Fatalf("LogConfig must remain untouched, got %s", string(cfg.LogConfig))
	}
	if string(cfg.InboundConfigs[1].Sniffing) != origSniff {
		t.Fatalf("Sniffing must remain untouched, got %s", string(cfg.InboundConfigs[1].Sniffing))
	}

	var outbounds []struct {
		Tag      string            `json:"tag"`
		Protocol string            `json:"protocol"`
		Settings map[string]string `json:"settings"`
	}
	if err := json.Unmarshal(cfg.OutboundConfigs, &outbounds); err != nil {
		t.Fatalf("unmarshal outbounds: %v", err)
	}
	if outbounds[0].Settings["domainStrategy"] != "UseIPv4v6" {
		t.Fatalf("direct freedom domainStrategy = %q, want UseIPv4v6", outbounds[0].Settings["domainStrategy"])
	}
	if outbounds[1].Settings["domainStrategy"] != "UseIPv4" {
		t.Fatalf("explicit freedom domainStrategy overwritten: %q", outbounds[1].Settings["domainStrategy"])
	}
	if outbounds[2].Protocol != "blackhole" || len(outbounds[2].Settings) != 0 {
		t.Fatalf("non-freedom outbound modified: %+v", outbounds[2])
	}

	var dnsObj struct {
		Servers      []string `json:"servers"`
		DisableCache bool     `json:"disableCache"`
	}
	if err := json.Unmarshal(cfg.DNSConfig, &dnsObj); err != nil {
		t.Fatalf("unmarshal dns: %v", err)
	}
	if dnsObj.DisableCache || !slices.Equal(dnsObj.Servers, []string{"1.1.1.1", "8.8.8.8"}) {
		t.Fatalf("expected built-in cached DNS, got %s", string(cfg.DNSConfig))
	}

	// Custom DNS servers must be preserved.
	customCfg := &xray.Config{
		DNSConfig: json_util.RawMessage(`{"servers":["9.9.9.9"]}`),
	}
	applyXrayPerformanceSettings(db, customCfg)
	if string(customCfg.DNSConfig) != `{"servers":["9.9.9.9"]}` {
		t.Fatalf("custom DNS servers were overwritten: %s", string(customCfg.DNSConfig))
	}

	// Disabling xrayDnsCacheEnable leaves DNSConfig and OutboundConfigs untouched.
	_ = ss.setBool("xrayDnsCacheEnable", false)
	offCfg := &xray.Config{
		DNSConfig:       json_util.RawMessage(`{}`),
		OutboundConfigs: json_util.RawMessage(origOutbounds),
	}
	applyXrayPerformanceSettings(db, offCfg)
	if string(offCfg.DNSConfig) != `{}` {
		t.Fatalf("dns cache disabled still modified DNSConfig: %s", string(offCfg.DNSConfig))
	}
	if string(offCfg.OutboundConfigs) != origOutbounds {
		t.Fatalf("dns cache disabled still modified OutboundConfigs: %s", string(offCfg.OutboundConfigs))
	}
}

func TestTorrentBlockerPerfSettings(t *testing.T) {
	dir := t.TempDir()
	dbtest.InitDB(t, filepath.Join(dir, "tb_perf.db"))
	db := database.GetDB()
	ss := &SettingService{}

	// Default mode is "off": disabled even when log.access is set, sniffing untouched.
	cfgDefault := &xray.Config{
		LogConfig: json_util.RawMessage(`{"access":"/var/log/xray-access.log","loglevel":"warning"}`),
		InboundConfigs: []xray.InboundConfig{
			{Tag: "in-disabled", Sniffing: json_util.RawMessage(`{"enabled":false}`)},
		},
	}
	applyXrayPerformanceSettings(db, cfgDefault)
	if !slices.Contains(cfgDefault.ExtraEnv, "XRAY_TORRENT_BLOCKER=0") {
		t.Fatalf("default mode (off) should disable torrent blocker, got env=%v", cfgDefault.ExtraEnv)
	}
	if string(cfgDefault.InboundConfigs[0].Sniffing) != `{"enabled":false}` {
		t.Fatalf("disabled blocker must not modify sniffing, got %s", string(cfgDefault.InboundConfigs[0].Sniffing))
	}

	// Mode "auto": enabled ONLY when log.access is non-empty and != "none".
	_ = ss.SetTorrentBlockerMode("auto")
	cfgWithAccess := &xray.Config{
		LogConfig: json_util.RawMessage(`{"access":"/var/log/xray-access.log","loglevel":"warning"}`),
		InboundConfigs: []xray.InboundConfig{
			{Tag: "api"},
			{Tag: "in-enabled", Sniffing: json_util.RawMessage(`{"enabled":true,"destOverride":["http","tls"]}`)},
			{Tag: "in-disabled", Sniffing: json_util.RawMessage(`{"enabled":false}`)},
		},
	}
	applyXrayPerformanceSettings(db, cfgWithAccess)
	if !slices.Contains(cfgWithAccess.ExtraEnv, "XRAY_TORRENT_BLOCKER=1") {
		t.Fatalf("auto + access log should enable torrent blocker, got env=%v", cfgWithAccess.ExtraEnv)
	}
	if string(cfgWithAccess.InboundConfigs[1].Sniffing) != `{"enabled":true,"destOverride":["http","tls"]}` {
		t.Fatalf("already-enabled sniffing must not be modified: %s", string(cfgWithAccess.InboundConfigs[1].Sniffing))
	}
	if string(cfgWithAccess.InboundConfigs[2].Sniffing) != `{"enabled":true,"destOverride":["bittorrent"],"routeOnly":true}` {
		t.Fatalf("disabled inbound should gain bittorrent routeOnly sniffing, got %s", string(cfgWithAccess.InboundConfigs[2].Sniffing))
	}
	if len(cfgWithAccess.InboundConfigs[0].Sniffing) != 0 {
		t.Fatalf("api inbound must never get sniffing")
	}

	// auto + access="none" => disabled and sniffing untouched.
	cfgNoAccess := &xray.Config{
		LogConfig: json_util.RawMessage(`{"access":"none","loglevel":"warning"}`),
		InboundConfigs: []xray.InboundConfig{
			{Tag: "in-disabled", Sniffing: json_util.RawMessage(`{"enabled":false}`)},
		},
	}
	applyXrayPerformanceSettings(db, cfgNoAccess)
	if !slices.Contains(cfgNoAccess.ExtraEnv, "XRAY_TORRENT_BLOCKER=0") {
		t.Fatalf("auto + access=none should disable torrent blocker, got env=%v", cfgNoAccess.ExtraEnv)
	}
	if string(cfgNoAccess.InboundConfigs[0].Sniffing) != `{"enabled":false}` {
		t.Fatalf("disabled blocker must not modify sniffing, got %s", string(cfgNoAccess.InboundConfigs[0].Sniffing))
	}

	// mode="on" overrides access="none" and passes custom duration/fanout/whitelist.
	_ = ss.SetTorrentBlockerMode("on")
	_ = ss.SetTorrentBlockerDuration(600)
	_ = ss.setBool("torrentBlockerFanoutEnable", true)
	_ = ss.setString("torrentBlockerWhitelist", "vip@example.com")
	cfgForcedOn := &xray.Config{
		LogConfig: json_util.RawMessage(`{"access":"none"}`),
	}
	applyXrayPerformanceSettings(db, cfgForcedOn)
	wantEnv := []string{
		"XRAY_TORRENT_BLOCKER=1",
		"XRAY_TORRENT_BLOCKER_DURATION=600",
		"XRAY_TORRENT_BLOCKER_FANOUT=1",
		"XRAY_TORRENT_BLOCKER_WHITELIST=vip@example.com",
	}
	if !slices.Equal(cfgForcedOn.ExtraEnv, wantEnv) {
		t.Fatalf("forced on ExtraEnv = %v, want %v", cfgForcedOn.ExtraEnv, wantEnv)
	}

	// mode="off" overrides active access log.
	_ = ss.SetTorrentBlockerMode("off")
	cfgForcedOff := &xray.Config{
		LogConfig: json_util.RawMessage(`{"access":"/var/log/xray-access.log"}`),
	}
	applyXrayPerformanceSettings(db, cfgForcedOff)
	if !slices.Contains(cfgForcedOff.ExtraEnv, "XRAY_TORRENT_BLOCKER=0") {
		t.Fatalf("forced off should disable torrent blocker, got env=%v", cfgForcedOff.ExtraEnv)
	}
}

func TestCpuSupportsAMD64v3(t *testing.T) {
	v3Intel := "processor\t: 0\nflags\t\t: fpu vme de pse tsc msr pae mce cx8 apic sep mtrr pge mca cmov pat pse36 clflush mmx fxsr sse sse2 ss ht syscall nx pdpe1gb rdtscp lm constant_tsc rep_good nopl xtopology nonstop_tsc cpuid aperfmperf pni pclmulqdq ssse3 fma cx16 pcid sse4_1 sse4_2 x2apic movbe popcnt aes xsave avx f16c rdrand avx2 smep bmi1 bmi2 abm\n"
	if !parseCPUInfoSupportsAMD64v3(v3Intel) {
		t.Fatal("expected Intel AVX2/BMI2/ABM cpuinfo to support amd64-v3")
	}
	v3AMD := "flags : sse4_2 popcnt cx16 avx avx2 bmi1 bmi2 f16c fma movbe xsave lzcnt\n"
	if !parseCPUInfoSupportsAMD64v3(v3AMD) {
		t.Fatal("expected AMD AVX2/BMI2/LZCNT cpuinfo to support amd64-v3")
	}
	oldCPU := "flags : fpu sse sse2 sse4_1 sse4_2 popcnt aes xsave avx\n"
	if parseCPUInfoSupportsAMD64v3(oldCPU) {
		t.Fatal("expected older CPU without avx2/bmi2 to return false")
	}
}
