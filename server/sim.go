package main

// Player movement and map geometry. The Godot client runs the same code
// (client/sim.gd) to predict its own movement, so any change here must be
// mirrored there. client/tools/parity_check.gd replays a recorded Go run in Godot to
// prove the two still agree (see the README).

import (
	"bufio"
	"fmt"
	"math"
	"strings"
)

const (
	TickRate   = 60
	Tick       = 1.0 / TickRate
	HalfW      = 0.4  // player half width (x and z)
	HalfH      = 0.9  // player half height
	Gravity    = 25.0 // m/s^2
	JumpVel    = 8.4
	MaxSpeed   = 10.0 // ground run speed
	Accel      = 10.0
	AirAccel   = 10.0
	AirWishCap = 0.95 // the Quake air-control cap that makes strafe-jumping work
	Friction   = 6.0
	StopSpeed  = 3.1
	MaxFall    = 50.0
	RampStep   = 0.6  // how far up a slope one tick may lift you; more than that is a wall
	RampStick  = 0.35 // running downhill, stay on the slope if it is this close below
	eps        = 1e-3 // 1 mm of give: positions travel as 32-bit floats and land a hair off

	BtnFwd   = 1
	BtnBack  = 2
	BtnLeft  = 4
	BtnRight = 8
	BtnJump  = 16
	BtnFire  = 32
	BtnUse   = 64

	MaxItems   = 64
	MaxTerms   = 8
	MaxMovers  = 16
	LowGravity = 9.0
	MaxCoord   = 4096   // maps must fit inside this many units of the origin
	MaxMapSize = 512000 // bytes of map text
)

type Box struct{ Min, Max [3]float64 }

type Pad struct {
	Box
	Vel [3]float64
}

// Ramp is a wedge filling its box below a slope. Dir is the way it rises:
// 0 +x, 1 -x, 2 +z, 3 -z.
type Ramp struct {
	Box
	Dir uint8
}

// Tele moves a player who touches its box to Dest (a feet position).
type Tele struct {
	Box
	Dest [3]float64
}

// Mover is a solid box that glides from its resting place to +Delta and back
// every Period ticks.
type Mover struct {
	Box
	Delta  [3]float64
	Period int
}

type Item struct {
	Kind uint8 // 0 health, 1 rockets, 2 railgun, 3+ power-ups (see power.go)
	Pos  [3]float64
}

// Terminal is a console a player can break into to trigger an arena effect.
type Terminal struct {
	Pos    [3]float64
	Effect uint8 // 0 reveal, 1 blackout, 2 lowgrav
}

type Map struct {
	Name     string
	Text     string
	Boxes    []Box
	Pads     []Pad
	Ramps    []Ramp
	Teles    []Tele
	Movers   []Mover
	Spawns   [][3]float64
	Items    []Item
	Terms    []Terminal
	Flags    [2][3]float64 // red and blue flag bases (capture the flag)
	HasFlags [2]bool
}

var (
	itemKinds   = map[string]uint8{"health": 0, "rockets": 1, "railgun": 2, "overvolt": 3, "afterburner": 4, "ghost": 5, "burnin": 6}
	termEffects = map[string]uint8{"reveal": 0, "blackout": 1, "lowgrav": 2}
	rampDirs    = map[string]uint8{"+x": 0, "-x": 1, "+z": 2, "-z": 3}
	teamNames   = map[string]int{"red": 0, "blue": 1}
)

type State struct {
	Pos, Vel [3]float64 // Pos is the centre of the player box
	Ground   bool
}

type Input struct {
	Seq      uint32
	Yaw      float64
	Pitch    float64
	Buttons  uint8
	Weapon   uint8
	ViewTick float64
	Speed    float64 // run-speed multiplier (the afterburner); 0 means normal
	Tick     uint32  // the tick the client predicted this input on (moving platforms); 0 = the server's own
}

