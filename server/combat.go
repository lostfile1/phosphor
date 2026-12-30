package main

// Weapons, damage, rockets and the event feed sent to clients.

import (
	"encoding/binary"
	"math"
	"math/rand"
)

const (
	EyeHeight = 0.7
	MaxHealth = 100

	WBlaster = 0
	WRocket  = 1
	WRail    = 2
	WPizza   = 3

	RocketSpeed  = 28.0
	RocketRadius = 4.0
	RocketDamage = 90.0
	RocketKnock  = 11.0
	RocketLife   = 5 * TickRate

	EvShot, EvBoom, EvKill, EvHit, EvBreachStart, EvBreachDone = 1, 2, 3, 4, 5, 6
	EvPizzaSpawn, EvPizzaTaken, EvPizzaTime                    = 7, 8, 9
	EventTicks                                                 = 12 // how long an event keeps being resent
	HistLen                                                    = 64
	MaxRewind                                                  = 24 // ticks of lag compensation (0.4 s)
)

type Weapon struct {
	Name     string
	Cooldown int // ticks between shots
	Damage   int
}

// The client keeps a matching table in main.gd.
var weapons = []Weapon{
	{"blaster", 6, 7},
	{"rockets", 48, 0},
	{"railgun", 90, 80},
	{"pizza box", 30, 0},
}

type Rocket struct {
	id       uint16
	owner    uint8
	pos, vel [3]float64
	age      int
	mult     float64 // damage multiplier when it was fired (overvolt)
}

type Event struct {
	id   uint32
	tick uint32
	data []byte
}

func add(a, b [3]float64, k float64) [3]float64 {
	return [3]float64{a[0] + b[0]*k, a[1] + b[1]*k, a[2] + b[2]*k}
}

func viewDir(yaw, pitch float64) [3]float64 {
	cp := math.Cos(pitch)
	return [3]float64{-math.Sin(yaw) * cp, math.Sin(pitch), -math.Cos(yaw) * cp}
}

// rayBox returns how far along the ray it enters the box, or -1.
func rayBox(o, d [3]float64, mn, mx [3]float64, maxT float64) float64 {
	t0, t1 := 0.0, maxT
	for a := 0; a < 3; a++ {
		if math.Abs(d[a]) < 1e-12 {
			if o[a] < mn[a] || o[a] > mx[a] {
				return -1
			}
			continue
		}
		ta, tb := (mn[a]-o[a])/d[a], (mx[a]-o[a])/d[a]
		if ta > tb {
			ta, tb = tb, ta
		}
		t0, t1 = math.Max(t0, ta), math.Min(t1, tb)
		if t0 > t1 {
			return -1
		}
	}
	return t0
}

// rayRamp returns how far along the ray it enters the ramp's wedge, or -1.
func rayRamp(o, d [3]float64, r *Ramp, maxT float64) float64 {
	t0, t1 := 0.0, maxT
	for a := 0; a < 3; a++ {
		if math.Abs(d[a]) < 1e-12 {
			if o[a] < r.Min[a] || o[a] > r.Max[a] {
				return -1
			}
			continue
		}
		ta, tb := (r.Min[a]-o[a])/d[a], (r.Max[a]-o[a])/d[a]
		if ta > tb {
			ta, tb = tb, ta
		}
		t0, t1 = math.Max(t0, ta), math.Min(t1, tb)
		if t0 > t1 {
			return -1
		}
	}
	// keep only the part of the ray under the slope: f(p) <= 0
	a := 0
	if r.Dir >= 2 {
		a = 2
	}
	k := (r.Max[1] - r.Min[1]) / (r.Max[a] - r.Min[a])
	var f, g float64
	if r.Dir%2 == 0 {
		f, g = o[1]-r.Min[1]-(o[a]-r.Min[a])*k, d[1]-d[a]*k
	} else {
		f, g = o[1]-r.Min[1]-(r.Max[a]-o[a])*k, d[1]+d[a]*k
	}
	if math.Abs(g) < 1e-12 {
		if f > 0 {
			return -1
		}
	} else if g > 0 {
		t1 = math.Min(t1, -f/g)
	} else {
		t0 = math.Max(t0, -f/g)
	}
	if t0 > t1 {
		return -1
	}
	return t0
}

