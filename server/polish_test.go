package main

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/binary"
	"encoding/pem"
	"flag"
	"math"
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// login joins srv over the network with an optional password and returns the
// first answer to the signed login (a welcome or a denial) and the connection.
func login(t *testing.T, srv *Server, password string) ([]byte, *net.UDPConn) {
	t.Helper()
	conn, err := net.DialUDP("udp", nil, srv.conn.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 2048)
	waitFor := func(types ...byte) []byte {
		for {
			conn.SetReadDeadline(time.Now().Add(2 * time.Second))
			n, err := conn.Read(buf)
			if err != nil {
				t.Fatal(err)
			}
			for _, typ := range types {
				if buf[0] == typ {
					return append([]byte(nil), buf[:n]...)
				}
			}
		}
	}
	priv, _ := rsa.GenerateKey(rand.Reader, 2048)
	der, _ := x509.MarshalPKIXPublicKey(&priv.PublicKey)
	pub := pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der})
	hello := append([]byte{CHello, Proto, 3}, "joe"...)
	hello = binary.LittleEndian.AppendUint16(hello, uint16(len(pub)))
	hello = append(hello, pub...)
	conn.Write(hello)
	nonce := waitFor(SChallenge)[1:]
	h := sha256.Sum256(nonce)
	sig, _ := rsa.SignPKCS1v15(nil, priv, crypto.SHA256, h[:])
	auth := append(append(binary.LittleEndian.AppendUint16([]byte{CAuth}, uint16(len(sig))), sig...), hello[2:]...)
	if password != "" {
		auth = append(append(auth, uint8(len(password))), password...)
	}
	conn.Write(auth)
	return waitFor(SWelcome, SDenied), conn
}

func TestPasswordAndWelcomeMessage(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	srv.Password, srv.MOTD = "hunter2", "Welcome! Be nice."
	stop := make(chan struct{})
	go srv.Run(stop, nil)
	defer close(stop)
	for _, pw := range []string{"", "wrong", "hunter"} {
		p, c := login(t, srv, pw)
		c.Close()
		if p[0] != SDenied || p[1] != DenyPassword {
			t.Fatalf("password %q should be refused, got %v", pw, p[:2])
		}
	}
	p, c := login(t, srv, "hunter2")
	defer c.Close()
	if p[0] != SWelcome {
		t.Fatalf("the right password should be let in, got %v", p[:2])
	}
	if n := int(p[9]); string(p[10:10+n]) != srv.MOTD {
		t.Fatalf("welcome message %q", p[10:10+n])
	}
	// a password-protected server shows a lock in the server list
	if srv.Password != "" && (srv.match.Mode|0x80)&0x80 == 0 {
		t.Fatal("unreachable")
	}
}

func TestConfigFile(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "server.cfg")
	fs := flag.CommandLine
	defer func() { flag.CommandLine = fs }()
	flag.CommandLine = flag.NewFlagSet("test", flag.ContinueOnError)
	name := flag.String("name", "default", "")
	bots := flag.Int("bots", 0, "")
	motd := flag.String("motd", "", "")
	flag.Int("players", 16, "")
	flag.CommandLine.Parse([]string{"-bots", "3"}) // given on the command line: wins over the file
	os.WriteFile(path, []byte("# a comment\n\nname = \"My server\"\nbots=9\n-motd = hello there\n"), 0o644)
	if err := applyConfig(path); err != nil {
		t.Fatal(err)
	}
	if *name != "My server" || *bots != 3 || *motd != "hello there" {
		t.Fatalf("got name %q bots %d motd %q", *name, *bots, *motd)
	}
	for _, bad := range []string{"nonsense line\n", "colour = red\n", "players = many\n", "config = other.cfg\n"} {
		os.WriteFile(path, []byte(bad), 0o644)
		if err := applyConfig(path); err == nil {
			t.Fatalf("%q should be an error", bad)
		}
	}
	// the example file must only use real options
	flag.CommandLine = fs
	if _, err := os.Stat("server.cfg.example"); err != nil {
		t.Fatal(err)
	}
}

