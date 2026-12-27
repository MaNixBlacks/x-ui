//go:build linux

package sys

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

var SIGUSR1 = syscall.SIGUSR1

func platformCPUSpeedMHz() (float64, error) { return 0, nil }

// countConnections returns the number of entries in a /proc/net/{tcp,udp}[6]
// file. Returns 0 if the file is absent (e.g. /proc/net/tcp6 when IPv6 is
// disabled) and excludes the column header line.
func countConnections(path string) (int, error) {
	f, err := os.Open(path)
	if os.IsNotExist(err) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	defer f.Close()

	sc := bufio.NewScanner(f)
	n := 0
	for sc.Scan() {
		n++
	}
	if err := sc.Err(); err != nil {
		return 0, err
	}
	if n > 0 {
		n-- // first line is the column header
	}
	return n, nil
}

// parseSockstatLine parses one protocol line from /proc/net/sockstat[6], e.g.:
//
//	TCP: inuse 124426 orphan 12 tw 3891 alloc 125100 mem 48231
//	TCP6: inuse 15
//	UDP: inuse 12174 mem 5210
func parseSockstatBytes(data []byte, protoPrefix string) (inuse int, tw int, ok bool) {
	prefix := []byte(protoPrefix)
	for len(data) > 0 {
		line := data
		if idx := bytes.IndexByte(data, '\n'); idx >= 0 {
			line = data[:idx]
			data = data[idx+1:]
		} else {
			data = nil
		}
		if !bytes.HasPrefix(line, prefix) {
			continue
		}
		fields := strings.Fields(string(line[len(prefix):]))
		for i := 0; i+1 < len(fields); i += 2 {
			switch fields[i] {
			case "inuse":
				v, err := strconv.Atoi(fields[i+1])
				if err != nil {
					return 0, 0, false
				}
				inuse = v
				ok = true
			case "tw":
				v, err := strconv.Atoi(fields[i+1])
				if err == nil {
					tw = v
				}
			}
		}
		return inuse, tw, ok
	}
	return 0, 0, false
}

func readSockstat(path, protoPrefix string) (inuse int, tw int, ok bool) {
	data, err := os.ReadFile(path)
	if err != nil {
		return 0, 0, false
	}
	return parseSockstatBytes(data, protoPrefix)
}

// GetTCPCount returns the number of active TCP sockets (including TIME_WAIT)
// in O(1) via /proc/net/sockstat + /proc/net/sockstat6 (~400 bytes), avoiding
// multi-megabyte /proc/net/tcp kernel hash-table scans on 100k+ socket nodes.
// Falls back to scanning /proc/net/tcp[6] if sockstat is unavailable.
func GetTCPCount() (int, error) {
	root := HostProc()
	if inuse4, tw4, ok := readSockstat(root+"/net/sockstat", "TCP:"); ok {
		inuse6, _, _ := readSockstat(root+"/net/sockstat6", "TCP6:")
		return inuse4 + tw4 + inuse6, nil
	}
	tcp4, err := countConnections(root + "/net/tcp")
	if err != nil {
		return 0, err
	}
	tcp6, err := countConnections(root + "/net/tcp6")
	if err != nil {
		return 0, err
	}
	return tcp4 + tcp6, nil
}

// GetUDPCount returns the number of active UDP sockets in O(1) via
// /proc/net/sockstat + /proc/net/sockstat6, falling back to /proc/net/udp[6].
func GetUDPCount() (int, error) {
	root := HostProc()
	if inuse4, _, ok := readSockstat(root+"/net/sockstat", "UDP:"); ok {
		inuse6, _, _ := readSockstat(root+"/net/sockstat6", "UDP6:")
		return inuse4 + inuse6, nil
	}
	udp4, err := countConnections(root + "/net/udp")
	if err != nil {
		return 0, err
	}
	udp6, err := countConnections(root + "/net/udp6")
	if err != nil {
		return 0, err
	}
	return udp4 + udp6, nil
}

// --- CPU Utilization (Linux native) ---

var (
	cpuMu       sync.Mutex
	lastTotal   uint64
	lastIdleAll uint64
	hasLast     bool
)

// CPUPercentRaw returns instantaneous total CPU utilization by reading
// /proc/stat. First call initializes and returns 0; subsequent calls return
// busy/total * 100. Uses HostProc so HOST_PROC overrides (containers) apply.
func CPUPercentRaw() (float64, error) {
	f, err := os.Open(HostProc("stat"))
	if err != nil {
		return 0, err
	}
	defer f.Close()

	rd := bufio.NewReader(f)
	line, err := rd.ReadString('\n')
	if err != nil && !errors.Is(err, io.EOF) {
		return 0, err
	}
	// Expect: cpu  user nice system idle iowait irq softirq steal guest guest_nice
	fields := strings.Fields(line)
	if len(fields) < 5 || fields[0] != "cpu" {
		return 0, fmt.Errorf("unexpected /proc/stat format")
	}

	nums := make([]uint64, 0, len(fields)-1)
	for i := 1; i < len(fields); i++ {
		v, err := strconv.ParseUint(fields[i], 10, 64)
		if err != nil {
			break
		}
		nums = append(nums, v)
	}
	if len(nums) < 4 {
		return 0, fmt.Errorf("insufficient cpu fields")
	}
	for len(nums) < 8 {
		nums = append(nums, 0)
	}

	user, nice, system, idle := nums[0], nums[1], nums[2], nums[3]
	iowait, irq, softirq, steal := nums[4], nums[5], nums[6], nums[7]

	idleAll := idle + iowait
	nonIdle := user + nice + system + irq + softirq + steal
	total := idleAll + nonIdle

	cpuMu.Lock()
	defer cpuMu.Unlock()

	if !hasLast {
		lastTotal = total
		lastIdleAll = idleAll
		hasLast = true
		return 0, nil
	}

	totald := total - lastTotal
	idled := idleAll - lastIdleAll
	lastTotal = total
	lastIdleAll = idleAll

	if totald == 0 {
		return 0, nil
	}
	busy := totald - idled
	pct := float64(busy) / float64(totald) * 100.0
	if pct > 100 {
		pct = 100
	}
	return pct, nil
}
