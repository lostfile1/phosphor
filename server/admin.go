package main

// Chat, admin commands (typed on the server, or in chat as /command by
// players whose key is in -admins), and the ban list.

import (
	"fmt"
	"log"
	"os"
	"sort"
	"strconv"
	"strings"
)

const DenyBanned, DenyKicked, DenyPassword, DenyShutdown = 4, 5, 6, 7

// Chat flood control: more than FloodLines lines in FloodWindow mutes a player for FloodMute.
const (
	FloodLines  = 6
	FloodWindow = 10 * TickRate
	FloodMute   = 30 * TickRate
)

func (s *Server) say(from uint8, text string) {
	text = cleanText([]byte(text), 120, "")
	if text != "" {
		s.event(append([]byte{EvChat, from, uint8(len(text))}, text...))
	}
}

func (s *Server) isAdmin(c *Client) bool {
	if s.LocalAdmins && c.addr != nil && c.addr.IP.IsLoopback() {
		return true // a private offline game: the player on this computer runs it
	}
	for _, a := range s.admins {
		a = strings.ToLower(strings.TrimSpace(a))
		if len(a) >= 8 && strings.HasPrefix(c.fp, a) {
			return true
		}
	}
	return false
}

func (s *Server) chat(c *Client, text string) {
	text = strings.TrimSpace(text)
	if text == "" || s.tick-c.lastChat < TickRate/2 {
		return
	}
	c.lastChat = s.tick
	if s.tick < c.mutedUntil {
		if s.tick-c.mutedTold > 3*TickRate {
			c.mutedTold = s.tick
			s.notice(c, fmt.Sprintf("You are muted for sending too many messages (%d s left)", (c.mutedUntil-s.tick)/TickRate+1))
		}
		return
	}
	if s.tick-c.floodStart > FloodWindow {
		c.floodStart, c.floodCount = s.tick, 0
	}
	if c.floodCount++; c.floodCount > FloodLines && !s.isAdmin(c) {
		c.mutedUntil = s.tick + FloodMute
		c.mutedTold = s.tick
		s.notice(c, "Slow down: you are muted for 30 seconds")
		log.Printf("muted %s for flooding the chat", c.name)
		return
	}
	if strings.HasPrefix(text, "/") {
		if !s.isAdmin(c) {
			s.say(255, c.name+": you are not an admin on this server")
			return
		}
		log.Printf("admin %s: %s", c.name, text)
		for _, line := range strings.Split(s.command(text[1:]), "\n") {
			s.say(255, line)
		}
		return
	}
	log.Printf("<%s> %s", c.name, text)
	s.say(c.id, text)
}

// find looks a player up by id number, or by the start of their name.
func (s *Server) find(arg string) *Client {
	if id, err := strconv.Atoi(arg); err == nil {
		for _, c := range s.everyone() {
			if int(c.id) == id {
				return c
			}
		}
		return nil
	}
	for _, c := range s.everyone() {
		if strings.HasPrefix(strings.ToLower(c.name), strings.ToLower(arg)) {
			return c
		}
	}
	return nil
}

// command runs one admin command and returns what to tell the admin.
func (s *Server) command(line string) string {
	f := strings.Fields(line)
	if len(f) == 0 {
		return ""
	}
	arg := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(line), f[0]))
	switch strings.ToLower(f[0]) {
	case "help":
		return "commands: status, kick <id or name>, ban <id or name>, unban <fingerprint>, bans, maps, map <name>, next, restart, mode <ffa|tdm|ctf>, bots <n>, say <text>; on the server console also: quit"
	case "status":
		list := s.everyone()
		sort.Slice(list, func(i, j int) bool { return list[i].id < list[j].id })
		out := fmt.Sprintf("%s: %q, %d players, %d s left", []string{"ffa", "tdm", "ctf"}[s.match.Mode], s.m.Name, len(list), s.secondsLeft())
		for _, c := range list {
			who := c.fp
			if c.bot != nil {
				who = "bot"
			} else if s.specs[c.addrKey()] == c {
				who += " (spectating)"
			}
			out += fmt.Sprintf("\n#%d %s frags %d ping %d %s", c.id, c.name, c.frags, int(c.ping), who)
		}
		return out
	case "kick", "ban":
		c := s.find(arg)
		if c == nil {
			return "no such player: " + arg
		}
		name := c.name
		if f[0] == "ban" {
			if c.bot != nil {
				return "that is a bot"
			}
			s.bans[c.fp] = name
			s.saveBans()
			s.kick(c, DenyBanned)
			return "banned " + name
		}
		if c.bot != nil {
			return "that is a bot; use bots <n> to change how many there are"
		}
		s.kick(c, DenyKicked)
		return "kicked " + name
	case "unban":
		for fp, name := range s.bans {
			if arg != "" && strings.HasPrefix(fp, strings.ToLower(arg)) {
				delete(s.bans, fp)
				s.saveBans()
				return "unbanned " + name
			}
		}
		return "no ban matches " + arg
	case "bans":
		out := fmt.Sprintf("%d banned", len(s.bans))
		for fp, name := range s.bans {
			out += "\n" + fp + " " + name
		}
		return out
	case "maps":
		names := []string{}
		for _, p := range s.maps {
			names = append(names, mapLabel(p))
		}
		return "maps: " + strings.Join(names, ", ")
	case "map":
		for i, p := range s.maps {
			if strings.EqualFold(mapLabel(p), arg) {
				if !s.changeMap(i) {
					return "could not load " + arg
				}
				s.startMatch()
				return "map changed to " + s.m.Name
			}
		}
		return "no map called " + arg + " (try: maps)"
	case "next":
		if len(s.maps) > 0 {
			s.changeMap((s.mapIdx + 1) % len(s.maps))
		}
		s.startMatch()
		return "map changed to " + s.m.Name
	case "restart":
		s.startMatch()
		return "match restarted"
	case "mode":
		modes := map[string]uint8{"ffa": ModeFFA, "tdm": ModeTDM, "ctf": ModeCTF}
		md, ok := modes[strings.ToLower(arg)]
		if !ok {
			return "mode is ffa, tdm or ctf"
		}
		s.match.Mode = md
		s.startMatch()
		return "mode is now " + strings.ToLower(arg)
	case "bots":
		n, err := strconv.Atoi(arg)
		if err != nil || n < 0 {
			return "bots <number>"
		}
		s.Bots = n
		return fmt.Sprintf("filling to %d players with bots", n)
	case "say":
		s.say(255, arg)
		return ""
	}
	return "unknown command (try: help)"
}

func (s *Server) loadBans() {
	data, err := os.ReadFile(s.banLog)
	if err != nil {
		return
	}
	for _, line := range strings.Split(string(data), "\n") {
		if f := strings.Fields(line); len(f) >= 1 {
			s.bans[f[0]] = strings.Join(f[1:], " ")
		}
	}
}

func (s *Server) saveBans() {
	if s.banLog == "" {
		return
	}
	var b strings.Builder
	for fp, name := range s.bans {
		b.WriteString(fp + " " + name + "\n")
	}
	if err := os.WriteFile(s.banLog, []byte(b.String()), 0o644); err != nil {
		log.Printf("could not save the ban list: %v", err)
	}
}