// rayWorld returns how far a ray travels before hitting the map (boxes,
// ramps, and moving platforms where they are at tick), or maxT.
func (m *Map) rayWorld(o, d [3]float64, maxT float64, tick uint32) float64 {
	best := maxT
	for i := range m.Boxes {
		if t := rayBox(o, d, m.Boxes[i].Min, m.Boxes[i].Max, best); t >= 0 {
			best = t
		}
	}
	for i := range m.Movers {
		b := m.Movers[i].At(tick)
		if t := rayBox(o, d, b.Min, b.Max, best); t >= 0 {
			best = t
		}
	}
	for i := range m.Ramps {
		if t := rayRamp(o, d, &m.Ramps[i], best); t >= 0 {
			best = t
		}
	}
	return best
}

func playerBox(p [3]float64) (mn, mx [3]float64) {
	return add(p, half, -1), add(p, half, 1)
}

// posAt returns where the player was at a past tick (may be fractional),
// which is what the shooter was seeing on their screen.
func (c *Client) posAt(vt float64) [3]float64 {
	t0 := uint32(math.Floor(vt))
	f := vt - math.Floor(vt)
	if t0 == 0 || c.histTick[t0%HistLen] != t0 { // tick 0 is never recorded
		return c.st.Pos
	}
	a := c.hist[t0%HistLen]
	if c.histTick[(t0+1)%HistLen] != t0+1 {
		return a
	}
	b := c.hist[(t0+1)%HistLen]
	if math.Abs(a[0]-b[0])+math.Abs(a[1]-b[1])+math.Abs(a[2]-b[2]) > 3 {
		return b // respawned between the two ticks
	}
	return [3]float64{a[0] + (b[0]-a[0])*f, a[1] + (b[1]-a[1])*f, a[2] + (b[2]-a[2])*f}
}

func (s *Server) event(data []byte) {
	s.nextEvent++
	s.events = append(s.events, Event{s.nextEvent, s.tick, data})
}

func put3(b []byte, v [3]float64) []byte {
	for a := 0; a < 3; a++ {
		b = putF32(b, v[a])
	}
	return b
}

func (s *Server) byID(id uint8) *Client {
	for _, c := range s.clients {
		if c.id == id {
			return c
		}
	}
	return nil
}

func (s *Server) damage(victim, attacker *Client, dmg int, weapon uint8) {
	if dmg <= 0 || s.match.Phase != PhasePlay {
		return
	}
	if s.teamMode() && attacker != nil && attacker != victim && attacker.team == victim.team {
		return // no friendly fire
	}
	if attacker != nil && attacker != victim {
		attacker.stats.damage += min(dmg, max(victim.health, 0))
	}
	victim.health -= dmg
	aid := victim.id
	if attacker != nil {
		aid = attacker.id
	}
	s.event([]byte{EvHit, aid, victim.id, uint8(min(dmg, 255))})
	if victim.health > 0 {
		return
	}
	victim.deaths++
	if s.quietFrags {
		// the Pizza Box pays its holder a fixed bonus afterwards
	} else if attacker != nil && attacker != victim {
		attacker.frags++
		attacker.stats.fragged(victim.id)
		victim.stats.diedTo(attacker.id)
		if s.teamMode() && !s.ctf() {
			s.match.score[attacker.team-1]++
		}
	} else {
		victim.frags--
		if s.teamMode() && !s.ctf() {
			s.match.score[victim.team-1]--
		}
	}
	victim.stats.spree = 0
	s.dropFlag(victim)
	s.event([]byte{EvKill, aid, victim.id, weapon})
	s.dropPizza(victim)
	s.spawn(victim)
}

