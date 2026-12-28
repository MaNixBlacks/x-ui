package service

import (
	"fmt"
	"strings"
	"sync"
	"time"

	"gorm.io/gorm"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/model"
	"github.com/mhsanaei/3x-ui/v3/internal/logger"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

const (
	defaultTorrentBlockLimit = 50
	maxTorrentBlockLimit     = 200
	maxStoredTorrentBlocks   = 500
)

var torrentBlockSyncMu sync.Mutex

// TorrentBlockItem is one serialized row returned by the torrent-blocks JSON API.
type TorrentBlockItem struct {
	Id             int    `json:"id"`
	Email          string `json:"email"`
	SourceIP       string `json:"sourceIp"`
	Target         string `json:"target"`
	Protocol       string `json:"protocol"`
	Reason         string `json:"reason"`
	BlockedAt      int64  `json:"blockedAt"`
	UnblockAt      int64  `json:"unblockAt"`
	DurationSec    int64  `json:"durationSec"`
	Active         bool   `json:"active"`
	RemainingSec   int64  `json:"remainingSec"`
	UnblockedEarly bool   `json:"unblockedEarly"`
}

// TorrentBlockListResponse is the JSON payload returned by GET/POST /panel/api/server/torrentBlocks.
type TorrentBlockListResponse struct {
	Enabled       bool               `json:"enabled"`
	Mode          string             `json:"mode"`
	DurationSec   int                `json:"durationSec"`
	FanoutEnabled bool               `json:"fanoutEnabled"`
	Whitelist     string             `json:"whitelist"`
	ActiveCount   int                `json:"activeCount"`
	TotalStored   int64              `json:"totalStored"`
	Blocks        []TorrentBlockItem `json:"blocks"`
}

// TorrentBlockService synchronizes automatic temporary BitTorrent ban events from
// the running Xray core into the panel DB (bounded to the latest 500 rows) and
// serves the JSON journal + manual unblock/clear actions.
type TorrentBlockService struct {
	settingService SettingService
	xrayService    XrayService
}

func torrentEventKey(blockedAt int64, email, protocol string) string {
	return fmt.Sprintf("%d|%s|%s", blockedAt, strings.ToLower(strings.TrimSpace(email)), protocol)
}

// IsEffectivelyEnabled reports whether automatic torrent blocking should be active
// given the saved mode ("auto" | "on" | "off") and current Xray access-log config.
func (s *TorrentBlockService) IsEffectivelyEnabled() (enabled bool, mode string) {
	mode, err := s.settingService.GetTorrentBlockerMode()
	if err != nil {
		mode = "off"
	}
	if mode == "on" {
		return true, mode
	}
	if mode != "auto" {
		return false, "off"
	}
	accessEnabled, err := s.settingService.GetAccessLogEnable()
	if err != nil {
		return false, mode
	}
	return accessEnabled, mode
}

// SyncIfEnabled pulls recent torrent block events from Xray into PostgreSQL only
// when the blocker is active (zero RPC cost when disabled).
func (s *TorrentBlockService) SyncIfEnabled() {
	enabled, _ := s.IsEffectivelyEnabled()
	if !enabled {
		return
	}
	if _, err := s.SyncFromXray(maxTorrentBlockLimit); err != nil {
		logger.Debug("sync torrent blocks from xray failed:", err)
	}
}

// SyncFromXray fetches the latest events from Xray's in-memory ring buffer and
// persists any unseen rows into torrent_blocks, auto-pruning rows older than the
// newest 500 entries.
func (s *TorrentBlockService) SyncFromXray(limit int) (*xray.TorrentBlockSnapshot, error) {
	snap, running, err := s.xrayService.GetTorrentBlocksFromXray(limit)
	if err != nil || !running || snap == nil {
		return snap, err
	}
	if err := persistTorrentBlockSnapshot(database.GetDB(), snap); err != nil {
		return snap, err
	}
	return snap, nil
}

func persistTorrentBlockSnapshot(db *gorm.DB, snap *xray.TorrentBlockSnapshot) error {
	if db == nil || snap == nil || len(snap.Events) == 0 {
		return nil
	}
	torrentBlockSyncMu.Lock()
	defer torrentBlockSyncMu.Unlock()

	var recent []model.TorrentBlock
	if err := db.Order("blocked_at DESC, id DESC").Limit(maxTorrentBlockLimit + 50).Find(&recent).Error; err != nil {
		return err
	}
	existing := make(map[string]struct{}, len(recent))
	for _, r := range recent {
		existing[torrentEventKey(r.BlockedAt, r.Email, r.Protocol)] = struct{}{}
	}

	toInsert := make([]model.TorrentBlock, 0, len(snap.Events))
	// Iterate oldest-to-newest so autoincrement IDs follow chronological order.
	for i := len(snap.Events) - 1; i >= 0; i-- {
		ev := snap.Events[i]
		if strings.TrimSpace(ev.Email) == "" || ev.BlockedAt <= 0 {
			continue
		}
		k := torrentEventKey(ev.BlockedAt, ev.Email, ev.Protocol)
		if _, dup := existing[k]; dup {
			continue
		}
		existing[k] = struct{}{}
		toInsert = append(toInsert, model.TorrentBlock{
			Email:          ev.Email,
			SourceIP:       ev.SourceIP,
			Target:         ev.Target,
			Protocol:       ev.Protocol,
			Reason:         ev.Reason,
			BlockedAt:      ev.BlockedAt,
			UnblockAt:      ev.UnblockAt,
			DurationSec:    ev.DurationSec,
			UnblockedEarly: false,
		})
	}
	if len(toInsert) == 0 {
		return nil
	}

	return db.Transaction(func(tx *gorm.DB) error {
		if err := tx.Create(&toInsert).Error; err != nil {
			return err
		}
		var total int64
		if err := tx.Model(&model.TorrentBlock{}).Count(&total).Error; err != nil {
			return err
		}
		if total > maxStoredTorrentBlocks {
			var keepIDs []int
			if err := tx.Model(&model.TorrentBlock{}).
				Order("blocked_at DESC, id DESC").
				Limit(maxStoredTorrentBlocks).
				Pluck("id", &keepIDs).Error; err != nil {
				return err
			}
			if len(keepIDs) > 0 {
				if err := tx.Where("id NOT IN ?", keepIDs).Delete(&model.TorrentBlock{}).Error; err != nil {
					return err
				}
			}
		}
		return nil
	})
}

// ListBlocks syncs the latest events from Xray (when running) and returns up to
// limit recent block rows (default 50, max 200) optionally filtered by substring.
func (s *TorrentBlockService) ListBlocks(limit int, filter string) (*TorrentBlockListResponse, error) {
	if limit <= 0 {
		limit = defaultTorrentBlockLimit
	}
	if limit > maxTorrentBlockLimit {
		limit = maxTorrentBlockLimit
	}

	snap, _ := s.SyncFromXray(maxTorrentBlockLimit)

	enabled, mode := s.IsEffectivelyEnabled()
	durationSec, err := s.settingService.GetTorrentBlockerDuration()
	if err != nil {
		durationSec = 300
	}
	fanout, _ := s.settingService.GetTorrentBlockerFanoutEnable()
	whitelist, _ := s.settingService.GetTorrentBlockerWhitelist()

	if snap != nil {
		enabled = snap.Enabled
		if snap.DurationSec > 0 {
			durationSec = int(snap.DurationSec)
		}
		fanout = snap.FanoutEnabled
	}

	return buildTorrentBlockListResponse(
		database.GetDB(),
		snap,
		enabled,
		mode,
		durationSec,
		fanout,
		whitelist,
		limit,
		filter,
		time.Now().Unix(),
	)
}

func buildTorrentBlockListResponse(
	db *gorm.DB,
	snap *xray.TorrentBlockSnapshot,
	enabled bool,
	mode string,
	durationSec int,
	fanout bool,
	whitelist string,
	limit int,
	filter string,
	nowUnix int64,
) (*TorrentBlockListResponse, error) {
	resp := &TorrentBlockListResponse{
		Enabled:       enabled,
		Mode:          mode,
		DurationSec:   durationSec,
		FanoutEnabled: fanout,
		Whitelist:     whitelist,
		Blocks:        []TorrentBlockItem{},
	}
	if db == nil {
		return resp, nil
	}

	var total int64
	_ = db.Model(&model.TorrentBlock{}).Count(&total).Error
	resp.TotalStored = total

	query := db.Model(&model.TorrentBlock{}).Order("blocked_at DESC, id DESC")
	filterTrim := strings.TrimSpace(filter)
	if filterTrim != "" {
		like := "%" + strings.ToLower(filterTrim) + "%"
		query = query.Where(
			"LOWER(email) LIKE ? OR LOWER(source_ip) LIKE ? OR LOWER(target) LIKE ? OR LOWER(protocol) LIKE ? OR LOWER(reason) LIKE ?",
			like, like, like, like, like,
		)
	}
	var rows []model.TorrentBlock
	if err := query.Limit(limit).Find(&rows).Error; err != nil {
		return nil, err
	}

	// Reconcile active status against live Xray snapshot when available so an Xray
	// restart (which clears in-memory bans) never displays stale "active" badges.
	liveKnown := snap != nil
	liveActiveByEmail := make(map[string]int64)
	if snap != nil {
		resp.ActiveCount = int(snap.ActiveCount)
		for _, ev := range snap.Events {
			if ev.Active {
				k := strings.ToLower(strings.TrimSpace(ev.Email))
				if ev.UnblockAt > liveActiveByEmail[k] {
					liveActiveByEmail[k] = ev.UnblockAt
				}
			}
		}
	}

	items := make([]TorrentBlockItem, 0, len(rows))
	computedActive := make(map[string]struct{})
	for _, r := range rows {
		active := !r.UnblockedEarly && r.UnblockAt > nowUnix
		unblockAt := r.UnblockAt
		if liveKnown {
			if snap.ActiveCount == 0 {
				active = false
			} else if len(snap.Events) < maxTorrentBlockLimit {
				liveUntil, ok := liveActiveByEmail[strings.ToLower(strings.TrimSpace(r.Email))]
				if !ok || liveUntil <= nowUnix {
					active = false
				} else if liveUntil > unblockAt {
					unblockAt = liveUntil
				}
			}
		}
		var rem int64
		if active {
			rem = unblockAt - nowUnix
			if rem < 0 {
				rem = 0
				active = false
			} else {
				computedActive[strings.ToLower(strings.TrimSpace(r.Email))] = struct{}{}
			}
		}
		items = append(items, TorrentBlockItem{
			Id:             r.Id,
			Email:          r.Email,
			SourceIP:       r.SourceIP,
			Target:         r.Target,
			Protocol:       r.Protocol,
			Reason:         r.Reason,
			BlockedAt:      r.BlockedAt,
			UnblockAt:      unblockAt,
			DurationSec:    r.DurationSec,
			Active:         active,
			RemainingSec:   rem,
			UnblockedEarly: r.UnblockedEarly,
		})
	}
	if !liveKnown {
		resp.ActiveCount = len(computedActive)
	}
	resp.Blocks = items
	return resp, nil
}

// UnblockUser immediately lifts an active temporary ban for email in Xray-core
// and marks matching active journal entries as unblocked early.
func (s *TorrentBlockService) UnblockUser(email string) (bool, error) {
	email = strings.TrimSpace(email)
	if email == "" {
		return false, fmt.Errorf("email is required")
	}
	removed, err := s.xrayService.UnblockTorrentUserInXray(email)
	if err != nil {
		return false, err
	}
	nowUnix := time.Now().Unix()
	if db := database.GetDB(); db != nil {
		res := db.Model(&model.TorrentBlock{}).
			Where("LOWER(email) = ? AND unblock_at > ? AND unblocked_early = ?", strings.ToLower(email), nowUnix, false).
			Updates(map[string]any{
				"unblock_at":      nowUnix,
				"unblocked_early": true,
			})
		if res.Error != nil {
			return removed, res.Error
		}
		if res.RowsAffected > 0 {
			removed = true
		}
	}
	return removed, nil
}

// ClearBlocks clears the torrent block history in both Xray-core's ring buffer
// and the panel database. Active in-memory bans continue expiring on schedule.
func (s *TorrentBlockService) ClearBlocks() error {
	if err := s.xrayService.ClearTorrentBlocksInXray(); err != nil {
		logger.Debug("clear xray torrent blocks failed:", err)
	}
	db := database.GetDB()
	if db == nil {
		return nil
	}
	return db.Where("1 = 1").Delete(&model.TorrentBlock{}).Error
}
