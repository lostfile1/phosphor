package main

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/binary"
	"encoding/pem"
	"math"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func loadArena(t *testing.T) *Map {
	text, err := os.ReadFile("maps/arena.map")
	if err != nil {
		t.Fatal(err)
	}
	m, err := ParseMap(string(text))
	if err != nil {
		t.Fatal(err)
	}
	return m
}

func hspeed(s *State) float64 { return math.Hypot(s.Vel[0], s.Vel[2]) }

func TestMovement(t *testing.T) {
	m := loadArena(t)
	s := State{Pos: [3]float64{-20, HalfH + 0.01, 0}}
	for i := 0; i < 30; i++ {
		Step(&s, Input{}, m, Gravity)
	}
	if !s.Ground || math.Abs(s.Pos[1]-HalfH) > 1e-6 {
		t.Fatalf("should rest on floor: %+v", s)
	}
	// run forward (yaw 0 faces -Z)
	for i := 0; i < 120; i++ {
		Step(&s, Input{Buttons: BtnFwd}, m, Gravity)
	}
	if math.Abs(hspeed(&s)-MaxSpeed) > 0.01 || s.Vel[2] > 0 {
		t.Fatalf("run speed %v vel %v", hspeed(&s), s.Vel)
	}
	// strafe-jump: hold jump + strafe while turning; speed must exceed run speed
	open, _ := ParseMap("box -500 -1 -500 1000 1 1000\nspawn 0 0 0")
	yaw := 0.0
	for i := 0; i < 240; i++ {
		yaw -= 0.012
		Step(&s, Input{Yaw: yaw, Buttons: BtnFwd | BtnRight | BtnJump}, open, Gravity)
	}
	if hspeed(&s) < MaxSpeed*1.1 {
		t.Fatalf("strafe jumping should build speed, got %v", hspeed(&s))
	}
	t.Logf("strafe-jump speed after 4s: %.1f m/s (run speed %.0f)", hspeed(&s), MaxSpeed)
	// walls hold: run at a wall for a while
	s = State{Pos: [3]float64{0, HalfH, 25}}
	for i := 0; i < 300; i++ {
		Step(&s, Input{Yaw: math.Pi, Buttons: BtnFwd | BtnJump}, m, Gravity)
	}
	if s.Pos[2] > 30-HalfW+1e-6 {
		t.Fatalf("went through wall: %v", s.Pos)
	}
	// jump pad puts you on the tower (top at y=6)
	// every entry point on a pad must land on its target (tower top y=6, ledge top y=3.6)
	for _, c := range []struct{ x, z, top float64 }{
		{0, -9.3, 6}, {0, -6.7, 6}, {0, 9.3, 6}, {0, 6.7, 6}, {-9.3, 0, 6}, {-6.7, 0, 6}, {9.3, 0, 6}, {6.7, 0, 6},
		{-25.3, 0, 3.6}, {-22.7, 0, 3.6}, {25.3, 0, 3.6}, {22.7, 0, 3.6},
	} {
		s = State{Pos: [3]float64{c.x, HalfH, c.z}}
		landed := false
		for i := 0; i < 300 && !landed; i++ {
			Step(&s, Input{}, m, Gravity)
			landed = s.Ground && math.Abs(s.Pos[1]-(c.top+HalfH)) < 1e-6
		}
		if !landed {
			t.Fatalf("pad at %v,%v should land at height %v: %+v", c.x, c.z, c.top, s)
		}
	}
}

