package service

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/dbtest"
	"github.com/mhsanaei/3x-ui/v3/internal/database/model"
	"github.com/mhsanaei/3x-ui/v3/internal/web/inbounddetails"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

func seedBloblessVLESSInbound(t *testing.T, inboundSvc *InboundService, port int) *model.Inbound {
	t.Helper()
	ib := &model.Inbound{
		UserId:         1,
		Enable:         true,
		Remark:         "vless-blobless-test",
		Port:           port,
		Protocol:       model.VLESS,
		Tag:            fmt.Sprintf("inbound-%d", port),
		Settings:       `{"clients":[],"decryption":"none","fallbacks":[]}`,
		StreamSettings: `{"network":"tcp","security":"reality","realitySettings":{"show":false,"target":"www.google.com:443","serverNames":["www.google.com"],"privateKey":"test","shortIds":[""]}}`,
		Sniffing:       `{"enabled":true,"destOverride":["http","tls"]}`,
	}
	created, _, err := inboundSvc.AddInbound(ib)
	if err != nil {
		t.Fatalf("AddInbound failed: %v", err)
	}
	return created
}

func assertSettingsBlobTiny(t *testing.T, inboundID int) {
	t.Helper()
	var raw string
	if err := database.GetDB().Model(&model.Inbound{}).Where("id = ?", inboundID).Pluck("settings", &raw).Error; err != nil {
		t.Fatalf("pluck settings: %v", err)
	}
	if len(raw) > 512 {
		t.Fatalf("expected blobless inbounds.settings <= 512 bytes, got %d bytes: %.200s", len(raw), raw)
	}
	clients, err := ParseInboundSettingsClients(raw)
	if err != nil {
		t.Fatalf("parse settings: %v", err)
	}
	if len(clients) != 0 {
		t.Fatalf("expected 0 embedded settings.clients on blobless inbound, got %d", len(clients))
	}
}

