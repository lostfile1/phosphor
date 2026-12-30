package main

// Phosphor game server. No dependencies outside the Go standard library.
//
//   go run . -port 27960 -map maps/arena.map
//
// Wire protocol (UDP, little-endian):
//   client -> server
//     1 HELLO   proto u8, nameLen u8, name, keyLen u16, public key PEM   (see auth.go)
//     2 MAPREQ  chunk u16
//     3 INPUT   count u8, count x {seq u32, yaw f32, pitch f32, buttons u8, weapon u8,
//               viewTick u32, viewFrac u8}   (viewTick: the server tick the player
//               was seeing other players at, used to judge hits fairly)
//     4 BYE
//     5 AUTH    sigLen u16, signature of the challenge, nameLen u8, name, keyLen u16, public key PEM
//     6 VOTE    map choice u8 (during the intermission)
//     7 CHAT    len u8, text
//     8 TAUNT   line u8
//     9 SPEC    1 to watch as a spectator, 0 to join the game
//   server -> client
//     1 WELCOME id u8, chunks u16, mapLen u32, mapSerial u8
//     2 MAPCHUNK chunk u16, data
//     3 SNAP    tick u32, ack u32, mapSerial u8, your rockets u8, your rail slugs u8,
//               seconds left on each of your power-ups 4 x u8,
//               maskLen u8, item mask (bit set = item is there to pick up),
//               terminals u8, each {state u8 (0 ready, 1 being breached, 2 active,
//                                   3 cooling down), who u8, progress u8},
//               pizza box: state u8 (0 none, 1 lying there, 2 held), who u8,
//                          pos 3xf32, seconds until armed u8
//               flags: 2 x {state u8 (0 home, 1 carried, 2 dropped), carrier u8, pos 3xf32}
//               disco ball: state u8 (0 none, 1 lying there, 2 party on), pos 3xf32, seconds left u8
//               n u8, n x {id u8, pos 3xf32, vel 3xf32, yaw f32, pitch f32, flags u8,
//                          health u8, weapon u8, frags i16, power-ups u8 (bit per power)}
//               rockets u8, each {id u16, pos 3xf32, vel 3xf32}
//               events u8, each {id u32, type u8, ...}:
//                 1 SHOT shooter u8, weapon u8, from 3xf32, to 3xf32
//                 2 BOOM pos 3xf32
//                 3 KILL killer u8, victim u8, weapon u8
//                 4 HIT  attacker u8, victim u8, damage u8
//                 5 BREACH_START terminal u8, player u8
//                 6 BREACH_DONE  terminal u8, player u8
//                 7 PIZZA_SPAWN, 8 PIZZA_TAKEN player u8, 9 PIZZA_TIME player u8
//                 10 CHAT from u8 (255 = server), len u8, text
//                 11 FLAG team u8, what u8 (0 taken, 1 dropped, 2 returned, 3 captured), player u8
//                 12 DISCO_SPAWN, 13 DISCO_START player u8, 14 TAUNT player u8, line u8
//                 15 POWER player u8, power u8 (0 overvolt, 1 afterburner, 2 ghost, 3 burn-in)
//     4 ROSTER  n u8, n x {id u8, team u8 (0 none, 1 red, 2 blue, 3 spectator), frags i16, deaths u16, ping u16, nameLen u8, name}
//     5 FULL
//     6 CHALLENGE 32 bytes to sign
//     7 DENIED  reason u8 (1 wrong version, 2 bad key, 3 bad signature, 4 banned, 5 kicked)
//     8 MATCH   mode u8, phase u8, seconds left u16, frag limit u16, capture limit u8,
//               red score i16, blue score i16, winner u8, n u8, n x {votes u8, nameLen u8, map name}

import (
	"bufio"
	crand "crypto/rand"
	"encoding/binary"
	"flag"
	"fmt"
	"log"
	"math"
	"math/rand"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
)

const (
	Proto     = 11
	ChunkSize = 1000
	Timeout   = 6 * time.Second

	CHello, CMapReq, CInput, CBye, CAuth, CVote, CChat, CTaunt, CSpec                = 1, 2, 3, 4, 5, 6, 7, 8, 9
	SWelcome, SMapChunk, SSnap, SRoster, SFull, SChallenge, SDenied, SMatch, SNotice = 1, 2, 3, 4, 5, 6, 7, 8, 9

	// one input in an INPUT packet: seq u32, yaw f32, pitch f32, buttons u8, weapon u8,
	// view tick u32 + 1/256ths u8, predicted tick as an offset from the view tick i8
	InputSize = 20
)

