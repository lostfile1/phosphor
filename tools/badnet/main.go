// badnet: a UDP proxy that makes a bad connection, for testing the game.
// Delay, jitter (which also reorders packets), loss, duplication, and optionally
// damaged packets from the server. One player at a time.
//
//	go run . -listen 27999 -target 127.0.0.1:27960 -delay 100ms -jitter 60ms -loss 0.08
//
// then connect the game to 127.0.0.1:27999.
package main

import (
	"flag"
	"log"
	"math/rand"
	"net"
	"sync"
	"time"
)

func main() {
	listen := flag.Int("listen", 27999, "port the game connects to")
	target := flag.String("target", "127.0.0.1:27960", "the real server")
	delay := flag.Duration("delay", 60*time.Millisecond, "one-way delay")
	jitter := flag.Duration("jitter", 20*time.Millisecond, "random extra delay, up to")
	loss := flag.Float64("loss", 0.05, "chance a packet is dropped")
	dup := flag.Float64("dup", 0.01, "chance a packet is sent twice")
	corrupt := flag.Float64("corrupt", 0, "chance a packet from the server is damaged (bytes flipped, cut short or padded)")
	after := flag.Duration("corrupt-after", 3*time.Second, "start damaging packets this long after the first one")
	flag.Parse()
	in, err := net.ListenUDP("udp", &net.UDPAddr{Port: *listen})
	if err != nil {
		log.Fatal(err)
	}
	srv, _ := net.ResolveUDPAddr("udp", *target)
	out, err := net.DialUDP("udp", nil, srv)
	if err != nil {
		log.Fatal(err)
	}
	var mu sync.Mutex
	var client *net.UDPAddr
	var sent, dropped int
	send := func(write func([]byte), p []byte) {
		if rand.Float64() < *loss {
			mu.Lock()
			dropped++
			mu.Unlock()
			return
		}
		n := 1
		if rand.Float64() < *dup {
			n = 2
		}
		for i := 0; i < n; i++ {
			d := *delay + time.Duration(rand.Int63n(int64(*jitter)+1))
			b := append([]byte(nil), p...)
			time.AfterFunc(d, func() { write(b) })
		}
		mu.Lock()
		sent++
		mu.Unlock()
	}
	start := time.Time{}
	go func() {
		buf := make([]byte, 65536)
		for {
			n, err := out.Read(buf)
			if start.IsZero() {
				start = time.Now()
			}
			if err == nil && *corrupt > 0 && time.Since(start) > *after && rand.Float64() < *corrupt && n > 0 {
				switch rand.Intn(4) {
				case 0: // flip a few bytes
					for k := 0; k < 1+rand.Intn(4); k++ {
						buf[rand.Intn(n)] ^= byte(1 + rand.Intn(255))
					}
				case 1: // cut short
					n = 1 + rand.Intn(n)
				case 2: // padded with junk
					extra := rand.Intn(200)
					rand.Read(buf[n : n+extra])
					n += extra
				case 3: // fully random body, real type
					rand.Read(buf[1:n])
				}
			}
			if err != nil {
				continue
			}
			mu.Lock()
			c := client
			mu.Unlock()
			if c != nil {
				send(func(b []byte) { in.WriteToUDP(b, c) }, buf[:n])
			}
		}
	}()
	go func() {
		for range time.Tick(10 * time.Second) {
			mu.Lock()
			log.Printf("sent %d dropped %d", sent, dropped)
			mu.Unlock()
		}
	}()
	buf := make([]byte, 65536)
	for {
		n, addr, err := in.ReadFromUDP(buf)
		if err != nil {
			continue
		}
		mu.Lock()
		client = addr
		mu.Unlock()
		send(func(b []byte) { out.Write(b) }, buf[:n])
	}
}
