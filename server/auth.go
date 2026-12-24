package main

// Key-based login. Each player has an RSA key pair made by their client.
// The server sends a challenge, the client signs it, and the server
// checks the signature against the public key. Nobody can pose as another
// player without that player's private key file. Players are shown as
// nickname#12345678, where the digits are the start of the key's fingerprint.
//
// (RSA rather than Ed25519 because it is what Godot ships with.)

import (
	"crypto"
	"crypto/hmac"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/x509"
	"encoding/binary"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"net"
	"time"
)

const DenyVersion, DenyKey, DenySignature = 1, 2, 3

// challenge is the 32 bytes a joining player must sign. It is worked out from
// the server's secret, the sender's address, their name and key, and the time
// (in 10-second steps), so the server keeps no record of half-finished logins
// and cannot be filled up with fake ones.
func (s *Server) challenge(addr string, name, keyPEM []byte, step int64) []byte {
	mac := hmac.New(sha256.New, s.secret[:])
	mac.Write([]byte(addr))
	mac.Write([]byte{0, byte(len(name))})
	mac.Write(name)
	sum := sha256.Sum256(keyPEM)
	mac.Write(sum[:])
	binary.Write(mac, binary.LittleEndian, step)
	return mac.Sum(nil)
}

// helloFields reads: nameLen u8, name, keyLen u16, public key (PEM)
func helloFields(d []byte) (name, keyPEM []byte, ok bool) {
	if len(d) < 1 {
		return
	}
	n := int(d[0])
	if len(d) < 3+n {
		return
	}
	kl := int(binary.LittleEndian.Uint16(d[1+n:]))
	if kl > 1200 || len(d) < 3+n+kl {
		return
	}
	return d[1 : 1+n], d[3+n : 3+n+kl], true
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

// hello: proto u8, then the hello fields. The reply is a challenge to sign.
func (s *Server) hello(addr *net.UDPAddr, key string, d []byte) {
	if len(d) < 3 {
		return
	}
	if d[1] != Proto {
		s.conn.WriteToUDP([]byte{SDenied, DenyVersion}, addr)
		return
	}
	name, keyPEM, ok := helloFields(d[2:])
	if !ok {
		return
	}
	nonce := s.challenge(key, name, keyPEM, time.Now().Unix()/10)
	s.conn.WriteToUDP(append([]byte{SChallenge}, nonce...), addr)
}

// auth: sigLen u16, signature of sha256(challenge), then the hello fields again
func (s *Server) auth(addr *net.UDPAddr, key string, d []byte) {
	if len(d) < 3 {
		return
	}
	sl := int(binary.LittleEndian.Uint16(d[1:]))
	if sl > 600 || len(d) < 3+sl {
		return
	}
	name, keyPEM, ok := helloFields(d[3+sl:])
	if !ok {
		return
	}
	pub, fp, err := parsePub(keyPEM)
	if err != nil {
		s.conn.WriteToUDP([]byte{SDenied, DenyKey}, addr)
		return
	}
	// the challenge from this 10-second step or the one before
	step, good := time.Now().Unix()/10, false
	for _, st := range []int64{step, step - 1} {
		h := sha256.Sum256(s.challenge(key, name, keyPEM, st))
		good = good || rsa.VerifyPKCS1v15(pub, crypto.SHA256, h[:], d[3:3+sl]) == nil
	}
	if !good {
		s.conn.WriteToUDP([]byte{SDenied, DenySignature}, addr)
		return
	}
	if s.Password != "" {
		// an optional password follows the key: length u8, then the text
		rest := d[3+sl+3+len(name)+len(keyPEM):]
		pw := []byte{}
		if len(rest) >= 1 && len(rest) >= 1+int(rest[0]) {
			pw = rest[1 : 1+int(rest[0])]
		}
		if subtle.ConstantTimeCompare(pw, []byte(s.Password)) != 1 {
			s.conn.WriteToUDP([]byte{SDenied, DenyPassword}, addr)
			return
		}
	}
	if _, banned := s.bans[fp]; banned {
		s.conn.WriteToUDP([]byte{SDenied, DenyBanned}, addr)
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
	c := &Client{id: id, addr: addr, name: cleanName(name) + "#" + fp[:8], fp: fp, credit: 2, heard: time.Now(), active: s.tick}
	s.join(key, c)
	s.welcome(c)
	s.sendMatch()
}

func (s *Server) welcome(c *Client) {
	chunks := (len(s.m.Text) + ChunkSize - 1) / ChunkSize
	out := []byte{SWelcome, c.id, 0, 0, 0, 0, 0, 0, s.mapSerial}
	binary.LittleEndian.PutUint16(out[2:], uint16(chunks))
	binary.LittleEndian.PutUint32(out[4:], uint32(len(s.m.Text)))
	motd := []byte(s.MOTD) // the welcome is repeated until it arrives, so the message always does
	out = append(append(out, uint8(len(motd))), motd...)
	s.send(c, out)
}