type Client struct {
	id     uint8
	addr   *net.UDPAddr
	name   string
	st     State
	queue  []Input
	newest uint32 // highest input seq received
	ack    uint32 // last input seq simulated
	credit int    // inputs this client may still run (stops speed hacks)
	view   Input
	heard  time.Time

	health, frags, deaths, cool int
	ammo                        [3]int            // by weapon; the blaster needs none
	powers                      [NumPowers]uint32 // tick each power-up runs out
	stats                       matchStats
	lastShot                    uint32
	burnCool                    uint32 // tick this player can next be hurt by a burn-in trail
	trail                       burnTrail
	fp                          string // key fingerprint
	weapon                      uint8
	team                        uint8 // 0 none, 1 red, 2 blue
	ping                        float64
	lastChat                    uint32
	floodStart, floodCount      uint32 // chat lines in the current flood window
	mutedUntil, mutedTold       uint32
	active                      uint32 // last tick this player moved, looked around or fired
	lastTaunt                   uint32
	bot                         *botState
	hist                        [HistLen][3]float64 // past positions, for lag compensation
	histTick                    [HistLen]uint32
}

type packet struct {
	addr *net.UDPAddr
	data []byte
}

type Server struct {
	conn    *net.UDPConn
	m       *Map
	clients map[string]*Client
	specs   map[string]*Client // spectators: connected and watching, but not in the game
	max     int
	tick    uint32

	rockets    []*Rocket
	nextRocket uint16
	events     []Event
	nextEvent  uint32

	itemBack []uint32 // per map item: tick it comes back, 0 while it is there
	secret   [32]byte // for login challenges, new on every start
	terms    []termState
	pizza    pizzaState
	disco    discoState

	PizzaEvery float64 // average seconds between Pizza Box appearances, 0 = never
	DiscoEvery float64 // the same for the disco ball
	pizzaSeen  bool    // the Pizza Box appears at most once a match
	quietFrags bool    // set while the Pizza Box goes off: its frags are counted separately

	match     matchState
	flags     [2]flagState
	mapSerial uint8
	maps      []string // rotation: paths of map files
	mapIdx    int

	Bots     int // fill the server with bots up to this many players
	BotSkill int // 1 (easy) to 5 (hard)
	botSeq   int

	Name string

	ExitWhenEmpty int    // seconds with no people before the server shuts itself down; 0 = never
	Password      string // needed to join; empty = open to all
	MOTD          string // shown to each player as they join
	closed        bool
	AFK           int  // seconds a player may stand idle before being moved to spectating; 0 = never
	LocalAdmins   bool // players on this computer may use /commands (Play Offline)
	emptySince    time.Time
	master        *net.UDPAddr
	bans          map[string]string // fingerprint -> name
	admins        []string          // fingerprints (or their first 8+ characters)
	banLog        string
}

func NewServer(port int, m *Map, max int) (*Server, error) { return NewServerAt("", port, m, max) }

// NewServerAt listens on one address only ("" for all; "127.0.0.1" keeps the
// server private to this computer, as Play Offline does).
func NewServerAt(bind string, port int, m *Map, max int) (*Server, error) {
	addr := &net.UDPAddr{Port: port}
	if bind != "" {
		if addr.IP = net.ParseIP(bind); addr.IP == nil {
			return nil, fmt.Errorf("bad -bind address %q", bind)
		}
	}
	conn, err := net.ListenUDP("udp", addr)
	if err != nil {
		return nil, err
	}
	s := &Server{conn: conn, clients: map[string]*Client{}, specs: map[string]*Client{}, max: min(max2(max, 1), 250),
		bans: map[string]string{}, BotSkill: 3, Name: "Phosphor server"}
	s.match.FragLimit, s.match.CapLimit = 20, 5
	crand.Read(s.secret[:])
	s.useMap(m)
	return s, nil
}

// useMap switches to a map and clears everything that belonged to the old one.
func (s *Server) useMap(m *Map) {
	s.m = m
	s.itemBack = make([]uint32, len(m.Items))
	s.terms = make([]termState, len(m.Terms))
	s.pizza, s.disco = pizzaState{}, discoState{}
	s.rockets = nil
	s.mapSerial++
	s.resetFlags()
	for _, c := range s.clients {
		c.queue, c.ack = nil, c.newest // dropped inputs count as done, so late copies never run
		s.spawn(c)
	}
}