// A fake client: joins, downloads the map, plays 2 seconds with prediction,
// and checks the server agrees with the predicted positions.
func TestNetworkPrediction(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	stop := make(chan struct{})
	go srv.Run(stop, nil)
	defer close(stop)

	conn, err := net.DialUDP("udp", nil, srv.conn.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	buf := make([]byte, 2048)
	read := func() []byte {
		conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		n, err := conn.Read(buf)
		if err != nil {
			t.Fatal(err)
		}
		return append([]byte(nil), buf[:n]...)
	}
	waitFor := func(typ byte) []byte {
		for {
			if p := read(); p[0] == typ {
				return p
			}
		}
	}

	// log in: send our public key, sign the challenge
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	der, _ := x509.MarshalPKIXPublicKey(&priv.PublicKey)
	pub := pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der})
	hello := append([]byte{CHello, Proto, 3}, "bot"...)
	hello = binary.LittleEndian.AppendUint16(hello, uint16(len(pub)))
	hello = append(hello, pub...)
	conn.Write(hello)
	nonce := waitFor(SChallenge)[1:]
	// a wrong signature must be refused
	conn.Write(append([]byte{CAuth, 4, 0, 1, 2, 3, 4}, hello[2:]...))
	if p := waitFor(SDenied); p[1] != DenySignature {
		t.Fatal("bad signature was not refused")
	}
	conn.Write(hello)
	nonce = waitFor(SChallenge)[1:]
	h := sha256.Sum256(nonce)
	sig, _ := rsa.SignPKCS1v15(nil, priv, crypto.SHA256, h[:])
	conn.Write(append(append(binary.LittleEndian.AppendUint16([]byte{CAuth}, uint16(len(sig))), sig...), hello[2:]...))
	w := waitFor(SWelcome)
	id := w[1]
	chunks := int(binary.LittleEndian.Uint16(w[2:]))
	text := ""
	for i := 0; i < chunks; i++ {
		conn.Write([]byte{CMapReq, byte(i), byte(i >> 8)})
		text += string(waitFor(SMapChunk)[3:])
	}
	if text != m.Text {
		t.Fatal("map download mismatch")
	}
	cm, err := ParseMap(text)
	if err != nil {
		t.Fatal(err)
	}

	// first snapshot gives our spawn
	var st State
	parse := func(p []byte) (ack uint32, s State, ok bool) {
		ack = binary.LittleEndian.Uint32(p[5:])
		base := 17 + int(p[16])    // skip the map serial, ammo, power-up timers and the item mask
		base += 1 + 3*int(p[base]) // and the terminals
		base += 15 + 28 + 14       // and the pizza box, flags and disco ball
		n := int(p[base])
		for i := 0; i < n; i++ {
			o := base + 1 + i*39
			if p[o] != id {
				continue
			}
			f := func(k int) float64 {
				return float64(math.Float32frombits(binary.LittleEndian.Uint32(p[o+1+k*4:])))
			}
			s.Pos = [3]float64{f(0), f(1), f(2)}
			s.Vel = [3]float64{f(3), f(4), f(5)}
			s.Ground = p[o+33]&1 != 0
			return ack, s, true
		}
		return
	}
	_, st, _ = parse(waitFor(SSnap))

	history := map[uint32]State{}
	var recent []Input
	checked := 0
	worst := 0.0
	done := make(chan struct{})
	snaps := make(chan []byte, 256)
	go func() {
		for {
			conn.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
			n, err := conn.Read(buf)
			if err != nil {
				close(done)
				return
			}
			if buf[0] == SSnap {
				snaps <- append([]byte(nil), buf[:n]...)
			}
		}
	}()
	tk := time.NewTicker(time.Second / TickRate)
	yaw := 0.0
	for seq := uint32(1); seq <= 120; seq++ {
		<-tk.C
		yaw += 0.01
		yaw32 := float64(float32(yaw))
		in := Input{Seq: seq, Yaw: yaw32, Buttons: BtnFwd | BtnRight | BtnJump}
		Step(&st, in, cm, Gravity)
		history[seq] = st
		recent = append(recent, in)
		if len(recent) > 3 {
			recent = recent[1:]
		}
		out := []byte{CInput, byte(len(recent))}
		for _, r := range recent {
			out = binary.LittleEndian.AppendUint32(out, r.Seq)
			out = binary.LittleEndian.AppendUint32(out, math.Float32bits(float32(r.Yaw)))
			out = binary.LittleEndian.AppendUint32(out, 0)
			out = append(out, r.Buttons, 0, 0, 0, 0, 0, 0, 0)
		}
		conn.Write(out)
	}
	tk.Stop()
	time.Sleep(100 * time.Millisecond)
	conn.Write([]byte{CBye})
	<-done
	close(snaps)
	for p := range snaps {
		ack, s, ok := parse(p)
		h, have := history[ack]
		if !ok || !have {
			continue
		}
		checked++
		for a := 0; a < 3; a++ {
			worst = math.Max(worst, math.Abs(h.Pos[a]-s.Pos[a]))
		}
	}
	if checked < 30 {
		t.Fatalf("only %d snapshots matched", checked)
	}
	if worst > 1e-3 {
		t.Fatalf("prediction drifted from server by %v m", worst)
	}
	t.Logf("%d snapshots checked, worst prediction error %.2g m", checked, worst)
}

func TestCombat(t *testing.T) {
	m, _ := ParseMap("box -50 -1 -50 100 1 100\nbox 4 0 -1 1 3 2\nspawn 0 0 0")
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	mk := func(id uint8, x, z float64) *Client {
		c := &Client{id: id, health: MaxHealth, st: State{Pos: [3]float64{x, HalfH, z}, Ground: true}}
		srv.clients[string(rune('a'+id))] = c
		return c
	}
	a, b, hidden := mk(0, 0, 0), mk(1, 0, -10), mk(2, 10, 0)
	a.ammo = [3]int{0, 2, 3}
	// a faces -Z (yaw 0) at b: railgun takes 80
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WRail})
	if b.health != 20 {
		t.Fatalf("rail should hit b: health %d", b.health)
	}
	// cooldown blocks an immediate second shot
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WRail})
	if b.health != 20 {
		t.Fatal("cooldown ignored")
	}
	// a wall protects the hidden player (yaw -pi/2 faces +X)
	a.cool = 0
	srv.fire(a, Input{Yaw: -math.Pi / 2, Buttons: BtnFire, Weapon: WRail})
	if hidden.health != MaxHealth {
		t.Fatal("shot went through a wall")
	}
	// lag compensation: b has since moved, but a was still seeing b at the old spot
	srv.tick = 100
	b.hist[98%HistLen], b.histTick[98%HistLen] = b.st.Pos, 98
	b.st.Pos[0] = 5
	a.cool = 0
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WBlaster, ViewTick: 98})
	if b.health != 13 {
		t.Fatalf("rewound shot should hit: health %d", b.health)
	}
	// finishing b gives a frag and respawns b at full health
	b.health = 5
	a.cool = 0
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WBlaster, ViewTick: 98})
	if a.frags != 1 || b.health != MaxHealth {
		t.Fatalf("frag not counted: frags %d health %d", a.frags, b.health)
	}
	// rocket: direct hit on b
	b.st.Pos = [3]float64{0, HalfH, -10}
	a.cool = 0
	srv.fire(a, Input{Pitch: -0.07, Buttons: BtnFire, Weapon: WRocket})
	for i := 0; i < 60 && len(srv.rockets) > 0; i++ {
		srv.stepRockets()
	}
	if len(srv.rockets) != 0 || b.health >= MaxHealth || b.health < 5 {
		t.Fatalf("rocket should hit b directly: rockets %d health %d", len(srv.rockets), b.health)
	}
	// rocket jump: fire straight down
	a.cool = 0
	a.health = MaxHealth
	srv.fire(a, Input{Pitch: -math.Pi / 2, Buttons: BtnFire, Weapon: WRocket})
	for i := 0; i < 10 && len(srv.rockets) > 0; i++ {
		srv.stepRockets()
	}
	if a.st.Vel[1] < 6 || a.health >= MaxHealth || a.health < 50 {
		t.Fatalf("rocket jump: up speed %.1f health %d", a.st.Vel[1], a.health)
	}
	t.Logf("rocket jump: +%.1f m/s upward for %d health", a.st.Vel[1], MaxHealth-a.health)
	if len(srv.events) < 6 {
		t.Fatalf("events missing: %d", len(srv.events))
	}
}

