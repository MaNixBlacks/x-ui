package xray

import "testing"

func TestParseClientAndTagTrafficStat(t *testing.T) {
	email, isDown, ok := parseClientTrafficStat("user>>>alice@example.com>>>traffic>>>downlink")
	if !ok || email != "alice@example.com" || !isDown {
		t.Fatalf("downlink parse = (%q, %v, %v), want (alice@example.com, true, true)", email, isDown, ok)
	}
	email, isDown, ok = parseClientTrafficStat("user>>>bob>>>traffic>>>uplink")
	if !ok || email != "bob" || isDown {
		t.Fatalf("uplink parse = (%q, %v, %v), want (bob, false, true)", email, isDown, ok)
	}
	if _, _, ok := parseClientTrafficStat("user>>>a>b>>>traffic>>>uplink"); ok {
		t.Fatal("email containing '>' must be rejected")
	}
	if _, _, ok := parseClientTrafficStat("inbound>>>in-443>>>traffic>>>uplink"); ok {
		t.Fatal("inbound stat must not parse as client stat")
	}

	kind, tag, isDown, ok := parseTagTrafficStat("inbound>>>vless-443>>>traffic>>>uplink")
	if !ok || kind != "inbound" || tag != "vless-443" || isDown {
		t.Fatalf("inbound parse = (%q, %q, %v, %v)", kind, tag, isDown, ok)
	}
	kind, tag, isDown, ok = parseTagTrafficStat("outbound>>>psiphon_1>>>traffic>>>downlink")
	if !ok || kind != "outbound" || tag != "psiphon_1" || !isDown {
		t.Fatalf("outbound parse = (%q, %q, %v, %v)", kind, tag, isDown, ok)
	}
}

func TestDefaultXrayGCSettings(t *testing.T) {
	const gib = 1 << 30
	if gogc, lim := defaultXrayGCSettings(128 * gib); gogc != "400" || lim != "85196MiB" {
		t.Fatalf("128GiB => (%q, %q), want (400, 85196MiB)", gogc, lim)
	}
	if gogc, lim := defaultXrayGCSettings(24 * gib); gogc != "400" || lim != "15974MiB" {
		t.Fatalf("24GiB => (%q, %q), want (400, 15974MiB)", gogc, lim)
	}
	if gogc, lim := defaultXrayGCSettings(12 * gib); gogc != "400" || lim != "7987MiB" {
		t.Fatalf("12GiB => (%q, %q), want (400, 7987MiB)", gogc, lim)
	}
	// Typical 4 GB VPS reports ~3.82 GiB MemTotal in /proc/meminfo.
	if gogc, lim := defaultXrayGCSettings(3914 << 20); gogc != "400" || lim != "2152MiB" {
		t.Fatalf("3.82GiB => (%q, %q), want (400, 2152MiB)", gogc, lim)
	}
	if gogc, lim := defaultXrayGCSettings(4 * gib); gogc != "400" || lim != "2252MiB" {
		t.Fatalf("4GiB => (%q, %q), want (400, 2252MiB)", gogc, lim)
	}
	if gogc, lim := defaultXrayGCSettings(2 * gib); gogc != "200" || lim != "1126MiB" {
		t.Fatalf("2GiB => (%q, %q), want (200, 1126MiB)", gogc, lim)
	}
	if gogc, lim := defaultXrayGCSettings(512 << 20); gogc != "200" || lim != "384MiB" {
		t.Fatalf("512MiB => (%q, %q), want (200, 384MiB)", gogc, lim)
	}
	if gogc, lim := defaultXrayGCSettings(0); gogc != "200" || lim != "" {
		t.Fatalf("unknown RAM => (%q, %q), want (200, '')", gogc, lim)
	}
}

func TestBuildXrayChildEnvExtraOverrides(t *testing.T) {
	t.Setenv("XRAY_TORRENT_BLOCKER", "0")
	env := buildXrayChildEnv(
		"XRAY_TORRENT_BLOCKER=1",
		"XRAY_TORRENT_BLOCKER_DURATION=300",
	)
	seen := 0
	for _, kv := range env {
		if kv == "XRAY_TORRENT_BLOCKER=0" {
			t.Fatalf("inherited XRAY_TORRENT_BLOCKER=0 should have been overridden")
		}
		if kv == "XRAY_TORRENT_BLOCKER=1" || kv == "XRAY_TORRENT_BLOCKER_DURATION=300" {
			seen++
		}
	}
	if seen != 2 {
		t.Fatalf("expected 2 torrent blocker extra env entries, saw %d", seen)
	}
}

func TestConfigEqualsAndHotDiffExtraEnv(t *testing.T) {
	a := &Config{ExtraEnv: []string{"XRAY_TORRENT_BLOCKER=0"}}
	b := &Config{ExtraEnv: []string{"XRAY_TORRENT_BLOCKER=1"}}
	if a.Equals(b) {
		t.Fatal("configs with different ExtraEnv must not be Equal")
	}
	if _, ok := ComputeHotDiff(a, b); ok {
		t.Fatal("ExtraEnv change must require full Xray restart, not hot diff")
	}
}