func (s *Server) spawn(c *Client) {
	sp := s.m.Spawns[rand.Intn(len(s.m.Spawns))]
	c.st = State{Pos: [3]float64{sp[0], sp[1] + HalfH + 0.01, sp[2]}}
	c.health = MaxHealth
	c.ammo = [3]int{}
	c.powers = [NumPowers]uint32{}
	c.trail = burnTrail{}
}

func (s *Server) freeID() (uint8, bool) {
	used := map[uint8]bool{}
	for _, c := range s.clients {
		used[c.id] = true
	}
	for _, c := range s.specs {
		used[c.id] = true
	}
	for i := 0; i < 250; i++ {
		if !used[uint8(i)] {
			return uint8(i), true
		}
	}
	return 0, false
}

func cleanText(b []byte, max int, strip string) string {
	out := make([]byte, 0, max)
	for _, ch := range b {
		if ch >= 32 && ch < 127 && !strings.ContainsRune(strip, rune(ch)) && len(out) < max {
			out = append(out, ch)
		}
	}
	return string(out)
}

func cleanName(b []byte) string {
	if n := strings.TrimSpace(cleanText(b, 16, "#")); n != "" {
		return n
	}
	return "player"
}

func (s *Server) send(c *Client, data []byte) {
	if c.addr != nil {
		s.conn.WriteToUDP(data, c.addr)
	}
}

func (s *Server) humans() int {
	n := 0
	for _, c := range s.clients {
		if c.bot == nil {
			n++
		}
	}
	return n
}

// join adds an authenticated player (or a bot) to the game.
func (s *Server) join(key string, c *Client) {
	c.team = s.pickTeam()
	s.spawn(c)
	s.clients[key] = c
	log.Printf("%s joined as #%d (%d online)", c.name, c.id, len(s.clients))
	s.sendRoster()
}

func (s *Server) handle(p packet) {
	d := p.data
	if len(d) < 1 {
		return
	}
	key := p.addr.String()
	c := s.clients[key]
	if c == nil {
		c = s.specs[key]
	}
	switch {
	case d[0] == CHello:
		if c != nil {
			c.heard = time.Now()
			s.welcome(c)
		} else {
			s.hello(p.addr, key, d)
		}
		return
	case d[0] == CAuth:
		if c != nil {
			s.welcome(c) // our first welcome was lost
		} else {
			s.auth(p.addr, key, d)
		}
		return
	case c == nil:
		return
	}
	c.heard = time.Now()
	switch d[0] {
	case CMapReq:
		if len(d) < 3 {
			return
		}
		i := int(binary.LittleEndian.Uint16(d[1:]))
		lo := i * ChunkSize
		if lo >= len(s.m.Text) {
			return
		}
		hi := min(lo+ChunkSize, len(s.m.Text))
		s.send(c, append([]byte{SMapChunk, d[1], d[2]}, s.m.Text[lo:hi]...))
	case CInput:
		if len(d) < 2 {
			return
		}
		n := int(d[1])
		if len(d) < 2+n*InputSize {
			return
		}
		for i := 0; i < n; i++ {
			o := 2 + i*InputSize
			in := Input{
				Seq:      binary.LittleEndian.Uint32(d[o:]),
				Yaw:      float64(math.Float32frombits(binary.LittleEndian.Uint32(d[o+4:]))),
				Pitch:    float64(math.Float32frombits(binary.LittleEndian.Uint32(d[o+8:]))),
				Buttons:  d[o+12],
				Weapon:   d[o+13],
				ViewTick: float64(binary.LittleEndian.Uint32(d[o+14:])) + float64(d[o+18])/256,
			}
			// the tick the client predicted this input on, as an offset from its view tick
			in.Tick = uint32(int64(in.ViewTick) + int64(int8(d[o+19])))
			if in.Seq <= c.ack || math.IsNaN(in.Yaw) || math.IsInf(in.Yaw, 0) || math.IsNaN(in.Pitch) || math.IsInf(in.Pitch, 0) {
				continue
			}
			// Never trust angles from the network: a wild pitch would give shots and
			// rockets a direction that is not a number, and that spreads to everyone they touch.
			in.Yaw = math.Remainder(in.Yaw, 2*math.Pi)
			in.Pitch = math.Max(-1.57, math.Min(1.57, in.Pitch))
			if in.Buttons != 0 || len(c.queue) > 0 && math.Abs(in.Yaw-c.queue[len(c.queue)-1].Yaw) > 0.002 {
				c.active = s.tick
			}
			if in.Seq > c.newest {
				c.newest = in.Seq
				c.queue = append(c.queue, in)
				continue
			}
			// arrived late, after a newer packet: slot it in if it has not run or been queued yet
			at := sort.Search(len(c.queue), func(k int) bool { return c.queue[k].Seq >= in.Seq })
			if at < len(c.queue) && c.queue[at].Seq == in.Seq {
				continue
			}
			c.queue = append(c.queue, Input{})
			copy(c.queue[at+1:], c.queue[at:])
			c.queue[at] = in
		}
		if len(c.queue) > 30 {
			c.queue = c.queue[len(c.queue)-30:]
		}
	case CVote:
		if len(d) >= 2 {
			s.vote(key, int(d[1]))
		}
	case CChat:
		if len(d) >= 2 && len(d) >= 2+int(d[1]) {
			s.chat(c, cleanText(d[2:2+int(d[1])], 120, ""))
		}
	case CTaunt:
		if len(d) >= 2 && s.clients[key] != nil && s.tick-c.lastTaunt > 4*TickRate && s.match.Phase == PhasePlay {
			c.lastTaunt = s.tick
			s.event([]byte{EvTaunt, c.id, d[1] % 8})
		}
	case CSpec:
		if len(d) >= 2 {
			s.setSpectator(key, d[1] != 0)
		}
	case CBye:
		s.drop(key, "left")
	}
}

