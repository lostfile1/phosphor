extends Node
## Background music: a chip-tune loop composed and rendered when the game
## starts, in the same square-wave-and-noise style as the sound effects.
## It speeds up for the last minute of a match (and for the disco ball).

const Sfx = preload("res://sfx.gd")
const Settings = preload("res://settings.gd")

const RATE := 22050
const BPM := 132.0
const VOLUME_DB := -16.0
# A minor: Am, F, C, G, two bars each. Notes are MIDI numbers.
const CHORDS := [[45, 57, 60, 64], [41, 53, 57, 60], [48, 55, 60, 64], [43, 55, 59, 62]]
const ARP := [0, 1, 2, 3, 2, 1, 2, 3]            # which chord note each eighth plays
const BASS := [1, 0, 0, 1, 0, 1, 1, 0]           # eighths the bass plays on
const LEAD := [12, -1, 15, 12, -1, 10, 12, -1, 7, -1, 10, 12, 15, -1, 12, 10]  # semitones over the chord root, -1 rests

var _player := AudioStreamPlayer.new()
var _want_pitch := 1.0
var _ready_stream: AudioStreamWAV


func _ready() -> void:
	add_child(_player)
	WorkerThreadPool.add_task(_compose)  # takes a moment; keep it off the game thread


static func _hz(midi: float) -> float:
	return 440.0 * pow(2.0, (midi - 69.0) / 12.0)


static func _put(track: PackedFloat32Array, at: int, samples: PackedFloat32Array) -> void:
	var n: int = min(samples.size(), track.size() - at)
	for i in n:
		track[at + i] += samples[i]


func _compose() -> void:
	var eighth := 60.0 / BPM / 2.0
	var step := int(eighth * RATE)
	var bars := 8
	var track := PackedFloat32Array()
	track.resize(step * 8 * bars)
	for bar in bars:
		var chord: Array = CHORDS[(bar / 2) % CHORDS.size()]
		for e in 8:
			var at := (bar * 8 + e) * step
			# drums: a low thump on the beat, a tick between
			if e % 4 == 0:
				_put(track, at, Sfx.voice(0.11, 150, 45, 0.5, 0.0))
			elif e % 2 == 0:
				_put(track, at, Sfx.voice(0.05, 100, 100, 0.22, 0.0, 1.0, 1, 2))
			else:
				_put(track, at, Sfx.voice(0.02, 100, 100, 0.1, 0.0, 1.0, 1, 1))
			if BASS[e] == 1:
				var f := _hz(chord[0] - 12 if (bar % 2 == 1 and e >= 6) else chord[0])
				_put(track, at, Sfx.voice(eighth * 0.9, f, f, 0.28, 0.12))
			var a := _hz(chord[ARP[e]] + 12)
			_put(track, at, Sfx.voice(eighth * 0.55, a, a, 0.13, 0.03))
			# the tune comes in on the second half of the loop
			var note: int = LEAD[(bar % 2) * 8 + e]
			if bar >= 4 and note >= 0:
				var l := _hz(chord[0] + 12 + note)
				_put(track, at, Sfx.voice(eighth * 0.8, l, l, 0.16, 0.05, 0.0, 2, 2, 1.0, 6, 0.01))
	for i in track.size():
		track[i] *= 0.8  # headroom: four voices and drums add up
	# each voice has chip-style volume, but the mix of them needs finer steps or the quiet parts crackle
	_ready_stream = Sfx.to_stream(track, true, 63.5)
	_start.call_deferred()


func _start() -> void:
	_player.stream = _ready_stream
	_player.volume_db = -80.0
	_player.play()


## Call every frame: playing says whether a match is on screen; hurry speeds the tune up.
func update(playing: bool, hurry: float) -> void:
	if _player.stream == null:
		return
	var vol := Settings.music if playing else 0.0
	_player.volume_db = VOLUME_DB + linear_to_db(maxf(vol, 0.0001))
	_want_pitch = hurry
	_player.pitch_scale = lerpf(_player.pitch_scale, _want_pitch, 0.05)
