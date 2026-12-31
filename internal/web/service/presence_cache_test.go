package service

import (
	"context"
	"path/filepath"
	"slices"
	"sync/atomic"
	"testing"

	"gorm.io/gorm"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/dbtest"
	"github.com/mhsanaei/3x-ui/v3/internal/database/inboundmove"
	"github.com/mhsanaei/3x-ui/v3/internal/database/model"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

func TestPresenceCache_CachesEmptyAndInvalidatesOnWrite(t *testing.T) {
	dbtest.InitDB(t, filepath.Join(t.TempDir(), "presence.db"))
	db := database.GetDB()

	var queryCount atomic.Int64
	const cbName = "test:presence_query_counter"
	if err := db.Callback().Query().After("gorm:query").Register(cbName, func(*gorm.DB) {
		queryCount.Add(1)
	}); err != nil {
		t.Fatalf("register query callback: %v", err)
	}
	t.Cleanup(func() { _ = db.Callback().Query().Remove(cbName) })

	nodeSvc := &NodeService{}
	inboundSvc := &InboundService{}
	subSvc := &OutboundSubscriptionService{}

	// 1) First pass populates negative cache for all empty tables.
	if nodes, err := nodeSvc.ListOperational(); err != nil || len(nodes) != 0 {
		t.Fatalf("initial ListOperational = (%d, %v), want (0, nil)", len(nodes), err)
	}
	if inst, err := inboundSvc.DesiredMtprotoInstances(); err != nil || len(inst) != 0 {
		t.Fatalf("initial DesiredMtprotoInstances = (%d, %v), want (0, nil)", len(inst), err)
	}
	if inst, err := inboundSvc.DesiredAmneziaWGInstances(); err != nil || len(inst) != 0 {
		t.Fatalf("initial DesiredAmneziaWGInstances = (%d, %v), want (0, nil)", len(inst), err)
	}
	if inst, err := inboundSvc.DesiredTuicInstances(); err != nil || len(inst) != 0 {
		t.Fatalf("initial DesiredTuicInstances = (%d, %v), want (0, nil)", len(inst), err)
	}
	if hasAWG, err := hasEnabledLocalAmneziaWG(db); err != nil || hasAWG {
		t.Fatalf("initial hasEnabledLocalAmneziaWG = (%v, %v), want (false, nil)", hasAWG, err)
	}
	if out, err := subSvc.RunningAmneziaWGOutbounds(); err != nil || len(out) != 0 {
		t.Fatalf("initial RunningAmneziaWGOutbounds = (%d, %v), want (0, nil)", len(out), err)
	}
	if r, c, err := subSvc.RefreshAllEnabled(); err != nil || r != 0 || c != 0 {
		t.Fatalf("initial RefreshAllEnabled = (%d, %d, %v), want (0, 0, nil)", r, c, err)
	}
	if err := RunOneDisabledInboundMove(context.Background()); err != nil {
		t.Fatalf("initial RunOneDisabledInboundMove: %v", err)
	}

	// 2) Second pass must execute ZERO SQL queries (all served from presenceCache).
	queryCount.Store(0)
	if nodes, err := nodeSvc.ListOperational(); err != nil || len(nodes) != 0 {
		t.Fatalf("cached ListOperational = (%d, %v)", len(nodes), err)
	}
	if inst, err := inboundSvc.DesiredMtprotoInstances(); err != nil || len(inst) != 0 {
		t.Fatalf("cached DesiredMtprotoInstances = (%d, %v)", len(inst), err)
	}
	if inst, err := inboundSvc.DesiredAmneziaWGInstances(); err != nil || len(inst) != 0 {
		t.Fatalf("cached DesiredAmneziaWGInstances = (%d, %v)", len(inst), err)
	}
	if inst, err := inboundSvc.DesiredTuicInstances(); err != nil || len(inst) != 0 {
		t.Fatalf("cached DesiredTuicInstances = (%d, %v)", len(inst), err)
	}
	if hasAWG, err := hasEnabledLocalAmneziaWG(db); err != nil || hasAWG {
		t.Fatalf("cached hasEnabledLocalAmneziaWG = (%v, %v)", hasAWG, err)
	}
	if out, err := subSvc.RunningAmneziaWGOutbounds(); err != nil || len(out) != 0 {
		t.Fatalf("cached RunningAmneziaWGOutbounds = (%d, %v)", len(out), err)
	}
	if r, c, err := subSvc.RefreshAllEnabled(); err != nil || r != 0 || c != 0 {
		t.Fatalf("cached RefreshAllEnabled = (%d, %d, %v)", r, c, err)
	}
	if err := RunOneDisabledInboundMove(context.Background()); err != nil {
		t.Fatalf("cached RunOneDisabledInboundMove: %v", err)
	}
	if got := queryCount.Load(); got != 0 {
		t.Fatalf("expected 0 SQL queries on cached empty pass, got %d", got)
	}

	// 3) Direct GORM insert into nodes immediately invalidates presenceNodes.
	node := &model.Node{Name: "edge-1", Address: "127.0.0.1", Port: 2053, ApiToken: "tok", Enable: true}
	if err := db.Create(node).Error; err != nil {
		t.Fatalf("create node: %v", err)
	}
	nodes, err := nodeSvc.ListOperational()
	if err != nil || len(nodes) != 1 {
		t.Fatalf("ListOperational after insert = (%d, %v), want (1, nil)", len(nodes), err)
	}

	// Deleting the node re-arms empty caching on the next empty read.
	if err := db.Delete(&model.Node{}, node.Id).Error; err != nil {
		t.Fatalf("delete node: %v", err)
	}
	if nodes, err := nodeSvc.ListOperational(); err != nil || len(nodes) != 0 {
		t.Fatalf("ListOperational after delete = (%d, %v), want (0, nil)", len(nodes), err)
	}
	queryCount.Store(0)
	if nodes, err := nodeSvc.ListOperational(); err != nil || len(nodes) != 0 {
		t.Fatalf("re-cached ListOperational = (%d, %v)", len(nodes), err)
	}
	if got := queryCount.Load(); got != 0 {
		t.Fatalf("expected 0 SQL queries after re-caching empty nodes, got %d", got)
	}

	// 4) Direct GORM insert of an enabled local AmneziaWG inbound invalidates presenceAmneziaWG.
	awg := &model.Inbound{Tag: "awg-1", Protocol: model.AmneziaWG, Port: 51820, Enable: true, Settings: `{}`}
	if err := db.Create(awg).Error; err != nil {
		t.Fatalf("create awg inbound: %v", err)
	}
	if hasAWG, err := hasEnabledLocalAmneziaWG(db); err != nil || !hasAWG {
		t.Fatalf("hasEnabledLocalAmneziaWG after insert = (%v, %v), want (true, nil)", hasAWG, err)
	}

	// 5) Direct GORM insert of an InboundMoveJob invalidates presenceInboundMoves.
	move := &model.InboundMoveJob{
		OperationID:            "op-test-1",
		InboundID:              awg.Id,
		KeepDisabled:           true,
		Phase:                  inboundmove.Executing,
		CoordinatorIncarnation: "stale-incarnation",
	}
	if err := db.Create(move).Error; err != nil {
		t.Fatalf("create move job: %v", err)
	}
	if _, empty := presenceCache.checkEmpty(db, presenceInboundMoves); empty {
		t.Fatal("expected presenceInboundMoves to be invalidated after insert")
	}
}

func TestGetClientsLastOnlineNonZero(t *testing.T) {
	dbtest.InitDB(t, filepath.Join(t.TempDir(), "last_online.db"))
	db := database.GetDB()

	rows := []xray.ClientTraffic{
		{InboundId: 1, Email: "never@example.com", Enable: true, LastOnline: 0},
		{InboundId: 1, Email: "active1@example.com", Enable: true, LastOnline: 1700000001000},
		{InboundId: 1, Email: "active2@example.com", Enable: true, LastOnline: 1700000002000},
	}
	for i := range rows {
		if err := db.Create(&rows[i]).Error; err != nil {
			t.Fatalf("create traffic %d: %v", i, err)
		}
	}

	svc := &InboundService{}
	all, err := svc.GetClientsLastOnline()
	if err != nil {
		t.Fatalf("GetClientsLastOnline: %v", err)
	}
	if len(all) != 3 || all["never@example.com"] != 0 || all["active1@example.com"] != 1700000001000 {
		t.Fatalf("GetClientsLastOnline = %v, want 3 entries including zero", all)
	}

	nonZero, err := svc.GetClientsLastOnlineNonZero()
	if err != nil {
		t.Fatalf("GetClientsLastOnlineNonZero: %v", err)
	}
	if len(nonZero) != 2 {
		t.Fatalf("GetClientsLastOnlineNonZero len = %d (%v), want 2", len(nonZero), nonZero)
	}
	if _, exists := nonZero["never@example.com"]; exists {
		t.Fatalf("expected never@example.com (last_online=0) to be omitted")
	}
	if nonZero["active1@example.com"] != 1700000001000 || nonZero["active2@example.com"] != 1700000002000 {
		t.Fatalf("unexpected nonZero values: %v", nonZero)
	}
}

func TestCanonicalizeClientTrafficFastPathAndMerge(t *testing.T) {
	// Fast path: unique, non-nil, non-TUIC entries returned directly without cloning.
	in := []*xray.ClientTraffic{
		{Email: "a@x", Up: 10, Down: 20},
		{Email: "b@x", Up: 30, Down: 40},
	}
	got, err := canonicalizeClientTraffic(nil, in)
	if err != nil {
		t.Fatalf("fast path err: %v", err)
	}
	if len(got) != 2 || got[0] != in[0] || got[1] != in[1] {
		t.Fatalf("expected zero-clone fast path to preserve pointers, got %+v", got)
	}

	// Slow path: duplicates, nil, and TUIC fields merged & cleared cleanly.
	dupIn := []*xray.ClientTraffic{
		nil,
		{Email: "a@x", Up: 10, Down: 20, Enable: false, TuicUUID: "u1", TuicInboundId: 9},
		{Email: "a@x", Up: 5, Down: 7, Enable: true},
	}
	merged, err := canonicalizeClientTraffic(nil, dupIn)
	if err != nil {
		t.Fatalf("merge path err: %v", err)
	}
	if len(merged) != 1 {
		t.Fatalf("merged len = %d, want 1", len(merged))
	}
	if merged[0].Email != "a@x" || merged[0].Up != 15 || merged[0].Down != 27 || !merged[0].Enable ||
		merged[0].TuicUUID != "" || merged[0].TuicInboundId != 0 {
		t.Fatalf("unexpected merged traffic: %+v", merged[0])
	}
}

func TestLoadAllClientInboundAggregatedInterning(t *testing.T) {
	dbtest.InitDB(t, filepath.Join(t.TempDir(), "intern.db"))
	db := database.GetDB()

	for _, ib := range []*model.Inbound{
		{Id: 3, Tag: "in-3", Protocol: model.VLESS, Port: 10003, Enable: true, Settings: `{"clients":[]}`},
		{Id: 7, Tag: "in-7", Protocol: model.VLESS, Port: 10007, Enable: true, Settings: `{"clients":[]}`},
	} {
		if err := db.Create(ib).Error; err != nil {
			t.Fatalf("insert inbound %d: %v", ib.Id, err)
		}
	}
	for id := 1; id <= 4; id++ {
		c := &model.ClientRecord{Id: id, Email: "u" + string(rune('0'+id)) + "@example.com", Enable: true}
		if err := db.Create(c).Error; err != nil {
			t.Fatalf("insert client %d: %v", id, err)
		}
	}

	for id := 1; id <= 3; id++ {
		if err := db.Create(&model.ClientInbound{ClientId: id, InboundId: 3}).Error; err != nil {
			t.Fatalf("insert client_inbound %d: %v", id, err)
		}
	}
	if err := db.Create(&model.ClientInbound{ClientId: 4, InboundId: 3}).Error; err != nil {
		t.Fatalf("insert client_inbound 4a: %v", err)
	}
	if err := db.Create(&model.ClientInbound{ClientId: 4, InboundId: 7}).Error; err != nil {
		t.Fatalf("insert client_inbound 4b: %v", err)
	}

	into := make(map[int][]int, 4)
	if err := loadAllClientInboundAggregated(db, into); err != nil {
		t.Fatalf("loadAllClientInboundAggregated: %v", err)
	}
	for id := 1; id <= 3; id++ {
		if !slices.Equal(into[id], []int{3}) {
			t.Fatalf("client %d inbounds = %v, want [3]", id, into[id])
		}
	}
	if &into[1][0] != &into[2][0] || &into[1][0] != &into[3][0] {
		t.Fatalf("expected identical CSV inbound lists to share interned backing slice")
	}
	if !slices.Equal(into[4], []int{3, 7}) {
		t.Fatalf("client 4 inbounds = %v, want [3 7]", into[4])
	}
}
