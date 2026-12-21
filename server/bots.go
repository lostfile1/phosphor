package main

// Bots. They run on the server as ordinary players whose input comes from
// botThink instead of the network. They roam between pickups and spawn points,
// chase and strafe around enemies they can see, hop over low obstacles, pick a
// weapon by range, and in capture the flag go for the enemy flag and bring it home.

import (
	"fmt"
	"math"
	"math/rand"
	"time"
)

type botState struct {
	goal        [3]float64
	goalUntil   uint32
	yaw, pitch  float64
	strafe      float64
	strafeUntil uint32
	detour      float64 // radians added to the direction of travel while getting round something
	detourUntil uint32
	lastPos     [3]float64
	checkAt     uint32
	hasTarget   bool
	target      uint8
	seenAt      uint32
	aimErr      [2]float64
	errUntil    uint32
	seq         uint32
}

var botNames = []string{"ZAX", "VEC", "NULL", "GLITCH", "PIXEL", "RASTER", "QUARK", "SPRITE", "BLIP", "VOXEL", "DIODE", "SCAN", "FLUX", "NOVA", "OHM", "BYTE"}

func (s *Server) botCount() int { return len(s.clients) - s.humans() }

// manageBots keeps the server filled to s.Bots players, one change a second.
func (s *Server) manageBots() {
	want := min(max(0, s.Bots-s.humans()), s.max-s.humans())
	have := s.botCount()
	if have > want {
		s.removeBot()
	} else if have < want {
		if id, ok := s.freeID(); ok {
			s.botSeq++
			name := botNames[(s.botSeq-1)%len(botNames)] + "#bot"
			c := &Client{id: id, name: name, heard: time.Now(), bot: &botState{strafe: 1}}
			s.join(fmt.Sprintf("bot:%d", s.botSeq), c)
		}
	}
}

func (s *Server) removeBot() bool {
	for key, c := range s.clients {
		if c.bot != nil {
			s.drop(key, "left")
			return true
		}
	}
	return false
}

func dist3(a, b [3]float64) float64 {
	return math.Sqrt(sq(a[0]-b[0]) + sq(a[1]-b[1]) + sq(a[2]-b[2]))
}

// sees reports whether nothing solid lies between eye and a point.
func (s *Server) sees(eye, p [3]float64) bool {
	d := [3]float64{p[0] - eye[0], p[1] - eye[1], p[2] - eye[2]}
	l := math.Sqrt(sq(d[0]) + sq(d[1]) + sq(d[2]))
	if l < 0.01 {
		return true
	}
	return s.m.rayWorld(eye, [3]float64{d[0] / l, d[1] / l, d[2] / l}, l, s.tick) >= l-0.01
}

func angleDiff(to, from float64) float64 {
	return math.Remainder(to-from, 2*math.Pi)
}

func (s *Server) roamGoal() [3]float64 {
	for i, it := range s.m.Items { // a power-up that is there right now is worth going for
		if it.Kind >= PowerFirst && s.itemBack[i] == 0 && rand.Intn(2) == 0 {
			return it.Pos
		}
	}
	if n := len(s.m.Items); n > 0 && rand.Intn(3) > 0 {
		return s.m.Items[rand.Intn(n)].Pos
	}
	return s.m.Spawns[rand.Intn(len(s.m.Spawns))]
}

