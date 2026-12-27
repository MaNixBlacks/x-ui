package service

import (
	"strings"
	"sync"
	"time"

	"gorm.io/gorm"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/model"
)

const presenceCacheTTL = 30 * time.Second

type presenceSlot uint8

const (
	presenceNodes presenceSlot = iota
	presenceInboundMoves
	presenceMtproto
	presenceAmneziaWG
	presenceTuic
	presenceOutboundSubs
	presenceSlotCount
)

type presenceEntry struct {
	knownEmpty bool
	expiresAt  time.Time
	generation uint64
}

// presenceCacheStore caches "0 matching rows in DB" observations for low-frequency
// optional features (remote nodes, sidecar protocols, inbound moves, outbound
// subscriptions) so standalone high-scale nodes avoid redundant SQL queries every
// 5-10 seconds. It is strictly negative-only: as soon as any row is created or
// modified via GORM hooks (or post-commit invalidation), the slot resets and all
// queries execute normally.
type presenceCacheStore struct {
	mu      sync.RWMutex
	db      *gorm.DB
	entries [presenceSlotCount]presenceEntry
}

var presenceCache = &presenceCacheStore{}

func init() {
	database.RegisterInitHook(presenceCache.installWriteHooks)
}

func InvalidatePresenceNodes() {
	presenceCache.invalidateSlots(presenceNodes)
}

func InvalidatePresenceInbounds() {
	presenceCache.invalidateSlots(presenceMtproto, presenceAmneziaWG, presenceTuic)
}

func InvalidatePresenceOutboundSubs() {
	presenceCache.invalidateSlots(presenceOutboundSubs)
}

func InvalidatePresenceInboundMoves() {
	presenceCache.invalidateSlots(presenceInboundMoves)
}

func (c *presenceCacheStore) invalidateSlots(slots ...presenceSlot) {
	c.mu.Lock()
	for _, slot := range slots {
		c.entries[slot].generation++
		c.entries[slot].knownEmpty = false
		c.entries[slot].expiresAt = time.Time{}
	}
	c.mu.Unlock()
}

func (c *presenceCacheStore) invalidateIfDB(d *gorm.DB, slots ...presenceSlot) {
	c.mu.Lock()
	if c.db == d {
		for _, slot := range slots {
			c.entries[slot].generation++
			c.entries[slot].knownEmpty = false
			c.entries[slot].expiresAt = time.Time{}
		}
	}
	c.mu.Unlock()
}

func (c *presenceCacheStore) invalidateTable(d *gorm.DB, table string) {
	switch table {
	case "nodes":
		c.invalidateIfDB(d, presenceNodes)
	case "inbounds":
		c.invalidateIfDB(d, presenceMtproto, presenceAmneziaWG, presenceTuic)
	case "outbound_subscriptions":
		c.invalidateIfDB(d, presenceOutboundSubs)
	case "inbound_move_jobs":
		c.invalidateIfDB(d, presenceInboundMoves)
	}
}

func (c *presenceCacheStore) installWriteHooks(d *gorm.DB) error {
	if d == nil {
		return nil
	}
	cb := func(tx *gorm.DB) {
		if table := stmtTable(tx); table != "" {
			c.invalidateTable(d, table)
		}
	}
	onRaw := func(tx *gorm.DB) {
		if tx == nil || tx.Statement == nil {
			return
		}
		sqlStr := strings.ToLower(tx.Statement.SQL.String())
		if !(strings.Contains(sqlStr, "insert ") || strings.Contains(sqlStr, "update ") ||
			strings.Contains(sqlStr, "delete ") || strings.Contains(sqlStr, "replace ") ||
			strings.Contains(sqlStr, "truncate ")) {
			return
		}
		if strings.Contains(sqlStr, "nodes") {
			c.invalidateIfDB(d, presenceNodes)
		}
		if strings.Contains(sqlStr, "inbounds") {
			c.invalidateIfDB(d, presenceMtproto, presenceAmneziaWG, presenceTuic)
		}
		if strings.Contains(sqlStr, "outbound_subscriptions") {
			c.invalidateIfDB(d, presenceOutboundSubs)
		}
		if strings.Contains(sqlStr, "inbound_move_jobs") {
			c.invalidateIfDB(d, presenceInboundMoves)
		}
	}
	if err := d.Callback().Create().After("gorm:create").Register("service:presence_cache_create", cb); err != nil {
		return err
	}
	if err := d.Callback().Update().After("gorm:update").Register("service:presence_cache_update", cb); err != nil {
		return err
	}
	if err := d.Callback().Delete().After("gorm:delete").Register("service:presence_cache_delete", cb); err != nil {
		return err
	}
	if err := d.Callback().Raw().After("gorm:raw").Register("service:presence_cache_raw", onRaw); err != nil {
		return err
	}

	c.mu.Lock()
	c.db = d
	for i := range c.entries {
		c.entries[i].generation++
		c.entries[i].knownEmpty = false
		c.entries[i].expiresAt = time.Time{}
	}
	c.mu.Unlock()
	return nil
}

// checkEmpty reports whether slot is known empty for db within its TTL and
// returns the current slot generation to pass to markEmpty if a query finds 0 rows.
func (c *presenceCacheStore) checkEmpty(db *gorm.DB, slot presenceSlot) (uint64, bool) {
	if db == nil {
		return 0, false
	}
	now := time.Now()
	c.mu.RLock()
	if c.db != db {
		c.mu.RUnlock()
		return 0, false
	}
	e := c.entries[slot]
	c.mu.RUnlock()
	if e.knownEmpty && now.Before(e.expiresAt) {
		return e.generation, true
	}
	return e.generation, false
}

// markEmpty records that slot had 0 rows only if db is still the bound handle
// and no write invalidated the slot since checkEmpty captured gen.
func (c *presenceCacheStore) markEmpty(db *gorm.DB, slot presenceSlot, gen uint64) {
	if db == nil {
		return
	}
	expiresAt := time.Now().Add(presenceCacheTTL)
	c.mu.Lock()
	if c.db == db && c.entries[slot].generation == gen {
		c.entries[slot].knownEmpty = true
		c.entries[slot].expiresAt = expiresAt
	}
	c.mu.Unlock()
}

func hasEnabledLocalAmneziaWG(db *gorm.DB) (bool, error) {
	gen, empty := presenceCache.checkEmpty(db, presenceAmneziaWG)
	if empty {
		return false, nil
	}
	var count int64
	if err := db.Model(model.Inbound{}).
		Where("protocol = ? AND enable = ? AND node_id IS NULL", model.AmneziaWG, true).
		Count(&count).Error; err != nil {
		return false, err
	}
	if count == 0 {
		presenceCache.markEmpty(db, presenceAmneziaWG, gen)
		return false, nil
	}
	return true, nil
}