func ParseMap(text string) (*Map, error) {
	if len(text) > MaxMapSize {
		return nil, fmt.Errorf("map is too large (%d bytes, the limit is %d)", len(text), MaxMapSize)
	}
	m := &Map{Name: "Unnamed", Text: text}
	sc := bufio.NewScanner(strings.NewReader(text))
	line := 0
	for sc.Scan() {
		line++
		s := strings.TrimSpace(sc.Text())
		if s == "" || strings.HasPrefix(s, "#") {
			continue
		}
		f := strings.Fields(s)
		// nums reads n numbers starting at field index from
		nums := func(from, n int) ([]float64, error) {
			if len(f)-from < n {
				return nil, fmt.Errorf("line %d: %s needs %d numbers", line, f[0], n)
			}
			out := make([]float64, n)
			for i := 0; i < n; i++ {
				if _, err := fmt.Sscanf(f[from+i], "%g", &out[i]); err != nil || math.IsNaN(out[i]) || math.Abs(out[i]) > MaxCoord {
					return nil, fmt.Errorf("line %d: bad number %q (must be between -%d and %d)", line, f[from+i], MaxCoord, MaxCoord)
				}
			}
			return out, nil
		}
		box := func(v []float64) Box {
			return Box{[3]float64{v[0], v[1], v[2]}, [3]float64{v[0] + v[3], v[1] + v[4], v[2] + v[5]}}
		}
		// sized reads a box (position then size) and insists every size is positive:
		// a zero or negative size would make a ramp divide by zero or a block that cannot be hit
		sized := func(n int) ([]float64, error) {
			v, err := nums(1, n)
			if err == nil && (v[3] <= 0 || v[4] <= 0 || v[5] <= 0) {
				err = fmt.Errorf("line %d: %s sizes must be greater than zero", line, f[0])
			}
			return v, err
		}
		word := func(i int, table map[string]uint8, what string) (uint8, error) {
			if len(f) <= i {
				return 0, fmt.Errorf("line %d: %s needs a %s", line, f[0], what)
			}
			v, ok := table[f[i]]
			if !ok {
				return 0, fmt.Errorf("line %d: unknown %s %q", line, what, f[i])
			}
			return v, nil
		}
		var v []float64
		var err error
		switch f[0] {
		case "name":
			m.Name = strings.TrimSpace(strings.TrimPrefix(s, "name"))
		case "box":
			if v, err = sized(6); err == nil {
				m.Boxes = append(m.Boxes, box(v))
			}
		case "pad":
			if v, err = sized(9); err == nil {
				m.Pads = append(m.Pads, Pad{box(v), [3]float64{v[6], v[7], v[8]}})
			}
		case "ramp":
			var dir uint8
			if v, err = sized(6); err == nil {
				if dir, err = word(7, rampDirs, "direction (+x, -x, +z or -z)"); err == nil {
					m.Ramps = append(m.Ramps, Ramp{box(v), dir})
				}
			}
		case "tele":
			if v, err = sized(9); err == nil {
				m.Teles = append(m.Teles, Tele{box(v), [3]float64{v[6], v[7], v[8]}})
			}
		case "mover":
			if v, err = sized(10); err == nil && len(m.Movers) < MaxMovers {
				period := int(math.Round(v[9] * TickRate))
				if period < 30 {
					err = fmt.Errorf("line %d: mover time must be at least half a second", line)
				} else {
					m.Movers = append(m.Movers, Mover{box(v), [3]float64{v[6], v[7], v[8]}, period})
				}
			}
		case "spawn":
			if v, err = nums(1, 3); err == nil {
				m.Spawns = append(m.Spawns, [3]float64{v[0], v[1], v[2]})
			}
		case "item":
			var kind uint8
			if kind, err = word(1, itemKinds, "item kind (health, rockets, railgun, overvolt, afterburner, ghost or burnin)"); err == nil {
				if v, err = nums(2, 3); err == nil && len(m.Items) < MaxItems {
					m.Items = append(m.Items, Item{kind, [3]float64{v[0], v[1], v[2]}})
				}
			}
		case "terminal":
			var eff uint8
			if v, err = nums(1, 3); err == nil {
				if eff, err = word(4, termEffects, "terminal effect (reveal, blackout or lowgrav)"); err == nil && len(m.Terms) < MaxTerms {
					m.Terms = append(m.Terms, Terminal{[3]float64{v[0], v[1], v[2]}, eff})
				}
			}
		case "board":
			// a scoreboard wall: board x y z facing [letter height]. Only the client draws it.
			if _, err = nums(1, 3); err == nil {
				if _, err = word(4, rampDirs, "facing (+x, -x, +z or -z)"); err == nil && len(f) > 5 {
					var h []float64
					if h, err = nums(5, 1); err == nil && (h[0] < 0.3 || h[0] > 20) {
						err = fmt.Errorf("line %d: board letter height must be between 0.3 and 20", line)
					}
				}
			}
		case "flag":
			if len(f) < 2 {
				err = fmt.Errorf("line %d: flag needs a team (red or blue)", line)
			} else if team, ok := teamNames[f[1]]; !ok {
				err = fmt.Errorf("line %d: flag team must be red or blue", line)
			} else if v, err = nums(2, 3); err == nil {
				m.Flags[team], m.HasFlags[team] = [3]float64{v[0], v[1], v[2]}, true
			}
		default:
			err = fmt.Errorf("line %d: unknown item %q", line, f[0])
		}
		if err != nil {
			return nil, err
		}
	}
	if len(m.Spawns) == 0 {
		return nil, fmt.Errorf("map has no spawn points")
	}
	return m, nil
}

