extends Node
## The arena's robot voice: a small formant speech synthesiser in the spirit of
## early-80s home computer speech (SAM, Speak & Spell). Original code, no samples.
##
##   announcer.say("you have taken the lead")
##
## Words in DICT use hand-written sounds; anything else (player names) goes
## through simple spelling rules, so it will say any nickname, badly, like the
## real thing did.

const Settings = preload("res://settings.gd")

const RATE := 22050
const PITCH := 112.0     # voice pitch in Hz
const SPEED := 0.85       # higher is faster
const BITS := 6          # output resolution; lower is crunchier
const VOLUME_DB := -4.0
const MAX_QUEUE := 3

# Sound table. Voiced sounds: [f1, f2, f3, a1, a2, a3, ms].
const VOICED := {
	"IY": [270, 2290, 3010, 1.0, 0.45, 0.25, 125], "IH": [390, 1990, 2550, 1.0, 0.5, 0.2, 95],
	"EH": [530, 1840, 2480, 1.0, 0.55, 0.2, 105], "AE": [660, 1720, 2410, 1.0, 0.6, 0.2, 125],
	"AA": [730, 1090, 2440, 1.0, 0.7, 0.15, 135], "AH": [640, 1190, 2390, 1.0, 0.65, 0.15, 95],
	"AX": [500, 1400, 2400, 0.8, 0.5, 0.12, 65], "AO": [570, 840, 2410, 1.0, 0.75, 0.1, 135],
	"UH": [440, 1020, 2240, 1.0, 0.6, 0.1, 95], "UW": [300, 870, 2240, 1.0, 0.55, 0.08, 125],
	"ER": [490, 1350, 1690, 1.0, 0.6, 0.25, 125],
	"L": [360, 1300, 2700, 0.6, 0.3, 0.08, 70], "R": [310, 1060, 1380, 0.6, 0.35, 0.15, 80],
	"W": [290, 610, 2150, 0.6, 0.35, 0.05, 70], "Y": [260, 2070, 3020, 0.55, 0.3, 0.12, 60],
	"M": [250, 1100, 2100, 0.5, 0.12, 0.04, 80], "N": [250, 1450, 2300, 0.5, 0.14, 0.04, 70],
	"NG": [250, 2000, 2600, 0.5, 0.12, 0.04, 80],
}
# Hissing sounds: [noise centre Hz, noise width Hz, loudness, ms, voiced underneath]
const NOISY := {
	"S": [6500, 2500, 0.55, 110, false], "SH": [3000, 1300, 0.65, 110, false],
	"F": [7500, 6000, 0.32, 100, false], "TH": [7000, 6000, 0.16, 85, false],
	"HH": [1500, 1500, 0.22, 65, false],
	"Z": [6500, 2500, 0.3, 85, true], "ZH": [3000, 1300, 0.35, 85, true],
	"V": [7500, 6000, 0.12, 70, true], "DH": [7000, 6000, 0.1, 60, true],
}
# Stops: [burst centre Hz, voiced, second-formant target for the glide into the next sound]
const STOPS := {
	"P": [900, false, 900], "T": [4500, false, 1750], "K": [2100, false, 2200],
	"B": [700, true, 900], "D": [3500, true, 1750], "G": [1900, true, 2200],
}
# Sounds built from others.
const COMBOS := {
	"EY": ["EH", "IY"], "AY": ["AA", "IY"], "OW": ["AO", "UW"], "AW": ["AA", "UW"], "OY": ["AO", "IY"],
	"CH": ["T", "SH"], "JH": ["D", "ZH"],
}

