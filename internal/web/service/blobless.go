package service

import (
	"bytes"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"github.com/mhsanaei/3x-ui/v3/internal/database"
	"github.com/mhsanaei/3x-ui/v3/internal/database/model"
	"github.com/mhsanaei/3x-ui/v3/internal/logger"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"

	"gorm.io/gorm"
)

const slowOpThreshold = 500 * time.Millisecond

// isBloblessProtocol reports whether protocol stores all client state in the
// normalized clients + client_inbounds tables and needs no copy inside
// inbounds.settings["clients"]. Tunnel protocols (WireGuard/AmneziaWG) keep
// per-inbound peer fields in settings, and sidecar protocols (MTProto/TUIC)
// parse settings directly.
func isBloblessProtocol(protocol model.Protocol) bool {
	switch protocol {
	case model.VLESS, model.VMESS, model.Trojan, model.Shadowsocks, model.Hysteria, model.MASQUE:
		return true
	default:
		return false
	}
}

// isBloblessInbound reports whether ib uses O(1) blobless storage (local
// non-tunnel Xray proxy inbounds). Remote-node inbounds retain full settings
// JSON so stock remote nodes continue receiving expected payloads.
func isBloblessInbound(ib *model.Inbound) bool {
	if ib == nil || ib.NodeID != nil {
		return false
	}
	return isBloblessProtocol(ib.Protocol)
}

// logSlowOp emits a diagnostic warning whenever a hot-path operation exceeds
// slowOpThreshold, with db/grpc breakdown for production profiling at 100k+ users.
func logSlowOp(op string, started time.Time, dbDur, grpcDur time.Duration, count int) {
	total := time.Since(started)
	if total < slowOpThreshold {
		return
	}
	logger.Warningf("[SLOW_OP] op=%s total_ms=%d db_ms=%d grpc_ms=%d count=%d",
		op, total.Milliseconds(), dbDur.Milliseconds(), grpcDur.Milliseconds(), count)
}

// stripSettingsClients replaces a non-empty "clients" array in an inbound
// settings JSON object with "clients": [] and encodes compact JSON.
// Returns (newSettings, true) if the stored JSON changed.
func stripSettingsClients(settings string) (string, bool) {
	trimmed := strings.TrimSpace(settings)
	if trimmed == "" || trimmed[0] != '{' {
		return settings, false
	}
	var top map[string]json.RawMessage
	if err := json.Unmarshal([]byte(trimmed), &top); err != nil || top == nil {
		return settings, false
	}
	rawClients, has := top["clients"]
	if !has {
		return settings, false
	}
	rc := bytes.TrimSpace(rawClients)
	if bytes.Equal(rc, []byte("[]")) {
		return settings, false
	}
	top["clients"] = json.RawMessage("[]")
	encoded, err := json.Marshal(top)
	if err != nil {
		return settings, false
	}
	return string(encoded), true
}

// settingsTopString reads a single top-level string field from inbound settings
// without decoding any clients array.
func settingsTopString(settings, key string) string {
	v, _ := settingsField(settings, key).(string)
	return v
}

// bloblessClientAttached checks via indexed client_inbounds + clients join
// whether email (case-insensitive) is already attached to inboundID.
func bloblessClientAttached(tx *gorm.DB, inboundID int, email string) (bool, error) {
	if email == "" {
		return false, nil
	}
	var found []int
	err := tx.Table("client_inbounds").
		Select("client_inbounds.client_id").
		Joins("JOIN clients ON clients.id = client_inbounds.client_id").
		Where("client_inbounds.inbound_id = ? AND LOWER(clients.email) = LOWER(?)", inboundID, email).
		Limit(1).
		Pluck("client_inbounds.client_id", &found).Error
	if err != nil {
		return false, err
	}
	return len(found) > 0, nil
}

// bloblessAttachedEmailsInBatch returns lowercased emails from batch that are
// already linked to inboundID.
func bloblessAttachedEmailsInBatch(tx *gorm.DB, inboundID int, emails []string) (map[string]struct{}, error) {
	out := make(map[string]struct{})
	if len(emails) == 0 {
		return out, nil
	}
	for _, chunk := range chunkStrings(EmailSpellings(emails), sqlInChunk) {
		var rows []string
		err := tx.Table("client_inbounds").
			Select("clients.email").
			Joins("JOIN clients ON clients.id = client_inbounds.client_id").
			Where("client_inbounds.inbound_id = ? AND (LOWER(clients.email) IN ? OR clients.email IN ?)", inboundID, chunk, chunk).
			Pluck("clients.email", &rows).Error
		if err != nil {
			return nil, err
		}
		for _, em := range rows {
			out[strings.ToLower(em)] = struct{}{}
		}
	}
	return out, nil
}

// LookupClientForInbound is the exported single-client O(1) lookup for background
// jobs (such as CheckClientIpJob) that previously parsed the entire settings JSON.
func LookupClientForInbound(inboundID int, email string) (*model.Client, bool, error) {
	return bloblessClientForInbound(database.GetDB(), inboundID, email)
}