// setSpectator moves a connected person between playing and watching.
func (s *Server) setSpectator(key string, watch bool) {
	if c := s.clients[key]; c != nil && watch && c.bot == nil {
		if len(s.specs) >= MaxSpectators {
			s.say(255, c.name+": the spectator seats are full")
			return
		}
		s.dropFlag(c)
		s.dropPizza(c)
		delete(s.clients, key)
		c.queue, c.ack, c.team = nil, c.newest, 0
		s.specs[key] = c
		s.sendRoster()
	} else if c := s.specs[key]; c != nil && !watch {
		if len(s.clients) >= s.max && !s.removeBot() {
			s.say(255, c.name+": the game is full")
			return
		}
		delete(s.specs, key)
		c.frags, c.deaths = 0, 0
		c.team = s.pickTeam()
		s.spawn(c)
		c.active = s.tick // back from watching: the idle clock starts again
		s.clients[key] = c
		s.sendRoster()
	}
}

// everyone is every connected person: players, bots and spectators.
func (s *Server) everyone() []*Client {
	out := make([]*Client, 0, len(s.clients)+len(s.specs))
	for _, c := range s.clients {
		out = append(out, c)
	}
	for _, c := range s.specs {
		out = append(out, c)
	}
	return out
}

func (s *Server) drop(key, why string) {
	c := s.clients[key]
	if c != nil {
		s.dropFlag(c)
		s.dropPizza(c)
		delete(s.clients, key)
	} else if c = s.specs[key]; c != nil {
		delete(s.specs, key)
	} else {
		return
	}
	delete(s.match.votes, key)
	log.Printf("%s %s (%d online)", c.name, why, len(s.clients))
	s.sendRoster()
}

// kick removes a player and tells their client why (4 banned, 5 kicked).
func (s *Server) kick(c *Client, reason uint8) {
	for _, group := range []map[string]*Client{s.clients, s.specs} {
		for key, o := range group {
			if o == c {
				s.send(c, []byte{SDenied, reason})
				s.drop(key, "was removed")
			}
		}
	}
}

func (s *Server) sendRoster() {
	all := s.everyone()
	out := []byte{SRoster, uint8(len(all))}
	for _, c := range all {
		team := c.team
		if s.specs[c.addrKey()] == c {
			team = 3
		}
		out = append(out, c.id, team)
		out = binary.LittleEndian.AppendUint16(out, uint16(int16(c.frags)))
		out = binary.LittleEndian.AppendUint16(out, uint16(min(c.deaths, 65535)))
		out = binary.LittleEndian.AppendUint16(out, uint16(min(int(c.ping), 9999)))
		out = append(out, uint8(len(c.name)))
		out = append(out, c.name...)
	}
	for _, c := range all {
		s.send(c, out)
	}
}

