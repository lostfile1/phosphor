package main

import (
	"io"
	"log"
	"net"
	"sync/atomic"
	"testing"
	"time"
)

// benchServer: a full server, 16 players (4 parked "people" with addresses so
// snapshots are built and sent, 12 bots), mid-match on a big map.
func benchServer(b *testing.B, mapFile string) *Server {
	log.SetOutput(io.Discard)
	m, err := loadMap(mapFile)
	if err != nil {
		b.Fatal(err)
	}
	srv, err := NewServer(0, m, 16)
	if err != nil {
		b.Fatal(err)
	}
	sink, _ := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	b.Cleanup(func() { srv.conn.Close(); sink.Close() })
	go func() { // drain what the server sends
		buf := make([]byte, 65536)
		for {
			if _, _, err := sink.ReadFromUDP(buf); err != nil {
				return
			}
		}
	}()
	for i := 0; i < 4; i++ {
		key := string(rune('a' + i))
		srv.join(key, &Client{id: uint8(i), addr: sink.LocalAddr().(*net.UDPAddr), name: key, fp: "0123456789", health: MaxHealth, heard: time.Now().Add(time.Hour)})
	}
	srv.Bots = 16
	srv.PizzaEvery, srv.DiscoEvery = 30, 30
	srv.startMatch()
	srv.manageBots()
	for i := 0; i < 600; i++ { // ten seconds in: rockets flying, items taken
		srv.step()
	}
	return srv
}

func BenchmarkStepReactor(b *testing.B) {
	srv := benchServer(b, "maps/reactor.map")
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		srv.step()
	}
}

func BenchmarkStepCanyon(b *testing.B) {
	srv := benchServer(b, "maps/canyon.map")
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		srv.step()
	}
}

func TestBandwidth(t *testing.T) {
	log.SetOutput(io.Discard)
	for _, f := range []string{"maps/arena.map", "maps/reactor.map", "maps/canyon.map"} {
		m, _ := loadMap(f)
		srv, _ := NewServer(0, m, 16)
		sink, _ := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		var bytes, packets, biggest atomic.Int64
		done := make(chan struct{})
		go func() {
			buf := make([]byte, 65536)
			for {
				n, _, err := sink.ReadFromUDP(buf)
				if err != nil {
					close(done)
					return
				}
				if buf[0] == SSnap {
					bytes.Add(int64(n + 28)) // plus IP and UDP headers
					packets.Add(1)
					if int64(n) > biggest.Load() {
						biggest.Store(int64(n))
					}
				}
			}
		}()
		srv.join("a", &Client{id: 0, addr: sink.LocalAddr().(*net.UDPAddr), name: "a", fp: "0123456789", health: MaxHealth, heard: time.Now().Add(time.Hour)})
		srv.Bots = 16
		srv.startMatch()
		srv.manageBots()
		for i := 0; i < 600; i++ {
			srv.step()
		}
		time.Sleep(100 * time.Millisecond)
		bytes.Store(0)
		packets.Store(0)
		biggest.Store(0)
		for i := 0; i < 1200; i++ { // 20 seconds
			srv.step()
			if i%60 == 0 {
				time.Sleep(time.Millisecond) // let the reader keep up
			}
		}
		time.Sleep(200 * time.Millisecond)
		sink.Close()
		<-done
		srv.conn.Close()
		t.Logf("%-18s 16 players: %d snapshots, average %d bytes, biggest %d; %.0f KB/s (%.0f kbit/s) to each player",
			f, packets.Load(), bytes.Load()/max(packets.Load(), 1), biggest.Load(), float64(bytes.Load())/20/1024, float64(bytes.Load())*8/20/1000)
		if biggest.Load() > 1400 || float64(bytes.Load())/20/1024 > 60 {
			t.Fatalf("%s: snapshots have grown too big for players on slow connections", f)
		}
	}
}