// fire runs once per simulated input, right after the movement step.
func (s *Server) fire(c *Client, in Input) {
	if c.cool > 0 {
		c.cool--
	}
	w := in.Weapon
	if int(w) >= len(weapons) {
		w = 0
	}
	c.weapon = w
	if in.Buttons&BtnFire == 0 || c.cool > 0 {
		return
	}
	c.lastShot = s.tick
	if w == WPizza {
		c.cool = weapons[w].Cooldown
		s.pizzaTime(c)
		return
	}
	if w != WBlaster {
		if c.ammo[w] <= 0 {
			return
		}
		c.ammo[w]--
	}
	c.cool = weapons[w].Cooldown
	eye := c.st.Pos
	eye[1] += EyeHeight
	dir := viewDir(in.Yaw, in.Pitch)

	if w == WRocket {
		s.nextRocket++
		s.rockets = append(s.rockets, &Rocket{id: s.nextRocket, owner: c.id, pos: eye, vel: add([3]float64{}, dir, RocketSpeed), mult: s.damageMult(c)})
		s.event(put3(put3([]byte{EvShot, c.id, w}, eye), eye))
		c.stats.shots[w]++
		return
	}

	vt := math.Min(math.Max(in.ViewTick, float64(s.tick)-MaxRewind), float64(s.tick))
	dist := s.m.rayWorld(eye, dir, 300, s.tick)
	var hit *Client
	for _, o := range s.clients {
		if o == c || (s.teamMode() && o.team == c.team) {
			continue // shots pass through team-mates
		}
		mn, mx := playerBox(o.posAt(vt))
		if t := rayBox(eye, dir, mn, mx, dist); t >= 0 {
			dist, hit = t, o
		}
	}
	s.event(put3(put3([]byte{EvShot, c.id, w}, eye), add(eye, dir, dist)))
	c.stats.shots[w]++
	if hit != nil {
		c.stats.hits[w]++
		s.damage(hit, c, int(float64(weapons[w].Damage)*s.damageMult(c)), w)
	}
}

func (s *Server) explode(p [3]float64, ownerID uint8, mult float64) {
	s.event(put3([]byte{EvBoom}, p))
	owner := s.byID(ownerID)
	hitEnemy := false
	defer func() {
		if hitEnemy && owner != nil {
			owner.stats.hits[WRocket]++ // a rocket counts as a hit once, however many it catches
		}
	}()
	for _, c := range s.clients {
		// distance from the blast to the nearest point of the player's box
		var near [3]float64
		for a := 0; a < 3; a++ {
			near[a] = math.Min(math.Max(p[a], c.st.Pos[a]-half[a]), c.st.Pos[a]+half[a])
		}
		d := math.Sqrt(sq(near[0]-p[0]) + sq(near[1]-p[1]) + sq(near[2]-p[2]))
		if d >= RocketRadius {
			continue
		}
		f := 1 - d/RocketRadius
		push := [3]float64{c.st.Pos[0] - p[0], c.st.Pos[1] - p[1], c.st.Pos[2] - p[2]}
		l := math.Sqrt(sq(push[0]) + sq(push[1]) + sq(push[2]))
		if l < 1e-6 {
			push, l = [3]float64{0, 1, 0}, 1
		}
		c.st.Vel = add(c.st.Vel, push, RocketKnock*f/l)
		dmg := RocketDamage * f
		if c != owner {
			dmg *= mult
		}
		if c == owner {
			dmg *= 0.5 // rocket jumping hurts, but not much
		} else if int(dmg) > 0 && !(s.teamMode() && owner != nil && owner.team == c.team) {
			hitEnemy = true
		}
		s.damage(c, owner, int(dmg), WRocket)
	}
}

func sq(x float64) float64 { return x * x }

func (s *Server) stepRockets() {
	keep := s.rockets[:0]
	for _, r := range s.rockets {
		r.age++
		dir := add([3]float64{}, r.vel, 1/RocketSpeed)
		step := RocketSpeed * Tick
		dist := s.m.rayWorld(r.pos, dir, step, s.tick)
		hit := dist < step
		owner := s.byID(r.owner)
		for _, c := range s.clients {
			if c.id == r.owner || (s.teamMode() && owner != nil && c.team == owner.team) {
				continue // rockets fly past their owner and team-mates
			}
			mn, mx := playerBox(c.st.Pos)
			if t := rayBox(r.pos, dir, mn, mx, dist); t >= 0 {
				dist, hit = t, true
			}
		}
		if hit || r.age > RocketLife {
			s.explode(add(r.pos, dir, math.Max(dist-0.05, 0)), r.owner, r.mult)
			continue
		}
		r.pos = add(r.pos, dir, step)
		keep = append(keep, r)
	}
	s.rockets = keep
}

