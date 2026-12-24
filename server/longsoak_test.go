package main

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"
)

// TestLongSoak runs hours of game time as fast as possible: bots on every map,
// map rotation, all modes, rare pickups often. Only with SOAK=1 (it takes a while).
func TestLongSoak(t *testing.T) {
	if os.Getenv("SOAK") == "" {
		t.Skip("set SOAK=1 to run")
	}
	files, _ := filepath.Glob("maps/*.map")
	m, err := loadMap(files[0])
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 16)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.maps = files
	srv.match.TimeLimit = 120
	srv.match.FragLimit = 25
	srv.PizzaEvery, srv.DiscoEvery = 40, 40
	srv.Bots = 10
	// one parked person, so the match clock runs (it stops when only bots are left)
	srv.join("human", &Client{id: 0, name: "human", health: MaxHealth, heard: time.Now().Add(24 * time.Hour)})
	srv.startMatch()
	srv.manageBots()
	var ms runtime.MemStats
	hours := 3
	start := time.Now()
	maps := map[string]bool{}
	for i := 0; i < hours*3600*TickRate; i++ {
		srv.step()
		maps[srv.m.Name] = true
		if i%(20*60*TickRate) == 0 {
			srv.match.Mode = uint8((i / (20 * 60 * TickRate)) % 3)
			srv.startMatch() // as the mode command does
			runtime.GC()
			runtime.ReadMemStats(&ms)
			t.Logf("game time %3d min: heap %5.1f MB, events %d, rockets %d, players %d, map %s", i/60/TickRate, float64(ms.HeapAlloc)/1e6, len(srv.events), len(srv.rockets), len(srv.clients), srv.m.Name)
		}
		if i%(97*TickRate) == 50 { // now and then, an admin does something
			cmds := []string{"next", "restart", "mode ffa", "mode tdm", "mode ctf", "bots 0", "bots 14", "bots 6", "map bunker", "map reactor", "kick 3", "status", "maps"}
			srv.command(cmds[(i/(97*TickRate))%len(cmds)])
		}
		if i%(53*TickRate) == 7 { // and the person drifts between watching and playing
			_, watching := srv.specs["human"]
			srv.setSpectator("human", !watching)
		}
		for _, c := range srv.clients {
			for k := 0; k < 3; k++ {
				if c.st.Pos[k] != c.st.Pos[k] {
					t.Fatalf("NaN position at tick %d", i)
				}
			}
		}
	}
	t.Logf("%d hours of game time in %v, %d maps played", hours, time.Since(start).Round(time.Second), len(maps))
	if len(maps) < len(files) {
		t.Fatalf("only %d of %d maps came up in rotation", len(maps), len(files))
	}
}