func (c *Client) addrKey() string {
	if c.addr == nil {
		return ""
	}
	return c.addr.String()
}

func putF32(b []byte, v float64) []byte {
	return binary.LittleEndian.AppendUint32(b, math.Float32bits(float32(v)))
}

func (s *Server) step() {
	s.tick++
	now := time.Now()
	grav := Gravity
	if s.lowGrav() {
		grav = LowGravity
	}
	playing := s.match.Phase == PhasePlay
	for key, c := range s.specs { // spectators: keep the connection alive, nothing to simulate
		if now.Sub(c.heard) > Timeout {
			s.drop(key, "timed out")
		} else if n := len(c.queue); n > 0 {
			c.ack, c.queue = c.queue[n-1].Seq, nil
		}
	}
	for key, c := range s.clients {
		if c.bot != nil {
			if playing {
				in := s.botThink(c)
				in.Speed = s.speedOf(c)
				before := c.st.Pos
				StepAt(&c.st, in, s.m, grav, s.tick)
				c.stats.moved(before, &c.st)
				s.fire(c, in)
				c.view = in
			}
		} else {
			if now.Sub(c.heard) > Timeout {
				s.drop(key, "timed out")
				continue
			}
			if c.credit < 8 {
				c.credit++
			}
			for n := 0; n < 3 && len(c.queue) > 0 && c.credit > 0; n++ {
				in := c.queue[0]
				c.queue = c.queue[1:]
				c.credit--
				if playing { // during the intermission everyone is frozen
					before := c.st.Pos
					in.Speed = s.speedOf(c)
					// move on the tick the client predicted, so moving platforms are where it
					// expected even when packets arrive unevenly; within half a second of now
					t := s.tick
					if in.Tick+30 >= s.tick && in.Tick <= s.tick+30 && in.Tick != 0 {
						t = in.Tick
					}
					StepAt(&c.st, in, s.m, grav, t)
					c.stats.moved(before, &c.st)
					s.fire(c, in)
				}
				c.ack = in.Seq
				c.view = in
				// rough ping: how far behind the present this player's view is, less the 5 ticks of smoothing
				c.ping += (math.Max(0, float64(s.tick)-in.ViewTick-5)*1000/TickRate - c.ping) * 0.05
				if len(c.queue) < 3 {
					break // only run extra inputs when a backlog has built up
				}
			}
		}
		if c.st.Pos[1] < -40 {
			s.dropFlag(c)
			s.spawn(c)
		}
	}
	if playing {
		s.stepRockets()
		s.stepItems()
		s.stepTerminals()
		s.stepPizza()
		s.stepDisco()
		s.stepBurn()
		s.stepFlags()
	}
	s.stepMatch()
	if s.tick%60 == 0 {
		s.manageBots()
		s.sendRoster()
	}
	if s.tick%900 == 30 {
		s.heartbeat()
	}
	for _, c := range s.clients {
		c.hist[s.tick%HistLen] = c.st.Pos
		c.histTick[s.tick%HistLen] = s.tick
	}
	for len(s.events) > 0 && s.tick-s.events[0].tick > EventTicks {
		s.events = s.events[1:]
	}
	if s.tick%2 != 0 {
		return
	}
	body := make([]byte, 0, 64*len(s.clients))
	body = append(body, uint8(len(s.clients)))
	for _, c := range s.clients {
		body = append(body, c.id)
		body = put3(put3(body, c.st.Pos), c.st.Vel)
		body = putF32(body, c.view.Yaw)
		body = putF32(body, c.view.Pitch)
		var fl uint8
		if c.st.Ground {
			fl = 1
		}
		body = append(body, fl, uint8(max(c.health, 0)), c.weapon)
		body = binary.LittleEndian.AppendUint16(body, uint16(int16(c.frags)))
		body = append(body, s.powerBits(c))
	}
	body = s.appendWorld(body)
	world := append(s.itemMaskBlock(), s.termBytes()...)
	world = append(world, s.pizzaBytes()...)
	world = append(world, s.flagBytes()...)
	world = append(world, s.discoBytes()...)
	for _, c := range s.everyone() {
		if c.addr == nil {
			continue
		}
		out := make([]byte, 0, 16+len(world)+len(body))
		out = append(out, SSnap)
		out = binary.LittleEndian.AppendUint32(out, s.tick)
		out = binary.LittleEndian.AppendUint32(out, c.ack)
		out = append(out, s.mapSerial, uint8(c.ammo[WRocket]), uint8(c.ammo[WRail]))
		out = append(out, s.powerSeconds(c)...)
		out = append(out, world...)
		out = append(out, body...)
		s.conn.WriteToUDP(out, c.addr)
	}
	if s.tick%30 == 0 {
		s.sendMatch()
		if s.match.Phase == PhaseOver {
			s.sendStats() // repeated through the intermission, in case one is lost
		}
	}
}