const DICT := {
	"fight": "F AY T", "excellent": "EH K S AX L AX N T", "impressive": "IH M P R EH S IH V",
	"you": "Y UW", "have": "HH AE V", "has": "HH AE Z", "taken": "T EY K AX N", "lost": "L AO S T",
	"the": "DH AX", "lead": "L IY D", "on": "AO N", "a": "AX", "killing": "K IH L IH NG",
	"spree": "S P R IY", "entered": "EH N T ER D", "arena": "AX R IY N AX", "welcome": "W EH L K AH M",
	"to": "T UW", "phosphor": "F AA S F ER", "left": "L EH F T", "tied": "T AY D", "for": "F AO R",
	"fragged": "F R AE G D", "by": "B AY", "rampage": "R AE M P EY JH", "unstoppable": "AH N S T AA P AX B AX L",
	"dominating": "D AA M IH N EY T IH NG", "denied": "D IH N AY D", "perfect": "P ER F EH K T",
	"zero": "Z IY R OW", "one": "W AH N", "two": "T UW", "three": "TH R IY", "four": "F AO R",
	"five": "F AY V", "six": "S IH K S", "seven": "S EH V AX N", "eight": "EY T", "nine": "N AY N",
	"warning": "W AO R N IH NG", "terminal": "T ER M IH N AX L", "breach": "B R IY CH",
	"breached": "B R IY CH T", "blackout": "B L AE K AW T", "low": "L OW", "gravity": "G R AE V IH T IY",
	"all": "AO L", "players": "P L EY ER Z", "revealed": "R IH V IY L D", "system": "S IH S T AX M",
	"restored": "R IH S T AO R D",
	"pizza": "P IY T S AX", "box": "B AA K S", "time": "T AY M", "its": "IH T S", "appeared": "AX P IH R D",
	"red": "R EH D", "blue": "B L UW", "flag": "F L AE G", "dropped": "D R AA P T", "returned": "R IH T ER N D",
	"captured": "K AE P CH ER D", "team": "T IY M", "scores": "S K AO R Z", "wins": "W IH N Z", "match": "M AE CH",
	"draw": "D R AO", "minute": "M IH N IH T", "remaining": "R IH M EY N IH NG",
	"that": "DH AE T", "was": "W AH Z", "nicely": "N AY S L IY", "done": "D AH N", "user": "Y UW Z ER",
	"error": "EH R ER", "try": "T R AY", "moving": "M UW V IH NG", "considered": "K AX N S IH D ER D",
	"dodging": "D AA JH IH NG", "are": "AA R", "still": "S T IH L", "there": "DH EH R", "this": "DH IH S",
	"way": "W EY", "hello": "HH AX L OW", "mind": "M AY N D", "gap": "G AE P", "first": "F ER S T",
	"blood": "B L AH D", "well": "W EH L", "too": "T UW", "slow": "S L OW", "catch": "K AE CH", "me": "M IY",
	"boring": "B AO R IH NG", "disco": "D IH S K OW", "ball": "B AO L", "says": "S EH Z", "missed": "M IH S T",
	"again": "AX G EH N", "ouch": "AW CH", "nice": "N AY S", "watching": "W AA CH IH NG", "now": "N AW",
	"over": "OW V ER", "here": "HH IH R", "is": "IH Z",
	"overvolt": "OW V ER V OW L T", "afterburner": "AE F T ER B ER N ER", "ghost": "G OW S T", "burn": "B ER N",
	"in": "IH N", "power": "P AW ER", "faded": "F EY D IH D", "burned": "B ER N D",
	"player": "P L EY ER", "bot": "B AA T", "ready": "R EH D IY", "go": "G OW",
}
const DIGITS := ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]

# Spelling rules for unknown words, longest patterns first.
const SPELL := [
	["tion", "SH AX N"], ["igh", "AY"], ["sch", "S K"], ["tch", "CH"],
	["ch", "CH"], ["sh", "SH"], ["th", "TH"], ["ph", "F"], ["wh", "W"], ["ck", "K"], ["ng", "NG"],
	["qu", "K W"], ["oo", "UW"], ["ee", "IY"], ["ea", "IY"], ["ai", "EY"], ["ay", "EY"], ["oa", "OW"],
	["ou", "AW"], ["ow", "OW"], ["oi", "OY"], ["oy", "OY"], ["au", "AO"], ["aw", "AO"], ["er", "ER"],
	["ir", "ER"], ["ur", "ER"], ["ar", "AA R"], ["or", "AO R"], ["ie", "IY"], ["ey", "IY"],
	["a", "AE"], ["b", "B"], ["c", "K"], ["d", "D"], ["e", "EH"], ["f", "F"], ["g", "G"], ["h", "HH"],
	["i", "IH"], ["j", "JH"], ["k", "K"], ["l", "L"], ["m", "M"], ["n", "N"], ["o", "AA"], ["p", "P"],
	["q", "K"], ["r", "R"], ["s", "S"], ["t", "T"], ["u", "AH"], ["v", "V"], ["w", "W"], ["x", "K S"],
	["y", "IH"], ["z", "Z"],
]
const LONG_VOWEL := {"a": "EY", "e": "IY", "i": "AY", "o": "OW", "u": "UW"}

