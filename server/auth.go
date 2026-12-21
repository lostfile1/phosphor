package main

// Key-based login. Each player has an RSA key pair made by their client.
// The server sends a random challenge, the client signs it, and the server
// checks the signature against the public key. Nobody can pose as another
// player without that player's private key file. Players are shown as
// nickname#12345678, where the digits are the start of the key's fingerprint.
//
// (RSA rather than Ed25519 because it is what Godot ships with.)

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/binary"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"net"
	"time"
)

const (
	DenyVersion, DenyKey, DenySignature = 1, 2, 3
	maxPending                          = 512
)

type pendingAuth struct {
	nonce [32]byte
	pub   *rsa.PublicKey
	name  string
	fp    string
	at    time.Time
}

func parsePub(pemBytes []byte) (*rsa.PublicKey, string, error) {
	blk, _ := pem.Decode(pemBytes)
	if blk == nil {
		return nil, "", errors.New("not a PEM key")
	}
	var pub *rsa.PublicKey
	if k, err := x509.ParsePKIXPublicKey(blk.Bytes); err == nil {
		rk, ok := k.(*rsa.PublicKey)
		if !ok {
			return nil, "", errors.New("not an RSA key")
		}
		pub = rk
	} else if k, err := x509.ParsePKCS1PublicKey(blk.Bytes); err == nil {
		pub = k
	} else {
		return nil, "", errors.New("unreadable key")
	}
	if b := pub.N.BitLen(); b < 2048 || b > 4096 {
		return nil, "", errors.New("key must be 2048 to 4096 bits")
	}
	sum := sha256.Sum256(x509.MarshalPKCS1PublicKey(pub))
	return pub, hex.EncodeToString(sum[:]), nil
}

// hello: proto u8, nameLen u8, name, keyLen u16, public key (PEM)
func (s *Server) hello(addr *net.UDPAddr, key string, d []byte) {
	if len(d) < 3 {
		return
	}
	if d[1] != Proto {
		s.conn.WriteToUDP([]byte{SDenied, DenyVersion}, addr)
		return
	}
	n := int(d[2])
	if len(d) < 5+n {
		return
	}
	kl := int(binary.LittleEndian.Uint16(d[3+n:]))
	if len(d) < 5+n+kl {
		return
	}
	pa := s.pending[key]
	if pa == nil {
		if len(s.pending) >= maxPending {
			return
		}
		pub, fp, err := parsePub(d[5+n : 5+n+kl])
		if err != nil {
			s.conn.WriteToUDP([]byte{SDenied, DenyKey}, addr)
			return
		}
		pa = &pendingAuth{pub: pub, fp: fp, name: cleanName(d[3 : 3+n]), at: time.Now()}
		rand.Read(pa.nonce[:])
		s.pending[key] = pa
	}
	s.conn.WriteToUDP(append([]byte{SChallenge}, pa.nonce[:]...), addr)
}

// auth: sigLen u16, signature of sha256(challenge)
func (s *Server) auth(addr *net.UDPAddr, key string, d []byte) {
	pa := s.pending[key]
	if pa == nil || len(d) < 3 {
		return
	}
	sl := int(binary.LittleEndian.Uint16(d[1:]))
	if len(d) < 3+sl {
		return
	}
	delete(s.pending, key)
	h := sha256.Sum256(pa.nonce[:])
	if rsa.VerifyPKCS1v15(pa.pub, crypto.SHA256, h[:], d[3:3+sl]) != nil {
		s.conn.WriteToUDP([]byte{SDenied, DenySignature}, addr)
		return
	}
	id, ok := s.freeID()
	if !ok && s.removeBot() { // a human takes a bot's place
		id, ok = s.freeID()
	}
	if !ok {
		s.conn.WriteToUDP([]byte{SFull}, addr)
		return
	}
	if _, banned := s.bans[pa.fp]; banned {
		s.conn.WriteToUDP([]byte{SDenied, DenyBanned}, addr)
		return
	}
	c := &Client{id: id, addr: addr, name: pa.name + "#" + pa.fp[:8], fp: pa.fp, credit: 2, heard: time.Now()}
	s.join(key, c)
	s.welcome(c)
	s.sendMatch()
}

func (s *Server) welcome(c *Client) {
	chunks := (len(s.m.Text) + ChunkSize - 1) / ChunkSize
	out := []byte{SWelcome, c.id, 0, 0, 0, 0, 0, 0, s.mapSerial}
	binary.LittleEndian.PutUint16(out[2:], uint16(chunks))
	binary.LittleEndian.PutUint32(out[4:], uint32(len(s.m.Text)))
	s.send(c, out)
}

func (s *Server) expirePending() {
	for k, pa := range s.pending {
		if time.Since(pa.at) > 10*time.Second {
			delete(s.pending, k)
		}
	}
}
