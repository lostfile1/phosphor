extends Node
## Sound effects, all synthesised when the game starts: square waves and stepped
## noise at 4-bit volume, the way early-80s arcade and Vectrex sound chips worked.
## No audio files.
##
##   sfx.play("blaster")                 # heard at full volume (your own sounds)
##   sfx.play_at("boom", position)       # heard from a place in the arena
##   sfx.alarm(true)                     # looping siren on / off

const Settings = preload("res://settings.gd")

const RATE := 22050
const VOLUME_DB := -9.0
const VOLUME_3D_DB := -3.0

var sounds := {}
var _flat: Array[AudioStreamPlayer] = []
var _spatial: Array[AudioStreamPlayer3D] = []
var _alarm := AudioStreamPlayer.new()
var _next_flat := 0
var _next_spatial := 0


func _ready() -> void:
	sounds = build_all()
	for i in 8:
		var p := AudioStreamPlayer.new()
		p.volume_db = VOLUME_DB
		add_child(p)
		_flat.append(p)
	for i in 12:
		var p := AudioStreamPlayer3D.new()
		p.volume_db = VOLUME_3D_DB
		p.unit_size = 14.0
		p.max_distance = 150.0
		add_child(p)
		_spatial.append(p)
	_alarm.volume_db = VOLUME_DB - 5.0
	_alarm.stream = sounds["alarm"]
	add_child(_alarm)


var muted := false  # set while a replay skips ahead


func play(sound: String, pitch := 1.0) -> void:
	if muted:
		return
	var p := _flat[_next_flat]
	_next_flat = (_next_flat + 1) % _flat.size()
	p.stream = sounds[sound]
	p.pitch_scale = pitch
	p.volume_db = VOLUME_DB + linear_to_db(maxf(Settings.effects, 0.0001))
	p.play()


func play_at(sound: String, where: Vector3, pitch := 1.0) -> void:
	if muted:
		return
	var p := _spatial[_next_spatial]
	_next_spatial = (_next_spatial + 1) % _spatial.size()
	p.stream = sounds[sound]
	p.pitch_scale = pitch
	p.position = where
	p.volume_db = VOLUME_3D_DB + linear_to_db(maxf(Settings.effects, 0.0001))
	p.play()


func alarm(on: bool) -> void:
	if on and not _alarm.playing:
		_alarm.volume_db = VOLUME_DB - 5.0 + linear_to_db(maxf(Settings.effects, 0.0001))
		_alarm.play()
	elif not on and _alarm.playing:
		_alarm.stop()


func stop_all() -> void:
	alarm(false)
	for p in _flat:
		p.stop()
	for p in _spatial:
		p.stop()


# ---------------------------------------------------------------- the sound chip

## One voice: a square wave sliding from f0 to f1 Hz mixed with stepped noise.
##   noise: 0 = all tone, 1 = all noise.  hold0/hold1: noise coarseness (bigger = lower rumble).
##   a0/a1: loudness at start and end, curve shapes the fade.  vib: wobble in Hz and depth.
static func voice(dur: float, f0: float, f1: float, a0: float, a1: float, noise := 0.0,
		hold0 := 2.0, hold1 := 2.0, curve := 1.0, vib_hz := 0.0, vib_depth := 0.0) -> PackedFloat32Array:
	var n := int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var phase := 0.0
	var seed := 2463534242
	var nz := 1.0
	var held := 0.0
	for i in n:
		var t := float(i) / n
		var f := f0 * pow(f1 / f0, t)
		if vib_hz > 0.0:
			f *= 1.0 + vib_depth * sin(TAU * vib_hz * i / RATE)
		phase += f / RATE
		var sq := 1.0 if phase - floor(phase) < 0.5 else -1.0
		held += 1.0
		if held >= lerpf(hold0, hold1, t):
			held = 0.0
			seed = (seed * 1103515245 + 12345) & 0x7fffffff
			nz = 1.0 if seed & 0x10000 else -1.0
		out[i] = (sq * (1.0 - noise) + nz * noise) * lerpf(a0, a1, pow(t, curve))
	return out


## A quick run of notes, like a chip-tune jingle.
static func notes(freqs: Array, each: float, amp := 0.4) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for f: float in freqs:
		out.append_array(voice(each, f, f, amp, amp * 0.5))
	return out


static func mix(a: PackedFloat32Array, b: PackedFloat32Array) -> PackedFloat32Array:
	var out := a.duplicate() if a.size() >= b.size() else b.duplicate()
	var short := b if a.size() >= b.size() else a
	for i in short.size():
		out[i] += short[i]
	return out


