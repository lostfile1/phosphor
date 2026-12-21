extends RefCounted
## Player movement and map geometry. A line-for-line mirror of server/sim.go so
## the client can predict its own movement. Change both together.
##
## State is a PackedFloat64Array: [x, y, z, vx, vy, vz, on_ground]
## A map ("world") is a Dictionary from parse_map. Its geometry is flat arrays:
##   boxes  6 floats each: min xyz, max xyz
##   pads   9: box + launch velocity
##   ramps  7: box + direction it rises (0 +x, 1 -x, 2 +z, 3 -z)
##   teles  9: box + destination (feet position)
##   movers 10: box at rest + travel xyz + period in ticks

const TICK := 1.0 / 60.0
const HALF := [0.4, 0.9, 0.4]
const HALF_W := 0.4
const HALF_H := 0.9
const GRAVITY := 25.0
const LOW_GRAVITY := 9.0
const JUMP_VEL := 8.4
const MAX_SPEED := 10.0
const ACCEL := 10.0
const AIR_ACCEL := 10.0
const AIR_WISH_CAP := 0.95
const FRICTION := 6.0
const STOP_SPEED := 3.1
const MAX_FALL := 50.0
const RAMP_STEP := 0.6
const RAMP_STICK := 0.35
const MAX_COORD := 4096.0  # maps must fit inside this many units of the origin
const EPS := 1e-3  # 1 mm of give: positions travel as 32-bit floats and land a hair off

const BTN_FWD := 1
const BTN_BACK := 2
const BTN_LEFT := 4
const BTN_RIGHT := 8
const BTN_JUMP := 16
const BTN_FIRE := 32
const BTN_USE := 64

const ITEM_KINDS := ["health", "rockets", "railgun", "overvolt", "afterburner", "ghost", "burnin"]
const AFTERBURNER := 1.35  # run-speed multiplier while the afterburner is on (server/power.go)
const TERM_EFFECTS := ["reveal", "blackout", "lowgrav"]
const RAMP_DIRS := ["+x", "-x", "+z", "-z"]
const TEAMS := ["red", "blue"]


static func empty_world() -> Dictionary:
	return {
		"name": "Unnamed", "boxes": PackedFloat64Array(), "pads": PackedFloat64Array(),
		"ramps": PackedFloat64Array(), "teles": PackedFloat64Array(), "movers": PackedFloat64Array(),
		"spawns": [], "items": [], "terminals": [], "flags": [null, null],
		"boards": [],  # scoreboard walls: [position, facing (as RAMP_DIRS), letter height]
	}


