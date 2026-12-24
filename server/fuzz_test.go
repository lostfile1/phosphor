package main

import (
	"math"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// FuzzParseMap: any text either fails cleanly or gives a map whose numbers are
// all finite and in bounds.
func FuzzParseMap(f *testing.F) {
	files, _ := filepath.Glob("maps/*.map")
	for _, p := range files {
		b, _ := os.ReadFile(p)
		f.Add(string(b))
	}
	f.Add("box 0 0 0 1 1 1\nspawn 0 0 0")
	f.Add("box NaN 0 0 1 1 1\nspawn 0 0 0")
	f.Add("mover 0 0 0 1 1 1 0 9 0 1e308\nspawn 0 0 0")
	f.Fuzz(func(t *testing.T, text string) {
		m, err := ParseMap(text)
		if err != nil {
			return
		}
		ok := func(v float64) bool { return !math.IsNaN(v) && !math.IsInf(v, 0) && math.Abs(v) <= 2*MaxCoord }
		for _, b := range m.Boxes {
			for i := 0; i < 3; i++ {
				if !ok(b.Min[i]) || !ok(b.Max[i]) || b.Max[i] < b.Min[i] {
					t.Fatalf("bad box %v", b)
				}
			}
		}
		if len(m.Spawns) == 0 {
			t.Fatal("a map without spawns was accepted")
		}
		// a player dropped at each spawn must not explode
		for _, sp := range m.Spawns {
			st := State{Pos: [3]float64{sp[0], sp[1] + HalfH, sp[2]}}
			for i := 0; i < 30; i++ {
				StepAt(&st, Input{Buttons: BtnFwd | BtnJump, Yaw: 1}, m, Gravity, uint32(i))
			}
			for i := 0; i < 3; i++ {
				if math.IsNaN(st.Pos[i]) || math.IsInf(st.Pos[i], 0) {
					t.Fatalf("player position became %v", st.Pos)
				}
			}
		}
	})
}

// FuzzPackets: a burst of arbitrary packets from a joined player and from
// strangers never panics, and the game keeps stepping.
func FuzzPackets(f *testing.F) {
	f.Add([]byte{CInput, 1, 0, 0, 0}, []byte{CHello, Proto, 1, 'a'}, []byte{CChat, 3, 'h', 'i', '!'})
	f.Add([]byte{CSpec}, []byte{CTaunt, 7}, []byte{CVote, 255})
	f.Add([]byte{CAuth, 255, 255}, []byte{CMapReq, 255, 255, 255, 255}, []byte{CBye})
	m, err := ParseMap("box -20 -1 -20 40 1 40\nspawn 0 0 0\nspawn 5 0 5\nitem rockets 3 0 3\nterminal 0 0 8 reveal\nflag red -10 0 0\nflag blue 10 0 0")
	if err != nil {
		f.Fatal(err)
	}
	f.Fuzz(func(t *testing.T, a, b, c []byte) {
		srv, err := NewServer(0, m, 4)
		if err != nil {
			t.Skip()
		}
		defer srv.conn.Close()
		srv.startMatch()
		known := &net.UDPAddr{IP: net.IPv4(10, 0, 0, 1), Port: 1000}
		srv.join(known.String(), &Client{id: 0, addr: known, name: "x#12345678", fp: "1234567890", health: MaxHealth, heard: time.Now().Add(time.Hour)})
		stranger := &net.UDPAddr{IP: net.IPv4(10, 0, 0, 9), Port: 999}
		for i, p := range [][]byte{a, b, c, a, b, c} {
			addr := known
			if i%2 == 1 {
				addr = stranger
			}
			srv.handle(packet{addr, p})
			srv.step()
		}
		for i := 0; i < 5; i++ {
			srv.step()
		}
	})
}

// FuzzCommand: admin commands with odd arguments never panic.
func FuzzCommand(f *testing.F) {
	for _, s := range []string{"status", "kick 0", "ban x", "map arena", "bots 99", "mode ctf", "say hi", "unban", "next", "restart", "bots -5", "kick", "map ../../etc/passwd"} {
		f.Add(s)
	}
	m := loadArenaF(f)
	f.Fuzz(func(t *testing.T, line string) {
		srv, err := NewServer(0, m, 4)
		if err != nil {
			t.Skip()
		}
		defer srv.conn.Close()
		srv.banLog = filepath.Join(t.TempDir(), "bans.txt")
		srv.startMatch()
		known := &net.UDPAddr{IP: net.IPv4(10, 0, 0, 1), Port: 1000}
		srv.join(known.String(), &Client{id: 0, addr: known, name: "x#12345678", fp: "1234567890", health: MaxHealth, heard: time.Now().Add(time.Hour)})
		srv.command(line)
		srv.step()
	})
}

func loadArenaF(f *testing.F) *Map {
	m, err := loadMap("maps/arena.map")
	if err != nil {
		f.Fatal(err)
	}
	return m
}
