//go:build linux

package sys

import (
	"os"
	"path/filepath"
	"testing"
)

func TestParseSockstatAndCounts(t *testing.T) {
	dir := t.TempDir()
	netDir := filepath.Join(dir, "net")
	if err := os.MkdirAll(netDir, 0o755); err != nil {
		t.Fatal(err)
	}
	sockstat := "sockets: used 154566\nTCP: inuse 124426 orphan 12 tw 3891 alloc 125100 mem 48231\nUDP: inuse 12174 mem 5210\nRAW: inuse 0\n"
	sockstat6 := "TCP6: inuse 412\nUDP6: inuse 88\nRAW6: inuse 0\n"
	if err := os.WriteFile(filepath.Join(netDir, "sockstat"), []byte(sockstat), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(netDir, "sockstat6"), []byte(sockstat6), 0o644); err != nil {
		t.Fatal(err)
	}

	t.Setenv("HOST_PROC", dir)

	tcp, err := GetTCPCount()
	if err != nil {
		t.Fatalf("GetTCPCount: %v", err)
	}
	if want := 124426 + 3891 + 412; tcp != want {
		t.Fatalf("GetTCPCount = %d, want %d", tcp, want)
	}

	udp, err := GetUDPCount()
	if err != nil {
		t.Fatalf("GetUDPCount: %v", err)
	}
	if want := 12174 + 88; udp != want {
		t.Fatalf("GetUDPCount = %d, want %d", udp, want)
	}
}
