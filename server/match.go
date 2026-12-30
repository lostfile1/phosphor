package main

// Matches, game modes, teams, capture the flag, and map rotation with a vote.

import (
	"encoding/binary"
	"log"
	"math"
	"path/filepath"
	"strings"
)

const (
	ModeFFA, ModeTDM, ModeCTF                       = 0, 1, 2
	PhasePlay, PhaseOver                            = 0, 1
	IntermissionTicks                               = 12 * TickRate
	FlagHome, FlagCarried, FlagDropped              = 0, 1, 2
	FlagTaken, FlagFell, FlagReturned, FlagCaptured = 0, 1, 2, 3
	FlagReturnTicks                                 = 20 * TickRate
	EvChat, EvFlag                                  = 10, 11
	EvDiscoSpawn, EvDiscoStart, EvTaunt             = 12, 13, 14
	MaxSpectators                                   = 8
	NoWinner                                        = 255
)

type matchState struct {
	Mode      uint8
	Phase     uint8
	FragLimit int
	CapLimit  int
	TimeLimit int // seconds, 0 = none
	start     uint32
	over      uint32 // tick the intermission ends
	score     [2]int // red, blue
	winner    uint8  // player id, or team (1 red, 2 blue) in team modes
	choices   []int  // maps on the ballot (indexes into Server.maps)
	votes     map[string]int
}

type flagState struct {
	state    uint8
	carrier  uint8
	pos      [3]float64
	returnAt uint32
}

func (s *Server) teamMode() bool { return s.match.Mode != ModeFFA }

// pickTeam puts a new player on the smaller team.
func (s *Server) pickTeam() uint8 {
	if !s.teamMode() {
		return 0
	}
	n := [3]int{}
	for _, c := range s.clients {
		n[c.team]++
	}
	if n[2] < n[1] {
		return 2
	}
	return 1
}

func (s *Server) resetFlags() {
	for t := 0; t < 2; t++ {
		s.flags[t] = flagState{pos: s.m.Flags[t]}
	}
}

// startMatch begins a fresh match on the current map.
func (s *Server) startMatch() {
	mt := &s.match
	if mt.Mode == ModeCTF && !(s.m.HasFlags[0] && s.m.HasFlags[1]) {
		log.Printf("map %q has no flag bases, so this match is team deathmatch", s.m.Name)
	}
	mt.Phase, mt.start, mt.score, mt.winner, mt.votes, mt.choices = PhasePlay, s.tick, [2]int{}, NoWinner, map[string]int{}, nil
	for i := range s.itemBack {
		s.itemBack[i] = 0
		if s.m.Items[i].Kind >= PowerFirst {
			s.itemBack[i] = s.tick + PowerDelayTicks // power-ups wait a little before they first appear
		}
	}
	s.terms = make([]termState, len(s.m.Terms))
	s.pizza, s.disco, s.rockets, s.pizzaSeen = pizzaState{}, discoState{}, nil, false
	s.resetFlags()
	for _, c := range s.clients {
		c.team = 0
	}
	for _, c := range s.clients {
		c.frags, c.deaths, c.queue, c.ack = 0, 0, nil, c.newest
		c.stats = matchStats{}
		c.team = s.pickTeam()
		s.spawn(c)
	}
	s.sendRoster()
	s.sendMatch()
}

func (s *Server) ctf() bool {
	return s.match.Mode == ModeCTF && s.m.HasFlags[0] && s.m.HasFlags[1]
}

func (s *Server) secondsLeft() int {
	mt := &s.match
	if mt.Phase == PhaseOver {
		return int(mt.over-s.tick) / TickRate
	}
	if mt.TimeLimit == 0 {
		return 0
	}
	return max(0, mt.TimeLimit-int(s.tick-mt.start)/TickRate)
}

func (s *Server) stepMatch() {
	mt := &s.match
	if mt.Phase == PhaseOver {
		if s.tick >= mt.over {
			s.nextMap()
		}
		return
	}
	if s.humans()+len(s.specs) == 0 {
		mt.start = s.tick // the clock only runs while someone is playing or watching
		return
	}
	// has anyone won?
	lead, leadScore, tied := uint8(NoWinner), math.MinInt, false
	limit := mt.FragLimit
	if s.teamMode() {
		if s.ctf() {
			limit = mt.CapLimit
		}
		lead, leadScore, tied = 1, mt.score[0], mt.score[0] == mt.score[1]
		if mt.score[1] > mt.score[0] {
			lead, leadScore = 2, mt.score[1]
		}
	} else {
		for _, c := range s.clients {
			if c.frags > leadScore {
				lead, leadScore, tied = c.id, c.frags, false
			} else if c.frags == leadScore {
				tied = true
			}
		}
	}
	timeUp := mt.TimeLimit > 0 && int(s.tick-mt.start) >= mt.TimeLimit*TickRate
	if (limit > 0 && leadScore >= limit) || timeUp {
		mt.winner = lead
		if tied {
			mt.winner = NoWinner // a draw
		}
		mt.Phase, mt.over = PhaseOver, s.tick+IntermissionTicks
		// ballot: the next few maps in the rotation
		mt.choices, mt.votes = nil, map[string]int{}
		for i := 1; i <= len(s.maps) && len(mt.choices) < 4; i++ {
			mt.choices = append(mt.choices, (s.mapIdx+i)%len(s.maps))
		}
		s.sendMatch()
	}
}

func (s *Server) vote(key string, choice int) {
	if s.match.Phase == PhaseOver && choice >= 0 && choice < len(s.match.choices) {
		s.match.votes[key] = choice
		s.sendMatch()
	}
}