func (s *Server) botThink(c *Client) Input {
	b := c.bot
	skill := float64(s.BotSkill)
	pos := c.st.Pos
	eye := pos
	eye[1] += EyeHeight

	// nearest enemy in sight
	var tgt *Client
	near := 60.0
	for _, o := range s.clients {
		if o == c || (s.teamMode() && o.team == c.team) {
			continue
		}
		sight := near
		if s.hasPower(o, PGhost) && s.tick-o.lastShot > TickRate {
			sight = math.Min(near, 9) // a ghost who has not fired lately is only noticed up close
		}
		if d := dist3(o.st.Pos, pos); d < sight && s.sees(eye, o.st.Pos) {
			near, tgt = d, o
		}
	}
	if tgt == nil {
		b.hasTarget = false
	} else if !b.hasTarget || b.target != tgt.id {
		b.hasTarget, b.target, b.seenAt = true, tgt.id, s.tick
	}

	// where to go
	chase := false
	switch {
	case s.ctf() && c.team > 0:
		mine, theirs := int(c.team)-1, 2-int(c.team)
		switch {
		case s.flags[theirs].state == FlagCarried && s.flags[theirs].carrier == c.id:
			b.goal = s.m.Flags[mine] // carrying: run it home
		case s.flags[mine].state == FlagDropped:
			b.goal = s.flags[mine].pos // get our flag back
		case s.flags[mine].state == FlagCarried && c.id%2 == 0:
			b.goal = s.flags[mine].pos // half the team hunts whoever took our flag
		case c.id%3 == 0 && s.flags[mine].state == FlagHome && tgt == nil:
			// one in three guards the base, pacing around the flag
			if s.tick >= b.goalUntil || dist3(pos, b.goal) < 1.5 {
				home := s.m.Flags[mine]
				b.goal = [3]float64{home[0] + rand.Float64()*10 - 5, home[1], home[2] + rand.Float64()*10 - 5}
				b.goalUntil = s.tick + 4*TickRate
			}
		default:
			b.goal = s.flags[theirs].pos
		}
	case c.health < 45 && s.nearestHealth(pos, &b.goal):
	case (tgt == nil || near > 15) && s.nearestPower(pos, &b.goal, 40):
	case tgt != nil:
		b.goal, chase = tgt.st.Pos, true
	default:
		if s.tick >= b.goalUntil || dist3(pos, b.goal) < 1.5 {
			b.goal, b.goalUntil = s.roamGoal(), s.tick+8*TickRate
		}
	}
	mx, mz := b.goal[0]-pos[0], b.goal[2]-pos[2]
	if l := math.Hypot(mx, mz); l > 0.01 {
		mx, mz = mx/l, mz/l
	}
	if s.tick >= b.strafeUntil {
		b.strafe, b.strafeUntil = -b.strafe, s.tick+uint32(30+rand.Intn(45))
	}
	if chase && near < 7 { // close enough: circle instead of charging in
		mx, mz = -mz*b.strafe, mx*b.strafe
	} else if tgt != nil { // weave while closing in
		mx, mz = mx-mz*b.strafe*0.5, mz+mx*b.strafe*0.5
	}
	if s.tick < b.detourUntil {
		sn, cs := math.Sin(b.detour), math.Cos(b.detour)
		mx, mz = mx*cs-mz*sn, mx*sn+mz*cs
	}
	if l := math.Hypot(mx, mz); l > 0.01 {
		mx, mz = mx/l, mz/l
	}

	// feel ahead: hop low things, go round tall ones
	jump := false
	ahead := [3]float64{mx, 0, mz}
	low := s.m.rayWorld([3]float64{pos[0], pos[1] - 0.5, pos[2]}, ahead, 1.3, s.tick) < 1.3
	high := s.m.rayWorld([3]float64{pos[0], pos[1] + 0.6, pos[2]}, ahead, 1.3, s.tick) < 1.3
	if low && !high {
		jump = true
	} else if high && s.tick >= b.detourUntil {
		b.detour = math.Pi / 2
		if rand.Intn(2) == 0 {
			b.detour = -b.detour
		}
		b.detourUntil = s.tick + 35
	}
	if s.tick >= b.checkAt { // not getting anywhere? try something else
		if dist3(pos, b.lastPos) < 0.6 {
			b.detour, b.detourUntil = (rand.Float64()-0.5)*4, s.tick+50
			b.goalUntil, jump = 0, true
		}
		b.lastPos, b.checkAt = pos, s.tick+45
	}

	// weapon by range
	weapon := uint8(WBlaster)
	if tgt != nil {
		if c.ammo[WRail] > 0 && near > 10 {
			weapon = WRail
		} else if c.ammo[WRocket] > 0 && near > 3.5 {
			weapon = WRocket
		}
	}

	// aim: turn towards the target (or the way we are going) at a limited rate, with some wobble
	wantYaw, wantPitch := math.Atan2(-mx, -mz), 0.0
	fire := false
	if tgt != nil {
		aim := tgt.st.Pos
		if weapon == WRocket { // rockets: at the feet, a little ahead of where they are running
			lead := near / RocketSpeed * 0.8
			aim = [3]float64{aim[0] + tgt.st.Vel[0]*lead, aim[1] - 0.7, aim[2] + tgt.st.Vel[2]*lead}
		}
		dx, dy, dz := aim[0]-eye[0], aim[1]-eye[1], aim[2]-eye[2]
		wantYaw, wantPitch = math.Atan2(-dx, -dz), math.Atan2(dy, math.Hypot(dx, dz))
		if s.tick >= b.errUntil {
			sigma := 0.17 - 0.032*skill
			b.aimErr, b.errUntil = [2]float64{rand.NormFloat64() * sigma, rand.NormFloat64() * sigma * 0.5}, s.tick+24
		}
		off := math.Abs(angleDiff(wantYaw, b.yaw)) + math.Abs(wantPitch-b.pitch)
		limit := 0.14
		if weapon == WRail {
			limit = 0.06
		}
		react := uint32(42 - 6*s.BotSkill)
		fire = off < limit && s.tick-b.seenAt > react
		wantYaw += b.aimErr[0]
		wantPitch += b.aimErr[1]
		if rand.Float64() < 0.004*skill && c.st.Ground {
			jump = true
		}
	} else if c.st.Ground && math.Hypot(c.st.Vel[0], c.st.Vel[2]) > 9 && rand.Float64() < 0.03 {
		jump = true // hop along like the players do
	}
	turn := (2 + 1.7*skill) / TickRate
	b.yaw += math.Max(-turn, math.Min(turn, angleDiff(wantYaw, b.yaw)))
	b.pitch += math.Max(-turn, math.Min(turn, wantPitch-b.pitch))
	b.pitch = math.Max(-1.5, math.Min(1.5, b.pitch))

	if s.pizza.state == PizzaHeld && s.pizza.who == c.id {
		weapon, fire = WPizza, true
	}

	// turn the direction of travel into movement keys relative to where we face
	sn, cs := math.Sin(b.yaw), math.Cos(b.yaw)
	f, r := -sn*mx-cs*mz, cs*mx-sn*mz
	var btn uint8
	if f > 0.3 {
		btn |= BtnFwd
	} else if f < -0.3 {
		btn |= BtnBack
	}
	if r > 0.3 {
		btn |= BtnRight
	} else if r < -0.3 {
		btn |= BtnLeft
	}
	if jump {
		btn |= BtnJump
	}
	if fire {
		btn |= BtnFire
	}
	b.seq++
	return Input{Seq: b.seq, Yaw: b.yaw, Pitch: b.pitch, Buttons: btn, Weapon: weapon, ViewTick: float64(s.tick)}
}

func (s *Server) nearestHealth(pos [3]float64, goal *[3]float64) bool {
	best := 1e9
	for i, it := range s.m.Items {
		if it.Kind == 0 && s.itemBack[i] == 0 {
			if d := dist3(pos, it.Pos); d < best {
				best, *goal = d, it.Pos
			}
		}
	}
	return best < 1e9
}

// nearestPower points goal at a power-up that is there right now, within reach.
func (s *Server) nearestPower(pos [3]float64, goal *[3]float64, reach float64) bool {
	best := reach
	found := false
	for i, it := range s.m.Items {
		if it.Kind >= PowerFirst && s.itemBack[i] == 0 {
			if d := dist3(pos, it.Pos); d < best {
				best, *goal, found = d, it.Pos, true
			}
		}
	}
	return found
}
