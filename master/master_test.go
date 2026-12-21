package main

import (
	"net"
	"testing"
	"time"
)

func TestMasterList(t *testing.T) {
	m, err := NewMaster(0)
	if err != nil {
		t.Fatal(err)
	}
	stopped := make(chan struct{})
	go func() { m.Run(); close(stopped) }()
	conn, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: m.conn.LocalAddr().(*net.UDPAddr).Port})
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	beat := func(port uint16, players byte, name string) {
		d := []byte{'H', byte(port), byte(port >> 8), players, 16, 2, byte(len(name))}
		d = append(append(d, name...), 5, 'A', 'r', 'e', 'n', 'a')
		conn.Write(d)
	}
	beat(27960, 3, "First")
	beat(27961, 9, "Second")
	beat(27960, 4, "First")                              // an update, not a third server
	conn.Write([]byte{'H', 1, 2, 3})                     // junk is ignored
	conn.Write([]byte{'H', 1, 2, 3, 16, 0, 200, 'x', 0}) // lying name length
	conn.Write([]byte{'L'})                              // too short: must be ignored
	conn.Write(append([]byte{'L'}, make([]byte, 511)...))
	buf := make([]byte, 2048)
	conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	n, err := conn.Read(buf)
	if err != nil {
		t.Fatal(err)
	}
	d := buf[:n]
	if d[0] != 'L' || d[1] != 2 {
		t.Fatalf("expected 2 servers, got %v", d[:2])
	}
	// fullest first: Second (9 players) on port 27961
	if port := uint16(d[6]) | uint16(d[7])<<8; port != 27961 || d[8] != 9 || string(d[12:18]) != "Second" {
		t.Fatalf("bad first entry: port %d players %d %q", port, d[8], d[12:18])
	}
	// silent servers drop off (stop the network loop first so the test can drive the master directly)
	m.conn.Close()
	<-stopped
	m.handle(append([]byte{'L'}, make([]byte, 511)...), &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 9}, time.Now().Add(expiry+time.Second))
	if len(m.servers) != 0 {
		t.Fatalf("servers should expire, %d left", len(m.servers))
	}
}
