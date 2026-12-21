package main

// Power-ups: rare map pickups that last a short while. Each one plays with the
// vector-screen look:
//   overvolt     double damage (more voltage, brighter beam)
//   afterburner  faster running and air control, so you build speed (and glow) quicker
//   ghost        no glow and no trail while you move; firing still gives you away
//   burn-in      your trail burns white-hot and hurts enemies who cross it, like an
//                image burned into an old screen

import "math"

const (
	PowerFirst      = 3 // item kinds from here on are power-ups
	NumPowers       = 4
	POvervolt       = 0
	PAfterburner    = 1
	PGhost          = 2
	PBurnIn         = 3
	PowerDelayTicks = 30 * TickRate // after a match starts, before power-ups first appear

	OvervoltMult    = 2.0
	AfterburnerMult = 1.35
	WBurn           = 4 // weapon number for burn-in frags in KILL and HIT events
	EvPower         = 15

	BurnPoints   = 40           // trail points kept per player
	BurnEvery    = 4            // ticks between trail points
	BurnLife     = 2 * TickRate // how long a stretch of trail stays hot
	BurnRadius   = 0.75         // how close to the trail counts as touching it
	BurnDamage   = 15           // per touch
	BurnCooldown = TickRate / 2 // a victim is hurt at most this often
	BurnMinSpeed = 4.0          // the same speed at which clients start drawing a trail
)

type burnTrail struct {
	pos  [BurnPoints][3]float64
	tick [BurnPoints]uint32
	head int // where the next point goes
	n    int
}

func (s *Server) hasPower(c *Client, p int) bool { return s.tick < c.powers[p] }

func (s *Server) givePower(c *Client, p uint8, seconds int) {
	c.powers[p] = s.tick + uint32(seconds*TickRate)
	if p == PBurnIn {
		c.trail = burnTrail{}
	}
	s.event([]byte{EvPower, c.id, p})
}

func (s *Server) damageMult(c *Client) float64 {
	if s.hasPower(c, POvervolt) {
		return OvervoltMult
	}
	return 1
}

func (s *Server) speedOf(c *Client) float64 {
	if s.hasPower(c, PAfterburner) {
		return AfterburnerMult
	}
	return 1
}

func (s *Server) powerBits(c *Client) uint8 {
	var b uint8
	for p := 0; p < NumPowers; p++ {
		if s.hasPower(c, p) {
			b |= 1 << p
		}
	}
	return b
}

func (s *Server) powerSeconds(c *Client) []byte {
	out := make([]byte, NumPowers)
	for p := range out {
		if s.hasPower(c, p) {
			out[p] = uint8(min(255, int(c.powers[p]-s.tick+TickRate-1)/TickRate))
		}
	}
	return out
}

// distToSegment is how far p is from the line between a and b.
func distToSegment(p, a, b [3]float64) float64 {
	ab := [3]float64{b[0] - a[0], b[1] - a[1], b[2] - a[2]}
	ap := [3]float64{p[0] - a[0], p[1] - a[1], p[2] - a[2]}
	l := ab[0]*ab[0] + ab[1]*ab[1] + ab[2]*ab[2]
	t := 0.0
	if l > 1e-9 {
		t = math.Max(0, math.Min(1, (ap[0]*ab[0]+ap[1]*ab[1]+ap[2]*ab[2])/l))
	}
	return dist3(p, [3]float64{a[0] + ab[0]*t, a[1] + ab[1]*t, a[2] + ab[2]*t})
}

// stepBurn lays down burn-in trails and hurts anyone who runs through one.
func (s *Server) stepBurn() {
	for _, c := range s.clients {
		if !s.hasPower(c, PBurnIn) {
			continue
		}
		tr := &c.trail
		if s.tick%BurnEvery == 0 && math.Hypot(c.st.Vel[0], c.st.Vel[2]) >= BurnMinSpeed {
			tr.pos[tr.head], tr.tick[tr.head] = c.st.Pos, s.tick
			tr.head = (tr.head + 1) % BurnPoints
			tr.n = min(tr.n+1, BurnPoints)
		}
		for _, v := range s.clients {
			if v == c || s.tick < v.burnCool || (s.teamMode() && v.team == c.team) {
				continue
			}
			for k := 1; k < tr.n; k++ {
				i := (tr.head - k + BurnPoints) % BurnPoints     // newer point
				j := (tr.head - k - 1 + BurnPoints) % BurnPoints // the one before it
				if s.tick-tr.tick[j] > BurnLife {
					break
				}
				if tr.tick[i]-tr.tick[j] > BurnEvery*3 || dist3(tr.pos[i], tr.pos[j]) > 3 {
					continue // a gap: the owner stopped, or was teleported
				}
				// the newest stretch, right behind the owner, does not count: it would hit
				// anyone the owner merely brushes past
				if s.tick-tr.tick[i] < BurnEvery*2 {
					continue
				}
				if distToSegment(v.st.Pos, tr.pos[j], tr.pos[i]) < BurnRadius+HalfW {
					v.burnCool = s.tick + BurnCooldown
					s.damage(v, c, BurnDamage, WBurn)
					break
				}
			}
		}
	}
}