func (s *Server) itemMaskBlock() []byte {
	mask := s.itemMask()
	return append([]byte{uint8(len(mask))}, mask...)
}

// heartbeat tells the master server (if one is set) that this server exists.
func (s *Server) heartbeat() {
	if s.master == nil {
		return
	}
	port := s.conn.LocalAddr().(*net.UDPAddr).Port
	mode := s.match.Mode
	if s.Password != "" {
		mode |= 0x80 // shown with a lock in the server list
	}
	out := []byte{'H', byte(port), byte(port >> 8), uint8(s.humans()), uint8(s.max), mode}
	name := cleanText([]byte(s.Name), 40, "")
	out = append(append(out, uint8(len(name))), name...)
	mapName := cleanText([]byte(s.m.Name), 40, "")
	out = append(append(out, uint8(len(mapName))), mapName...)
	s.conn.WriteToUDP(out, s.master)
}

// Run blocks until stop is closed. console carries admin commands typed on the server.
func (s *Server) Run(stop <-chan struct{}, console <-chan string) {
	in := make(chan packet, 1024)
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := s.conn.ReadFromUDP(buf)
			if err != nil {
				return
			}
			select {
			case in <- packet{addr, append([]byte(nil), buf[:n]...)}:
			default: // drop packets rather than fall behind
			}
		}
	}()
	t := time.NewTicker(time.Second / TickRate)
	defer t.Stop()
	defer s.Shutdown() // tell everyone, then close the socket
	for {
		select {
		case <-stop:
			return
		case p := <-in:
			s.handle(p)
		case line := <-console:
			if l := strings.TrimSpace(line); l == "quit" || l == "exit" { // console only, not chat
				log.Print("shutting down")
				return
			}
			if reply := s.command(line); reply != "" {
				log.Print(reply)
			}
		case <-t.C:
			for more := true; more; {
				select {
				case p := <-in:
					s.handle(p)
				default:
					more = false
				}
			}
			s.step()
			if s.tick%TickRate == 0 {
				s.checkIdle()
			}
			if s.ExitWhenEmpty > 0 {
				if s.humans()+len(s.specs) > 0 {
					s.emptySince = time.Time{}
				} else if s.emptySince.IsZero() {
					s.emptySince = time.Now()
				} else if time.Since(s.emptySince) > time.Duration(s.ExitWhenEmpty)*time.Second {
					log.Printf("nobody here for %d seconds: shutting down", s.ExitWhenEmpty)
					return
				}
			}
		}
	}
}

// loadMap reads a map file, or a map share code (PHM1:...) given in its place.
func loadMap(path string) (*Map, error) {
	if strings.HasPrefix(strings.TrimSpace(path), MapCodePrefix) {
		text, err := DecodeMapCode(path)
		if err != nil {
			return nil, err
		}
		return ParseMap(text)
	}
	text, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return ParseMap(string(text))
}