// appendWorld adds rockets and recent events to a snapshot.
func (s *Server) appendWorld(out []byte) []byte {
	// Keep a snapshot inside one network packet (about 1300 bytes) where possible:
	// bigger ones get split up on the way and are lost more often. Rockets and
	// the important events (frags, chat, alerts) always go; shots fill what is left,
	// newest first.
	budget := 1300 - len(out) - 80
	n := min(len(s.rockets), 60, max(8, budget/2/26))
	out = append(out, uint8(n))
	for _, r := range s.rockets[len(s.rockets)-n:] {
		out = binary.LittleEndian.AppendUint16(out, r.id)
		out = put3(put3(out, r.pos), r.vel)
	}
	budget -= n * 26
	ev := s.events
	if len(ev) > 60 {
		ev = ev[len(ev)-60:]
	}
	keep := make([]bool, len(ev))
	count := 0
	for i, e := range ev {
		if e.data[0] != EvShot {
			keep[i] = true
			budget -= len(e.data) + 4
			count++
		}
	}
	for i := len(ev) - 1; i >= 0 && count < 40; i-- {
		if !keep[i] && budget >= len(ev[i].data)+4 {
			keep[i] = true
			budget -= len(ev[i].data) + 4
			count++
		}
	}
	out = append(out, uint8(count))
	for i, e := range ev {
		if keep[i] {
			out = binary.LittleEndian.AppendUint32(out, e.id)
			out = append(out, e.data...)
		}
	}
	return out
}

// Pickups: {health given or ammo given, cap, seconds until it comes back}
// For power-ups the first number is how many seconds it lasts.
var itemRules = [7][3]int{
	{25, MaxHealth, 15}, // health
	{10, 25, 10},        // rockets
	{5, 15, 10},         // railgun slugs
	{20, 0, 60},         // overvolt
	{20, 0, 60},         // afterburner
	{20, 0, 60},         // ghost
	{15, 0, 60},         // burn-in
}

func (s *Server) stepItems() {
	for i := range s.itemBack {
		if s.itemBack[i] != 0 {
			if s.tick >= s.itemBack[i] {
				s.itemBack[i] = 0
			}
			continue
		}
		it := &s.m.Items[i]
		r := itemRules[it.Kind]
		for _, c := range s.clients {
			feet := c.st.Pos[1] - HalfH
			if math.Abs(c.st.Pos[0]-it.Pos[0]) > 0.9 || math.Abs(c.st.Pos[2]-it.Pos[2]) > 0.9 || feet < it.Pos[1]-1.0 || feet > it.Pos[1]+1.2 {
				continue
			}
			if it.Kind >= PowerFirst {
				s.givePower(c, it.Kind-PowerFirst, r[0])
			} else if it.Kind == 0 {
				if c.health >= r[1] {
					continue // full health leaves it for someone who needs it
				}
				c.health = min(c.health+r[0], r[1])
			} else {
				if c.ammo[it.Kind] >= r[1] {
					continue
				}
				c.ammo[it.Kind] = min(c.ammo[it.Kind]+r[0], r[1])
			}
			s.itemBack[i] = s.tick + uint32(r[2]*TickRate)
			break
		}
	}
}

func (s *Server) itemMask() []byte {
	mask := make([]byte, (len(s.itemBack)+7)/8)
	for i, back := range s.itemBack {
		if back == 0 {
			mask[i/8] |= 1 << (i % 8)
		}
	}
	return mask
}

// Terminals. A player stands at one and holds the use key for BreachTicks.
// Everyone is warned when a breach starts, so it can be stopped by fragging
// the intruder. A finished breach switches on the terminal's effect.
const (
	TermReady, TermBreaching, TermActive, TermCooling = 0, 1, 2, 3
	BreachTicks                                       = 4 * TickRate
	EffectTicks                                       = 20 * TickRate
	CoolTicks                                         = 40 * TickRate
	EffReveal, EffBlackout, EffLowGrav                = 0, 1, 2
)

