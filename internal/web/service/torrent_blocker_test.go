package service

import (
	"fmt"
	"path/filepath"
	"testing"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/dbtest"
	"github.com/mhsanaei/3x-ui/v3/internal/database/model"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

func TestTorrentBlockServicePersistenceDedupAndFilter(t *testing.T) {
	dir := t.TempDir()
	dbtest.InitDB(t, filepath.Join(dir, "tb_service.db"))
	db := database.GetDB()

	const baseNow int64 = 1_750_000_000
	snap := &xray.TorrentBlockSnapshot{
		Enabled:       true,
		DurationSec:   300,
		FanoutEnabled: false,
		ActiveCount:   1,
		Events: []xray.TorrentBlockEvent{
			{
				ID:          2,
				Email:       "seeder@example.com",
				SourceIP:    "203.0.113.10",
				Target:      "198.51.100.2:6881",
				Protocol:    "bittorrent-dht",
				Reason:      "Mainline DHT KRPC (BEP 5)",
				BlockedAt:   baseNow - 60,
				UnblockAt:   baseNow + 240,
				DurationSec: 300,
				Active:      true,
			},
			{
				ID:          1,
				Email:       "old@example.com",
				SourceIP:    "203.0.113.20",
				Target:      "tracker.example:80",
				Protocol:    "bittorrent-http-tracker",
				Reason:      "BitTorrent HTTP tracker announce",
				BlockedAt:   baseNow - 600,
				UnblockAt:   baseNow - 300,
				DurationSec: 300,
				Active:      false,
			},
		},
	}

	// Persisting twice must deduplicate cleanly.
	if err := persistTorrentBlockSnapshot(db, snap); err != nil {
		t.Fatalf("persist #1: %v", err)
	}
	if err := persistTorrentBlockSnapshot(db, snap); err != nil {
		t.Fatalf("persist #2: %v", err)
	}
	var count int64
	if err := db.Model(&model.TorrentBlock{}).Count(&count).Error; err != nil {
		t.Fatalf("count: %v", err)
	}
	if count != 2 {
		t.Fatalf("expected 2 deduplicated rows, got %d", count)
	}

	// Build response with live snapshot.
	resp, err := buildTorrentBlockListResponse(db, snap, true, "auto", 300, false, "", 50, "", baseNow)
	if err != nil {
		t.Fatalf("build list: %v", err)
	}
	if !resp.Enabled || resp.ActiveCount != 1 || len(resp.Blocks) != 2 {
		t.Fatalf("unexpected response summary: enabled=%v active=%d len=%d", resp.Enabled, resp.ActiveCount, len(resp.Blocks))
	}
	if resp.Blocks[0].Email != "seeder@example.com" || !resp.Blocks[0].Active || resp.Blocks[0].RemainingSec != 240 {
		t.Fatalf("unexpected newest block: %+v", resp.Blocks[0])
	}
	if resp.Blocks[1].Email != "old@example.com" || resp.Blocks[1].Active || resp.Blocks[1].RemainingSec != 0 {
		t.Fatalf("unexpected expired block: %+v", resp.Blocks[1])
	}

	// Filter by email/protocol substring.
	filtered, err := buildTorrentBlockListResponse(db, snap, true, "auto", 300, false, "", 50, "dht", baseNow)
	if err != nil {
		t.Fatalf("build filtered: %v", err)
	}
	if len(filtered.Blocks) != 1 || filtered.Blocks[0].Email != "seeder@example.com" {
		t.Fatalf("unexpected filtered blocks: %+v", filtered.Blocks)
	}

	// If Xray restarted cleanly (snap.ActiveCount == 0), stale active badge must clear.
	restartedSnap := &xray.TorrentBlockSnapshot{Enabled: true, DurationSec: 300, ActiveCount: 0, Events: []xray.TorrentBlockEvent{}}
	afterRestart, err := buildTorrentBlockListResponse(db, restartedSnap, true, "auto", 300, false, "", 50, "", baseNow)
	if err != nil {
		t.Fatalf("build after restart: %v", err)
	}
	if afterRestart.ActiveCount != 0 || afterRestart.Blocks[0].Active || afterRestart.Blocks[0].RemainingSec != 0 {
		t.Fatalf("expected active status cleared after xray restart, got %+v", afterRestart.Blocks[0])
	}

	// Auto-pruning keeps at most maxStoredTorrentBlocks rows.
	events := make([]xray.TorrentBlockEvent, 0, 520)
	for i := 520; i >= 1; i-- {
		events = append(events, xray.TorrentBlockEvent{
			Email:       fmt.Sprintf("user-%d@example.com", i),
			Protocol:    "bittorrent-tcp",
			Reason:      "BitTorrent TCP handshake (BEP 3)",
			BlockedAt:   baseNow + int64(i),
			UnblockAt:   baseNow + int64(i) + 300,
			DurationSec: 300,
		})
	}
	if err := persistTorrentBlockSnapshot(db, &xray.TorrentBlockSnapshot{Events: events}); err != nil {
		t.Fatalf("persist bulk: %v", err)
	}
	if err := db.Model(&model.TorrentBlock{}).Count(&count).Error; err != nil {
		t.Fatalf("count after prune: %v", err)
	}
	if count > maxStoredTorrentBlocks {
		t.Fatalf("expected auto-prune <= %d rows, got %d", maxStoredTorrentBlocks, count)
	}
}