static func parse_map(text: String) -> Dictionary:
	var w := empty_world()
	var boxes: PackedFloat64Array = w["boxes"]
	var pads: PackedFloat64Array = w["pads"]
	var ramps: PackedFloat64Array = w["ramps"]
	var teles: PackedFloat64Array = w["teles"]
	var movers: PackedFloat64Array = w["movers"]
	for raw in text.split("\n"):
		var line := raw.strip_edges()
		if line == "" or line.begins_with("#"):
			continue
		var f := line.split(" ", false)
		var first := 2 if f[0] == "item" or f[0] == "flag" else 1
		var v: Array[float] = []
		for i in range(first, f.size()):
			v.append(f[i].to_float())
		# The server refuses maps with numbers like these; skip them here too so a
		# broken or hostile map cannot freeze the game.
		var bad := false
		for x in v:
			if is_nan(x) or absf(x) > MAX_COORD:
				bad = true
		var b: Array = []
		if v.size() >= 6:
			b = [v[0], v[1], v[2], v[0] + v[3], v[1] + v[4], v[2] + v[5]]
			if f[0] in ["box", "pad", "ramp", "tele", "mover"] and (v[3] <= 0.0 or v[4] <= 0.0 or v[5] <= 0.0):
				bad = true
		if bad and f[0] != "name":
			continue
		match f[0]:
			"name":
				w["name"] = line.substr(4).strip_edges()
			"box":
				if v.size() >= 6:
					boxes.append_array(b)
			"pad":
				if v.size() >= 9:
					pads.append_array(b + [v[6], v[7], v[8]])
			"ramp":
				if f.size() >= 8 and RAMP_DIRS.has(f[7]):
					ramps.append_array(b + [float(RAMP_DIRS.find(f[7]))])
			"tele":
				if v.size() >= 9:
					teles.append_array(b + [v[6], v[7], v[8]])
			"mover":
				if v.size() >= 10 and movers.size() < 160 and round(v[9] * 60.0) >= 30:
					movers.append_array(b + [v[6], v[7], v[8], round(v[9] * 60.0)])
			"spawn":
				if v.size() >= 3:
					w["spawns"].append(Vector3(v[0], v[1], v[2]))
			"item":
				if f.size() >= 5 and ITEM_KINDS.has(f[1]) and w["items"].size() < 64:
					w["items"].append([ITEM_KINDS.find(f[1]), Vector3(v[0], v[1], v[2])])
			"terminal":
				if f.size() >= 5 and TERM_EFFECTS.has(f[4]) and w["terminals"].size() < 8:
					w["terminals"].append([Vector3(v[0], v[1], v[2]), TERM_EFFECTS.find(f[4])])
			"board":
				if f.size() >= 5 and RAMP_DIRS.has(f[4]) and w["boards"].size() < 8:
					var h := v[4] if v.size() >= 5 and v[4] >= 0.3 and v[4] <= 20.0 else 1.6
					w["boards"].append([Vector3(v[0], v[1], v[2]), RAMP_DIRS.find(f[4]), h])
			"flag":
				if f.size() >= 5 and TEAMS.has(f[1]):
					w["flags"][TEAMS.find(f[1])] = Vector3(v[0], v[1], v[2])
	return w


static func _overlaps(s: PackedFloat64Array, b: PackedFloat64Array, o: int) -> bool:
	for a in 3:
		var h: float = HALF[a]
		if s[a] - h >= b[o + 3 + a] - EPS or s[a] + h <= b[o + a] + EPS:
			return false
	return true


## Fills out[o..o+5] with where mover i is at a tick.
static func mover_at(movers: PackedFloat64Array, i: int, tick: int, out: PackedFloat64Array, o: int) -> void:
	var k := i * 10
	var period := int(movers[k + 9])
	var f := 0.5 - 0.5 * cos(TAU * float((tick & 0xFFFFFFFF) % period) / float(period))
	for a in 3:
		out[o + a] = movers[k + a] + movers[k + 6 + a] * f
		out[o + 3 + a] = movers[k + 3 + a] + movers[k + 6 + a] * f


static func _ramp_height(r: PackedFloat64Array, o: int, px: float, pz: float) -> float:
	var dir := int(r[o + 6])
	var a := 0 if dir < 2 else 2
	var p := px if a == 0 else pz
	var lo := r[o + a]
	var hi := r[o + 3 + a]
	var t: float
	if dir % 2 == 0:
		t = (minf(maxf(p + HALF_W, lo), hi) - lo) / (hi - lo)
	else:
		t = (hi - minf(maxf(p - HALF_W, lo), hi)) / (hi - lo)
	return r[o + 1] + t * (r[o + 4] - r[o + 1])


static func _ramp_over(r: PackedFloat64Array, o: int, px: float, pz: float) -> bool:
	return px + HALF_W > r[o] + EPS and px - HALF_W < r[o + 3] - EPS and pz + HALF_W > r[o + 2] + EPS and pz - HALF_W < r[o + 5] - EPS


static func _push_out(s: PackedFloat64Array, b: PackedFloat64Array, o: int) -> void:
	if not _overlaps(s, b, o):
		return
	var best_a := 0
	var best_d := INF
	for a in 3:
		var h: float = HALF[a]
		var up := b[o + 3 + a] - (s[a] - h)
		var down := (s[a] + h) - b[o + a]
		if up < absf(best_d):
			best_a = a
			best_d = up
		if down < absf(best_d):
			best_a = a
			best_d = -down
	s[best_a] += best_d
	if s[3 + best_a] * best_d < 0.0:
		s[3 + best_a] = 0.0
	if best_a == 1 and best_d > 0.0:
		s[6] = 1.0