func TestPickupsAndAmmo(t *testing.T) {
	m, err := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0\nitem health 0 0 0\nitem rockets 5 0 0")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	c := &Client{id: 0, health: MaxHealth, st: State{Pos: [3]float64{0, HalfH, 0}}}
	srv.clients["a"] = c
	srv.tick = 10
	srv.stepItems()
	if srv.itemBack[0] != 0 {
		t.Fatal("full-health player should not take health")
	}
	c.health = 50
	srv.stepItems()
	if c.health != 75 || srv.itemBack[0] == 0 || srv.itemMask()[0] != 2 {
		t.Fatalf("health pickup: hp %d mask %v", c.health, srv.itemMask())
	}
	srv.tick = srv.itemBack[0]
	srv.stepItems()
	if srv.itemBack[0] != 0 && c.health != 100 {
		t.Fatal("health should come back")
	}
	// no rockets yet: firing does nothing
	srv.fire(c, Input{Buttons: BtnFire, Weapon: WRocket})
	if len(srv.rockets) != 0 {
		t.Fatal("fired without ammo")
	}
	c.st.Pos[0] = 5
	srv.stepItems()
	if c.ammo[WRocket] != 10 {
		t.Fatalf("rocket pickup: %v", c.ammo)
	}
	srv.fire(c, Input{Buttons: BtnFire, Weapon: WRocket})
	if len(srv.rockets) != 1 || c.ammo[WRocket] != 9 {
		t.Fatalf("rocket should fire and use ammo: %v", c.ammo)
	}
}

func TestTerminals(t *testing.T) {
	m, err := ParseMap("box -50 -1 -50 100 1 100\nspawn 30 0 30\nterminal 0 0 0 lowgrav\nterminal 20 0 0 blackout")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	c := &Client{id: 3, health: MaxHealth, st: State{Pos: [3]float64{1, HalfH, 0}}}
	srv.clients["a"] = c
	run := func(n int) {
		for i := 0; i < n; i++ {
			srv.tick++
			srv.stepTerminals()
		}
	}
	run(10)
	if srv.terms[0].state != TermReady {
		t.Fatal("nobody is using it yet")
	}
	c.view.Buttons = BtnUse
	run(1)
	if srv.terms[0].state != TermBreaching || len(srv.events) != 1 || srv.events[0].data[0] != EvBreachStart {
		t.Fatal("breach should start and warn everyone")
	}
	run(BreachTicks / 2)
	c.view.Buttons = 0 // interrupted
	run(1)
	if srv.terms[0].state != TermReady || srv.lowGrav() {
		t.Fatal("letting go should cancel the breach")
	}
	c.view.Buttons = BtnUse
	run(BreachTicks)
	if srv.terms[0].state != TermActive || !srv.lowGrav() || srv.terms[1].state != TermReady {
		t.Fatalf("breach should finish: %+v", srv.terms)
	}
	if last := srv.events[len(srv.events)-1].data; last[0] != EvBreachDone || last[2] != 3 {
		t.Fatal("finish event missing")
	}
	run(EffectTicks)
	if srv.lowGrav() || srv.terms[0].state != TermCooling {
		t.Fatal("effect should end and the terminal cool down")
	}
	run(1)
	if srv.terms[0].state != TermCooling {
		t.Fatal("no breaching while it cools down")
	}
	run(CoolTicks)
	if srv.terms[0].state != TermBreaching {
		t.Fatal("ready again after cooldown")
	}
	// low gravity really changes a jump
	jump := func(g float64) float64 {
		s, top := State{Pos: [3]float64{10, HalfH, 10}, Ground: true}, 0.0
		for i := 0; i < 200; i++ {
			b := uint8(0)
			if i == 0 {
				b = BtnJump
			}
			Step(&s, Input{Buttons: b}, m, g)
			top = math.Max(top, s.Pos[1]-HalfH)
		}
		return top
	}
	if n, l := jump(Gravity), jump(LowGravity); l < n*2 {
		t.Fatalf("low gravity jump %.1f vs normal %.1f", l, n)
	} else {
		t.Logf("jump height %.1f m normal, %.1f m in low gravity", n, l)
	}
}

func TestPizzaBox(t *testing.T) {
	m, _ := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0")
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	mk := func(id uint8, x float64) *Client {
		c := &Client{id: id, health: MaxHealth, st: State{Pos: [3]float64{x, HalfH, 20}}}
		srv.clients[string(rune('a'+id))] = c
		return c
	}
	a, b, c := mk(0, 10), mk(1, 20), mk(2, 30)
	srv.stepPizza()
	if srv.pizza.state != PizzaNone {
		t.Fatal("pizza is off by default in tests")
	}
	srv.PizzaEvery = 1.0 / TickRate // appears at once
	srv.tick = 100
	srv.stepPizza()
	if srv.pizza.state != PizzaGround {
		t.Fatal("pizza should appear")
	}
	a.st.Pos = [3]float64{0, HalfH, 0} // the only spawn point
	srv.stepPizza()
	if srv.pizza.state != PizzaHeld || srv.pizza.who != 0 {
		t.Fatal("a should pick it up")
	}
	// not armed yet: opening it does nothing
	srv.fire(a, Input{Buttons: BtnFire, Weapon: WPizza})
	if b.health != MaxHealth || srv.pizza.state != PizzaHeld {
		t.Fatal("box opened before it was armed")
	}
	// b cannot open a box it does not hold
	srv.tick += PizzaArmTicks
	srv.fire(b, Input{Buttons: BtnFire, Weapon: WPizza})
	if a.health != MaxHealth {
		t.Fatal("non-holder opened the box")
	}
	// fragging the holder drops the box where they stood
	a.health = 1
	srv.damage(a, b, 5, WBlaster)
	if srv.pizza.state != PizzaGround || srv.pizza.pos != [3]float64{0, 0, 0} {
		t.Fatalf("box should drop: %+v", srv.pizza)
	}
	// c grabs it, waits, and opens it: everyone else is fragged
	a.st.Pos = [3]float64{10, HalfH, 20} // a respawned on the box; move it off
	c.st.Pos = [3]float64{0, HalfH, 0}
	srv.stepPizza()
	srv.tick += PizzaArmTicks
	before := c.frags
	c.cool = 0
	srv.fire(c, Input{Buttons: BtnFire, Weapon: WPizza})
	if c.frags != before+2 || srv.pizza.state != PizzaNone || c.health != MaxHealth || a.deaths == 0 || b.deaths == 0 {
		t.Fatalf("pizza time should frag the other two: frags %d state %d", c.frags, srv.pizza.state)
	}
	kills := 0
	for _, e := range srv.events {
		if e.data[0] == EvKill && e.data[3] == WPizza {
			kills++
		}
	}
	if kills != 2 {
		t.Fatalf("expected 2 pizza kills, got %d", kills)
	}
}