var half = [3]float64{HalfW, HalfH, HalfW}

func overlaps(p *[3]float64, b *Box) bool {
	for a := 0; a < 3; a++ {
		if p[a]-half[a] >= b.Max[a]-eps || p[a]+half[a] <= b.Min[a]+eps {
			return false
		}
	}
	return true
}

// At returns where the mover's box is at a tick.
func (mv *Mover) At(tick uint32) Box {
	f := 0.5 - 0.5*math.Cos(2*math.Pi*float64(int(tick)%mv.Period)/float64(mv.Period))
	b := mv.Box
	for a := 0; a < 3; a++ {
		b.Min[a] += mv.Delta[a] * f
		b.Max[a] += mv.Delta[a] * f
	}
	return b
}

// height is the ramp surface under a player at p: the highest point the
// player's footprint reaches.
func (r *Ramp) height(p *[3]float64) float64 {
	a := 0
	if r.Dir >= 2 {
		a = 2
	}
	size := r.Max[a] - r.Min[a]
	var t float64
	if r.Dir%2 == 0 {
		t = (math.Min(math.Max(p[a]+HalfW, r.Min[a]), r.Max[a]) - r.Min[a]) / size
	} else {
		t = (r.Max[a] - math.Min(math.Max(p[a]-HalfW, r.Min[a]), r.Max[a])) / size
	}
	return r.Min[1] + t*(r.Max[1]-r.Min[1])
}

func (r *Ramp) over(p *[3]float64) bool {
	return p[0]+HalfW > r.Min[0]+eps && p[0]-HalfW < r.Max[0]-eps && p[2]+HalfW > r.Min[2]+eps && p[2]-HalfW < r.Max[2]-eps
}

// pushOut moves the player out of a box it is stuck in, by the shortest way.
func pushOut(s *State, b *Box) {
	if !overlaps(&s.Pos, b) {
		return
	}
	bestA, bestD := 0, math.Inf(1)
	for a := 0; a < 3; a++ {
		up := b.Max[a] - (s.Pos[a] - half[a])   // distance to leave on the + side
		down := (s.Pos[a] + half[a]) - b.Min[a] // and on the - side
		if up < math.Abs(bestD) {
			bestA, bestD = a, up
		}
		if down < math.Abs(bestD) {
			bestA, bestD = a, -down
		}
	}
	s.Pos[bestA] += bestD
	if s.Vel[bestA]*bestD < 0 {
		s.Vel[bestA] = 0
	}
	if bestA == 1 && bestD > 0 {
		s.Ground = true
	}
}

func accelerate(s *State, wx, wz, wishSpeed, accel, capSpeed float64) {
	cur := s.Vel[0]*wx + s.Vel[2]*wz
	add := math.Min(wishSpeed, capSpeed) - cur
	if add <= 0 {
		return
	}
	a := accel * wishSpeed * Tick
	if a > add {
		a = add
	}
	s.Vel[0] += a * wx
	s.Vel[2] += a * wz
}

// Step advances one player by one tick with moving platforms at rest.
func Step(s *State, in Input, m *Map, gravity float64) { StepAt(s, in, m, gravity, 0) }

