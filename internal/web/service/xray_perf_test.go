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

	// Defaults: clientIpTrackingEnable=false; xrayDnsCacheEnable/LowLog/FastSniffing=true.
	if enabled, err := ss.GetClientIpTrackingEnable(); err != nil || enabled {
		t.Fatalf("default clientIpTrackingEnable = (%v, %v), want (false, nil)", enabled, err)
	}

	cfg := &xray.Config{
		LogConfig: json_util.RawMessage(`{"loglevel":"warning","access":"/var/log/access.log"}`),
		DNSConfig: json_util.RawMessage(`{}`),
		InboundConfigs: []xray.InboundConfig{
			{Tag: "api"},
			{Tag: "inbound-443", Sniffing: json_util.RawMessage(`{"enabled":true,"destOverride":["http","tls","quic"],"routeOnly":false}`)},
		},
	}
	applyXrayPerformanceSettings(db, cfg)

	var logObj map[string]any
	if err := json.Unmarshal(cfg.LogConfig, &logObj); err != nil {
		t.Fatalf("unmarshal log: %v", err)
	}
	if logObj["loglevel"] != "none" || logObj["access"] != "none" {
		t.Fatalf("expected low log config, got %s", string(cfg.LogConfig))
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

	var sniffObj struct {
		Enabled      bool     `json:"enabled"`
		RouteOnly    bool     `json:"routeOnly"`
		DestOverride []string `json:"destOverride"`
	}
	if err := json.Unmarshal(cfg.InboundConfigs[1].Sniffing, &sniffObj); err != nil {
		t.Fatalf("unmarshal sniffing: %v", err)
	}
	if !sniffObj.Enabled || !sniffObj.RouteOnly || !slices.Equal(sniffObj.DestOverride, []string{"http", "tls"}) {
		t.Fatalf("expected routeOnly + no quic sniffing, got %s", string(cfg.InboundConfigs[1].Sniffing))
	}

	// Explicit debug loglevel and custom DNS servers must be preserved.
	customCfg := &xray.Config{
		LogConfig: json_util.RawMessage(`{"loglevel":"debug"}`),
		DNSConfig: json_util.RawMessage(`{"servers":["9.9.9.9"]}`),
	}
	applyXrayPerformanceSettings(db, customCfg)
	if string(customCfg.LogConfig) != `{"loglevel":"debug"}` {
		t.Fatalf("explicit debug loglevel was overwritten: %s", string(customCfg.LogConfig))
	}
	if string(customCfg.DNSConfig) != `{"servers":["9.9.9.9"]}` {
		t.Fatalf("custom DNS servers were overwritten: %s", string(customCfg.DNSConfig))
	}

	// Disabling toggles leaves everything untouched.
	_ = ss.setBool("xrayLowLogEnable", false)
	_ = ss.setBool("xrayDnsCacheEnable", false)
	_ = ss.setBool("xrayFastSniffingEnable", false)
	offCfg := &xray.Config{
		LogConfig: json_util.RawMessage(`{"loglevel":"warning"}`),
		DNSConfig: json_util.RawMessage(`{}`),
		InboundConfigs: []xray.InboundConfig{
			{Tag: "inbound-443", Sniffing: json_util.RawMessage(`{"enabled":true,"destOverride":["http","tls","quic"],"routeOnly":false}`)},
		},
	}
	applyXrayPerformanceSettings(db, offCfg)
	if string(offCfg.LogConfig) != `{"loglevel":"warning"}` {
		t.Fatalf("low log disabled still modified LogConfig: %s", string(offCfg.LogConfig))
	}
	if string(offCfg.DNSConfig) != `{}` {
		t.Fatalf("dns cache disabled still modified DNSConfig: %s", string(offCfg.DNSConfig))
	}
	if string(offCfg.InboundConfigs[0].Sniffing) != `{"enabled":true,"destOverride":["http","tls","quic"],"routeOnly":false}` {
		t.Fatalf("fast sniffing disabled still modified Sniffing: %s", string(offCfg.InboundConfigs[0].Sniffing))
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
