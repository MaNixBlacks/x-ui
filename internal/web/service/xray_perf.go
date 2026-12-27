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
