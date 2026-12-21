package main

// Phosphor master server: the list that game servers put themselves on and
// that clients read to fill their server browser. Run one on a machine with a
// public address, then start game servers with -master host:27950.
//
//   go run . -port 27950
//
// Protocol (UDP):
//   game server -> master   'H' port u16, players u8, max u8, mode u8, nameLen u8, name, mapLen u8, map
//                           (sent every 15 seconds; a server silent for 45 seconds is dropped)
//   client -> master        'L' followed by zero bytes up to 512 bytes in all. The padding is
//                           required so the master cannot be used to flood a third party:
//                           a short request with a forged sender address gets no reply.
//   master -> client        'L' n u8, n x {ip 4 bytes, port u16, players u8, max u8, mode u8,
//                                          nameLen u8, name, mapLen u8, map}

import (
	"flag"
	"log"
	"net"
	"sort"
	"time"
)

const (
	expiry     = 45 * time.Second
	maxServers = 200
	maxPerIP   = 8
	maxReply   = 1300 // bytes; keeps the list in one packet
	minRequest = 512  // a list request must be at least this long (see the protocol notes)
)

type entry struct {
	ip   net.IP
	port uint16
	info []byte // players, max, mode, name, map: passed through as sent
	seen time.Time
}

type Master struct {
	conn    *net.UDPConn
	servers map[string]*entry
}

func NewMaster(port int) (*Master, error) {
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{Port: port})
	if err != nil {
		return nil, err
	}
	return &Master{conn: conn, servers: map[string]*entry{}}, nil
}

// valid checks a heartbeat's layout so a broken one cannot corrupt the list.
func valid(d []byte) bool {
	if len(d) < 8 || d[0] != 'H' {
		return false
	}
	n := int(d[6])
	if n > 40 || len(d) < 8+n {
		return false
	}
	m := int(d[7+n])
	return m <= 40 && len(d) == 8+n+m
}

func (m *Master) handle(d []byte, addr *net.UDPAddr, now time.Time) {
	for k, e := range m.servers {
		if now.Sub(e.seen) > expiry {
			delete(m.servers, k)
		}
	}
	switch {
	case valid(d):
		port := uint16(d[1]) | uint16(d[2])<<8
		key := (&net.UDPAddr{IP: addr.IP, Port: int(port)}).String()
		if m.servers[key] == nil {
			same := 0
			for _, e := range m.servers {
				if e.ip.Equal(addr.IP) {
					same++
				}
			}
			if len(m.servers) >= maxServers || same >= maxPerIP {
				return
			}
			log.Printf("new server %s", key)
		}
		m.servers[key] = &entry{ip: addr.IP.To4(), port: port, info: append([]byte(nil), d[3:]...), seen: now}
	case len(d) >= minRequest && d[0] == 'L':
		list := make([]*entry, 0, len(m.servers))
		for _, e := range m.servers {
			list = append(list, e)
		}
		sort.Slice(list, func(i, j int) bool { return list[i].info[0] > list[j].info[0] }) // fullest first
		out := []byte{'L', 0}
		for _, e := range list {
			if e.ip == nil || len(out)+6+len(e.info) > maxReply || out[1] == 255 {
				continue
			}
			out = append(out, e.ip...)
			out = append(out, byte(e.port), byte(e.port>>8))
			out = append(out, e.info...)
			out[1]++
		}
		m.conn.WriteToUDP(out, addr)
	}
}

func (m *Master) Run() {
	buf := make([]byte, 2048)
	for {
		n, addr, err := m.conn.ReadFromUDP(buf)
		if err != nil {
			return
		}
		m.handle(buf[:n], addr, time.Now())
	}
}

func main() {
	port := flag.Int("port", 27950, "UDP port")
	flag.Parse()
	m, err := NewMaster(*port)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("Phosphor master server on UDP port %d", *port)
	m.Run()
}