// The client rebuilds its position from 32-bit floats in every snapshot, which
// lands a hair inside floors and walls. Movement must not care.
func TestFloat32Positions(t *testing.T) {
	m := loadArena(t)
	f32 := func(s State) State {
		for a := 0; a < 3; a++ {
			s.Pos[a] = float64(float32(s.Pos[a]))
			s.Vel[a] = float64(float32(s.Vel[a]))
		}
		return s
	}
	exact := State{Pos: [3]float64{20, HalfH + 0.01, 0}}
	yaw := 0.0
	for i := 0; i < 3000; i++ {
		// run around the arena, grinding along walls and over platforms, hopping now and then
		yaw += 0.013
		in := Input{Yaw: float64(float32(yaw)), Buttons: BtnFwd}
		if i%90 < 20 {
			in.Buttons |= BtnJump
		}
		if i%400 > 300 {
			in.Yaw = 0 // push straight into the north wall for a while
		}
		rounded := f32(exact)
		Step(&exact, in, m, Gravity)
		Step(&rounded, in, m, Gravity)
		for a := 0; a < 3; a++ {
			if math.Abs(exact.Pos[a]-rounded.Pos[a]) > 0.01 {
				t.Fatalf("tick %d: rounding moved the player from %v to %v", i, exact.Pos, rounded.Pos)
			}
		}
		if math.Abs(exact.Pos[0]) > 29.61 || math.Abs(exact.Pos[2]) > 29.61 || exact.Pos[1] < HalfH-0.01 {
			t.Fatalf("tick %d: left the arena: %v", i, exact.Pos)
		}
	}
}

func TestRampsTelesMovers(t *testing.T) {
	m, err := ParseMap(`box -40 -1 -40 80 1 80
ramp 5 0 -2 6 3 4 +x
box 11 0 -2 4 3 4
tele -10 0 -1 2 0.3 2  20 0 20
mover -20 0 10 3 0.5 3  0 4 0  4
mover -20 0 -15 3 0.5 3  8 0 0  4
spawn 0 0 0`)
	if err != nil {
		t.Fatal(err)
	}
	// run up the ramp onto the platform behind it (yaw -pi/2 faces +x)
	s := State{Pos: [3]float64{0, HalfH, 0}, Ground: true}
	top := 0.0
	for i := 0; i < 150; i++ {
		in := Input{Yaw: -math.Pi / 2, Buttons: BtnFwd}
		if s.Pos[0] > 12 {
			in.Buttons = 0 // stop on the platform
		}
		Step(&s, in, m, Gravity)
		top = math.Max(top, s.Pos[1]-HalfH)
	}
	if math.Abs(s.Pos[1]-HalfH-3) > 1e-6 || s.Pos[0] < 11 || !s.Ground {
		t.Fatalf("should run up the ramp to the platform: %+v", s)
	}
	if top > 3.05 {
		t.Fatalf("ramp launched the player to %.2f", top)
	}
	// and back down without leaving the surface for long
	air := 0
	for i := 0; i < 150; i++ {
		Step(&s, Input{Yaw: math.Pi / 2, Buttons: BtnFwd}, m, Gravity)
		if !s.Ground {
			air++
		}
	}
	if s.Pos[1]-HalfH > 1e-6 || air > 8 {
		t.Fatalf("should run back down the ramp: %+v (airborne %d ticks)", s, air)
	}
	// the tall back of the ramp's platform and the ramp's side are walls
	s = State{Pos: [3]float64{8, HalfH, -6}, Ground: true}
	for i := 0; i < 120; i++ {
		Step(&s, Input{Yaw: math.Pi, Buttons: BtnFwd}, m, Gravity) // yaw pi faces +z, into the ramp's side
	}
	if s.Pos[2] > -2-HalfW+0.01 {
		t.Fatalf("walked through the side of a ramp: %+v", s)
	}
	// dropping onto a ramp lands on it
	s = State{Pos: [3]float64{9, 9, 0}}
	for i := 0; i < 120; i++ {
		Step(&s, Input{}, m, Gravity)
	}
	if want := m.Ramps[0].height(&s.Pos); math.Abs(s.Pos[1]-HalfH-want) > 1e-6 {
		t.Fatalf("should land on the ramp at %.2f: %+v", want, s)
	}
	// shots stop at the slope
	if d := m.rayWorld([3]float64{0, 1, 0}, [3]float64{1, 0, 0}, 100, 0); math.Abs(d-7) > 1e-6 {
		t.Fatalf("ray should hit the slope 7 m away, got %v", d)
	}
	if d := m.rayWorld([3]float64{0, 3.5, 0}, [3]float64{1, 0, 0}, 100, 0); d != 100 {
		t.Fatalf("ray above the ramp should pass, got %v", d)
	}
	// teleporter
	s = State{Pos: [3]float64{-6, HalfH, 0}, Ground: true}
	for i := 0; i < 60; i++ {
		Step(&s, Input{Yaw: math.Pi / 2, Buttons: BtnFwd}, m, Gravity) // faces -x
	}
	if s.Pos[2] < 15 {
		t.Fatalf("teleporter did not move the player: %+v", s)
	}
	// ride the lift and the sideways platform through two full trips each
	for _, start := range [][3]float64{{-18.5, 0.5 + HalfH, 11.5}, {-18.5, 0.5 + HalfH, -13.5}} {
		s = State{Pos: start, Ground: true}
		mv := &m.Movers[0]
		if start[2] < 0 {
			mv = &m.Movers[1]
		}
		far := 0.0
		for tick := uint32(1); tick <= 480; tick++ {
			StepAt(&s, Input{}, m, Gravity, tick)
			b := mv.At(tick)
			if math.Abs(s.Pos[1]-HalfH-b.Max[1]) > 0.05 || s.Pos[0] < b.Min[0] || s.Pos[0] > b.Max[0] {
				t.Fatalf("tick %d: fell off the platform: player %v platform %v", tick, s.Pos, b)
			}
			far = math.Max(far, math.Abs(s.Pos[0]-start[0])+math.Abs(s.Pos[1]-start[1]))
		}
		if far < 3.9 {
			t.Fatalf("platform should carry the player, moved only %.2f", far)
		}
	}
	// a platform coming down on a player pushes them out, not through the floor
	s = State{Pos: [3]float64{-18.5, HalfH, 11.5}, Ground: true}
	for tick := uint32(120); tick <= 600; tick++ { // starts while the lift is up
		StepAt(&s, Input{}, m, Gravity, tick)
		if s.Pos[1] < HalfH-0.01 {
			t.Fatalf("tick %d: pushed through the floor: %v", tick, s.Pos)
		}
	}
}

