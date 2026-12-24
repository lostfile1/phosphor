package main

// Server housekeeping: a config file, private notices, idle players, and a
// clean shutdown.

import (
	"bufio"
	"flag"
	"fmt"
	"log"
	"os"
	"strings"
	"time"
)

// applyConfig sets flags from a file of "option = value" lines. Blank lines
// and lines starting with # are skipped; values may be quoted. An option given
// on the command line is left as it is.
func applyConfig(path string) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	given := map[string]bool{}
	flag.Visit(func(fl *flag.Flag) { given[fl.Name] = true })
	sc := bufio.NewScanner(f)
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, val, ok := strings.Cut(line, "=")
		if !ok {
			return fmt.Errorf("%s line %d: expected option = value", path, n)
		}
		key = strings.TrimPrefix(strings.TrimSpace(key), "-")
		val = strings.TrimSpace(val)
		if len(val) >= 2 && (val[0] == '"' && val[len(val)-1] == '"' || val[0] == '\'' && val[len(val)-1] == '\'') {
			val = val[1 : len(val)-1]
		}
		if key == "config" {
			return fmt.Errorf("%s line %d: a config file cannot load another", path, n)
		}
		if flag.Lookup(key) == nil {
			return fmt.Errorf("%s line %d: unknown option %q (run with -h for the list)", path, n, key)
		}
		if given[key] {
			continue
		}
		if err := flag.Set(key, val); err != nil {
			return fmt.Errorf("%s line %d: %s: %v", path, n, key, err)
		}
	}
	return sc.Err()
}

// notice sends one player a line for their chat box, from the server.
func (s *Server) notice(c *Client, text string) {
	if c.bot != nil {
		return
	}
	b := []byte(cleanText([]byte(text), 200, ""))
	s.send(c, append([]byte{SNotice, uint8(len(b))}, b...))
}

// checkIdle moves players who have done nothing for a while to spectating, so
// they stop filling a slot and feeding frags.
func (s *Server) checkIdle() {
	if s.AFK <= 0 || s.match.Phase != PhasePlay {
		return
	}
	limit := uint32(s.AFK * TickRate)
	for key, c := range s.clients {
		if c.bot != nil || s.tick-c.active < limit {
			continue
		}
		if len(s.specs) >= MaxSpectators {
			continue // nowhere to put them; leave them be
		}
		log.Printf("%s was idle for %d seconds: now watching", c.name, s.AFK)
		s.notice(c, fmt.Sprintf("You were idle for %d seconds, so you are watching now. Press the spectate key to play again.", s.AFK))
		s.setSpectator(key, true)
		c.active = s.tick
	}
}

// Shutdown tells everyone the server is closing, so their game says so
// instead of waiting for a connection that has gone quiet.
func (s *Server) Shutdown() {
	if s.closed {
		return
	}
	s.closed = true
	for i := 0; i < 2; i++ { // twice, in case one is lost
		for _, c := range s.everyone() {
			if c.bot == nil {
				s.send(c, []byte{SDenied, DenyShutdown})
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	s.conn.Close()
}
