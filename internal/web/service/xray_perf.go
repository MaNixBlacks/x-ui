package service

import (
	"encoding/json"
	"strings"

	"gorm.io/gorm"

	"github.com/mhsanaei/3x-ui/v3/internal/util/json_util"
	"github.com/mhsanaei/3x-ui/v3/internal/xray"
)

func getBoolSettingOrDefault(db *gorm.DB, key string, fallback bool) bool {
	if db == nil {
		return fallback
	}
	raw, err := getStringSetting(db, key)
	if err != nil {
		return fallback
	}
	switch strings.TrimSpace(strings.ToLower(raw)) {
	case "true", "1":
		return true
	case "false", "0":
		return false
	default:
		return fallback
	}
}

func applyXrayPerformanceSettings(db *gorm.DB, cfg *xray.Config) {
	if cfg == nil {
		return
	}
	if getBoolSettingOrDefault(db, "xrayDnsCacheEnable", true) {
		cfg.DNSConfig = applyDefaultCachedDNS(cfg.DNSConfig)
		cfg.OutboundConfigs = applyFreedomCachedDNS(cfg.OutboundConfigs)
	}
}

func applyDefaultCachedDNS(dnsCfg json_util.RawMessage) json_util.RawMessage {
	if len(dnsCfg) > 0 {
		var parsed map[string]any
		if json.Unmarshal(dnsCfg, &parsed) == nil {
			if servers, ok := parsed["servers"].([]any); ok && len(servers) > 0 {
				return dnsCfg
			}
		}
	}
	return json_util.RawMessage(`{"disableCache":false,"servers":["1.1.1.1","8.8.8.8"]}`)
}

// applyFreedomCachedDNS switches freedom outbounds that have default/AsIs
// domainStrategy to UseIPv4v6 so direct connections actually use Xray's built-in
// in-memory DNS cache instead of hitting systemd-resolved (127.0.0.53) on every
// connection. Explicit non-AsIs domainStrategy/targetStrategy values are preserved.
func applyFreedomCachedDNS(outboundsRaw json_util.RawMessage) json_util.RawMessage {
	if len(outboundsRaw) == 0 {
		return outboundsRaw
	}
	var outbounds []map[string]any
	if err := json.Unmarshal(outboundsRaw, &outbounds); err != nil || len(outbounds) == 0 {
		return outboundsRaw
	}
	changed := false
	for _, ob := range outbounds {
		proto, _ := ob["protocol"].(string)
		if !strings.EqualFold(strings.TrimSpace(proto), "freedom") {
			continue
		}
		settings, _ := ob["settings"].(map[string]any)
		if settings == nil {
			settings = map[string]any{}
			ob["settings"] = settings
		}
		ts, _ := settings["targetStrategy"].(string)
		ds, _ := settings["domainStrategy"].(string)
		tsTrim := strings.TrimSpace(ts)
		dsTrim := strings.TrimSpace(ds)
		if tsTrim != "" && !strings.EqualFold(tsTrim, "AsIs") {
			continue
		}
		if dsTrim != "" && !strings.EqualFold(dsTrim, "AsIs") {
			continue
		}
		settings["domainStrategy"] = "UseIPv4v6"
		if tsTrim != "" {
			delete(settings, "targetStrategy")
		}
		changed = true
	}
	if !changed {
		return outboundsRaw
	}
	encoded, err := json.Marshal(outbounds)
	if err != nil {
		return outboundsRaw
	}
	return json_util.RawMessage(encoded)
}