// bloblessClientForInbound loads a single client attached to inboundID directly
// from clients + client_inbounds (O(1) indexed lookup, zero settings parsing).
func bloblessClientForInbound(tx *gorm.DB, inboundID int, email string) (*model.Client, bool, error) {
	if tx == nil {
		tx = database.GetDB()
	}
	if email == "" {
		return nil, false, nil
	}
	type joinedRow struct {
		model.ClientRecord
		FlowOverride string
	}
	var row joinedRow
	err := tx.Table("clients").
		Select("clients.*, client_inbounds.flow_override AS flow_override").
		Joins("JOIN client_inbounds ON client_inbounds.client_id = clients.id").
		Where("client_inbounds.inbound_id = ? AND LOWER(clients.email) = LOWER(?)", inboundID, email).
		Take(&row).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	c := row.ToClient()
	c.Flow = row.FlowOverride
	return c, true, nil
}

// bloblessClientsForInboundBatch loads a subset of clients attached to inboundID
// keyed by exact email.
func bloblessClientsForInboundBatch(tx *gorm.DB, inboundID int, emails []string) (map[string]model.Client, error) {
	if tx == nil {
		tx = database.GetDB()
	}
	out := make(map[string]model.Client, len(emails))
	if len(emails) == 0 {
		return out, nil
	}
	type joinedRow struct {
		model.ClientRecord
		FlowOverride string
	}
	for _, batch := range chunkStrings(uniqueNonEmptyStrings(emails), sqlInChunk) {
		var rows []joinedRow
		err := tx.Table("clients").
			Select("clients.*, client_inbounds.flow_override AS flow_override").
			Joins("JOIN client_inbounds ON client_inbounds.client_id = clients.id").
			Where("client_inbounds.inbound_id = ? AND clients.email IN ?", inboundID, batch).
			Find(&rows).Error
		if err != nil {
			return nil, err
		}
		for i := range rows {
			c := rows[i].ToClient()
			c.Flow = rows[i].FlowOverride
			out[c.Email] = *c
		}
	}
	return out, nil
}

// bloblessFirstClientForInbound loads at most one client attached to inboundID
// for lightweight views like GetInboundInfo.
func bloblessFirstClientForInbound(tx *gorm.DB, inboundID int) (*model.Client, error) {
	if tx == nil {
		tx = database.GetDB()
	}
	type joinedRow struct {
		model.ClientRecord
		FlowOverride string
	}
	var row joinedRow
	err := tx.Table("clients").
		Select("clients.*, client_inbounds.flow_override AS flow_override").
		Joins("JOIN client_inbounds ON client_inbounds.client_id = clients.id").
		Where("client_inbounds.inbound_id = ?", inboundID).
		Order("clients.id ASC").
		Limit(1).
		Take(&row).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	c := row.ToClient()
	c.Flow = row.FlowOverride
	return c, nil
}

// bloblessRuntimeClient is a compact typed struct for Xray config serialization,
// avoiding 100k-200k map[string]any heap allocations on every Xray restart.
type bloblessRuntimeClient struct {
	Email    string               `json:"email"`
	Enable   bool                 `json:"enable"`
	ID       string               `json:"id,omitempty"`
	Flow     string               `json:"flow,omitempty"`
	Reverse  *model.ClientReverse `json:"reverse,omitempty"`
	Security string               `json:"security,omitempty"`
	Password string               `json:"password,omitempty"`
	Method   string               `json:"method,omitempty"`
	Auth     string               `json:"auth,omitempty"`
}

