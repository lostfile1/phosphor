package main

// Match stats: what each player did this match, shown on the end screen.

import (
	"encoding/binary"
	"math"
)

const SStats = 10

type matchStats struct {
	shots, hits [3]uint32 // by weapon: blaster, rockets, railgun
	damage      int
	topSpeed    float64 // fastest along the ground, m/s
	distance    float64 // metres travelled
	spree       int     // frags since last death
	bestSpree   int
	fragsOn     map[uint8]int // victim -> times this player fragged them
	deathsBy    map[uint8]int // attacker -> times they fragged this player
}

func (m *matchStats) fragged(victim uint8) {
	if m.fragsOn == nil {
		m.fragsOn = map[uint8]int{}
	}
	m.fragsOn[victim]++
	m.spree++
	m.bestSpree = max(m.bestSpree, m.spree)
}

func (m *matchStats) diedTo(attacker uint8) {
	if m.deathsBy == nil {
		m.deathsBy = map[uint8]int{}
	}
	m.deathsBy[attacker]++
}

// moved records speed and distance for one step (teleports and respawns are not travel).
func (m *matchStats) moved(before [3]float64, st *State) {
	d := math.Sqrt(sq(st.Pos[0]-before[0]) + sq(st.Pos[1]-before[1]) + sq(st.Pos[2]-before[2]))
	if d < 3 {
		m.distance += d
	}
	m.topSpeed = math.Max(m.topSpeed, math.Hypot(st.Vel[0], st.Vel[2]))
}

// most returns the id with the highest count (lowest id on a tie), or 255 for none.
func most(counts map[uint8]int) (uint8, int) {
	best, n := uint8(255), 0
	for id, c := range counts {
		if c > n || c == n && id < best {
			best, n = id, c
		}
	}
	return best, n
}

// sendStats: STATS, count u8, then per player: id u8, shots u16 x3, hits u16 x3,
// damage u16, top speed u8 (m/s), best spree u8, distance u16 (m), nemesis id u8
// (who fragged them most; 255 none) + count u8, favourite target id u8 + count u8.
func (s *Server) sendStats() {
	players := make([]*Client, 0, len(s.clients))
	for _, c := range s.clients {
		players = append(players, c)
	}
	out := []byte{SStats, uint8(len(players))}
	for _, c := range players {
		st := &c.stats
		out = append(out, c.id)
		for w := 0; w < 3; w++ {
			out = binary.LittleEndian.AppendUint16(out, uint16(min(st.shots[w], 65535)))
		}
		for w := 0; w < 3; w++ {
			out = binary.LittleEndian.AppendUint16(out, uint16(min(st.hits[w], 65535)))
		}
		out = binary.LittleEndian.AppendUint16(out, uint16(min(st.damage, 65535)))
		out = append(out, uint8(math.Min(st.topSpeed, 255)), uint8(min(st.bestSpree, 255)))
		out = binary.LittleEndian.AppendUint16(out, uint16(math.Min(st.distance, 65535)))
		nem, nc := most(st.deathsBy)
		fav, fc := most(st.fragsOn)
		out = append(out, nem, uint8(min(nc, 255)), fav, uint8(min(fc, 255)))
	}
	for _, c := range s.everyone() {
		s.send(c, out)
	}
}