static func _accelerate(s: PackedFloat64Array, wx: float, wz: float, wish: float, accel: float, cap: float) -> void:
	var cur := s[3] * wx + s[5] * wz
	var add: float = min(wish, cap) - cur
	if add <= 0.0:
		return
	var a: float = accel * wish * TICK
	if a > add:
		a = add
	s[3] += a * wx
	s[5] += a * wz


## Advances the state by one tick, in place. tick says where the moving platforms are.
static func step(s: PackedFloat64Array, yaw: float, buttons: int, w: Dictionary, gravity := GRAVITY, tick := 0, speed := 1.0) -> void:
	var boxes: PackedFloat64Array = w["boxes"]
	var pads: PackedFloat64Array = w["pads"]
	var ramps: PackedFloat64Array = w["ramps"]
	var teles: PackedFloat64Array = w["teles"]
	var movers: PackedFloat64Array = w["movers"]
	var was_ground := s[6] != 0.0
	var sx := s[0]
	var sy0 := s[1]
	var sz := s[2]

	var nm := movers.size() / 10
	var mv := PackedFloat64Array()
	if nm > 0:
		mv.resize(nm * 6)
		var prev := PackedFloat64Array()
		prev.resize(6)
		for i in nm:
			mover_at(movers, i, tick - 1, prev, 0)
			mover_at(movers, i, tick, mv, i * 6)
			var feet := s[1] - HALF_H
			if was_ground and absf(feet - prev[4]) < 0.02 and s[0] + HALF_W > prev[0] and s[0] - HALF_W < prev[3] and s[2] + HALF_W > prev[2] and s[2] - HALF_W < prev[5]:
				for a in 3:
					s[a] += mv[i * 6 + a] - prev[a]
		for i in nm:
			_push_out(s, mv, i * 6)
	var nb := boxes.size() / 6
	for i in nb:
		_push_out(s, boxes, i * 6)

	var fwd := 0.0
	var side := 0.0
	if buttons & BTN_FWD: fwd += 1.0
	if buttons & BTN_BACK: fwd -= 1.0
	if buttons & BTN_RIGHT: side += 1.0
	if buttons & BTN_LEFT: side -= 1.0
	var sn := sin(yaw)
	var cs := cos(yaw)
	var wx := -sn * fwd + cs * side
	var wz := -cs * fwd - sn * side
	var wl := sqrt(wx * wx + wz * wz)
	var wish := 0.0
	if wl > 0.0:
		wx /= wl
		wz /= wl
		wish = MAX_SPEED * speed

	if was_ground and not (buttons & BTN_JUMP):
		var sp := sqrt(s[3] * s[3] + s[5] * s[5])
		if sp > 0.0:
			var ctl: float = max(sp, STOP_SPEED)
			var ns: float = max(sp - ctl * FRICTION * TICK, 0.0)
			s[3] *= ns / sp
			s[5] *= ns / sp
		_accelerate(s, wx, wz, wish, ACCEL, wish)
	else:
		if was_ground:
			s[4] = JUMP_VEL
		_accelerate(s, wx, wz, wish, AIR_ACCEL, AIR_WISH_CAP)

	s[4] -= gravity * TICK
	if s[4] < -MAX_FALL:
		s[4] = -MAX_FALL

	s[6] = 0.0
	for a: int in [0, 2, 1]:
		var d := s[3 + a] * TICK
		if d == 0.0:
			continue
		s[a] += d
		for i in nb + nm:
			var b := boxes
			var o := i * 6
			if i >= nb:
				b = mv
				o = (i - nb) * 6
			if not _overlaps(s, b, o):
				continue
			if d > 0.0:
				s[a] = b[o + a] - HALF[a]
			else:
				s[a] = b[o + 3 + a] + HALF[a]
				if a == 1:
					s[6] = 1.0
			s[3 + a] = 0.0

	for i in ramps.size() / 7:
		var o := i * 7
		if not _ramp_over(ramps, o, s[0], s[2]) or s[1] + HALF_H <= ramps[o + 1] + EPS:
			continue
		var h := _ramp_height(ramps, o, s[0], s[2])
		var feet := s[1] - HALF_H
		if feet >= h - EPS:
			if was_ground and s[4] <= 0.0 and feet - h < RAMP_STICK:
				s[1] = h + HALF_H
				s[4] = 0.0
				s[6] = 1.0
			continue
		var was_above := _ramp_over(ramps, o, sx, sz) and sy0 - HALF_H >= _ramp_height(ramps, o, sx, sz) - EPS
		if h - feet <= RAMP_STEP or was_above:
			s[1] = h + HALF_H
			if s[4] < 0.0:
				s[4] = 0.0
			s[6] = 1.0
		else:
			s[0] = sx
			s[2] = sz
			s[3] = 0.0
			s[5] = 0.0

	for i in pads.size() / 9:
		var o := i * 9
		if _overlaps(s, pads, o):
			s[3] = pads[o + 6]
			s[4] = pads[o + 7]
			s[5] = pads[o + 8]
			s[6] = 0.0
	for i in teles.size() / 9:
		var o := i * 9
		if _overlaps(s, teles, o):
			s[0] = teles[o + 6]
			s[1] = teles[o + 7] + HALF_H + 0.01
			s[2] = teles[o + 8]
			s[6] = 0.0
			break