func TestBotsFight(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.BotSkill = 3
	srv.match.FragLimit, srv.match.TimeLimit = 0, 0
	// a watching human keeps the match clock running; bots fill up to 5 players
	srv.clients["human"] = &Client{id: 200, health: MaxHealth, heard: time.Now().Add(time.Hour), st: State{Pos: [3]float64{0, 7, 0}}}
	srv.Bots = 5
	travelled := map[uint8]float64{}
	last := map[uint8][3]float64{}
	for i := 0; i < 90*TickRate; i++ {
		srv.step()
		for _, c := range srv.clients {
			if c.bot == nil {
				continue
			}
			if math.IsNaN(c.st.Pos[0]) || math.Abs(c.st.Pos[0]) > 30 || math.Abs(c.st.Pos[2]) > 30 || c.st.Pos[1] < 0 {
				t.Fatalf("bot left the arena: %v", c.st.Pos)
			}
			if p, ok := last[c.id]; ok {
				if d := dist3(p, c.st.Pos); d < 3 { // ignore respawn jumps
					travelled[c.id] += d
				}
			}
			last[c.id] = c.st.Pos
		}
	}
	if srv.botCount() != 4 {
		t.Fatalf("expected 4 bots, have %d", srv.botCount())
	}
	frags, least := 0, 1e9
	for _, c := range srv.clients {
		if c.bot != nil {
			frags += c.frags
			least = math.Min(least, travelled[c.id])
		}
	}
	if least < 150 {
		t.Fatalf("a bot barely moved: %.0f m in 90 s", least)
	}
	if frags < 3 {
		t.Fatalf("bots should frag each other, total %d", frags)
	}
	t.Logf("4 bots, 90 s: %d frags, each ran %.0f m or more", frags, least)
}