var _player := AudioStreamPlayer.new()
var _queue: Array[AudioStreamWAV] = []
var _cache := {}
var _mutex := Mutex.new()


func _ready() -> void:
	_player.volume_db = VOLUME_DB
	add_child(_player)
	_player.finished.connect(_next)


## Speaks a line. Lines queue up; if too many are waiting, new ones are dropped.
var muted := false  # set while a replay skips ahead, so it does not chatter
signal spoken(text: String)  # each line as it is queued, for captions


func say(text: String) -> void:
	if muted:
		return
	if _queue.size() >= MAX_QUEUE:
		return
	spoken.emit(text)
	var clean := ""
	for ch in text.to_lower():
		clean += ch if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") else " "
	text = clean.strip_edges()
	if _cache.has(text):
		_enqueue(_cache[text])
	else:
		WorkerThreadPool.add_task(_make.bind(text))  # synthesis takes a moment, keep it off the game thread


## Speaks a line at once, dropping anything waiting or playing.
func say_now(text: String) -> void:
	_queue.clear()
	_player.stop()
	say(text)


func _make(text: String) -> void:
	var wav := render(text)
	_mutex.lock()
	_cache[text] = wav
	_mutex.unlock()
	_enqueue.call_deferred(wav)


func _enqueue(wav: AudioStreamWAV) -> void:
	_queue.append(wav)
	if not _player.playing:
		_next()


func _next() -> void:
	if _queue.is_empty():
		return
	_player.stream = _queue.pop_front()
	_player.volume_db = VOLUME_DB + linear_to_db(maxf(Settings.voice, 0.0001))
	_player.play()


# ---------------------------------------------------------------- text to sounds

static func word_sounds(word: String) -> Array:
	if DICT.has(word):
		return Array(DICT[word].split(" "))
	var out: Array = []
	var n := word.length()
	var i := 0
	while i < n:
		var ch := word[i]
		if ch >= "0" and ch <= "9":
			out.append_array(word_sounds(DIGITS[int(ch)]))
			i += 1
			continue
		if ch < "a" or ch > "z":
			i += 1
			continue
		# "magic e": vowel, consonant, final e -> long vowel (name, time, home)
		if LONG_VOWEL.has(ch) and i == n - 3 and word[n - 1] == "e" and not LONG_VOWEL.has(word[n - 2]) and n > 3:
			out.append(LONG_VOWEL[ch])
			i += 1
			continue
		if ch == "e" and i == n - 1 and n > 2 and not out.is_empty():
			break  # silent final e
		if i + 1 < n and word[i + 1] == ch and not LONG_VOWEL.has(ch):
			i += 1  # double consonant sounds once
			continue
		if ch == "c" and i + 1 < n and word[i + 1] in "eiy":
			out.append("S")
			i += 1
			continue
		if ch == "y" and i == 0:
			out.append("Y")
			i += 1
			continue
		if ch == "y" and i == n - 1:
			out.append("IY")
			i += 1
			continue
		if ch == "o" and i == n - 1:
			out.append("OW")
			i += 1
			continue
		for rule: Array in SPELL:
			var pat: String = rule[0]
			if word.substr(i, pat.length()) == pat:
				out.append_array(rule[1].split(" "))
				i += pat.length()
				break
	return out


## Turns sounds into segments: [f1, f2, f3, a1, a2, a3, noise_hz, noise_width, noise_amp, ms]
static func _segments(text: String) -> Array:
	var segs: Array = []
	for word in text.split(" ", false):
		var sounds: Array = []
		for s: String in word_sounds(word):
			if COMBOS.has(s):
				sounds.append_array(COMBOS[s])
			else:
				sounds.append(s)
		for s: String in sounds:
			if VOICED.has(s):
				var v: Array = VOICED[s]
				segs.append([v[0], v[1], v[2], v[3], v[4], v[5], 0, 0, 0.0, v[6]])
			elif NOISY.has(s):
				var z: Array = NOISY[s]
				var a := 0.3 if z[4] else 0.0
				segs.append([250, 1500, 2500, a, a * 0.2, 0.0, z[0], z[1], z[2], z[3]])
			elif STOPS.has(s):
				var p: Array = STOPS[s]
				if p[1]:  # voiced: a quiet hum while the mouth is closed, then a soft pop
					segs.append([200, p[2], 2400, 0.22, 0.03, 0.0, 0, 0, 0.0, 45])
					segs.append([300, p[2], 2400, 0.4, 0.2, 0.0, p[0], 2000, 0.35, 12])
				else:     # unvoiced: silence, a sharp burst, a puff of air
					segs.append([300, p[2], 2400, 0.0, 0.0, 0.0, 0, 0, 0.0, 55])
					segs.append([300, p[2], 2400, 0.0, 0.0, 0.0, p[0], 2000, 1.0, 20])
					segs.append([300, p[2], 2400, 0.0, 0.0, 0.0, 1500, 1500, 0.16, 22])
		segs.append([300, 1500, 2500, 0.0, 0.0, 0.0, 0, 0, 0.0, 35])  # short gap between words
	return segs