type termState struct {
	state    uint8
	who      uint8
	progress int
	until    uint32
}

func (s *Server) atTerminal(c *Client, t *Terminal) bool {
	feet := c.st.Pos[1] - HalfH
	return c.view.Buttons&BtnUse != 0 && math.Hypot(c.st.Pos[0]-t.Pos[0], c.st.Pos[2]-t.Pos[2]) < 2.2 && math.Abs(feet-t.Pos[1]) < 1.5
}

func (s *Server) stepTerminals() {
	for i := range s.terms {
		ts, t := &s.terms[i], &s.m.Terms[i]
		switch ts.state {
		case TermActive:
			if s.tick >= ts.until {
				ts.state, ts.until = TermCooling, s.tick+CoolTicks
			}
		case TermCooling:
			if s.tick >= ts.until {
				ts.state = TermReady
			}
		case TermBreaching:
			c := s.byID(ts.who)
			if c == nil || !s.atTerminal(c, t) {
				ts.state, ts.progress = TermReady, 0 // walked off, let go, or got fragged
				continue
			}
			ts.progress++
			if ts.progress >= BreachTicks {
				ts.state, ts.progress, ts.until = TermActive, 0, s.tick+EffectTicks
				s.event([]byte{EvBreachDone, uint8(i), ts.who})
			}
		case TermReady:
			for _, c := range s.clients {
				if s.atTerminal(c, t) {
					ts.state, ts.who, ts.progress = TermBreaching, c.id, 1
					s.event([]byte{EvBreachStart, uint8(i), c.id})
					break
				}
			}
		}
	}
}

func (s *Server) lowGrav() bool {
	for i := range s.terms {
		if s.terms[i].state == TermActive && s.m.Terms[i].Effect == EffLowGrav {
			return true
		}
	}
	return false
}

func (s *Server) termBytes() []byte {
	out := []byte{uint8(len(s.terms))}
	for i := range s.terms {
		ts := &s.terms[i]
		out = append(out, ts.state, ts.who, uint8(ts.progress*255/BreachTicks))
	}
	return out
}

// The Pizza Box. Very rarely one appears at a spawn point. Whoever picks it up
// is announced to the whole arena, and after a short arming delay can open it,
// which frags every other player at once. Fragging the holder makes them drop it.
const (
	PizzaNone, PizzaGround, PizzaHeld = 0, 1, 2
	PizzaStayTicks                    = 45 * TickRate // how long it waits to be picked up
	PizzaArmTicks                     = 5 * TickRate  // delay before the holder can open it
	PizzaFrags                        = 3             // frags for opening it, however many it wipes out
)

type pizzaState struct {
	state uint8
	who   uint8
	pos   [3]float64 // where it lies (feet level)
	until uint32     // tick it vanishes if nobody takes it
	armAt uint32     // tick the holder may open it
}

func (s *Server) stepPizza() {
	pz := &s.pizza
	switch pz.state {
	case PizzaNone:
		// PizzaEvery is the average number of seconds between appearances (0 = never)
		if s.PizzaEvery > 0 && !s.pizzaSeen && len(s.clients) > 0 && rand.Float64() < 1/(s.PizzaEvery*TickRate) {
			sp := s.m.Spawns[rand.Intn(len(s.m.Spawns))]
			*pz = pizzaState{state: PizzaGround, pos: sp, until: s.tick + PizzaStayTicks}
			s.pizzaSeen = true // a rare event, not a second weapon: once a match at most
			s.event([]byte{EvPizzaSpawn})
		}
	case PizzaGround:
		if s.tick >= pz.until {
			pz.state = PizzaNone
			return
		}
		for _, c := range s.clients {
			feet := c.st.Pos[1] - HalfH
			if math.Abs(c.st.Pos[0]-pz.pos[0]) < 0.9 && math.Abs(c.st.Pos[2]-pz.pos[2]) < 0.9 && feet > pz.pos[1]-1.0 && feet < pz.pos[1]+1.2 {
				pz.state, pz.who, pz.armAt = PizzaHeld, c.id, s.tick+PizzaArmTicks
				s.event([]byte{EvPizzaTaken, c.id})
				break
			}
		}
	case PizzaHeld:
		if s.byID(pz.who) == nil {
			pz.state = PizzaNone // holder vanished without dropping it (should not happen)
		}
	}
}

