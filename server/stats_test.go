package main

import (
	"testing"
	"time"
)

func TestMatchStats(t *testing.T) {
	m, err := ParseMap("box -40 -1 -40 80 1 80\nspawn 0 0 30\nspawn 0 0 -30")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	a := &Client{id: 0, name: "a", health: MaxHealth, heard: time.Now().Add(time.Hour)}
	b := &Client{id: 1, name: "b", health: MaxHealth, heard: time.Now().Add(time.Hour)}
	srv.join("a", a)
	srv.join("b", b)
	srv.startMatch()
	at := func(c *Client, x, z float64) { c.st = State{Pos: [3]float64{x, HalfH, z}, Ground: true} }

	// a fires the railgun at b four times: three hits (80 damage each) and a miss
	for i := 0; i < 4; i++ {
		at(a, 0, 10)
		at(b, 0, 0)
		if i == 3 {
			at(b, 20, 0) // out of the line of fire
		}
		a.ammo[WRail], a.cool = 5, 0
		srv.fire(a, Input{Buttons: BtnFire, Weapon: WRail, ViewTick: float64(srv.tick)})
		srv.tick++
	}
	st := a.stats
	if st.shots[WRail] != 4 || st.hits[WRail] != 3 {
		t.Fatalf("railgun shots %d hits %d", st.shots[WRail], st.hits[WRail])
	}
	if a.frags != 1 || st.spree != 1 || st.bestSpree != 1 {
		t.Fatalf("frags %d spree %d best %d", a.frags, st.spree, st.bestSpree)
	}
	// damage counts only what b had left to lose: 80, then 20 for the frag, then 80 after the respawn
	if st.damage != 180 {
		t.Fatalf("damage %d", st.damage)
	}
	if id, n := most(b.stats.deathsBy); id != a.id || n != 1 {
		t.Fatalf("b's nemesis %d x%d", id, n)
	}
	if id, n := most(st.fragsOn); id != b.id || n != 1 {
		t.Fatalf("a's favourite target %d x%d", id, n)
	}
	// dying ends a spree, but the best is kept
	srv.damage(a, b, 500, WBlaster)
	if a.stats.spree != 0 || a.stats.bestSpree != 1 {
		t.Fatal("spree should reset on death")
	}

	// one rocket that catches someone counts as one hit
	at(a, 0, 10)
	at(b, 0, 7)
	a.ammo[WRocket], a.cool = 5, 0
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WRocket})
	for i := 0; i < 60 && len(srv.rockets) > 0; i++ {
		srv.tick++
		srv.stepRockets()
	}
	if a.stats.shots[WRocket] != 1 || a.stats.hits[WRocket] != 1 {
		t.Fatalf("rocket shots %d hits %d", a.stats.shots[WRocket], a.stats.hits[WRocket])
	}

	// speed and distance from movement, not from respawns
	var ms matchStats
	s0 := State{Pos: [3]float64{0, 0, 0}, Vel: [3]float64{12, 0, 5}}
	ms.moved([3]float64{0, 0, -0.2}, &s0)
	s1 := State{Pos: [3]float64{50, 0, 0}}
	ms.moved([3]float64{0, 0, 0}, &s1)
	if ms.distance < 0.19 || ms.distance > 0.21 || ms.topSpeed != 13 {
		t.Fatalf("distance %.2f top speed %.1f", ms.distance, ms.topSpeed)
	}

	// a new match starts clean
	srv.startMatch()
	if a.stats.shots != [3]uint32{} || a.stats.fragsOn != nil {
		t.Fatal("stats should reset with the match")
	}
}