# ---------------------------------------------------------------- sounds to samples

static func render(text: String) -> AudioStreamWAV:
	var data := render_samples(text)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.data = data
	return wav


static func render_samples(text: String) -> PackedByteArray:
	var segs := _segments(text)
	# Lay the segments out as 5 ms frames, then smooth so sounds glide into each other.
	const FRAME := 110
	var tracks: Array = []  # one PackedFloat32Array per parameter
	for k in 9:
		tracks.append(PackedFloat32Array())
	for seg: Array in segs:
		var frames: int = max(1, int(round(seg[9] / SPEED / 5.0)))
		for f in frames:
			for k in 9:
				tracks[k].append(seg[k])
	var nf: int = tracks[0].size()
	for k in 9:
		var passes := 2 if k < 3 else 1  # formants glide more than loudness does
		if k == 6 or k == 7:
			continue  # noise colour switches instantly
		for p in passes:
			var src: PackedFloat32Array = tracks[k]
			var dst := PackedFloat32Array()
			dst.resize(nf)
			for i in nf:
				var a: float = src[max(i - 2, 0)] + src[max(i - 1, 0)] + src[i] + src[min(i + 1, nf - 1)] + src[min(i + 2, nf - 1)]
				dst[i] = a / 5.0
			tracks[k] = dst

	var total := nf * FRAME
	var out := PackedByteArray()
	out.resize(total * 2)
	var levels := float((1 << BITS) / 2 - 1)
	var t := 0.0            # time since the current voice pulse began
	var period := 1.0 / PITCH
	var y1 := 0.0           # noise filter memory
	var y2 := 0.0
	var seed := 12345
	for f in nf:
		var f1: float = tracks[0][f] * TAU
		var f2: float = tracks[1][f] * TAU
		var f3: float = tracks[2][f] * TAU
		var a1: float = tracks[3][f]
		var a2: float = tracks[4][f]
		var a3: float = tracks[5][f]
		var na: float = tracks[8][f]
		var c1 := 0.0
		var c2 := 0.0
		var ng := 0.0
		if na > 0.001 and tracks[6][f] > 0.0:
			var r := exp(-PI * tracks[7][f] / RATE)
			c1 = 2.0 * r * cos(TAU * tracks[6][f] / RATE)
			c2 = -r * r
			ng = (1.0 - r) * 2.5
		# pitch falls gently through the line, like a flat robotic statement
		period = 1.0 / (PITCH * (1.06 - 0.16 * float(f) / nf))
		var voiced := a1 > 0.001
		for i in FRAME:
			var s := 0.0
			if voiced:
				# each pulse restarts the three tones, which is what gives the buzzy robot sound
				var env := exp(-t * 260.0)
				s = (a1 * sin(f1 * t) + a2 * sin(f2 * t) + (a3 if sin(f3 * t) >= 0.0 else -a3)) * env
				t += 1.0 / RATE
				if t >= period:
					t -= period
			if ng > 0.0:
				seed = (seed * 1103515245 + 12345) & 0x7fffffff
				var white := float(seed >> 8) / 4194304.0 - 1.0
				var y := white * ng + c1 * y1 + c2 * y2
				y2 = y1
				y1 = y
				s += y * na * (1.0 if not voiced or t < period * 0.6 else 0.3)
			s = clampf(s * 0.5, -1.0, 1.0)
			s = round(s * levels) / levels  # coarse steps for the old-chip crunch
			out.encode_s16((f * FRAME + i) * 2, int(s * 30000.0))
	return out