func TestMatchTeamsFlags(t *testing.T) {
	m, err := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0\nspawn 5 0 5\nflag red -30 0 0\nflag blue 30 0 0")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.maps = []string{"maps/arena.map"}
	add := func(key string, id uint8) *Client {
		c := &Client{id: id, health: MaxHealth, heard: time.Now().Add(time.Hour)}
		srv.join(key, c)
		return c
	}
	// free for all: frag limit ends the match, then the next map loads
	srv.match.FragLimit = 2
	srv.startMatch()
	a, b := add("a", 0), add("b", 1)
	a.st.Pos, b.st.Pos = [3]float64{0, HalfH, 0}, [3]float64{0, HalfH, -10}
	for i := 0; i < 2; i++ {
		b.health = 1
		srv.damage(b, a, 5, WBlaster)
	}
	srv.tick++
	srv.stepMatch()
	if srv.match.Phase != PhaseOver || srv.match.winner != 0 {
		t.Fatalf("a should have won: %+v", srv.match)
	}
	b.health = MaxHealth
	srv.damage(b, a, 50, WBlaster)
	if b.health != MaxHealth {
		t.Fatal("no damage during the intermission")
	}
	srv.vote("a", 0)
	serial := srv.mapSerial
	srv.tick += IntermissionTicks
	srv.stepMatch()
	if srv.match.Phase != PhasePlay || srv.mapSerial == serial || srv.m.Name != "Test Arena" || a.frags != 0 {
		t.Fatalf("next map should load and scores reset: phase %d map %q frags %d", srv.match.Phase, srv.m.Name, a.frags)
	}

	// capture the flag on the flag map
	srv.useMap(m)
	srv.match.Mode, srv.match.FragLimit, srv.match.CapLimit = ModeCTF, 0, 1
	srv.startMatch()
	if a.team == b.team || a.team == 0 {
		t.Fatalf("players should be on opposite teams: %d %d", a.team, b.team)
	}
	red, blue := a, b
	if a.team == 2 {
		red, blue = b, a
	}
	red.st.Pos, blue.st.Pos = [3]float64{0, HalfH, 20}, [3]float64{0, HalfH, -20}
	// no friendly fire
	c := add("c", 2)
	mate := red
	if c.team == 2 {
		mate = blue
	}
	c.st.Pos = [3]float64{10, HalfH, 20}
	srv.damage(mate, c, 50, WBlaster)
	if mate.health != MaxHealth {
		t.Fatal("friendly fire should do nothing")
	}
	// red takes the blue flag, gets fragged, blue returns it
	red.st.Pos = [3]float64{30, HalfH, 0}
	srv.stepFlags()
	if srv.flags[1].state != FlagCarried || srv.flags[1].carrier != red.id {
		t.Fatalf("red should carry the blue flag: %+v", srv.flags[1])
	}
	red.st.Pos = [3]float64{10, HalfH, 0}
	srv.stepFlags()
	red.health = 1
	srv.damage(red, blue, 5, WBlaster)
	if srv.flags[1].state != FlagDropped || srv.flags[1].pos[0] != 10 {
		t.Fatalf("flag should drop where red died: %+v", srv.flags[1])
	}
	red.st.Pos = [3]float64{0, HalfH, 20}
	blue.st.Pos = [3]float64{10, HalfH, 0}
	srv.stepFlags()
	if srv.flags[1].state != FlagHome {
		t.Fatal("blue should return its own flag by touching it")
	}
	// red takes it again and carries it home to score and win
	blue.st.Pos = [3]float64{0, HalfH, -20}
	red.st.Pos = [3]float64{30, HalfH, 0}
	srv.stepFlags()
	red.st.Pos = [3]float64{-30, HalfH, 0}
	srv.stepFlags()
	srv.stepFlags()
	if srv.match.score[0] != 1 || srv.flags[1].state != FlagHome {
		t.Fatalf("red should have captured: score %v flag %+v", srv.match.score, srv.flags[1])
	}
	srv.tick++
	srv.stepMatch()
	if srv.match.Phase != PhaseOver || srv.match.winner != 1 {
		t.Fatalf("red should win at the capture limit: %+v", srv.match)
	}
}

func TestChatAndAdmin(t *testing.T) {
	m, _ := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0")
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.banLog = filepath.Join(t.TempDir(), "bans.txt")
	admin := &Client{id: 0, name: "boss#aaaaaaaa", fp: "aaaaaaaabbbbbbbb", health: MaxHealth}
	troll := &Client{id: 1, name: "troll#cccccccc", fp: "ccccccccdddddddd", health: MaxHealth}
	srv.join("a", admin)
	srv.join("t", troll)
	srv.admins = []string{"aaaaaaaa"}
	srv.tick = 100
	lastChat := func() string {
		for i := len(srv.events) - 1; i >= 0; i-- {
			if d := srv.events[i].data; d[0] == EvChat {
				return string(d[3:])
			}
		}
		return ""
	}
	srv.chat(troll, "hello all")
	if lastChat() != "hello all" {
		t.Fatalf("chat not relayed: %q", lastChat())
	}
	srv.chat(troll, "spam") // too soon after the last line
	if lastChat() != "hello all" {
		t.Fatal("chat flood not limited")
	}
	srv.tick += 60
	srv.chat(troll, "/kick boss")
	if len(srv.clients) != 2 || !strings.Contains(lastChat(), "not an admin") {
		t.Fatal("a non-admin must not run commands")
	}
	srv.chat(admin, "/ban troll")
	if len(srv.clients) != 1 || srv.bans[troll.fp] == "" {
		t.Fatalf("ban failed: %v", srv.bans)
	}
	// the ban survives a restart
	srv2, _ := NewServer(0, m, 8)
	defer srv2.conn.Close()
	srv2.banLog = srv.banLog
	srv2.loadBans()
	if _, ok := srv2.bans[troll.fp]; !ok {
		t.Fatal("ban list was not saved")
	}
	if !strings.Contains(srv.command("unban cccc"), "unbanned") || len(srv.bans) != 0 {
		t.Fatal("unban failed")
	}
	srv.command("bots 3")
	for i := 0; i < 5; i++ {
		srv.manageBots()
	}
	if srv.botCount() != 2 { // filled up to 3 players including the admin
		t.Fatalf("expected 2 bots beside 1 human, got %d", srv.botCount())
	}
	if !strings.Contains(srv.command("status"), "boss") {
		t.Fatal("status should list players")
	}
}