// StepAt advances one player by one tick. tick says where the moving platforms are.
func StepAt(s *State, in Input, m *Map, gravity float64, tick uint32) {
	wasGround := s.Ground
	start := s.Pos

	// Moving platforms: ride the one we stand on, then get out of the way of any that moved into us.
	var movers [MaxMovers]Box
	for i := range m.Movers {
		prev := m.Movers[i].At(tick - 1)
		movers[i] = m.Movers[i].At(tick)
		feet := s.Pos[1] - HalfH
		if wasGround && math.Abs(feet-prev.Max[1]) < 0.02 &&
			s.Pos[0]+HalfW > prev.Min[0] && s.Pos[0]-HalfW < prev.Max[0] && s.Pos[2]+HalfW > prev.Min[2] && s.Pos[2]-HalfW < prev.Max[2] {
			for a := 0; a < 3; a++ {
				s.Pos[a] += movers[i].Min[a] - prev.Min[a]
			}
		}
	}
	for i := range m.Movers {
		pushOut(s, &movers[i])
	}
	for i := range m.Boxes {
		pushOut(s, &m.Boxes[i])
	}

	fwd, side := 0.0, 0.0
	if in.Buttons&BtnFwd != 0 {
		fwd += 1
	}
	if in.Buttons&BtnBack != 0 {
		fwd -= 1
	}
	if in.Buttons&BtnRight != 0 {
		side += 1
	}
	if in.Buttons&BtnLeft != 0 {
		side -= 1
	}
	sy, cy := math.Sin(in.Yaw), math.Cos(in.Yaw)
	wx := -sy*fwd + cy*side
	wz := -cy*fwd - sy*side
	wl := math.Sqrt(wx*wx + wz*wz)
	wish := 0.0
	if wl > 0 {
		wx /= wl
		wz /= wl
		wish = MaxSpeed
		if in.Speed > 0 {
			wish *= in.Speed
		}
	}

	if wasGround && in.Buttons&BtnJump == 0 {
		sp := math.Sqrt(s.Vel[0]*s.Vel[0] + s.Vel[2]*s.Vel[2])
		if sp > 0 {
			ctl := sp
			if ctl < StopSpeed {
				ctl = StopSpeed
			}
			ns := sp - ctl*Friction*Tick
			if ns < 0 {
				ns = 0
			}
			s.Vel[0] *= ns / sp
			s.Vel[2] *= ns / sp
		}
		accelerate(s, wx, wz, wish, Accel, wish)
	} else {
		if wasGround {
			s.Vel[1] = JumpVel // jumping skips friction, which is what allows bunny hopping
		}
		accelerate(s, wx, wz, wish, AirAccel, AirWishCap)
	}

	s.Vel[1] -= gravity * Tick
	if s.Vel[1] < -MaxFall {
		s.Vel[1] = -MaxFall
	}

	s.Ground = false
	for _, a := range [3]int{0, 2, 1} {
		d := s.Vel[a] * Tick
		if d == 0 {
			continue
		}
		s.Pos[a] += d
		for i := 0; i < len(m.Boxes)+len(m.Movers); i++ {
			var b *Box
			if i < len(m.Boxes) {
				b = &m.Boxes[i]
			} else {
				b = &movers[i-len(m.Boxes)]
			}
			if !overlaps(&s.Pos, b) {
				continue
			}
			if d > 0 {
				s.Pos[a] = b.Min[a] - half[a]
			} else {
				s.Pos[a] = b.Max[a] + half[a]
				if a == 1 {
					s.Ground = true
				}
			}
			s.Vel[a] = 0
		}
	}

	// Ramps: the slope lifts you as you walk up, holds you as you run down, and its tall sides are walls.
	for i := range m.Ramps {
		r := &m.Ramps[i]
		if !r.over(&s.Pos) || s.Pos[1]+HalfH <= r.Min[1]+eps {
			continue
		}
		h := r.height(&s.Pos)
		feet := s.Pos[1] - HalfH
		if feet >= h-eps {
			if wasGround && s.Vel[1] <= 0 && feet-h < RampStick {
				s.Pos[1], s.Vel[1], s.Ground = h+HalfH, 0, true
			}
			continue
		}
		wasAbove := r.over(&start) && start[1]-HalfH >= r.height(&start)-eps
		if h-feet <= RampStep || wasAbove {
			s.Pos[1] = h + HalfH
			if s.Vel[1] < 0 {
				s.Vel[1] = 0
			}
			s.Ground = true
		} else {
			s.Pos[0], s.Pos[2] = start[0], start[2]
			s.Vel[0], s.Vel[2] = 0, 0
		}
	}

	for i := range m.Pads {
		p := &m.Pads[i]
		if overlaps(&s.Pos, &p.Box) {
			s.Vel = p.Vel
			s.Ground = false
		}
	}
	for i := range m.Teles {
		t := &m.Teles[i]
		if overlaps(&s.Pos, &t.Box) {
			s.Pos = [3]float64{t.Dest[0], t.Dest[1] + HalfH + 0.01, t.Dest[2]}
			s.Ground = false
			break
		}
	}
}
