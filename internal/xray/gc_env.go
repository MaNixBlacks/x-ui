package xray

import (
	"bufio"
	"fmt"
	"os"
	"strconv"
	"strings"
)

// buildXrayChildEnv prepares the environment for the managed xray child process
// with RAM-aware Go GC defaults (GOGC + GOMEMLIMIT) to avoid frequent mark-sweep
// storms over 100k-200k live client structs while staying memory-safe on small VPSs.
// Explicit XRAY_GOGC / XRAY_GOMEMLIMIT overrides always win. Any extra KEY=VALUE
// pairs override inherited entries of the same key.
func buildXrayChildEnv(extra ...string) []string {
	overrideKeys := make(map[string]struct{}, len(extra))
	for _, kv := range extra {
		if k, _, ok := strings.Cut(kv, "="); ok && k != "" {
			overrideKeys[k] = struct{}{}
		}
	}

	env := os.Environ()
	var inheritedMemLimit string
	var explicitXrayGOGC, explicitXrayMemLimit string
	out := make([]string, 0, len(env)+len(extra)+2)
	for _, kv := range env {
		k, v, ok := strings.Cut(kv, "=")
		if !ok {
			out = append(out, kv)
			continue
		}
		if _, overridden := overrideKeys[k]; overridden {
			continue
		}
		switch k {
		case "XRAY_GOGC":
			explicitXrayGOGC = strings.TrimSpace(v)
		case "XRAY_GOMEMLIMIT":
			explicitXrayMemLimit = strings.TrimSpace(v)
		case "GOMEMLIMIT":
			inheritedMemLimit = strings.TrimSpace(v)
			continue
		case "GOGC":
			continue
		}
		out = append(out, kv)
	}

	gogc, memLimit := defaultXrayGCSettings(readHostMemTotalBytes())
	if explicitXrayGOGC != "" {
		gogc = explicitXrayGOGC
	}
	if explicitXrayMemLimit != "" {
		memLimit = explicitXrayMemLimit
	} else if inheritedMemLimit != "" {
		memLimit = inheritedMemLimit
	}

	if gogc != "" {
		out = append(out, "GOGC="+gogc)
	}
	if memLimit != "" {
		out = append(out, "GOMEMLIMIT="+memLimit)
	}
	for _, kv := range extra {
		if strings.Contains(kv, "=") {
			out = append(out, kv)
		}
	}
	return out
}

func defaultXrayGCSettings(memTotalBytes uint64) (gogc string, memLimit string) {
	const (
		mib = 1 << 20
		gib = 1 << 30
	)
	if memTotalBytes >= 8*gib {
		limitMiB := max(uint64(4096), (memTotalBytes*65/100)/mib)
		return "400", fmt.Sprintf("%dMiB", limitMiB)
	}
	// 4 GB VPS hosts typically report ~3.7-3.85 GiB MemTotal due to kernel reservation;
	// use 3 GiB threshold so 4 GB nodes get GOGC=400 while GOMEMLIMIT prevents OOM.
	if memTotalBytes >= 3*gib {
		limitMiB := max(uint64(1536), (memTotalBytes*55/100)/mib)
		return "400", fmt.Sprintf("%dMiB", limitMiB)
	}
	if memTotalBytes > 0 {
		limitMiB := max(uint64(384), (memTotalBytes*55/100)/mib)
		return "200", fmt.Sprintf("%dMiB", limitMiB)
	}
	return "200", ""
}

func readHostMemTotalBytes() uint64 {
	f, err := os.Open("/proc/meminfo")
	if err != nil {
		return 0
	}
	defer f.Close()

	sc := bufio.NewScanner(f)
	for sc.Scan() {
		line := sc.Text()
		if !strings.HasPrefix(line, "MemTotal:") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) < 2 {
			return 0
		}
		kb, err := strconv.ParseUint(fields[1], 10, 64)
		if err != nil {
			return 0
		}
		return kb * 1024
	}
	return 0
}