// Every shipped map must load, and bots must be able to play capture the flag on Crossfire.
func TestMapsAndBotCTF(t *testing.T) {
	files, _ := filepath.Glob("maps/*.map")
	files = append(files, "tutorial/tutorial.map")
	if len(files) < 4 {
		t.Fatal("expected at least four maps")
	}
	for _, f := range files {
		if _, err := loadMap(f); err != nil {
			t.Fatalf("%s: %v", f, err)
		}
	}
	// nothing may be placed inside a block or under a ramp: every spawn, pickup,
	// terminal, flag and teleporter exit must be somewhere a player can stand
	for _, f := range files {
		mm, _ := loadMap(f)
		spots := append([][3]float64{}, mm.Spawns...)
		for t := 0; t < 2; t++ {
			if mm.HasFlags[t] {
				spots = append(spots, mm.Flags[t])
			}
		}
		for _, it := range mm.Items {
			spots = append(spots, it.Pos)
		}
		for _, tm := range mm.Terms {
			spots = append(spots, tm.Pos)
		}
		for _, tl := range mm.Teles {
			spots = append(spots, tl.Dest)
		}
		for _, p := range spots {
			c := [3]float64{p[0], p[1] + HalfH + 0.05, p[2]}
			for i := range mm.Boxes {
				if overlaps(&c, &mm.Boxes[i]) {
					t.Fatalf("%s: %v is inside a block", f, p)
				}
			}
			for i := range mm.Ramps {
				r := &mm.Ramps[i]
				if r.over(&c) && c[1]-HalfH < r.height(&c)-0.01 && c[1]+HalfH > r.Min[1] {
					t.Fatalf("%s: %v is inside a ramp", f, p)
				}
			}
			// and it must have something to stand on within a short drop
			if d := mm.rayWorld([3]float64{p[0], p[1] + 0.5, p[2]}, [3]float64{0, -1, 0}, 3, 0); d >= 3 {
				t.Fatalf("%s: %v floats in mid-air", f, p)
			}
		}
	}
	// no jump pad, teleporter, or resting platform may be buried in a block,
	// and every jump pad must throw a player somewhere they can land
	for _, f := range files {
		mm, _ := loadMap(f)
		check := func(what string, b Box) {
			for _, o := range mm.Boxes {
				if boxesOverlap(b, o) {
					t.Fatalf("%s: %s %v is inside the block %v", f, what, b, o)
				}
			}
		}
		for _, p := range mm.Pads {
			check("jump pad", p.Box)
			st := State{Pos: [3]float64{(p.Min[0] + p.Max[0]) / 2, p.Max[1] - 0.2 + HalfH, (p.Min[2] + p.Max[2]) / 2}}
			landed := false
			for i := 0; i < 10*TickRate && !landed; i++ {
				Step(&st, Input{}, mm, Gravity)
				landed = st.Ground && i > 10
			}
			if !landed || st.Pos[1] < -1 {
				t.Fatalf("%s: the jump pad at %v never lands its player (ended at %v)", f, p.Min, st.Pos)
			}
		}
		for _, tl := range mm.Teles {
			check("teleporter", tl.Box)
		}
		for _, mv := range mm.Movers {
			check("platform", mv.Box)
		}
	}
	m, _ := loadMap("maps/crossfire.map")
	srv, err := NewServer(0, m, 8)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.match.Mode, srv.match.FragLimit, srv.match.TimeLimit, srv.match.CapLimit = ModeCTF, 0, 0, 99
	srv.clients["human"] = &Client{id: 200, health: MaxHealth, heard: time.Now().Add(time.Hour), st: State{Pos: [3]float64{0, 30, 0}}}
	srv.Bots = 7
	srv.startMatch()
	taken := 0
	for i := 0; i < 240*TickRate; i++ {
		srv.clients["human"].st = State{Pos: [3]float64{0, 30, 0}} // hover out of the way
		srv.step()
		for _, e := range srv.events {
			if e.tick == srv.tick && e.data[0] == EvFlag && e.data[2] == FlagTaken {
				taken++
			}
		}
		for _, c := range srv.clients {
			if c.bot != nil && (math.Abs(c.st.Pos[0]) > 36 || math.Abs(c.st.Pos[2]) > 20 || c.st.Pos[1] < 0) {
				t.Fatalf("bot left the map: %v", c.st.Pos)
			}
		}
	}
	t.Logf("crossfire CTF, 6 bots, 4 minutes: flags taken %d times, score red %d blue %d", taken, srv.match.score[0], srv.match.score[1])
	if taken == 0 {
		t.Fatal("bots never reached a flag")
	}
}

func TestPizzaIsRareAndCapped(t *testing.T) {
	m, _ := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0")
	srv, err := NewServer(0, m, 16)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	var holder *Client
	for i := 0; i < 12; i++ {
		c := &Client{id: uint8(i), health: MaxHealth, st: State{Pos: [3]float64{float64(10 + i*2), HalfH, 20}}}
		srv.clients[string(rune('a'+i))] = c
		if i == 0 {
			holder = c
		}
	}
	srv.startMatch()
	for _, c := range srv.clients {
		c.st.Pos = [3]float64{float64(10 + int(c.id)*2), HalfH, 20}
	}
	srv.PizzaEvery = 1.0 / TickRate
	srv.tick = 100
	srv.stepPizza()
	holder.st.Pos = [3]float64{0, HalfH, 0}
	srv.stepPizza()
	srv.tick += PizzaArmTicks
	srv.fire(holder, Input{Buttons: BtnFire, Weapon: WPizza})
	if holder.frags != PizzaFrags {
		t.Fatalf("wiping 11 players should be worth %d frags, got %d", PizzaFrags, holder.frags)
	}
	// it does not come back in the same match
	for i := 0; i < 1000; i++ {
		srv.tick++
		srv.stepPizza()
	}
	if srv.pizza.state != PizzaNone {
		t.Fatal("the Pizza Box appeared twice in one match")
	}
	srv.startMatch()
	srv.tick++
	srv.stepPizza()
	if srv.pizza.state != PizzaGround {
		t.Fatal("a new match should allow it again")
	}
}