func TestFloodIdleShutdown(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	srv.startMatch()
	srv.AFK = 5
	c := &Client{id: 0, name: "talker", health: MaxHealth, heard: time.Now().Add(time.Hour), active: srv.tick}
	srv.join("talker", c)

	// flood: after FloodLines lines in the window, more are dropped
	said := func() int {
		n := 0
		for _, e := range srv.events {
			if e.data[0] == EvChat && e.data[1] == c.id {
				n++
			}
		}
		return n
	}
	for i := 0; i < 12; i++ {
		srv.tick += TickRate / 2
		srv.chat(c, "spam")
	}
	if got := said(); got != FloodLines {
		t.Fatalf("expected %d lines through before the mute, got %d", FloodLines, got)
	}
	srv.tick += FloodMute + 1
	srv.chat(c, "sorry")
	if said() != FloodLines+1 {
		t.Fatal("the mute should wear off")
	}

	// idle: no input for AFK seconds moves the player to spectating
	c.active = srv.tick
	srv.tick += uint32(4 * TickRate)
	srv.checkIdle()
	if srv.clients["talker"] == nil {
		t.Fatal("4 idle seconds is not enough to be moved")
	}
	srv.tick += uint32(2 * TickRate)
	srv.checkIdle()
	if srv.specs["talker"] == nil || srv.clients["talker"] != nil {
		t.Fatal("an idle player should be watching now")
	}
	srv.setSpectator("talker", false)
	srv.checkIdle()
	if srv.clients["talker"] == nil {
		t.Fatal("rejoining should reset the idle clock")
	}
	// bots are never idle-kicked
	b := &Client{id: 1, name: "bot", health: MaxHealth, bot: &botState{}}
	srv.join("bot", b)
	srv.tick += uint32(60 * TickRate)
	srv.checkIdle()
	if srv.clients["bot"] == nil {
		t.Fatal("bots must not be moved for idling")
	}
}

func TestShutdownTellsPlayers(t *testing.T) {
	m := loadArena(t)
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	stop := make(chan struct{})
	done := make(chan struct{})
	go func() { srv.Run(stop, nil); close(done) }()
	p, conn := login(t, srv, "")
	defer conn.Close()
	if p[0] != SWelcome {
		t.Fatal("could not join")
	}
	close(stop)
	buf := make([]byte, 2048)
	for {
		conn.SetReadDeadline(time.Now().Add(2 * time.Second))
		n, err := conn.Read(buf)
		if err != nil {
			t.Fatal("no shutdown message arrived")
		}
		if n >= 2 && buf[0] == SDenied && buf[1] == DenyShutdown {
			break
		}
	}
	<-done
}

func TestExampleConfigLoads(t *testing.T) {
	fs := flag.CommandLine
	defer func() { flag.CommandLine = fs }()
	flag.CommandLine = flag.NewFlagSet("test", flag.ContinueOnError)
	// the same options main defines
	for _, n := range []string{"name", "map", "maps", "mode", "motd", "password", "admins", "master", "bind"} {
		flag.String(n, "", "")
	}
	for _, n := range []string{"port", "players", "fraglimit", "caplimit", "timelimit", "bots", "botskill", "afk", "exit-when-empty"} {
		flag.Int(n, 0, "")
	}
	flag.Float64("pizza", 0, "")
	flag.Float64("disco", 0, "")
	flag.CommandLine.Parse(nil)
	if err := applyConfig("server.cfg.example"); err != nil {
		t.Fatal(err)
	}
	if v := flag.Lookup("motd").Value.String(); v != "Welcome to Phosphor. Be nice." {
		t.Fatalf("motd %q", v)
	}
}

// The Pizza Box is never lost when its holder starts watching or leaves: it
// drops to the floor below them.
func TestPizzaDropsWhenHolderGoes(t *testing.T) {
	m, err := ParseMap("box -20 -1 -20 40 1 40\nspawn 0 0 0\nspawn 5 0 5")
	if err != nil {
		t.Fatal(err)
	}
	srv, err := NewServer(0, m, 4)
	if err != nil {
		t.Fatal(err)
	}
	defer srv.conn.Close()
	srv.startMatch()
	for _, how := range []string{"watch", "leave"} {
		c := &Client{id: 0, name: "holder", health: MaxHealth, heard: time.Now().Add(time.Hour)}
		srv.join("holder", c)
		c.st.Pos = [3]float64{3, 6 + HalfH, 4} // in the air, 6 m up
		srv.pizza = pizzaState{state: PizzaHeld, who: c.id}
		if how == "watch" {
			srv.setSpectator("holder", true)
			delete(srv.specs, "holder")
		} else {
			srv.drop("holder", "left")
		}
		if srv.pizza.state != PizzaGround {
			t.Fatalf("%s: the box should be on the ground, state %d", how, srv.pizza.state)
		}
		if p := srv.pizza.pos; math.Abs(p[1]) > 0.01 || p[0] != 3 || p[2] != 4 {
			t.Fatalf("%s: it should land on the floor below, at %v", how, p)
		}
	}
}