func main() {
	port := flag.Int("port", 27960, "UDP port")
	mapPath := flag.String("map", "maps/arena.map", "map to start on: a .map file, or a share code from the map editor (PHM1:...)")
	shareCode := flag.String("sharecode", "", "print the share code for this map file, then exit")
	mapList := flag.String("maps", "", "comma-separated map files to rotate through (default: every .map file next to -map)")
	max := flag.Int("players", 16, "maximum players")
	pizza := flag.Float64("pizza", 300, "average seconds before the Pizza Box appears, at most once a match (0 = never)")
	disco := flag.Float64("disco", 240, "average seconds between disco ball appearances (0 = never)")
	mode := flag.String("mode", "ffa", "game mode: ffa (free for all), tdm (team deathmatch) or ctf (capture the flag)")
	fragLimit := flag.Int("fraglimit", 20, "frags to win (team total in tdm); 0 = no limit")
	capLimit := flag.Int("caplimit", 5, "flag captures to win in ctf")
	timeLimit := flag.Int("timelimit", 600, "match length in seconds; 0 = no limit")
	bots := flag.Int("bots", 0, "fill the server with bots up to this many players")
	botSkill := flag.Int("botskill", 3, "bot skill, 1 (easy) to 5 (hard)")
	name := flag.String("name", "Phosphor server", "server name shown in the server list")
	bind := flag.String("bind", "", "listen on this address only (127.0.0.1 keeps the server private to this computer)")
	exitEmpty := flag.Int("exit-when-empty", 0, "shut down after this many seconds with nobody connected (0 = never)")
	master := flag.String("master", "", "master server to appear on, host:port (see ../master)")
	admins := flag.String("admins", "", "comma-separated key fingerprints allowed to use /commands in chat")
	password := flag.String("password", "", "password players need to join (sent without encryption: a door lock, not a safe)")
	motd := flag.String("motd", "", "message shown to each player as they join")
	afk := flag.Int("afk", 120, "seconds a player may stand idle before being moved to spectating (0 = never)")
	localAdmins := flag.Bool("local-admins", false, "players connecting from this computer may use /commands (for private offline games)")
	config := flag.String("config", "", "read options from this file, one 'option = value' per line (see server.cfg.example); the command line wins")
	flag.Parse()
	if *config != "" {
		if err := applyConfig(*config); err != nil {
			log.Fatal(err)
		}
	}

	if *shareCode != "" {
		text, err := os.ReadFile(*shareCode)
		if err != nil {
			log.Fatal(err)
		}
		if _, err := ParseMap(string(text)); err != nil {
			log.Fatalf("%s: %v", *shareCode, err)
		}
		fmt.Println(EncodeMapCode(string(text)))
		return
	}
	m, err := loadMap(*mapPath)
	if err != nil {
		log.Fatalf("%s: %v", mapLabel(*mapPath), err)
	}
	s, err := NewServerAt(*bind, *port, m, *max)
	if err != nil {
		log.Fatal(err)
	}
	if *mapList != "" {
		s.maps = strings.Split(*mapList, ",")
	} else if strings.HasPrefix(*mapPath, MapCodePrefix) {
		s.maps = []string{*mapPath} // a shared map on its own, unless -maps adds others
	} else {
		s.maps, _ = filepath.Glob(filepath.Join(filepath.Dir(*mapPath), "*.map"))
		sort.Strings(s.maps)
	}
	for i, p := range s.maps {
		if filepath.Clean(p) == filepath.Clean(*mapPath) {
			s.mapIdx = i
		}
	}
	modes := map[string]uint8{"ffa": ModeFFA, "tdm": ModeTDM, "ctf": ModeCTF}
	md, ok := modes[*mode]
	if !ok {
		log.Fatalf("unknown mode %q (ffa, tdm or ctf)", *mode)
	}
	s.match.Mode, s.match.FragLimit, s.match.CapLimit, s.match.TimeLimit = md, *fragLimit, *capLimit, *timeLimit
	s.DiscoEvery = *disco
	s.PizzaEvery, s.Bots, s.BotSkill, s.Name = *pizza, *bots, min(max2(*botSkill, 1), 5), *name
	if *admins != "" {
		s.admins = strings.Split(*admins, ",")
	}
	if *master != "" {
		if s.master, err = net.ResolveUDPAddr("udp4", *master); err != nil {
			log.Fatalf("master server %q: %v", *master, err)
		}
	}
	s.banLog = "bans.txt"
	s.loadBans()
	s.startMatch()
	s.ExitWhenEmpty = *exitEmpty
	s.LocalAdmins = *localAdmins
	s.Password, s.MOTD, s.AFK = *password, cleanText([]byte(*motd), 200, ""), max2(*afk, 0)
	log.Printf("%s on UDP port %d: %s on %q, %d player slots, %d maps in rotation", s.Name, *port, strings.ToUpper(*mode), m.Name, *max, len(s.maps))
	log.Print("type help for admin commands")

	console := make(chan string)
	go func() {
		sc := bufio.NewScanner(os.Stdin)
		for sc.Scan() {
			console <- sc.Text()
		}
	}()
	stop := make(chan struct{})
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, os.Interrupt, syscall.SIGTERM)
	go func() {
		<-sigs
		log.Print("shutting down")
		close(stop)
	}()
	s.Run(stop, console)
}

func max2(a, b int) int {
	if a > b {
		return a
	}
	return b
}