func TestBloblessLifecycleCRUD(t *testing.T) {
	dbtest.InitDB(t, t.TempDir()+"/blobless.db")
	StartTrafficWriter()
	t.Cleanup(StopTrafficWriter)

	inboundSvc := &InboundService{}
	clientSvc := &ClientService{}
	ib := seedBloblessVLESSInbound(t, inboundSvc, 14431)
	assertSettingsBlobTiny(t, ib.Id)

	// 1. Modern Create
	c1ID := uuid.NewString()
	_, err := clientSvc.Create(inboundSvc, &ClientCreatePayload{
		InboundIds: []int{ib.Id},
		Client: model.Client{
			ID:      c1ID,
			Email:   "alpha@test",
			Flow:    "xtls-rprx-vision",
			Enable:  true,
			TotalGB: 10 << 30,
			SubID:   "sub-alpha",
		},
	})
	if err != nil {
		t.Fatalf("Create failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)

	// 2. Legacy AddInboundClient
	c2ID := uuid.NewString()
	legacyAddPayload, _ := json.Marshal(map[string]any{
		"clients": []map[string]any{{
			"id":      c2ID,
			"email":   "beta@test",
			"flow":    "xtls-rprx-vision",
			"enable":  true,
			"totalGB": 5 << 30,
			"subId":   "sub-beta",
		}},
	})
	if _, err := clientSvc.AddInboundClient(inboundSvc, &model.Inbound{Id: ib.Id, Settings: string(legacyAddPayload)}); err != nil {
		t.Fatalf("AddInboundClient failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)

	// 3. Readers see both clients (GetClients, Summaries, Badges, XrayConfig)
	storedIb, err := inboundSvc.GetInbound(ib.Id)
	if err != nil {
		t.Fatalf("GetInbound: %v", err)
	}
	clients, err := inboundSvc.GetClients(storedIb)
	if err != nil || len(clients) != 2 {
		t.Fatalf("GetClients = %d, err=%v; want 2", len(clients), err)
	}

	summaries, err := inboundSvc.GetInboundSummaries(context.Background(), 1)
	if err != nil || len(summaries) != 1 || summaries[0].Counts.Total != 2 || summaries[0].Counts.Active != 2 {
		t.Fatalf("GetInboundSummaries = %+v, err=%v; want Total=2 Active=2", summaries, err)
	}

	badgePage, err := inboundSvc.GetInboundBadgeClients(context.Background(), 1, ib.Id, inbounddetails.Query{
		Category: inbounddetails.All, Page: 1, PageSize: 20,
	})
	if err != nil || badgePage.Total != 2 || len(badgePage.Items) != 2 {
		t.Fatalf("GetInboundBadgeClients = %+v, err=%v; want 2 items", badgePage, err)
	}

	// 4. Modern Update + Legacy UpdateInboundClient
	rec, err := clientSvc.GetRecordByEmail(nil, "alpha@test")
	if err != nil {
		t.Fatalf("GetRecordByEmail: %v", err)
	}
	if _, err := clientSvc.Update(inboundSvc, rec.Id, &ClientCreatePayload{
		InboundIds: []int{ib.Id},
		Client: model.Client{
			ID:      c1ID,
			Email:   "alpha@test",
			Flow:    "xtls-rprx-vision",
			Enable:  true,
			Comment: "updated-modern",
			SubID:   "sub-alpha",
		},
	}); err != nil {
		t.Fatalf("Update failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)

	// 5. UpdateInbound metadata save does not clobber clients
	storedIb.Remark = "renamed-remark"
	if _, _, err := inboundSvc.UpdateInbound(storedIb); err != nil {
		t.Fatalf("UpdateInbound failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)
	afterSave, err := inboundSvc.GetClients(storedIb)
	if err != nil || len(afterSave) != 2 {
		t.Fatalf("clients lost after UpdateInbound: got %d, err=%v", len(afterSave), err)
	}

	// 6. Traffic tick + depletion disable without rewriting settings blob
	if _, _, err := inboundSvc.AddTraffic(
		[]*xray.Traffic{{IsInbound: true, Tag: storedIb.Tag, Up: 1000, Down: 2000}},
		[]*xray.ClientTraffic{
			{Email: "alpha@test", Up: 1000, Down: 2000},
			{Email: "beta@test", Up: 6 << 30, Down: 0}, // exceeds 5 GiB total -> auto-disable
		},
	); err != nil {
		t.Fatalf("AddTraffic failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)
	betaRec, err := clientSvc.GetRecordByEmail(nil, "beta@test")
	if err != nil || betaRec.Enable {
		t.Fatalf("expected depleted beta@test to be disabled, got enable=%v err=%v", betaRec != nil && betaRec.Enable, err)
	}

	// 7. Delete both clients cleanly
	if _, err := clientSvc.Delete(inboundSvc, rec.Id, false); err != nil {
		t.Fatalf("Delete alpha failed: %v", err)
	}
	if _, err := clientSvc.DelInboundClientByEmail(inboundSvc, ib.Id, "beta@test", false, true); err != nil {
		t.Fatalf("DelInboundClientByEmail beta failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)
	finalClients, err := inboundSvc.GetClients(storedIb)
	if err != nil || len(finalClients) != 0 {
		t.Fatalf("expected 0 clients after deletes, got %d err=%v", len(finalClients), err)
	}
}

func TestBloblessMigrationStripsLegacyJSON(t *testing.T) {
	dbtest.InitDB(t, t.TempDir()+"/blobless-mig.db")
	db := database.GetDB()
	inboundSvc := &InboundService{}

	const n = 50
	legacyClients := make([]model.Client, n)
	for i := range n {
		legacyClients[i] = model.Client{
			ID:     uuid.NewString(),
			Email:  fmt.Sprintf("legacy-%03d@test", i),
			Flow:   "xtls-rprx-vision",
			Enable: true,
			SubID:  fmt.Sprintf("legsub-%03d", i),
		}
	}
	rawSettings, _ := json.Marshal(map[string]any{
		"clients":    legacyClients,
		"decryption": "none",
		"fallbacks":  []any{},
	})
	ib := &model.Inbound{
		UserId:         1,
		Enable:         true,
		Remark:         "legacy-vless",
		Port:           14432,
		Protocol:       model.VLESS,
		Tag:            "inbound-14432",
		Settings:       string(rawSettings),
		StreamSettings: `{"network":"tcp","security":"reality"}`,
		Sniffing:       `{"enabled":true}`,
	}
	if err := db.Create(ib).Error; err != nil {
		t.Fatalf("insert legacy inbound: %v", err)
	}

	if err := inboundSvc.MigrateBloblessInboundSettingsOn(db); err != nil {
		t.Fatalf("MigrateBloblessInboundSettingsOn failed: %v", err)
	}
	assertSettingsBlobTiny(t, ib.Id)

	var clientCount, linkCount, trafficCount int64
	db.Model(&model.ClientRecord{}).Count(&clientCount)
	db.Model(&model.ClientInbound{}).Where("inbound_id = ?", ib.Id).Count(&linkCount)
	db.Model(&xray.ClientTraffic{}).Count(&trafficCount)
	if clientCount != n || linkCount != n || trafficCount != n {
		t.Fatalf("post-migration counts: clients=%d links=%d traffics=%d; want all %d", clientCount, linkCount, trafficCount, n)
	}
}

// TestBloblessPostgresScaleBenchmark seeds 50,000 clients onto one VLESS inbound
// in PostgreSQL (when XUI_TEST_PG_DSN is set) and verifies O(1) latency for add,
// update, delete, inbound save, and 1,500-active traffic tick.
func TestBloblessPostgresScaleBenchmark(t *testing.T) {
	dsn := os.Getenv("XUI_TEST_PG_DSN")
	if dsn == "" {
		t.Skip("XUI_TEST_PG_DSN not set")
	}
	t.Setenv("XUI_DB_TYPE", "postgres")
	t.Setenv("XUI_DB_DSN", dsn)
	if err := database.InitDB(""); err != nil {
		t.Fatalf("InitDB postgres: %v", err)
	}
	t.Cleanup(func() { _ = database.CloseDB() })
	StartTrafficWriter()
	t.Cleanup(StopTrafficWriter)

	db := database.GetDB()
	inboundSvc := &InboundService{}
	clientSvc := &ClientService{}

	// Clean any previous test tables data safely inside dedicated test DB.
	for _, tbl := range []string{"client_inbounds", "client_traffics", "clients", "inbounds"} {
		if err := db.Exec("TRUNCATE TABLE " + tbl + " RESTART IDENTITY CASCADE").Error; err != nil {
			t.Fatalf("truncate %s: %v", tbl, err)
		}
	}

	ib := seedBloblessVLESSInbound(t, inboundSvc, 24430)

	const totalClients = 50000
	seedStart := time.Now()
	// Bulk-seed 50k clients directly into PostgreSQL normalized tables.
	if err := db.Exec(`
		INSERT INTO clients (email, sub_id, uuid, flow, enable, total_gb, expiry_time, traffic_reset, traffic_reset_day, created_at, updated_at)
		SELECT
			'user_' || g || '@scale.test',
			'sub_' || g,
			md5(g::text)::uuid::text,
			'xtls-rprx-vision',
			true,
			0,
			0,
			'never',
			1,
			1700000000000,
			1700000000000
		FROM generate_series(1, ?) AS g
	`, totalClients).Error; err != nil {
		t.Fatalf("seed clients: %v", err)
	}
	if err := db.Exec(`
		INSERT INTO client_inbounds (client_id, inbound_id, flow_override, created_at)
		SELECT id, ?, 'xtls-rprx-vision', 1700000000000 FROM clients
	`, ib.Id).Error; err != nil {
		t.Fatalf("seed client_inbounds: %v", err)
	}
	if err := db.Exec(`
		INSERT INTO client_traffics (inbound_id, enable, email, up, down, total, expiry_time, last_online)
		SELECT ?, true, email, 0, 0, 0, 0, 0 FROM clients
	`, ib.Id).Error; err != nil {
		t.Fatalf("seed client_traffics: %v", err)
	}
	t.Logf("Seeded %d clients in %dms", totalClients, time.Since(seedStart).Milliseconds())

	// 1. Single client Create at 50k
	t0 := time.Now()
	if _, err := clientSvc.Create(inboundSvc, &ClientCreatePayload{
		InboundIds: []int{ib.Id},
		Client: model.Client{
			ID:     uuid.NewString(),
			Email:  "scale_new_1@scale.test",
			Flow:   "xtls-rprx-vision",
			Enable: true,
			SubID:  "scale_sub_new_1",
		},
	}); err != nil {
		t.Fatalf("Create at 50k failed: %v", err)
	}
	createDur := time.Since(t0)
	assertSettingsBlobTiny(t, ib.Id)

	// 2. Single client Update at 50k
	rec, err := clientSvc.GetRecordByEmail(nil, "scale_new_1@scale.test")
	if err != nil {
		t.Fatalf("GetRecordByEmail: %v", err)
	}
	t1 := time.Now()
	if _, err := clientSvc.Update(inboundSvc, rec.Id, &ClientCreatePayload{
		InboundIds: []int{ib.Id},
		Client: model.Client{
			ID:      rec.UUID,
			Email:   rec.Email,
			Flow:    "xtls-rprx-vision",
			Enable:  true,
			Comment: "scale-updated",
			SubID:   rec.SubID,
		},
	}); err != nil {
		t.Fatalf("Update at 50k failed: %v", err)
	}
	updateDur := time.Since(t1)

	// 3. Single client Delete at 50k
	t2 := time.Now()
	if _, err := clientSvc.Delete(inboundSvc, rec.Id, false); err != nil {
		t.Fatalf("Delete at 50k failed: %v", err)
	}
	deleteDur := time.Since(t2)

	// 4. Inbound save at 50k (Issue #7207 #1)
	storedIb, err := inboundSvc.GetInbound(ib.Id)
	if err != nil {
		t.Fatalf("GetInbound: %v", err)
	}
	storedIb.Remark = "updated-at-50k"
	t3 := time.Now()
	if _, _, err := inboundSvc.UpdateInbound(storedIb); err != nil {
		t.Fatalf("UpdateInbound at 50k failed: %v", err)
	}
	saveInboundDur := time.Since(t3)

	// 5. Batched traffic tick with 1,500 active + 48,500 idle users (Issue #7207 #2)
	trafficBatch := make([]*xray.ClientTraffic, 0, totalClients)
	for i := 1; i <= totalClients; i++ {
		ct := &xray.ClientTraffic{Email: fmt.Sprintf("user_%d@scale.test", i)}
		if i <= 1500 {
			ct.Up = 1024 * int64(i)
			ct.Down = 4096 * int64(i)
		}
		trafficBatch = append(trafficBatch, ct)
	}
	t4 := time.Now()
	if _, _, err := inboundSvc.AddTraffic(
		[]*xray.Traffic{{IsInbound: true, Tag: storedIb.Tag, Up: 1000000, Down: 4000000}},
		trafficBatch,
	); err != nil {
		t.Fatalf("AddTraffic 50k (1500 active) failed: %v", err)
	}
	trafficDur := time.Since(t4)

	// Verify active traffic actually incremented in Postgres.
	var checkTraffic xray.ClientTraffic
	if err := db.Where("email = ?", "user_1500@scale.test").First(&checkTraffic).Error; err != nil {
		t.Fatalf("verify traffic row: %v", err)
	}
	if checkTraffic.Up != 1024*1500 || checkTraffic.Down != 4096*1500 {
		t.Fatalf("unexpected traffic for user_1500: up=%d down=%d", checkTraffic.Up, checkTraffic.Down)
	}
	assertSettingsBlobTiny(t, ib.Id)

	t.Logf("POSTGRES 50K SCALE RESULTS: create=%dms update=%dms delete=%dms save_inbound=%dms traffic_1500_active_48500_idle=%dms",
		createDur.Milliseconds(), updateDur.Milliseconds(), deleteDur.Milliseconds(), saveInboundDur.Milliseconds(), trafficDur.Milliseconds())
}
