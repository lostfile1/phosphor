package main

import (
	"math"
	"testing"
	"time"
)

func TestPowerUps(t *testing.T) {
	m, err := ParseMap("box -60 -1 -60 120 1 120\nspawn 0 0 0\nitem overvolt 0 0 10\nitem afterburner 0 0 20\nitem ghost 0 0 30\nitem burnin 0 0 40")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	a := &Client{id: 0, health: MaxHealth, heard: time.Now().Add(time.Hour)}
	b := &Client{id: 1, health: MaxHealth, heard: time.Now().Add(time.Hour)}
	srv.join("a", a)
	srv.join("b", b)
	srv.startMatch()
	at := func(c *Client, x, z float64) { c.st = State{Pos: [3]float64{x, HalfH, z}, Ground: true} }

	// power-ups wait before they first appear
	at(a, 0, 10)
	srv.tick++
	srv.stepItems()
	if srv.powerBits(a) != 0 {
		t.Fatal("power-ups should not be there at the very start of a match")
	}
	srv.tick += PowerDelayTicks
	srv.stepItems() // they come back
	srv.stepItems() // and a takes the overvolt
	if !srv.hasPower(a, POvervolt) || srv.itemBack[0] == 0 {
		t.Fatal("a should have overvolt")
	}
	if ev := srv.events[len(srv.events)-1].data; ev[0] != EvPower || ev[1] != a.id || ev[2] != POvervolt {
		t.Fatalf("expected a POWER event, got %v", ev)
	}
	if sec := srv.powerSeconds(a); sec[POvervolt] != 20 {
		t.Fatalf("overvolt should show 20 seconds, got %v", sec)
	}

	// overvolt: a railgun hit does double damage, which is a frag
	at(b, 0, 0) // a at z=10 faces -z (yaw 0) towards b
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WRail, ViewTick: float64(srv.tick)})
	a.ammo[WRail] = 0
	if a.frags != 0 {
		t.Fatal("a had no slugs, so nothing should have fired")
	}
	a.ammo[WRail] = 3
	a.cool = 0
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WRail, ViewTick: float64(srv.tick)})
	if a.frags != 1 {
		t.Fatalf("an overvolted railgun hit (160) should frag: b health %d frags %d", b.health, a.frags)
	}
	// and an overvolted rocket carries its multiplier, but rocket jumps still cost the usual
	a.ammo[WRocket] = 2
	a.cool = 0
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WRocket})
	if r := srv.rockets[len(srv.rockets)-1]; r.mult != OvervoltMult {
		t.Fatalf("rocket multiplier %v", r.mult)
	}
	srv.rockets = nil

	// the power ends on time, and dying takes it away
	srv.tick = a.powers[POvervolt]
	if srv.hasPower(a, POvervolt) {
		t.Fatal("overvolt should have run out")
	}
	a.powers[POvervolt] = srv.tick + 100
	a.health = 1
	srv.damage(a, b, 5, WBlaster)
	if srv.powerBits(a) != 0 {
		t.Fatal("power-ups are lost on death")
	}

	// afterburner: faster top speed, in the shared movement code
	run := func(speed float64) float64 {
		st := State{Pos: [3]float64{-50, HalfH, 0}, Ground: true}
		for i := 0; i < 120; i++ {
			Step(&st, Input{Yaw: -math.Pi / 2, Buttons: BtnFwd, Speed: speed}, m, Gravity)
		}
		return math.Hypot(st.Vel[0], st.Vel[2])
	}
	if n, f := run(0), run(AfterburnerMult); math.Abs(n-MaxSpeed) > 0.01 || math.Abs(f-MaxSpeed*AfterburnerMult) > 0.01 {
		t.Fatalf("run speeds: normal %.2f, afterburner %.2f", n, f)
	}
	at(a, 0, 20)
	srv.stepItems()
	if srv.speedOf(a) != AfterburnerMult {
		t.Fatal("a should have the afterburner")
	}

	// ghost: a bot does not notice a ghost far away unless it fires
	bot := &Client{id: 2, health: MaxHealth, bot: &botState{strafe: 1}}
	srv.join("bot", bot)
	at(bot, 0, -10)
	at(b, 0, 10)  // 20 m away in plain sight
	at(a, 55, 55) // a is out of the bot's range, so only b could be its target
	b.powers[PGhost] = srv.tick + 600
	b.lastShot = 0
	srv.tick += 100
	srv.botThink(bot)
	if bot.bot.hasTarget {
		t.Fatal("the bot should not see a distant ghost")
	}
	b.lastShot = srv.tick
	srv.botThink(bot)
	if !bot.bot.hasTarget || bot.bot.target != b.id {
		t.Fatal("a ghost who fires is seen")
	}
	b.powers[PGhost], b.lastShot = srv.tick+600, 0
	at(b, 0, -5)
	srv.botThink(bot)
	if !bot.bot.hasTarget {
		t.Fatal("a ghost up close is seen")
	}
	delete(srv.clients, "bot")

	// burn-in: a runs a straight line; b steps onto the trail behind a and gets burned,
	// but only once per cooldown; a's own trail never hurts a
	a.health, b.health = MaxHealth, MaxHealth
	a.powers[PBurnIn] = srv.tick + 15*TickRate
	a.trail = burnTrail{}
	at(a, -40, 0)
	at(b, 40, 40)
	for i := 0; i < 90; i++ { // run along +x at full speed
		srv.tick++
		a.st.Vel = [3]float64{12, 0, 0}
		a.st.Pos[0] += 12 * Tick
		srv.stepBurn()
	}
	if b.health != MaxHealth || a.health != MaxHealth {
		t.Fatal("nobody has touched the trail yet")
	}
	at(b, -35, 0) // right on a stretch laid about a second ago
	before := b.health
	for i := 0; i < BurnCooldown; i++ {
		srv.tick++
		a.st.Pos[0] += 12 * Tick
		srv.stepBurn()
	}
	if b.health != before-BurnDamage {
		t.Fatalf("the trail should burn once per cooldown: health %d -> %d", before, b.health)
	}
	// the trail cools after BurnLife
	at(b, 40, 40)
	for i := 0; i < BurnLife+10; i++ {
		srv.tick++
		a.st.Vel = [3]float64{}
		srv.stepBurn()
	}
	at(b, -30, 0)
	before = b.health
	for i := 0; i < 60; i++ {
		srv.tick++
		srv.stepBurn()
	}
	if b.health != before {
		t.Fatal("an old trail should have cooled down")
	}
	// team-mates are never burned
	srv.match.Mode = ModeTDM
	a.team, b.team = 1, 1
	a.trail = burnTrail{}
	at(a, -40, 0)
	for i := 0; i < 90; i++ {
		srv.tick++
		a.st.Vel = [3]float64{12, 0, 0}
		a.st.Pos[0] += 12 * Tick
		srv.stepBurn()
	}
	at(b, -35, 0)
	before = b.health
	for i := 0; i < 30; i++ {
		srv.tick++
		srv.stepBurn()
	}
	if b.health != before {
		t.Fatal("burn-in must not hurt team-mates")
	}
}
