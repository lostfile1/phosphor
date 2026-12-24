package main

import (
	"encoding/binary"
	"fmt"
	"math"
	"math/rand"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// The server must shrug off any bytes anyone sends it.
func TestGarbagePackets(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.startMatch()
	known := &net.UDPAddr{IP: net.IPv4(10, 0, 0, 1), Port: 1000}
	srv.join(known.String(), &Client{id: 0, addr: known, name: "x#12345678", fp: "1234567890", health: MaxHealth, heard: time.Now().Add(time.Hour)})
	rng := rand.New(rand.NewSource(1))
	for i := 0; i < 200000; i++ {
		d := make([]byte, rng.Intn(60))
		rng.Read(d)
		if len(d) > 0 && rng.Intn(3) > 0 {
			d[0] = byte(rng.Intn(9)) // mostly real packet types with random bodies
		}
		addr := known
		if rng.Intn(2) == 0 {
			addr = &net.UDPAddr{IP: net.IPv4(10, 0, 0, byte(2+rng.Intn(50))), Port: 1000 + rng.Intn(50)}
		}
		if len(d) > 0 && d[0] == CBye && addr == known {
			continue // keep our known player in the game
		}
		srv.handle(packet{addr, d})
		if i%50 == 0 {
			srv.step()
		}
	}
	c := srv.clients[known.String()]
	if c == nil {
		c = srv.specs[known.String()] // a random packet may have asked to spectate
	}
	if c == nil {
		t.Fatal("known player vanished")
	}
	for a := 0; a < 3; a++ {
		if math.IsNaN(c.st.Pos[a]) || math.IsInf(c.st.Pos[a], 0) || math.IsNaN(c.st.Vel[a]) {
			t.Fatalf("garbage input broke the player's position: %+v", c.st)
		}
	}
	if len(srv.clients)+len(srv.specs) != 1 {
		t.Fatalf("garbage created players: %d", len(srv.clients)+len(srv.specs))
	}
}

// A hostile client must not be able to poison other players with bad view angles.
func TestBadAnglesCannotHurtOthers(t *testing.T) {
	m, _ := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0\nitem rockets 0 0 0")
	for _, pitch := range []float32{float32(math.Inf(1)), float32(math.Inf(-1)), 1e30, -1e30} {
		srv, err := NewServer(0, m, 4)
		if err != nil {
			t.Fatal(err)
		}
		evil := &net.UDPAddr{IP: net.IPv4(10, 0, 0, 9), Port: 9}
		a := &Client{id: 0, addr: evil, health: MaxHealth, heard: time.Now().Add(time.Hour), credit: 8}
		b := &Client{id: 1, health: MaxHealth, heard: time.Now().Add(time.Hour)}
		srv.join(evil.String(), a)
		srv.join("b", b)
		srv.startMatch()
		a.st.Pos, b.st.Pos = [3]float64{0, HalfH, 0}, [3]float64{3, HalfH, 0}
		a.ammo[WRocket] = 5
		seq := uint32(0)
		for i := 0; i < 400; i++ {
			seq++
			d := []byte{CInput, 1}
			d = append(d, byte(seq), byte(seq>>8), 0, 0)
			d = append(d, 0, 0, 0, 0) // yaw 0
			bits := math.Float32bits(pitch)
			d = append(d, byte(bits), byte(bits>>8), byte(bits>>16), byte(bits>>24))
			d = append(d, BtnFire, WRocket, 0, 0, 0, 0, 0, 0)
			srv.handle(packet{evil, d})
			srv.step()
			for _, c := range []*Client{a, b} {
				for k := 0; k < 3; k++ {
					if math.IsNaN(c.st.Pos[k]) || math.IsNaN(c.st.Vel[k]) || math.IsInf(c.st.Pos[k], 0) {
						t.Fatalf("pitch %v: player %d state went bad at step %d: %+v", pitch, c.id, i, c.st)
					}
				}
			}
			for _, r := range srv.rockets {
				if math.IsNaN(r.pos[0]) || math.IsNaN(r.vel[1]) {
					t.Fatalf("pitch %v: rocket with a broken path", pitch)
				}
			}
		}
		srv.conn.Close()
	}
}

// Bad maps are refused with a message instead of breaking movement later.
func TestBadMapsRefused(t *testing.T) {
	for _, text := range []string{
		"spawn 0 0 0\nramp 0 0 0 0 2 4 +x",       // zero-length ramp
		"spawn 0 0 0\nramp 0 0 0 4 2 0 +z",       // zero-length ramp the other way
		"spawn 0 0 0\nbox 0 0 0 -4 1 4",          // inside-out block
		"spawn 0 0 0\nmover 0 0 0 4 0 4 0 3 0 4", // flat platform
		"spawn 0 0 0\nbox 0 0 0 nan 1 4",         // not a number
		"spawn 0 0 0\nbox 0 0 0 inf 1 4",         // endless
		"spawn 0 0 0\npad 0 0 0 2 0.3 2 0 nan 0", // pad throwing to nowhere
		"spawn nan 0 0",
		"box 0 0 0 4 1 4", // no spawn
	} {
		if _, err := ParseMap(text); err == nil {
			t.Errorf("map should be refused: %q", text)
		}
	}
}

// A long unattended run across modes and map changes must not crash or lose its bots.
func TestSoak(t *testing.T) {
	dir := t.TempDir()
	for _, name := range []string{"arena", "crossfire"} {
		data, err := os.ReadFile("maps/" + name + ".map")
		if err != nil {
			t.Fatal(err)
		}
		os.WriteFile(filepath.Join(dir, name+".map"), data, 0o644)
	}
	// a third map with no flags and no pickups, to exercise the fallbacks
	os.WriteFile(filepath.Join(dir, "bare.map"), []byte("name Bare\nbox -20 -1 -20 40 1 40\nbox -21 0 -21 42 6 1\nbox -21 0 20 42 6 1\nbox -21 0 -20 1 6 40\nbox 20 0 -20 1 6 40\nspawn 0 0 0\nspawn 5 0 5\n"), 0o644)
	m, _ := loadMap(filepath.Join(dir, "arena.map"))
	srv, err := NewServer(0, m, 10)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.maps, _ = filepath.Glob(filepath.Join(dir, "*.map"))
	srv.Bots, srv.PizzaEvery = 8, 20
	srv.match.FragLimit, srv.match.CapLimit, srv.match.TimeLimit = 10, 2, 90
	srv.clients["human"] = &Client{id: 200, health: MaxHealth, heard: time.Now().Add(time.Hour)}
	srv.startMatch()
	maps, matches := map[string]bool{}, 0
	phase := srv.match.Phase
	for i := 0; i < 45*60*TickRate; i++ { // 45 minutes of game time
		if i%(6*60*TickRate) == 0 {
			srv.command([]string{"mode ctf", "mode tdm", "mode ffa"}[(i/(6*60*TickRate))%3])
		}
		if i%1000 == 0 && srv.match.Phase == PhaseOver {
			srv.vote("human", rand.Intn(4))
		}
		srv.clients["human"].st = State{Pos: [3]float64{0, 3, 0}} // stands in the open, gets shot a lot
		srv.clients["human"].view.Buttons = BtnUse
		srv.step()
		if srv.match.Phase != phase {
			phase = srv.match.Phase
			if phase == PhasePlay {
				matches++
			}
		}
		maps[srv.m.Name] = true
		if i%600 == 0 {
			for _, c := range srv.clients {
				for a := 0; a < 3; a++ {
					if math.IsNaN(c.st.Pos[a]) || math.Abs(c.st.Pos[a]) > 500 {
						t.Fatalf("minute %d: %s is at %v", i/3600, c.name, c.st.Pos)
					}
				}
			}
			if n := len(srv.events); n > 400 {
				t.Fatalf("event queue is growing: %d", n)
			}
			if n := len(srv.rockets); n > 200 {
				t.Fatalf("rockets are piling up: %d", n)
			}
		}
	}
	if srv.botCount() != 7 {
		t.Fatalf("expected 7 bots at the end, have %d", srv.botCount())
	}
	if len(maps) < 3 || matches < 10 {
		t.Fatalf("expected rotation through all maps and many matches: maps %v matches %d", maps, matches)
	}
	t.Logf("45 minutes: %d matches over maps %v", matches, maps)
}

// Snapshots stay inside one packet even in a full, busy server.
func TestSnapshotSize(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 16)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	for i := 0; i < 16; i++ {
		srv.join(string(rune('a'+i)), &Client{id: uint8(i), health: MaxHealth, heard: time.Now().Add(time.Hour)})
	}
	for i := 0; i < 80; i++ {
		srv.event(put3(put3([]byte{EvShot, 0, 0}, [3]float64{}), [3]float64{}))
	}
	srv.say(3, "this chat line must survive the crush of shots")
	srv.event([]byte{EvKill, 1, 2, 0})
	for i := 0; i < 30; i++ {
		srv.rockets = append(srv.rockets, &Rocket{id: uint16(i)})
	}
	body := make([]byte, 16*39+1)
	out := srv.appendWorld(body)
	if len(out) > 1300 {
		t.Fatalf("snapshot body is %d bytes", len(out))
	}
	// the chat line and the frag are in there
	found := 0
	for i := 0; i+5 < len(out); i++ {
		if string(out[i:i+4]) == "this" {
			found++
		}
	}
	if found != 1 {
		t.Fatal("important event was dropped in favour of shots")
	}
}

