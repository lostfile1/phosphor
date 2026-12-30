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
# accessibility
static var flashes := 1.0       # strength of screen flashes (hits, pizza time, overvolt shimmer)
static var speed_view := 1.0    # how much the view widens at speed
static var ripples := 1.0       # brightness of the rings of light in the floor
static var palette := 0         # team colours: see PALETTES
static var text_size := 1.0     # scales the menus and HUD
static var captions := false    # show what the announcer says as text
static var damage_arrows := true
static var cross_style := 0     # see CROSS_STYLES
static var cross_size := 1.0
static var cross_color := 0     # see CROSS_COLORS
# controller
static var pad_sens := 1.0      # look speed with the right stick
static var pad_invert := false
static var aim_assist := true   # the view slows a little over an enemy
const PALETTES := [
	["Standard (red and blue)", [Color(1.0, 0.22, 0.15), Color(0.3, 0.5, 1.0)]],
	["Red-green friendly (orange and blue)", [Color(1.0, 0.6, 0.05), Color(0.2, 0.55, 1.0)]],
	["High contrast (yellow and purple)", [Color(1.0, 0.95, 0.2), Color(0.75, 0.3, 1.0)]],
]
const CROSS_STYLES := ["Cross", "Dot", "Circle", "Cross and dot"]
const CROSS_COLORS := [["Cyan", Color(0.45, 1.0, 1.0)], ["White", Color(1, 1, 1)], ["Yellow", Color(1.0, 0.95, 0.2)],
	["Green", Color(0.3, 1.0, 0.3)], ["Magenta", Color(1.0, 0.3, 1.0)]]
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
	flashes = clampf(cfg.get_value("access", "flashes", flashes), 0.0, 1.0)
	speed_view = clampf(cfg.get_value("access", "speed_view", speed_view), 0.0, 1.0)
	ripples = clampf(cfg.get_value("access", "ripples", ripples), 0.0, 1.0)
	palette = clampi(cfg.get_value("access", "palette", palette), 0, PALETTES.size() - 1)
	text_size = clampf(cfg.get_value("access", "text_size", text_size), 0.75, 1.75)
	captions = cfg.get_value("access", "captions", captions)
	damage_arrows = cfg.get_value("access", "damage_arrows", damage_arrows)
	cross_style = clampi(cfg.get_value("access", "crosshair_style", cross_style), 0, CROSS_STYLES.size() - 1)
	cross_size = clampf(cfg.get_value("access", "crosshair_size", cross_size), 0.5, 3.0)
	cross_color = clampi(cfg.get_value("access", "crosshair_color", cross_color), 0, CROSS_COLORS.size() - 1)
	pad_sens = clampf(cfg.get_value("controller", "look_speed", pad_sens), 0.2, 4.0)
	pad_invert = cfg.get_value("controller", "invert", pad_invert)
	aim_assist = cfg.get_value("controller", "aim_assist", aim_assist)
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
	cfg.set_value("access", "flashes", flashes)
	cfg.set_value("access", "speed_view", speed_view)
	cfg.set_value("access", "ripples", ripples)
	cfg.set_value("access", "palette", palette)
	cfg.set_value("access", "text_size", text_size)
	cfg.set_value("access", "captions", captions)
	cfg.set_value("access", "damage_arrows", damage_arrows)
	cfg.set_value("access", "crosshair_style", cross_style)
	cfg.set_value("access", "crosshair_size", cross_size)
	cfg.set_value("access", "crosshair_color", cross_color)
	cfg.set_value("controller", "look_speed", pad_sens)
	cfg.set_value("controller", "invert", pad_invert)
	cfg.set_value("controller", "aim_assist", aim_assist)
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
	if DisplayServer.get_name() == "headless":  # no keyboard layout to ask (tests, servers)
		return OS.get_keycode_string(code)
	var shown := DisplayServer.keyboard_get_keycode_from_physical(code)
	return OS.get_keycode_string(shown if shown != 0 else code)