static func _ray_box(o: Vector3, d: Vector3, b: PackedFloat64Array, k: int, max_t: float) -> Vector2:
	# returns (entry, exit) along the ray, or (-1, -1) for a miss
	var t0 := 0.0
	var t1 := max_t
	for a in 3:
		if absf(d[a]) < 1e-12:
			if o[a] < b[k + a] or o[a] > b[k + 3 + a]:
				return Vector2(-1, -1)
			continue
		var ta: float = (b[k + a] - o[a]) / d[a]
		var tb: float = (b[k + 3 + a] - o[a]) / d[a]
		t0 = maxf(t0, minf(ta, tb))
		t1 = minf(t1, maxf(ta, tb))
		if t0 > t1:
			return Vector2(-1, -1)
	return Vector2(t0, t1)


## Distance along a ray to the first solid thing in the map, or max_t if it hits nothing.
static func ray_world(o: Vector3, d: Vector3, w: Dictionary, max_t: float, tick := 0) -> float:
	var boxes: PackedFloat64Array = w["boxes"]
	var ramps: PackedFloat64Array = w["ramps"]
	var movers: PackedFloat64Array = w["movers"]
	var best := max_t
	for i in boxes.size() / 6:
		var hit := _ray_box(o, d, boxes, i * 6, best)
		if hit.x >= 0.0:
			best = hit.x
	if movers.size() > 0:
		var mb := PackedFloat64Array()
		mb.resize(6)
		for i in movers.size() / 10:
			mover_at(movers, i, tick, mb, 0)
			var hit := _ray_box(o, d, mb, 0, best)
			if hit.x >= 0.0:
				best = hit.x
	for i in ramps.size() / 7:
		var k := i * 7
		var hit := _ray_box(o, d, ramps, k, best)
		if hit.x < 0.0:
			continue
		# keep only the part of the ray under the slope
		var dir := int(ramps[k + 6])
		var a := 0 if dir < 2 else 2
		var slope := (ramps[k + 4] - ramps[k + 1]) / (ramps[k + 3 + a] - ramps[k + a])
		var f: float
		var g: float
		if dir % 2 == 0:
			f = o.y - ramps[k + 1] - (o[a] - ramps[k + a]) * slope
			g = d.y - d[a] * slope
		else:
			f = o.y - ramps[k + 1] - (ramps[k + 3 + a] - o[a]) * slope
			g = d.y + d[a] * slope
		var t0 := hit.x
		var t1 := hit.y
		if absf(g) < 1e-12:
			if f > 0.0:
				continue
		elif g > 0.0:
			t1 = minf(t1, -f / g)
		else:
			t0 = maxf(t0, -f / g)
		if t0 <= t1:
			best = t0
	return best
