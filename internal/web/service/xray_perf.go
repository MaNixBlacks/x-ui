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
	if getBoolSettingOrDefault(db, "xrayLowLogEnable", true) {
		cfg.LogConfig = applyLowLogConfig(cfg.LogConfig)
	}
	if getBoolSettingOrDefault(db, "xrayDnsCacheEnable", true) {
		cfg.DNSConfig = applyDefaultCachedDNS(cfg.DNSConfig)
	}
	if getBoolSettingOrDefault(db, "xrayFastSniffingEnable", true) {
		for i := range cfg.InboundConfigs {
			ib := &cfg.InboundConfigs[i]
			if ib.Tag == "api" || len(ib.Sniffing) == 0 {
				continue
			}
			ib.Sniffing = optimizeInboundSniffing(ib.Sniffing)
		}
	}
}

func applyLowLogConfig(logCfg json_util.RawMessage) json_util.RawMessage {
	if len(logCfg) > 0 {
		var parsed map[string]any
		if json.Unmarshal(logCfg, &parsed) == nil {
			if lvl, ok := parsed["loglevel"].(string); ok && strings.EqualFold(strings.TrimSpace(lvl), "debug") {
				return logCfg
			}
		}
	}
	return json_util.RawMessage(`{"access":"none","dnsLog":false,"error":"","loglevel":"none","maskAddress":""}`)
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

func optimizeInboundSniffing(sniffCfg json_util.RawMessage) json_util.RawMessage {
	var parsed map[string]any
	if err := json.Unmarshal(sniffCfg, &parsed); err != nil {
		return sniffCfg
	}
	enabled, _ := parsed["enabled"].(bool)
	if !enabled {
		return sniffCfg
	}
	changed := false
	if routeOnly, ok := parsed["routeOnly"].(bool); !ok || !routeOnly {
		parsed["routeOnly"] = true
		changed = true
	}
	if rawOverrides, ok := parsed["destOverride"].([]any); ok && len(rawOverrides) > 1 {
		filtered := make([]any, 0, len(rawOverrides))
		droppedQuic := false
		for _, item := range rawOverrides {
			if s, ok := item.(string); ok && strings.EqualFold(strings.TrimSpace(s), "quic") {
				droppedQuic = true
				continue
			}
			filtered = append(filtered, item)
		}
		if droppedQuic && len(filtered) > 0 {
			parsed["destOverride"] = filtered
			changed = true
		}
	}
	if !changed {
		return sniffCfg
	}
	out, err := json.Marshal(parsed)
	if err != nil {
		return sniffCfg
	}
	return out
}