// loadBloblessRuntimeClients builds the Xray-ready client entry slice for a
// blobless local inbound directly from clients + client_inbounds (+ filtering
// disabled client_traffics when filterDisabled is true) in a single SQL query.
func loadBloblessRuntimeClients(tx *gorm.DB, ib *model.Inbound, filterDisabled bool) ([]bloblessRuntimeClient, error) {
	if tx == nil {
		tx = database.GetDB()
	}
	q := tx.Table("clients c").
		Select("c.email, c.uuid, c.password, c.auth, c.security, c.reverse, c.enable, ci.flow_override").
		Joins("JOIN client_inbounds ci ON ci.client_id = c.id").
		Where("ci.inbound_id = ?", ib.Id)
	if filterDisabled {
		q = q.Where("c.enable = ?", true).
			Where("NOT EXISTS (SELECT 1 FROM client_traffics ct WHERE ct.email = c.email AND ct.enable = ?)", false)
	}
	rows, err := q.Order("c.id ASC").Rows()
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	flowAllowed := !ib.DisableFlow &&
		inboundCanEnableTlsFlow(string(ib.Protocol), ib.StreamSettings, ib.Settings)
	ssMethod := ""
	if ib.Protocol == model.Shadowsocks {
		ssMethod = settingsTopString(ib.Settings, "method")
	}

	out := make([]bloblessRuntimeClient, 0)
	for rows.Next() {
		var (
			email, uuidStr, password, auth, security, reverseStr, flowOverride string
			enable                                                             bool
		)
		if scanErr := rows.Scan(&email, &uuidStr, &password, &auth, &security, &reverseStr, &enable, &flowOverride); scanErr != nil {
			return nil, scanErr
		}
		entry := bloblessRuntimeClient{
			Email:  email,
			Enable: enable,
		}
		flow := flowOverride
		if flow == "xtls-rprx-vision-udp443" {
			flow = "xtls-rprx-vision"
		}
		if !flowAllowed {
			flow = ""
		}
		switch ib.Protocol {
		case model.VLESS:
			entry.ID = uuidStr
			entry.Flow = flow
			if reverseStr != "" {
				var rev model.ClientReverse
				if json.Unmarshal([]byte(reverseStr), &rev) == nil && rev.Tag != "" {
					entry.Reverse = &rev
				}
			}
		case model.VMESS:
			entry.ID = uuidStr
			entry.Security = security
		case model.Trojan:
			entry.Password = password
			entry.Flow = flow
		case model.Shadowsocks:
			entry.Password = password
			entry.Method = ssMethod
		case model.Hysteria:
			entry.Auth = auth
		case model.MASQUE:
			entry.Password = password
		}
		out = append(out, entry)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}

// MigrateBloblessInboundSettings normalizes any remaining settings.clients[]
// entries on local non-tunnel Xray inbounds into clients + client_inbounds +
// client_traffics and strips inbounds.settings["clients"] to "[]".
// Safe and idempotent to call on every startup and after migrate-db.
func (s *InboundService) MigrateBloblessInboundSettings() error {
	return s.MigrateBloblessInboundSettingsOn(database.GetDB())
}

// MigrateBloblessInboundSettingsOn runs blobless normalization against db directly,
// safe to invoke inside CLI `x-ui migrate` or startup before traffic jobs run.
func (s *InboundService) MigrateBloblessInboundSettingsOn(db *gorm.DB) error {
	if db == nil {
		return nil
	}
	protocols := []model.Protocol{
		model.VLESS, model.VMESS, model.Trojan, model.Shadowsocks, model.Hysteria, model.MASQUE,
	}
	var metas []struct {
		Id       int
		Protocol model.Protocol
		Tag      string
		Length   int `gorm:"column:settings_len"`
	}
	lengthExpr := "LENGTH(settings)"
	if db.Name() == database.DialectPostgres {
		lengthExpr = "OCTET_LENGTH(settings)"
	}
	if err := db.Model(&model.Inbound{}).
		Select("id, protocol, tag, "+lengthExpr+" AS settings_len").
		Where("node_id IS NULL AND protocol IN ?", protocols).
		Find(&metas).Error; err != nil {
		return err
	}
	for _, m := range metas {
		var ib model.Inbound
		if err := db.First(&ib, m.Id).Error; err != nil {
			continue
		}
		clients, parseErr := ParseInboundSettingsClients(ib.Settings)
		if parseErr != nil || len(clients) == 0 {
			continue
		}
		started := time.Now()
		stripped, changed := stripSettingsClients(ib.Settings)
		if !changed {
			continue
		}
		err := db.Transaction(func(tx *gorm.DB) error {
			// Ensure every client from the legacy JSON blob exists in clients,
			// client_inbounds, and client_traffics before stripping settings.
			if err := s.clientService.ApplyInboundClientDelta(tx, ib.Id, clients, nil); err != nil {
				return err
			}
			emails := make([]string, 0, len(clients))
			clientByEmail := make(map[string]*model.Client, len(clients))
			for i := range clients {
				em := strings.TrimSpace(clients[i].Email)
				if em == "" {
					continue
				}
				if _, dup := clientByEmail[em]; !dup {
					emails = append(emails, em)
					clientByEmail[em] = &clients[i]
				}
			}
			existingTraffic := make(map[string]struct{}, len(emails))
			for _, batch := range chunkStrings(emails, sqlInChunk) {
				var found []string
				if err := tx.Model(xray.ClientTraffic{}).Where("email IN ?", batch).Pluck("email", &found).Error; err != nil {
					return err
				}
				for _, e := range found {
					existingTraffic[e] = struct{}{}
				}
			}
			missingStats := make([]xray.ClientTraffic, 0)
			for _, em := range emails {
				if _, ok := existingTraffic[em]; ok {
					continue
				}
				c := clientByEmail[em]
				missingStats = append(missingStats, xray.ClientTraffic{
					InboundId:    ib.Id,
					Email:        em,
					Total:        c.TotalGB,
					ExpiryTime:   c.ExpiryTime,
					Enable:       c.Enable,
					Reset:        c.Reset,
					ResetDay:     c.ResetDay,
					ResetWeekday: c.ResetWeekday,
					ResetMax:     c.ResetMax,
				})
			}
			if len(missingStats) > 0 {
				if err := tx.CreateInBatches(&missingStats, 500).Error; err != nil {
					return err
				}
			}
			return tx.Model(&model.Inbound{}).Where("id = ?", ib.Id).Update("settings", stripped).Error
		})
		if err != nil {
			return err
		}
		InvalidateInboundSettingsCache(ib.Id)
		logger.Infof("Blobless migration: normalized %d clients and stripped settings JSON on inbound #%d (%s) in %dms",
			len(clients), ib.Id, ib.Tag, time.Since(started).Milliseconds())
	}
	return nil
}