// pizzaTime opens the box: everyone but the holder is fragged.
func (s *Server) pizzaTime(c *Client) {
	if s.pizza.state != PizzaHeld || s.pizza.who != c.id || s.tick < s.pizza.armAt {
		return
	}
	s.pizza.state = PizzaNone
	s.event([]byte{EvPizzaTime, c.id})
	// Everyone else dies, but it is worth a fixed few frags however full the server
	// is, so it makes a moment without deciding the match.
	before := 0
	for _, o := range s.clients {
		before += o.deaths
	}
	s.quietFrags = true
	for _, o := range s.clients {
		if o != c {
			s.damage(o, c, 9999, WPizza)
		}
	}
	s.quietFrags = false
	after := 0
	for _, o := range s.clients {
		after += o.deaths
	}
	bonus := min(PizzaFrags, after-before)
	c.frags += bonus
	if s.teamMode() && !s.ctf() && c.team > 0 {
		s.match.score[c.team-1] += bonus
	}
}

func (s *Server) pizzaBytes() []byte {
	pz := &s.pizza
	out := put3([]byte{pz.state, pz.who}, pz.pos)
	arm := 0
	if pz.state == PizzaHeld && pz.armAt > s.tick {
		arm = int(pz.armAt-s.tick+TickRate-1) / TickRate
	}
	return append(out, uint8(arm))
}

// The disco ball: another rare thing that turns up at a spawn point. Touch it
// and for a while every player in the arena is lit up in cycling colours, so
// nobody can hide. It hurts no one.
const (
	DiscoNone, DiscoGround, DiscoOn = 0, 1, 2
	DiscoStayTicks                  = 40 * TickRate
	DiscoPartyTicks                 = 15 * TickRate
)

type discoState struct {
	state uint8
	pos   [3]float64
	until uint32
}

func (s *Server) stepDisco() {
	d := &s.disco
	switch d.state {
	case DiscoNone:
		if s.DiscoEvery > 0 && len(s.clients) > 0 && rand.Float64() < 1/(s.DiscoEvery*TickRate) {
			*d = discoState{state: DiscoGround, pos: s.m.Spawns[rand.Intn(len(s.m.Spawns))], until: s.tick + DiscoStayTicks}
			s.event([]byte{EvDiscoSpawn})
		}
	case DiscoGround:
		if s.tick >= d.until {
			d.state = DiscoNone
			return
		}
		for _, c := range s.clients {
			if touching(c, d.pos) {
				d.state, d.until = DiscoOn, s.tick+DiscoPartyTicks
				s.event([]byte{EvDiscoStart, c.id})
				break
			}
		}
	case DiscoOn:
		if s.tick >= d.until {
			d.state = DiscoNone
		}
	}
}

func (s *Server) discoBytes() []byte {
	d := &s.disco
	left := 0
	if d.state != DiscoNone && d.until > s.tick {
		left = int(d.until-s.tick+TickRate-1) / TickRate
	}
	return append(put3([]byte{d.state}, d.pos), uint8(min(left, 255)))
}

// dropPizza: if c holds the Pizza Box, it falls to the floor where they are,
// for anyone to grab. Called when the holder dies, starts watching or leaves.
func (s *Server) dropPizza(c *Client) {
	if s.pizza.state != PizzaHeld || s.pizza.who != c.id {
		return
	}
	pos := c.st.Pos
	pos[1] -= HalfH
	if t := s.m.rayWorld(pos, [3]float64{0, -1, 0}, 60, s.tick); t < 60 {
		pos[1] -= t // down to the floor, so it never hangs out of reach in the air
	} else if len(s.m.Spawns) > 0 {
		pos = s.m.Spawns[rand.Intn(len(s.m.Spawns))] // over a pit: back to a spawn point
	}
	s.pizza = pizzaState{state: PizzaGround, pos: pos, until: s.tick + PizzaStayTicks}
	s.event([]byte{EvPizzaSpawn})
}