// Play Offline starts a private server that cleans up after itself.
func TestOfflineServer(t *testing.T) {
	m := loadArena(t)
	if _, err := NewServerAt("not-an-address", 0, m, 4); err == nil {
		t.Fatal("a bad bind address should be refused")
	}
	srv, err := NewServerAt("127.0.0.1", 0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	if ip := srv.conn.LocalAddr().(*net.UDPAddr).IP; !ip.IsLoopback() {
		t.Fatalf("should listen on loopback only, got %v", ip)
	}
	srv.ExitWhenEmpty = 1
	done := make(chan struct{})
	go func() { srv.Run(make(chan struct{}), nil); close(done) }()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("an empty offline server should shut itself down")
	}
}

// Inputs that arrive out of order are put back in order, and nothing runs twice.
func TestLateInputsFillGaps(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.startMatch()
	addr := &net.UDPAddr{IP: net.IPv4(10, 0, 0, 1), Port: 1000}
	c := &Client{id: 0, addr: addr, name: "x#12345678", fp: "1234567890", health: MaxHealth, heard: time.Now().Add(time.Hour)}
	srv.join(addr.String(), c)
	pkt := func(seqs ...uint32) []byte {
		d := []byte{CInput, byte(len(seqs))}
		for _, q := range seqs {
			d = binary.LittleEndian.AppendUint32(d, q)
			d = append(d, make([]byte, InputSize-4)...)
		}
		return d
	}
	srv.handle(packet{addr, pkt(1, 2, 3)})
	srv.handle(packet{addr, pkt(6, 7, 8)}) // 4 and 5 are late
	srv.handle(packet{addr, pkt(3, 4, 5)})
	srv.handle(packet{addr, pkt(5, 6, 7)}) // duplicates
	var got []uint32
	for _, in := range c.queue {
		got = append(got, in.Seq)
	}
	if fmt.Sprint(got) != "[1 2 3 4 5 6 7 8]" {
		t.Fatalf("queue %v", got)
	}
	for i := 0; i < 20; i++ {
		srv.step()
	}
	if c.ack != 8 || len(c.queue) != 0 {
		t.Fatalf("ack %d queue %d", c.ack, len(c.queue))
	}
	srv.handle(packet{addr, pkt(2, 3, 9)}) // old ones are ignored once run
	if len(c.queue) != 1 || c.queue[0].Seq != 9 {
		t.Fatalf("queue after old inputs %v", c.queue)
	}
}