func TestDiscoTauntSpectate(t *testing.T) {
	m, err := ParseMap("box -50 -1 -50 100 1 100\nspawn 0 0 0\nboard 0 3 -49 +z 2\nboard 0 3 49 -z")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := ParseMap("spawn 0 0 0\nboard 0 3 0 up"); err == nil {
		t.Fatal("a board needs a real facing")
	}
	srv, err := NewServer(0, m, 2)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.startMatch()
	addr := func(n byte) *net.UDPAddr { return &net.UDPAddr{IP: net.IPv4(10, 0, 0, n), Port: 7} }
	a := &Client{id: 0, addr: addr(1), health: MaxHealth, heard: time.Now().Add(time.Hour)}
	b := &Client{id: 1, addr: addr(2), health: MaxHealth, heard: time.Now().Add(time.Hour)}
	srv.join(addr(1).String(), a)
	srv.join(addr(2).String(), b)
	a.st.Pos, b.st.Pos = [3]float64{20, HalfH, 20}, [3]float64{-20, HalfH, 20}

	// disco ball
	srv.DiscoEvery = 1.0 / TickRate
	srv.tick = 50
	srv.stepDisco()
	if srv.disco.state != DiscoGround {
		t.Fatal("disco ball should appear")
	}
	a.st.Pos = [3]float64{0, HalfH, 0}
	srv.stepDisco()
	if srv.disco.state != DiscoOn || a.health != MaxHealth || b.health != MaxHealth {
		t.Fatal("touching the ball should start the party and hurt nobody")
	}
	srv.tick += DiscoPartyTicks
	srv.stepDisco()
	if srv.disco.state != DiscoNone {
		t.Fatal("the party should end")
	}
	srv.DiscoEvery = 0

	// taunts are relayed, but not more than one every few seconds
	count := func(kind byte) (n int) {
		for _, e := range srv.events {
			if e.data[0] == kind {
				n++
			}
		}
		return
	}
	srv.tick += 1000
	srv.handle(packet{addr(1), []byte{CTaunt, 2}})
	srv.handle(packet{addr(1), []byte{CTaunt, 3}})
	if count(EvTaunt) != 1 {
		t.Fatalf("expected one taunt, got %d", count(EvTaunt))
	}

	// spectating: b steps out, is no longer a target, and can come back
	srv.handle(packet{addr(2), []byte{CSpec, 1}})
	if len(srv.clients) != 1 || len(srv.specs) != 1 {
		t.Fatalf("b should be watching: %d players %d spectators", len(srv.clients), len(srv.specs))
	}
	srv.handle(packet{addr(2), []byte{CTaunt, 1}}) // spectators cannot taunt
	if count(EvTaunt) != 1 {
		t.Fatal("a spectator taunted")
	}
	srv.tick += 60
	srv.handle(packet{addr(2), append([]byte{CChat, 2}, "hi"...)}) // but they can chat
	if count(EvChat) != 1 {
		t.Fatal("spectator chat should work")
	}
	if id, ok := srv.freeID(); !ok || id == b.id {
		t.Fatal("a spectator's id must stay reserved")
	}
	// the freed slot is taken by someone else: b cannot rejoin a full game
	c := &Client{id: 2, addr: addr(3), health: MaxHealth, heard: time.Now().Add(time.Hour)}
	srv.join(addr(3).String(), c)
	srv.handle(packet{addr(2), []byte{CSpec, 0}})
	if len(srv.specs) != 1 {
		t.Fatal("b should not get into a full game")
	}
	srv.drop(addr(3).String(), "left")
	srv.handle(packet{addr(2), []byte{CSpec, 0}})
	if len(srv.clients) != 2 || len(srv.specs) != 0 || b.health != MaxHealth {
		t.Fatalf("b should be playing again: %d players %d spectators", len(srv.clients), len(srv.specs))
	}
	for i := 0; i < 120; i++ { // and a full step with a spectator present must be safe
		if i == 5 {
			srv.handle(packet{addr(2), []byte{CSpec, 1}})
		}
		srv.step()
	}
}

// Bots must be able to get around and fight on every shipped map.
func TestBotsOnEveryMap(t *testing.T) {
	files, _ := filepath.Glob("maps/*.map")
	for _, f := range files {
		m, err := loadMap(f)
		if err != nil {
			t.Fatal(err)
		}
		srv, err := NewServer(0, m, 8)
		if err != nil {
			t.Fatal(err)
		}
		srv.match.FragLimit, srv.match.TimeLimit = 0, 0
		srv.clients["human"] = &Client{id: 200, health: MaxHealth, heard: time.Now().Add(time.Hour)}
		srv.Bots = 7
		srv.startMatch()
		lo, hi := [3]float64{1e9, 1e9, 1e9}, [3]float64{-1e9, -1e9, -1e9}
		for _, b := range m.Boxes {
			for a := 0; a < 3; a++ {
				lo[a], hi[a] = math.Min(lo[a], b.Min[a]), math.Max(hi[a], b.Max[a])
			}
		}
		seen := map[[2]int]bool{} // 4 m squares some bot has stood in
		falls, powers := 0, 0
		for i := 0; i < 120*TickRate; i++ {
			srv.clients["human"].st = State{Pos: [3]float64{0, 60, 0}} // parked out of the way
			srv.step()
			for _, e := range srv.events {
				if e.tick == srv.tick && e.data[0] == EvPower {
					powers++
				}
			}
			for _, c := range srv.clients {
				if c.bot == nil {
					continue
				}
				for a := 0; a < 3; a++ {
					if math.IsNaN(c.st.Pos[a]) || c.st.Pos[a] < lo[a]-1 || c.st.Pos[a] > hi[a]+60 {
						falls++
					}
				}
				seen[[2]int{int(math.Floor(c.st.Pos[0] / 4)), int(math.Floor(c.st.Pos[2] / 4))}] = true
			}
		}
		frags := 0
		for _, c := range srv.clients {
			frags += max(c.frags, 0)
		}
		area := (hi[0] - lo[0]) * (hi[2] - lo[2]) / 16
		t.Logf("%-22s 6 bots, 2 minutes: %3d frags, %d power-ups taken, visited %2.0f%% of the floor plan", m.Name, frags, powers, float64(len(seen))/area*100)
		if powers == 0 {
			t.Fatalf("%s: no bot picked up a power-up", f)
		}
		if falls > 0 {
			t.Fatalf("%s: a bot left the map %d times", f, falls)
		}
		if frags < 5 || float64(len(seen))/area < 0.25 {
			t.Fatalf("%s: bots are not getting around (%d frags, %d squares)", f, frags, len(seen))
		}
		srv.conn.Close()
	}
}

func boxesOverlap(a, b Box) bool {
	for i := 0; i < 3; i++ {
		if a.Max[i] <= b.Min[i]+0.01 || a.Min[i] >= b.Max[i]-0.01 {
			return false
		}
	}
	return true
}
