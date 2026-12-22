extends RefCounted
## Player settings, kept in user://settings.cfg.

const PATH := "user://settings.cfg"
const BASE_SENS := 0.0022  # radians per pixel of mouse movement at sensitivity 1
const ACTIONS := [
	["forward", "Move forward"], ["back", "Move back"], ["left", "Strafe left"], ["right", "Strafe right"],
	["jump", "Jump"], ["use", "Breach terminal"], ["chat", "Chat"], ["scores", "Scoreboard"],
	["taunt", "Taunt"], ["watch", "Spectate / join"],
]
const DEFAULT_KEYS := {
	"forward": KEY_W, "back": KEY_S, "left": KEY_A, "right": KEY_D,
	"jump": KEY_SPACE, "use": KEY_E, "chat": KEY_T, "scores": KEY_TAB,
	"taunt": KEY_G, "watch": KEY_F2,
}

static var sens := 1.0
static var fov := 100.0
static var invert_y := false
static var volume := 0.8
static var voice := 1.0
static var effects := 1.0
static var music := 0.5
static var chatter := true  # the announcer's dry remarks
static var record := true   # record matches for replays
static var nick := "player"
static var address := "127.0.0.1:27960"
static var master := "127.0.0.1:27950"
static var keys := DEFAULT_KEYS.duplicate()


static func load_file() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		apply_audio()
		return
	sens = clampf(cfg.get_value("mouse", "sensitivity", sens), 0.05, 10.0)
	invert_y = cfg.get_value("mouse", "invert_y", invert_y)
	fov = clampf(cfg.get_value("video", "fov", fov), 60.0, 140.0)
	volume = clampf(cfg.get_value("audio", "volume", volume), 0.0, 1.0)
	voice = clampf(cfg.get_value("audio", "voice", voice), 0.0, 1.0)
	effects = clampf(cfg.get_value("audio", "effects", effects), 0.0, 1.0)
	music = clampf(cfg.get_value("audio", "music", music), 0.0, 1.0)
	chatter = cfg.get_value("audio", "announcer_remarks", chatter)
	record = cfg.get_value("player", "record_matches", record)
	nick = str(cfg.get_value("player", "nickname", nick))
	address = str(cfg.get_value("player", "last_server", address))
	master = str(cfg.get_value("player", "master_server", master))
	for action: String in DEFAULT_KEYS:
		keys[action] = int(cfg.get_value("keys", action, DEFAULT_KEYS[action]))
	apply_audio()


static func save_file() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("mouse", "sensitivity", sens)
	cfg.set_value("mouse", "invert_y", invert_y)
	cfg.set_value("video", "fov", fov)
	cfg.set_value("audio", "volume", volume)
	cfg.set_value("audio", "voice", voice)
	cfg.set_value("audio", "effects", effects)
	cfg.set_value("audio", "music", music)
	cfg.set_value("audio", "announcer_remarks", chatter)
	cfg.set_value("player", "record_matches", record)
	cfg.set_value("player", "nickname", nick)
	cfg.set_value("player", "last_server", address)
	cfg.set_value("player", "master_server", master)
	for action: String in keys:
		cfg.set_value("keys", action, keys[action])
	cfg.save(PATH)


static func apply_audio() -> void:
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(volume, 0.0001)))


static func down(action: String) -> bool:
	return Input.is_physical_key_pressed(keys[action])


static func key_name(action: String) -> String:
	var code: int = keys[action]
	var shown := DisplayServer.keyboard_get_keycode_from_physical(code)
	return OS.get_keycode_string(shown if shown != 0 else code)