func (s *Server) tally() []int {
	n := make([]int, len(s.match.choices))
	for _, v := range s.match.votes {
		if v < len(n) {
			n[v]++
		}
	}
	return n
}

// nextMap loads the map that won the vote (or the next in rotation) and starts a match.
func (s *Server) nextMap() {
	best := 0
	for i, n := range s.tally() {
		if n > s.tally()[best] {
			best = i
		}
	}
	if len(s.match.choices) > 0 {
		s.changeMap(s.match.choices[best])
	}
	s.startMatch()
}

func (s *Server) changeMap(idx int) bool {
	m, err := loadMap(s.maps[idx])
	if err != nil {
		log.Printf("cannot load %s: %v (staying on this map)", s.maps[idx], err)
		return false
	}
	s.mapIdx = idx
	s.useMap(m)
	log.Printf("map is now %q", m.Name)
	return true
}

// mapLabel: a map's short name for votes and commands: the file name, or for a
// share code, the map's own name.
func mapLabel(path string) string {
	if strings.HasPrefix(path, MapCodePrefix) {
		if text, err := DecodeMapCode(path); err == nil {
			if m, err := ParseMap(text); err == nil && m.Name != "" {
				return strings.ToLower(strings.ReplaceAll(m.Name, " ", "-"))
			}
		}
		return "shared-map"
	}
	return strings.TrimSuffix(filepath.Base(path), ".map")
}

func (s *Server) sendMatch() {
	mt := &s.match
	out := []byte{SMatch, mt.Mode, mt.Phase}
	if mt.Mode == ModeCTF && !s.ctf() {
		out[1] = ModeTDM
	}
	out = binary.LittleEndian.AppendUint16(out, uint16(s.secondsLeft()))
	out = binary.LittleEndian.AppendUint16(out, uint16(mt.FragLimit))
	out = append(out, uint8(mt.CapLimit))
	out = binary.LittleEndian.AppendUint16(out, uint16(int16(mt.score[0])))
	out = binary.LittleEndian.AppendUint16(out, uint16(int16(mt.score[1])))
	out = append(out, mt.winner, uint8(len(mt.choices)))
	votes := s.tally()
	for i, idx := range mt.choices {
		name := cleanText([]byte(mapLabel(s.maps[idx])), 30, "")
		out = append(out, uint8(votes[i]), uint8(len(name)))
		out = append(out, name...)
	}
	for _, c := range s.everyone() {
		s.send(c, out)
	}
}

// ---------------------------------------------------------------- capture the flag

func (s *Server) flagEvent(team int, what, player uint8) {
	s.event([]byte{EvFlag, uint8(team), what, player})
}

func touching(c *Client, p [3]float64) bool {
	feet := c.st.Pos[1] - HalfH
	return math.Abs(c.st.Pos[0]-p[0]) < 1.0 && math.Abs(c.st.Pos[2]-p[2]) < 1.0 && feet > p[1]-1.2 && feet < p[1]+1.5
}

// dropFlag makes a player let go of any flag they carry (they died or left).
func (s *Server) dropFlag(c *Client) {
	for t := range s.flags {
		f := &s.flags[t]
		if f.state == FlagCarried && f.carrier == c.id {
			f.state, f.returnAt = FlagDropped, s.tick+FlagReturnTicks
			f.pos = [3]float64{c.st.Pos[0], c.st.Pos[1] - HalfH, c.st.Pos[2]}
			if f.pos[1] < -5 {
				f.state, f.pos = FlagHome, s.m.Flags[t] // fell out of the world
			}
			s.flagEvent(t, FlagFell, c.id)
		}
	}
}

func (s *Server) stepFlags() {
	if !s.ctf() {
		return
	}
	for t := range s.flags {
		f := &s.flags[t]
		own := uint8(t + 1)
		switch f.state {
		case FlagCarried:
			c := s.byID(f.carrier)
			if c == nil || c.team < 1 || c.team > 2 {
				f.state, f.returnAt = FlagDropped, s.tick+FlagReturnTicks
				continue
			}
			f.pos = [3]float64{c.st.Pos[0], c.st.Pos[1] - HalfH, c.st.Pos[2]}
			// bring it to your own base, with your own flag at home, to score
			mine := int(c.team) - 1
			if s.flags[mine].state == FlagHome && touching(c, s.m.Flags[mine]) {
				s.match.score[mine]++
				f.state, f.pos = FlagHome, s.m.Flags[t]
				s.flagEvent(t, FlagCaptured, c.id)
			}
		case FlagDropped:
			if s.tick >= f.returnAt {
				f.state, f.pos = FlagHome, s.m.Flags[t]
				s.flagEvent(t, FlagReturned, NoWinner)
				continue
			}
			fallthrough
		case FlagHome:
			for _, c := range s.clients {
				if c.team < 1 || c.team > 2 || !touching(c, f.pos) {
					continue // only red and blue players touch flags
				}
				if c.team != own {
					f.state, f.carrier = FlagCarried, c.id
					s.flagEvent(t, FlagTaken, c.id)
					break
				} else if f.state == FlagDropped {
					f.state, f.pos = FlagHome, s.m.Flags[t]
					s.flagEvent(t, FlagReturned, c.id)
					break
				}
			}
		}
	}
}

func (s *Server) flagBytes() []byte {
	out := make([]byte, 0, 28)
	for t := range s.flags {
		out = put3(append(out, s.flags[t].state, s.flags[t].carrier), s.flags[t].pos)
	}
	return out
}
