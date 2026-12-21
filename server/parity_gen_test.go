package main

import (
	"fmt"
	"math"
	"math/rand"
	"os"
	"strings"
	"testing"
)

// Writes a recorded run (inputs and resulting states) for the Godot side to replay.
func TestWriteParity(t *testing.T) {
	out := os.Getenv("PARITY_OUT")
	if out == "" {
		t.Skip()
	}
	text := `box -40 -1 -40 80 1 80
box -41 0 -41 82 8 1
box -41 0 40 82 8 1
box -41 0 -40 1 8 80
box 40 0 -40 1 8 80
box -4 0 -4 8 1.2 8
box 10 0 10 4 2.4 4
ramp 5 0 -2 6 3 4 +x
ramp -12 0 -2 6 3 4 -x
ramp -2 0 6 4 2 6 +z
ramp -2 0 -14 4 2 6 -z
box 11 0 -2 4 3 4
pad 20 0 20 2 0.3 2  -6 14 -6
tele -30 0 -30 2 0.3 2  25 0 -25
mover -20 0 10 3 0.5 3  0 4 0  4
mover -20 0 -15 3 0.5 3  8 0 0  3
mover 15 0 -20 4 0.5 4  0 0 10  5
spawn 0 2 0`
	m, err := ParseMap(text)
	if err != nil {
		t.Fatal(err)
	}
	var b strings.Builder
	b.WriteString(text + "\n===\n")
	rng := rand.New(rand.NewSource(42))
	s := State{Pos: [3]float64{0, 3, 0}}
	yaw, btn, grav, speed := 0.0, uint8(0), Gravity, 1.0
	for tick := uint32(1); tick <= 20000; tick++ {
		if rng.Intn(25) == 0 {
			btn = uint8(rng.Intn(32))
			if rng.Intn(3) > 0 {
				btn |= BtnFwd
			}
		}
		if rng.Intn(200) == 0 {
			yaw = rng.Float64()*2*math.Pi - math.Pi
		}
		yaw += (rng.Float64() - 0.5) * 0.08
		if rng.Intn(3000) == 0 {
			grav = Gravity + LowGravity - grav
		}
		if rng.Intn(2500) == 0 {
			speed = 1 + AfterburnerMult - speed // afterburner on and off
		}
		if tick%4000 == 0 { // drop in somewhere new, including onto platforms and ramps
			spots := [][3]float64{{-18.5, 6, 11.5}, {-18.5, 3, -13.5}, {17, 3, -15}, {8, 6, 0}, {-9, 6, 0}}
			s = State{Pos: spots[rng.Intn(len(spots))]}
		}
		y32 := float64(float32(yaw))
		StepAt(&s, Input{Yaw: y32, Buttons: btn, Speed: speed}, m, grav, tick)
		g := 0
		if s.Ground {
			g = 1
		}
		fmt.Fprintf(&b, "%d %.9g %d %g %.17g %.17g %.17g %.17g %.17g %.17g %d %g\n", tick, y32, btn, grav, s.Pos[0], s.Pos[1], s.Pos[2], s.Vel[0], s.Vel[1], s.Vel[2], g, speed)
	}
	// rays
	b.WriteString("===\n")
	for i := 0; i < 400; i++ {
		o := [3]float64{rng.Float64()*60 - 30, rng.Float64()*6 + 0.2, rng.Float64()*60 - 30}
		d := [3]float64{rng.Float64() - 0.5, rng.Float64()*0.6 - 0.4, rng.Float64() - 0.5}
		l := math.Sqrt(d[0]*d[0] + d[1]*d[1] + d[2]*d[2])
		d = [3]float64{d[0] / l, d[1] / l, d[2] / l}
		tick := uint32(rng.Intn(1000))
		fmt.Fprintf(&b, "%d %.17g %.17g %.17g %.17g %.17g %.17g %.17g\n", tick, o[0], o[1], o[2], d[0], d[1], d[2], m.rayWorld(o, d, 200, tick))
	}
	os.WriteFile(out, []byte(b.String()), 0o644)
}