## steps is how coarse the volume is: 7.5 gives the 16 levels of an old sound chip.
static func to_stream(samples: PackedFloat32Array, loop := false, steps := 7.5) -> AudioStreamWAV:
	var data := PackedByteArray()
	data.resize(samples.size() * 2)
	for i in samples.size():
		var s: float = round(clampf(samples[i], -1.0, 1.0) * steps) / steps
		data.encode_s16(i * 2, int(s * 26000.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.data = data
	if loop:
		wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
		wav.loop_end = samples.size()
	return wav


static func build_all() -> Dictionary:
	var s := {}
	# weapons
	s["blaster"] = to_stream(voice(0.11, 1500, 320, 0.5, 0.0))
	s["rocket"] = to_stream(mix(voice(0.4, 90, 60, 0.5, 0.0, 1.0, 3, 14), voice(0.3, 240, 70, 0.3, 0.0)))
	s["rail"] = to_stream(mix(voice(0.55, 2600, 180, 0.55, 0.0, 0.0, 2, 2, 0.7, 45, 0.25), voice(0.25, 100, 100, 0.3, 0.0, 1.0, 1, 3)))
	s["boom"] = to_stream(mix(voice(0.8, 100, 100, 0.95, 0.0, 1.0, 5, 48, 0.6), voice(0.35, 110, 35, 0.4, 0.0)))
	s["switch"] = to_stream(mix(voice(0.03, 900, 900, 0.3, 0.0), voice(0.05, 100, 100, 0.2, 0.0, 1.0, 4, 4)))
	# you
	s["hit"] = to_stream(voice(0.05, 1900, 1900, 0.4, 0.1))
	s["hurt"] = to_stream(mix(voice(0.2, 150, 70, 0.5, 0.0), voice(0.12, 100, 100, 0.3, 0.0, 1.0, 8, 12)))
	s["jump"] = to_stream(voice(0.08, 300, 540, 0.22, 0.05))
	s["pad"] = to_stream(voice(0.32, 220, 1300, 0.38, 0.0, 0.0, 2, 2, 1.5, 28, 0.08))
	s["death"] = to_stream(voice(0.75, 620, 55, 0.5, 0.0, 0.0, 2, 2, 1.0, 14, 0.12))
	s["frag"] = to_stream(notes([523.0, 659.0, 784.0, 1047.0], 0.065))
	s["burst"] = to_stream(mix(voice(0.4, 100, 100, 0.6, 0.0, 1.0, 2, 20), voice(0.3, 900, 120, 0.3, 0.0)))
	# pickups
	s["health"] = to_stream(notes([660.0, 880.0, 1320.0], 0.06))
	s["ammo"] = to_stream(notes([330.0, 440.0, 660.0], 0.05))
	# terminals
	s["alarm"] = to_stream(notes([880.0, 880.0, 587.0, 587.0], 0.13, 0.45), true)
	s["breach"] = to_stream(mix(voice(0.9, 1400, 70, 0.5, 0.0, 0.0, 2, 2, 1.0, 9, 0.3), voice(0.9, 100, 100, 0.35, 0.0, 1.0, 2, 30)))
	s["restored"] = to_stream(notes([392.0, 523.0, 784.0, 1047.0], 0.09))
	# power-ups
	s["power"] = to_stream(mix(voice(0.45, 180, 1500, 0.4, 0.0, 0.0, 2, 2, 1.0, 24, 0.12), notes([523.0, 784.0, 1047.0, 1568.0], 0.06, 0.25)))
	s["power_end"] = to_stream(voice(0.07, 1200, 1200, 0.3, 0.1))
	s["burn"] = to_stream(mix(voice(0.25, 100, 100, 0.45, 0.0, 1.0, 1, 3), voice(0.18, 700, 300, 0.25, 0.0)))
	# the Pizza Box
	s["pizza_spawn"] = to_stream(notes([784.0, 988.0, 1175.0, 1568.0, 1175.0, 1568.0], 0.08))
	s["pizza_taken"] = to_stream(notes([1047.0, 523.0, 1047.0, 523.0, 1047.0, 523.0], 0.07, 0.45))
	s["pizza"] = to_stream(mix(voice(1.7, 900, 38, 0.6, 0.0, 0.0, 2, 2, 1.0, 6, 0.35), voice(1.7, 100, 100, 0.75, 0.0, 1.0, 3, 64, 0.7)))
	return s
