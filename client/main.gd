extends Node3D
## Phosphor client: networking, prediction, vector rendering, trails and HUD.
## Run with "-- --bot" to make this client run around by itself (handy for
## watching another player's trail when testing alone).

# Scripts load each other directly (no class_name), so the game runs even if
# Godot has never scanned the project.
const Sim = preload("res://sim.gd")
const Lines = preload("res://lines.gd")
const MapDraw = preload("res://map_draw.gd")
const Announcer = preload("res://announcer.gd")
const Sfx = preload("res://sfx.gd")
const Settings = preload("res://settings.gd")
const Panels = preload("res://panels.gd")
const VectorFont = preload("res://vector_font.gd")
const Music = preload("res://music.gd")
const Offline = preload("res://offline.gd")
const Replay = preload("res://replay.gd")
const MapEditor = preload("res://editor.gd")

const PROTO := 11
const DEFAULT_PORT := 27960
const EYE := 0.7
const INTERP_TICKS := 5.0

const TRAIL_LIFE := 3.0        # seconds an afterimage takes to fade
const TRAIL_MIN_SPEED := 4.0   # below this you leave no trail
const TRAIL_SPACING := 0.4
const GLOW_FULL_SPEED := 13.0  # speed at which a player is fully lit
const GLOW_DECAY := 1.3        # how fast a player dims after slowing down
const DIM := 0.10              # brightness when standing still

# name, ticks between shots, colour, seconds the beam stays on screen.
# Cooldowns must match the weapons table in server/combat.go.
const WEAPONS := [
	["BLASTER", 6, Color(1.0, 0.85, 0.3), 0.10],
	["ROCKETS", 48, Color(1.0, 0.45, 0.15), 0.0],
	["RAILGUN", 90, Color(0.4, 1.0, 0.55), 0.9],
	["PIZZA BOX", 30, Color(1.0, 0.85, 0.1), 0.0],
]
const W_ROCKET := 1
const W_RAIL := 2
const W_PIZZA := 3
const W_BURN := 4  # burn-in trail frags
const POWER_NAMES := ["OVERVOLT", "AFTERBURNER", "GHOST", "BURN-IN"]
const POWER_WORDS := ["overvolt", "afterburner", "ghost", "burn in"]
const P_OVERVOLT := 0
const P_AFTERBURNER := 1
const P_GHOST := 2
const P_BURN := 3
const BURN_TINT := Color(1.0, 0.75, 0.45)  # a burn-in trail glows white-hot
const KEY_FILE := "user://identity.key"
const DENY_REASONS := ["", "Server runs a different version of the game", "Server could not read your key", "Server refused your key signature", "You are banned from this server", "You were kicked from the server",
	"That server needs a password: type it in the Password box (or check it)", "The server shut down"]


enum { MENU, JOINING, LOADING, PLAYING }

var mode := MENU
var udp := PacketPeerUDP.new()
var bot := false
var my_id := -1
var chunk_count := 0
var next_chunk := 0
var map_bytes := PackedByteArray()
var map_name := ""
var resend := 0.0
var last_heard := 0.0
var last_snap_tick := 0

var world := Sim.empty_world()  # the map: see Sim.parse_map
var map_serial := -1            # which map we have loaded; the server bumps it on every map change
var loading_serial := -1
var base_tick := 0              # server tick of the last snapshot, and the input it had seen by then:
var base_ack := 0               # together they say which tick each of our later inputs will run on

var match_mode := 0             # 0 free for all, 1 team deathmatch, 2 capture the flag
var match_phase := 0            # 0 playing, 1 intermission
var match_left := 0             # seconds
var frag_limit := 0
var cap_limit := 0
var team_score := [0, 0]
var match_winner := 255
var ballot: Array = []          # map vote: [name, votes]
var minute_called := false
var roster := {}                # id -> [team, frags, deaths, ping]
var flag_state: Array = [[0, 0, Vector3.ZERO], [0, 0, Vector3.ZERO]]  # per team: state, carrier, position
var flag_nodes: Array[MeshInstance3D] = []
var chat_log: Array = []        # [text, time]
var chatting := false
var chat_edit: LineEdit
var hud_chat: Label
var hud_over: Label
var score_panel: PanelContainer
var score_grid: GridContainer
var score_you: Label            # the end screen's line about you: accuracy, nemesis, favourite target
var match_stats := {}            # id -> what they did this match, sent at the end
var score_title: Label
var scores_at := -10.0
var overlay: CenterContainer
var settings_panel: Control
var browser: Control
var settings_btn: Button
var state := PackedFloat64Array([0, 0, 0, 0, 0, 0, 0])
var prev_pos := Vector3.ZERO
var view_fix := Vector3.ZERO  # a server correction, eased out on screen instead of snapping
const PAD_DEAD := 0.18          # stick dead zone
var pad_used := -100.0          # when a controller was last touched (seconds); long ago at the start
var have_state := false
var yaw := 0.0
var pitch := 0.0
var seq := 0
var pending: Array = []        # unacknowledged inputs: [seq, yaw, pitch, buttons]
var my_glow := 0.0
var my_trail: Trail

var weapon := 0
var ammo := [0, 0, 0, 0]       # by weapon, from the server; the blaster needs none, the pizza box is 0 or 1
var pizza_state := 0           # 0 none, 1 lying in the arena, 2 held
var pizza_who := 0
var pizza_arm := 0             # seconds until the holder can open it
var pizza_node: MeshInstance3D
var pizza_flash := 0.0
var pizza_note_time := -10.0
var hud_pizza: ColorRect
var items: Array = []          # [kind, position]
var item_nodes: Array[MeshInstance3D] = []
var crypto := Crypto.new()
var key: CryptoKey             # this player's identity (see server/auth.go)
var auth_packet := PackedByteArray()
var announcer := Announcer.new()
var sfx := Sfx.new()
var music := Music.new()

const TAUNTS := ["too slow", "is that all", "catch me", "boring"]
var ripples: Array = []        # rings of light running through the map's lines: [centre, start time, strength]
var ripple_next := 0
var marks: Array = []          # scorch rings left by rockets: [position, time]
var debris: Array = []         # pieces of fragged players: [start, velocity, colour, time, direction]
var board_nodes: Array[MeshInstance3D] = []
var board_shown := ["", "", ""]   # the text on each row, so only a changed row is rebuilt
var board_rows: Array[ArrayMesh] = [ArrayMesh.new(), ArrayMesh.new(), ArrayMesh.new()]  # shared by every wall
var board_roots: Array[Node3D] = []
var board_at := -10.0
var banner := ""               # short-lived headline for the scoreboard walls
var banner_until := -10.0
var disco_state := 0           # 0 none, 1 ball lying in the arena, 2 party on
var disco_left := 0
var disco_node: MeshInstance3D
var disco_was := false
var spectating := false
var offline_pid := -1           # the private server Play Offline started, if any
var offline_panel: Control
var offline_retry: Array = []    # how the offline server was started, to try again on another port
var offline_extra: Array = []    # more server options for this offline game (the tutorial's)
var tut_on := false              # playing the tutorial
var tut_step := 0
var tut_since := 0.0             # when this step began
var tut_hold := 0.0              # how long a step's condition has held
var tut_start := Vector3.ZERO
var hud_tut: Label
var recorder := Replay.new()
var replaying := false          # watching a recording instead of playing
var rp: Dictionary = {}          # the recording: map text, times, packets
var rp_index := 0
var rp_time := 0.0
var rp_speed := 1.0
var rp_paused := false
var replay_panel: Control
const RP_SPEEDS := [0.25, 0.5, 1.0, 2.0, 4.0]
var my_powers := [0, 0, 0, 0]  # seconds left on each of our power-ups
var my_burn_shown := false
var hud_power: Label
var hud_volt: ColorRect
var spec_pos := Vector3.ZERO
var spec_follow := -1
var gun_spin_until := -10.0
var quip_time := -100.0
var death_streak := 0
var idle_ticks := 0
var first_blood := false
var shown_weapon := 0
var health_gained := false
var known_ids := {}
var roster_seen := false
var streaks := {}
var last_frag_time := -10.0
var i_lead := false
var editor: Node
var cool := 0                  # ticks until the next shot is allowed
var health := 100
var frags := {}
var rockets := {}              # id -> [position, velocity, time received]
var beams: Array = []          # [from, to, colour, start time, life]
var booms: Array = []          # bursts: [position, start time, colour]
var sparks: Array = []         # beam impacts: [position, start time, colour]
var terminals: Array = []      # [position, effect]
var term_nodes: Array[MeshInstance3D] = []
var term_states: Array = []    # [state, who, progress] per terminal, from the server
var low_grav := false
var recoil := 0.0
var flash := 0.0
var feed: Array = []           # kill feed: [text, time]
var last_event := 0
var hit_time := -10.0
var death_msg := ""
var death_time := -10.0

var players := {}              # other players by id
var names := {}
var server_tick := 0.0
var bot_ticks := 0
var shot_path := ""
var shot_tick := 250
var bot_use := false
var bot_watch := false
var watch_time := 0.0
var bot_walk := false
var bot_chaos := false
var test_buttons := -1            # test hook: buttons to hold, in place of the keyboard
var test_server := ""
var bad_welcomes := 0
var perf_on := false             # --perf: time each part of the frame (test output)
var perf_acc := {}               # part -> [total microseconds, worst, count]
var perf_since := 0.0
var serial_misses := 0
var bot_worst := 0.0
var bot_fix := 0.0

var cam: Camera3D
var map_root: Node3D
var fx_mesh := ArrayMesh.new()
var fxl: Lines
var player_mesh: ArrayMesh
var stars: MeshInstance3D
var guns: Array[MeshInstance3D] = []

var menu: Control
var name_edit: LineEdit
var addr_edit: LineEdit
var menu_msg: Label
var hud: Control
var hud_speed: Label
var hud_glow: Label
var hud_info: Label
var hud_roster: Label
var leave_btn: Button
var cross: Control               # crosshair, hit marker and damage arrows, drawn each frame
var hurt_from: Array = []        # [attacker position, time] for the damage arrows
var hud_caption: Label
var captions: Array = []         # [text, time] of recent announcer lines
var pass_edit: LineEdit
var hud_status: Label
var hud_feed: Label
var hud_center: Label
var hud_alert: Label
var hud_prompt: Label
var hud_flash: ColorRect


## One player's afterimage. Lines are only added at the head and dropped at the
## tail; the fading itself happens in the line shader.
class Trail:
	var lines := Lines.new()
	var times: Array[float] = []   # when each point was laid down
	var counts: Array[int] = []    # how many lines came with each point
	var last := Vector3.ZERO
	var mesh := ArrayMesh.new()
	var node := MeshInstance3D.new()
	var mat: ShaderMaterial


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg == "--bot":
			bot = true
		elif arg.begins_with("--tutorial-test="):  # test hook: go through the tutorial
			_tutorial_test.call_deferred(arg.substr(16))
		elif arg == "--pad-test":  # test hook: play with simulated controller input
			_pad_test.call_deferred()
		elif arg.begins_with("--bigtext-test="):  # test hook: menus and HUD at the largest text size
			_bigtext_test.call_deferred(arg.substr(15))
		elif arg.begins_with("--access-test="):  # test hook: pictures with the accessibility options on
			_access_test.call_deferred(arg.substr(14))
		elif arg.begins_with("--replay-test="):  # test hook: record a stretch of a match, then watch it back
			bot = true
			_replay_test.call_deferred(arg.substr(14))
		elif arg.begins_with("--offline-test="):  # test hook: start an offline match, look, leave
			_offline_test.call_deferred(arg.substr(15))
		elif arg.begins_with("--powers-test="):  # test hook: a close look at power-ups and a burn-in trail
			_powers_test.call_deferred(arg.substr(14))
		elif arg.begins_with("--ui-test="):
			_ui_test.call_deferred(arg.substr(10))
		elif arg.begins_with("--editor-test="):
			_open_editor.call_deferred()
			(func() -> void: editor.self_test(arg.substr(14))).call_deferred()
		elif arg.begins_with("--server="):  # test hook: which server the test client joins
			test_server = arg.substr(9)
		elif arg == "--render-bench":  # test hook: frames per second from a fixed spot, with settings changed
			_render_bench.call_deferred()
		elif arg == "--perf":
			perf_on = true
		elif arg == "--chaos":  # bot that also chats, taunts, votes, watches, breaches and switches at random
			bot = true
			bot_chaos = true
		elif arg == "--walk":  # bot that runs along the ground in circles without jumping
			bot = true
			bot_walk = true
		elif arg == "--watch":  # test hook: become a spectator, follow someone, save a picture
			bot_watch = true
		elif arg == "--use":  # bot that stands still holding the use key
			bot = true
			bot_use = true
		elif arg.begins_with("--shot-tick="):
			shot_tick = arg.substr(12).to_int()
		elif arg.begins_with("--shot="):  # bot that saves a screenshot after 5 seconds
			bot = true
			shot_path = arg.substr(7)
	Settings.load_file()
	_load_key()
	add_child(announcer)
	announcer.spoken.connect(func(text: String) -> void:
		captions.append([text, _now()])
		if captions.size() > 3:
			captions.pop_front())
	add_child(sfx)
	add_child(music)
	for i in 8:
		ripples.append([Vector3.ZERO, -100.0, 0.0])
	_build_world()
	_build_ui()
	_pad_menus()
	_apply_access()
	get_window().size_changed.connect(_apply_access)
	if test_server != "":
		addr_edit.text = test_server
	_show_menu("")
	if bot:
		name_edit.text = "bot"
		_connect_pressed()


# ---------------------------------------------------------------- scene setup

func _load_key() -> void:
	key = CryptoKey.new()
	if not FileAccess.file_exists(KEY_FILE) or key.load(KEY_FILE) != OK:
		key = crypto.generate_rsa(2048)
		key.save(KEY_FILE)


func _build_world() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
	env.glow_enabled = true
	env.glow_intensity = 0.9
	env.glow_bloom = 0.15
	env.glow_hdr_threshold = 0.85
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	cam = Camera3D.new()
	cam.fov = 100.0
	cam.near = 0.08
	cam.far = 400.0
	add_child(cam)

	var fx := MeshInstance3D.new()
	fx.mesh = fx_mesh
	fx.material_override = Lines.material(4.5)
	fx.custom_aabb = AABB(Vector3(-2000, -2000, -2000), Vector3(4000, 4000, 4000))
	add_child(fx)
	my_trail = _trail_new(Color(0.5, 1.0, 1.0), 0.35)

	# a sky of faint dots, so there is something to steer by in mid-air
	var sl := Lines.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for i in 260:
		var d := Vector3(rng.randfn(), absf(rng.randfn()) * 0.9 + 0.05, rng.randfn()).normalized() * 340.0
		var g := rng.randf_range(0.15, 0.6)
		sl.add(d, d + Vector3(0, 1.4, 0), Color(g * 0.7, g * 0.85, g))
	stars = Lines.node(sl, Lines.material(2.4))
	stars.custom_aabb = AABB(Vector3(-400, -400, -400), Vector3(800, 800, 800))
	add_child(stars)

	# the weapon in your hand, drawn over everything
	for w in WEAPONS.size():
		var gl := Lines.new()
		var white := Color.WHITE
		if w == 0:
			MapDraw.box_edges(gl, Vector3(-0.035, -0.04, -0.42), Vector3(0.035, 0.04, 0.05), white)
			MapDraw.box_edges(gl, Vector3(-0.025, -0.14, -0.05), Vector3(0.025, -0.04, 0.03), white)
		elif w == 1:
			MapDraw.box_edges(gl, Vector3(-0.07, -0.07, -0.5), Vector3(0.07, 0.07, 0.1), white)
			MapDraw.box_edges(gl, Vector3(-0.09, -0.09, -0.56), Vector3(0.09, 0.09, -0.5), white)
		elif w == 3:  # the box, held flat out in front
			MapDraw.box_edges(gl, Vector3(-0.2, -0.02, -0.5), Vector3(0.2, 0.02, -0.1), white)
			gl.add(Vector3(-0.2, 0.02, -0.5), Vector3(0.2, 0.02, -0.1), white)
			gl.add(Vector3(0.2, 0.02, -0.5), Vector3(-0.2, 0.02, -0.1), white)
		else:
			MapDraw.box_edges(gl, Vector3(-0.025, -0.03, -0.8), Vector3(0.025, 0.03, 0.1), white)
			gl.add(Vector3(-0.05, 0.05, -0.75), Vector3(-0.05, 0.05, -0.1), white)
			gl.add(Vector3(0.05, 0.05, -0.75), Vector3(0.05, 0.05, -0.1), white)
		var gun := Lines.node(gl, Lines.material(3.0, WEAPONS[w][2], true))
		gun.visible = false
		cam.add_child(gun)
		guns.append(gun)

	for t in 2:
		var fn := MapDraw.flag_node(t)
		fn.visible = false
		add_child(fn)
		flag_nodes.append(fn)
	disco_node = MapDraw.disco_node()
	disco_node.visible = false
	add_child(disco_node)
	pizza_node = MapDraw.pizza_node()
	pizza_node.visible = false
	add_child(pizza_node)

	map_root = Node3D.new()
	add_child(map_root)
	player_mesh = _make_player_mesh()


func _make_player_mesh() -> ArrayMesh:
	var l := Lines.new()
	var w := Color.WHITE
	var ring := [Vector3(0.4, 0.2, 0), Vector3(0, 0.2, 0.4), Vector3(-0.4, 0.2, 0), Vector3(0, 0.2, -0.4)]
	var head := [Vector3(0.17, 0.72, 0), Vector3(0, 0.72, 0.17), Vector3(-0.17, 0.72, 0), Vector3(0, 0.72, -0.17)]
	for i in 4:
		for pair: Array in [
			[Vector3(0, -0.9, 0), ring[i]], [ring[i], ring[(i + 1) % 4]], [ring[i], Vector3(0, 0.55, 0)],
			[head[i], head[(i + 1) % 4]], [head[i], Vector3(0, 0.9, 0)], [head[i], Vector3(0, 0.55, 0)],
		]:
			l.add(pair[0], pair[1], w)
	l.add(Vector3(0, 0.72, -0.17), Vector3(0, 0.72, -0.6), w)  # a short line showing which way they face
	return l.to_mesh()


func _label(parent: Control, size: int, color: Color) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	parent.add_child(l)
	return l


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var cyan := Color(0.45, 1.0, 1.0)

	hud = Control.new()
	hud.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(hud)
	cross = Control.new()
	cross.set_anchors_preset(Control.PRESET_FULL_RECT)
	cross.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross.draw.connect(_draw_cross)
	hud.add_child(cross)
	hud_tut = _label(hud, 22, Color(1.0, 0.95, 0.6))
	hud_tut.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE)
	hud_tut.position.y += 150
	hud_tut.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_tut.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var tut_bg := StyleBoxFlat.new()
	tut_bg.bg_color = Color(0, 0.05, 0.08, 0.75)
	tut_bg.border_color = Color(0.45, 1.0, 1.0, 0.6)
	tut_bg.set_border_width_all(1)
	tut_bg.set_content_margin_all(12)
	hud_tut.add_theme_stylebox_override("normal", tut_bg)
	hud_tut.visible = false
	hud_caption = _label(hud, 22, Color(1, 1, 1))
	hud_caption.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE)
	hud_caption.position.y -= 110
	hud_caption.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_caption.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var cap_bg := StyleBoxFlat.new()  # a dark box behind captions so they read over anything
	cap_bg.bg_color = Color(0, 0, 0, 0.6)
	cap_bg.set_content_margin_all(6)
	hud_caption.add_theme_stylebox_override("normal", cap_bg)
	hud_speed = _label(hud, 26, cyan)
	hud_speed.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 24)
	hud_speed.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_glow = _label(hud, 20, Color(1.0, 0.8, 0.3))
	hud_glow.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 24)
	hud_glow.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_glow.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_info = _label(hud, 16, cyan)
	hud_info.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	hud_roster = _label(hud, 16, cyan)
	hud_roster.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	hud_roster.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hud_roster.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hud_status = _label(hud, 26, cyan)
	hud_status.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 24)
	hud_status.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_status.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hud_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hud_power = _label(hud, 22, Color(1.0, 0.85, 1.0))
	hud_power.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 24)
	hud_power.position.y -= 40
	hud_power.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_power.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hud_power.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hud_feed = _label(hud, 16, Color(1.0, 0.8, 0.3))
	hud_feed.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 16)
	hud_feed.position.y += 62  # below the match line, which can be long (and bigger with a larger text size)
	hud_feed.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_feed.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud_center = _label(hud, 34, Color(1.0, 0.4, 0.3))
	hud_center.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
	hud_center.position.y -= 110
	hud_center.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_center.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud_alert = _label(hud, 28, Color(1.0, 0.25, 0.2))
	hud_alert.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE)
	hud_alert.position.y = 120
	hud_alert.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_alert.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud_prompt = _label(hud, 20, Color(1.0, 0.5, 1.0))
	hud_prompt.set_anchors_and_offsets_preset(Control.PRESET_CENTER, Control.PRESET_MODE_MINSIZE)
	hud_prompt.position.y += 150
	hud_prompt.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_prompt.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud_pizza = ColorRect.new()
	hud_pizza.color = Color(1.0, 0.9, 0.15, 0)
	hud_pizza.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud_pizza.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(hud_pizza)
	hud_volt = ColorRect.new()  # a faint violet charge over the screen while overvolted
	hud_volt.color = Color(0.7, 0.1, 1.0, 0)
	hud_volt.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud_volt.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(hud_volt)
	hud_flash = ColorRect.new()
	hud_flash.color = Color(1, 0.1, 0.05, 0)
	hud_flash.set_anchors_preset(Control.PRESET_FULL_RECT)
	hud_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(hud_flash)
	leave_btn = Button.new()
	leave_btn.text = "Disconnect"
	leave_btn.position = Vector2(16, 84)
	leave_btn.pressed.connect(func() -> void: _disconnect(""))
	hud.add_child(leave_btn)
	settings_btn = Button.new()
	settings_btn.text = "Settings"
	settings_btn.position = Vector2(120, 84)
	settings_btn.pressed.connect(_open_settings)
	hud.add_child(settings_btn)

	hud_chat = _label(hud, 16, Color(0.8, 1.0, 0.8))
	hud_chat.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 24)
	hud_chat.position.y -= 80
	hud_chat.grow_vertical = Control.GROW_DIRECTION_BEGIN
	chat_edit = LineEdit.new()
	chat_edit.placeholder_text = "say something, then Enter"
	chat_edit.max_length = 120
	chat_edit.custom_minimum_size = Vector2(460, 0)
	chat_edit.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 24)
	chat_edit.position.y -= 44
	chat_edit.visible = false
	chat_edit.text_submitted.connect(_chat_send)
	hud.add_child(chat_edit)
	hud_over = _label(hud, 24, Color(1.0, 0.85, 0.3))
	hud_over.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE)
	hud_over.position.y = 60
	hud_over.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hud_over.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	var score_center := CenterContainer.new()
	score_center.set_anchors_preset(Control.PRESET_FULL_RECT)
	score_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hud.add_child(score_center)
	score_panel = PanelContainer.new()
	score_panel.visible = false
	score_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	score_center.add_child(score_panel)
	var sm := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		sm.add_theme_constant_override("margin_" + side, 16)
	score_panel.add_child(sm)
	var sv := VBoxContainer.new()
	sm.add_child(sv)
	score_title = _label(sv, 22, cyan)
	score_grid = GridContainer.new()
	score_grid.columns = 4
	score_grid.add_theme_constant_override("h_separation", 28)
	sv.add_child(score_grid)
	score_you = _label(sv, 16, Color(1.0, 0.85, 0.4))

	# the menu scrolls if it does not fit the window (a small window with large text)
	var menu_scroll := ScrollContainer.new()
	menu_scroll.set_anchors_preset(Control.PRESET_FULL_RECT)
	menu_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	layer.add_child(menu_scroll)
	menu = menu_scroll
	var menu_center := CenterContainer.new()
	menu_center.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	menu_center.size_flags_vertical = Control.SIZE_EXPAND_FILL
	menu_scroll.add_child(menu_center)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(380, 0)
	box.add_theme_constant_override("separation", 12)
	menu_center.add_child(box)
	var title := _label(box, 56, cyan)
	title.text = "PHOSPHOR"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	menu_msg = _label(box, 16, Color(1.0, 0.6, 0.3))  # up top, where it is always seen
	menu_msg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name_edit = LineEdit.new()
	name_edit.placeholder_text = "Nickname"
	name_edit.text = Settings.nick
	name_edit.max_length = 16
	box.add_child(name_edit)
	addr_edit = LineEdit.new()
	addr_edit.placeholder_text = "Server address"
	addr_edit.text = Settings.address
	addr_edit.text_submitted.connect(func(_t: String) -> void: _connect_pressed())
	box.add_child(addr_edit)
	pass_edit = LineEdit.new()
	pass_edit.placeholder_text = "Password (only if the server has one)"
	pass_edit.secret = true
	pass_edit.max_length = 64
	pass_edit.text_submitted.connect(func(_t: String) -> void: _connect_pressed())
	box.add_child(pass_edit)
	var go := Button.new()
	go.text = "Connect"
	go.pressed.connect(_connect_pressed)
	box.add_child(go)
	var tut := Button.new()
	tut.text = "Tutorial"
	tut.pressed.connect(_start_tutorial)
	box.add_child(tut)
	var solo := Button.new()
	solo.text = "Play offline"
	solo.pressed.connect(_open_offline)
	box.add_child(solo)
	var servers := Button.new()
	servers.text = "Server list"
	servers.pressed.connect(_open_browser)
	box.add_child(servers)
	var replays := Button.new()
	replays.text = "Replays"
	replays.pressed.connect(_open_replays)
	box.add_child(replays)
	var prefs := Button.new()
	prefs.text = "Settings"
	prefs.pressed.connect(_open_settings)
	box.add_child(prefs)
	overlay = CenterContainer.new()
	overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(overlay)
	var edit := Button.new()
	edit.text = "Map editor"
	edit.pressed.connect(_open_editor)
	box.add_child(edit)
	var help := _label(box, 14, Color(0.4, 0.7, 0.7))
	help.text = "Move with WASD, Space jumps (hold to keep hopping)\nMouse aim, click to fire  -  1-4 or wheel: weapons\nT chat  -  Tab scores  -  keys can be changed in Settings\nPick up rockets, railgun slugs and health around the map\nHold E at a terminal to breach it\nIf the Pizza Box appears, get it before someone else does\nEsc frees the mouse\nMove fast and you glow. Stand still and you fade."
	help.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER


func _show_menu(msg: String) -> void:
	mode = MENU
	menu.visible = true
	hud.visible = false
	menu_msg.text = msg
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


# ---------------------------------------------------------------- connection

func _open_settings() -> void:
	if settings_panel != null:
		return
	settings_panel = Panels.SettingsPanel.new()
	settings_panel.closed.connect(func() -> void:
		settings_panel.queue_free()
		settings_panel = null
		_apply_access()
		menu.visible = mode == MENU)
	menu.visible = false
	overlay.add_child(settings_panel)


## Puts the accessibility settings that are not read every frame into effect.
func _apply_access() -> void:
	# never so large that the menus no longer fit the window (a 720p window allows 150%)
	get_window().content_scale_factor = minf(Settings.text_size, maxf(0.75, get_window().size.y / 480.0))
	MapDraw.TEAM_COLORS = Settings.PALETTES[Settings.palette][1].duplicate()
	for id: int in players:
		_recolor(id)


## Crosshair, hit marker and damage arrows.
func _draw_cross() -> void:
	var c := cross.size / 2.0
	var col: Color = Settings.CROSS_COLORS[Settings.cross_color][1]
	var s := Settings.cross_size
	var w := maxf(1.5, 2.0 * s * 0.75)
	var now := _now()
	if now - hit_time < 0.15:  # hit marker: an X
		for d: Vector2 in [Vector2(1, 1), Vector2(1, -1), Vector2(-1, 1), Vector2(-1, -1)]:
			cross.draw_line(c + d * 5.0 * s, c + d * 11.0 * s, Color(1, 1, 1), w + 1.0, true)
	else:
		var style := Settings.cross_style
		if style == 0 or style == 3:
			for d: Vector2 in [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]:
				cross.draw_line(c + d * 4.0 * s, c + d * 11.0 * s, col, w, true)
		if style == 1 or style == 3:
			cross.draw_circle(c, 2.2 * s, col)
		if style == 2:
			cross.draw_arc(c, 9.0 * s, 0, TAU, 32, col, w, true)
			cross.draw_circle(c, 1.2 * s, col)
	if Settings.damage_arrows and not spectating:
		var me := Vector3(state[0], state[1], state[2]) if have_state else Vector3.ZERO
		var fwd := Vector2(-sin(yaw), -cos(yaw))
		var right := Vector2(cos(yaw), -sin(yaw))
		for h: Array in hurt_from:
			var age: float = now - h[1]
			if age > 1.2:
				continue
			var to := Vector2(h[0].x - me.x, h[0].z - me.z)
			var ang := atan2(to.dot(right), to.dot(fwd)) - PI / 2.0  # 0 is straight ahead, at the top
			var a := clampf(1.2 - age, 0.0, 1.0)
			cross.draw_arc(c, 70.0, ang - 0.32, ang + 0.32, 16, Color(1.0, 0.25, 0.15, a), 6.0, true)


func _open_browser() -> void:
	if browser != null:
		return
	var sb := Panels.ServerBrowser.new()
	browser = sb
	var close := func() -> void:
		browser.queue_free()
		browser = null
		menu.visible = mode == MENU
	sb.closed.connect(close)
	sb.chosen.connect(func(address: String) -> void:
		close.call()
		addr_edit.text = address
		_connect_pressed())
	menu.visible = false
	overlay.add_child(sb)
	sb.refresh()


func _tutorial_test(path: String) -> void:
	_start_tutorial()
	var t0 := _now()
	while not (mode == PLAYING and have_state) and _now() - t0 < 60.0:
		await get_tree().process_frame
	print("tutorial: joined ", map_name, " after ", snappedf(_now() - t0, 0.1), " s; showing step ", tut_step, ": ", hud_tut.text.get_slice("\n", 0))
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	test_buttons = Sim.BTN_FWD  # walk: lesson 1
	await get_tree().create_timer(2.5).timeout
	print("tutorial: after walking, on step ", tut_step)
	test_buttons = Sim.BTN_JUMP  # lesson 2
	await get_tree().create_timer(1.5).timeout
	test_buttons = 0
	print("tutorial: after jumping, on step ", tut_step)
	print("tutorial: camera at ", cam.global_position, " yaw ", yaw, " pitch ", pitch, ", map pieces ", map_root.get_child_count())
	get_viewport().get_texture().get_image().save_png(path)
	# the later lessons' checks, on made-up moments (each restored straight after)
	var saved := state.duplicate()
	var check := func(step: int, px: float, py: float, pz: float, vx: float, vy: float, vz: float) -> bool:
		state[0] = px; state[1] = py + Sim.HALF_H; state[2] = pz; state[3] = vx; state[4] = vy; state[5] = vz
		var r := _tut_done(step, 0.016)
		state = saved.duplicate()
		return r
	print("tutorial: bunny hop at 14 m/s counts: ", check.call(2, 0, 0, 0, 14, 0, 0), ", at 11 does not: ", not check.call(2, 0, 0, 0, 11, 0, 0))
	print("tutorial: on the platform counts: ", check.call(4, 0, 4, -48, 0, 0, 0), ", on the floor does not: ", not check.call(4, 0, 0, -48, 0, 0, 0))
	print("tutorial: on the tall box counts: ", check.call(6, 18, 3.5, -26, 0, 0, 0), ", flying past it does not: ", not check.call(6, 18, 5, -26, 0, 6, 0))
	tut_step = 6
	tut_since = _now() - 5.0
	var before := players.size()
	state[0] = 18; state[1] = 3.5 + Sim.HALF_H; state[2] = -26; state[3] = 0; state[4] = 0; state[5] = 0
	_tutorial_update(0.016)
	await get_tree().create_timer(2.0).timeout
	print("tutorial: on to step ", tut_step, ", players before %d, after %d (the practice bot arrived: %s)" % [before, players.size(), players.size() > before])
	print("tutorial: text: ", hud_tut.text.get_slice("\n", 0))
	get_tree().quit()


func _pad_test() -> void:
	var axis := func(ax: JoyAxis, v: float) -> void:
		var ev := InputEventJoypadMotion.new()
		ev.device = 0
		ev.axis = ax
		ev.axis_value = v
		Input.parse_input_event(ev)
	var button := func(bt: JoyButton, down: bool) -> void:
		var ev := InputEventJoypadButton.new()
		ev.device = 0
		ev.button_index = bt
		ev.pressed = down
		Input.parse_input_event(ev)
	# the menu: a d-pad press picks a button
	button.call(JOY_BUTTON_DPAD_DOWN, true)
	for i in 3:  # simulated input arrives with the next frames
		await get_tree().process_frame
	button.call(JOY_BUTTON_DPAD_DOWN, false)
	var f := get_viewport().gui_get_focus_owner()
	print("pad: menu focus after a d-pad press: ", f.get_class() if f != null else "none")
	_connect_pressed()
	while not (mode == PLAYING and have_state):
		await get_tree().process_frame
	await get_tree().create_timer(1.0).timeout
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	var p0 := Vector3(state[0], state[1], state[2])
	axis.call(JOY_AXIS_LEFT_Y, -1.0)
	await get_tree().create_timer(0.1).timeout
	print("pad: left stick up gives forward: ", _buttons() & Sim.BTN_FWD != 0, ", right as well: ", _buttons() & Sim.BTN_RIGHT != 0)
	axis.call(JOY_AXIS_LEFT_X, 0.9)
	await get_tree().create_timer(0.1).timeout
	print("pad: up and right gives forward+right: ", _buttons() & (Sim.BTN_FWD | Sim.BTN_RIGHT) == Sim.BTN_FWD | Sim.BTN_RIGHT)
	await get_tree().create_timer(1.0).timeout
	axis.call(JOY_AXIS_LEFT_Y, 0.0)
	axis.call(JOY_AXIS_LEFT_X, 0.0)
	print("pad: moved %.1f m with the stick" % p0.distance_to(Vector3(state[0], state[1], state[2])))
	var y0 := yaw
	axis.call(JOY_AXIS_RIGHT_X, 1.0)
	await get_tree().create_timer(0.5).timeout
	axis.call(JOY_AXIS_RIGHT_X, 0.0)
	print("pad: right stick turned the view %.2f rad in half a second" % absf(angle_difference(y0, yaw)))
	axis.call(JOY_AXIS_RIGHT_X, 0.1)  # inside the dead zone
	var y1 := yaw
	await get_tree().create_timer(0.3).timeout
	axis.call(JOY_AXIS_RIGHT_X, 0.0)
	print("pad: a small nudge inside the dead zone does nothing: ", is_equal_approx(y1, yaw))
	axis.call(JOY_AXIS_TRIGGER_RIGHT, 1.0)
	button.call(JOY_BUTTON_A, true)
	await get_tree().create_timer(0.1).timeout
	print("pad: trigger fires: ", _buttons() & Sim.BTN_FIRE != 0, ", A jumps: ", _buttons() & Sim.BTN_JUMP != 0)
	axis.call(JOY_AXIS_TRIGGER_RIGHT, 0.0)
	button.call(JOY_BUTTON_A, false)
	var switched := [""]
	var before_step := weapon
	_weapon_step(1)  # the bumper's own path is covered by the wheel; check the step with no ammo
	switched[0] = WEAPONS[weapon][0]
	print("pad: weapon step with only the blaster stays on: ", switched[0], " (was ", WEAPONS[before_step][0], ")")
	# aim assist: look straight at someone
	var ids: Array = players.keys()
	if not ids.is_empty():
		var target: Node3D = players[ids[0]]["node"]
		var to := target.position + Vector3(0, 0.3, 0) - cam.global_position
		yaw = atan2(-to.x, -to.z)
		pitch = asin(clampf(to.normalized().y, -1, 1))
		cam.rotation = Vector3(pitch, yaw, 0)
		await get_tree().process_frame
		var on := _enemy_near_crosshair()
		yaw += 1.0
		cam.rotation = Vector3(pitch, yaw, 0)
		await get_tree().process_frame
		print("pad: aim assist sees a player under the crosshair: ", on, ", and not when looking away: ", not _enemy_near_crosshair())
	button.call(JOY_BUTTON_START, true)
	await get_tree().process_frame
	button.call(JOY_BUTTON_START, false)
	await get_tree().process_frame
	await get_tree().process_frame
	var fo := get_viewport().gui_get_focus_owner()
	print("pad: Start opens the game menu: ", Input.mouse_mode != Input.MOUSE_MODE_CAPTURED, ", focus on ", (fo as Button).text if fo is Button else "nothing")
	button.call(JOY_BUTTON_B, true)
	await get_tree().process_frame
	button.call(JOY_BUTTON_B, false)
	print("pad: B goes back to the game: ", Input.mouse_mode == Input.MOUSE_MODE_CAPTURED)
	get_tree().quit()


func _bigtext_test(path: String) -> void:
	Settings.text_size = 1.75
	if "@" in path:  # path@scale
		Settings.text_size = path.get_slice("@", 1).to_float()
		path = path.get_slice("@", 0)
	_apply_access()
	await get_tree().create_timer(0.3).timeout
	get_viewport().get_texture().get_image().save_png(path + "_menu.png")
	_open_settings()
	await get_tree().create_timer(0.3).timeout
	get_viewport().get_texture().get_image().save_png(path + "_settings.png")
	settings_panel.closed.emit()
	_open_offline()
	await get_tree().create_timer(0.3).timeout
	get_viewport().get_texture().get_image().save_png(path + "_offline.png")
	print("bigtext: saved")
	get_tree().quit()


func _access_test(path: String) -> void:
	Settings.captions = true
	Settings.palette = 1
	Settings.cross_style = 2
	Settings.cross_size = 2.0
	Settings.cross_color = 2
	Settings.text_size = 1.25
	Settings.flashes = 0.0
	_apply_access()
	pass_edit.text = "pw"
	_connect_pressed()
	var t0 := _now()
	while not (mode == PLAYING and have_state) and _now() - t0 < 15.0:
		await get_tree().process_frame
	print("access: mode ", mode, " (", menu_msg.text, ")")
	if mode != PLAYING:
		get_tree().quit()
		return
	await get_tree().create_timer(4.0).timeout
	var me := Vector3(state[0], state[1], state[2])
	hurt_from.append([me + Vector3(-sin(yaw + PI / 2), 0, -cos(yaw + PI / 2)) * 10.0, _now()])  # someone on our left
	announcer.say("it's pizza time")
	flash = 0.5
	await get_tree().create_timer(0.4).timeout
	print("access: caption '", hud_caption.text, "', flash shown ", hud_flash.color.a, ", red team colour ", MapDraw.TEAM_COLORS[0])
	get_viewport().get_texture().get_image().save_png(path + "_game.png")
	_open_settings()
	var tabs: TabContainer = settings_panel.find_children("*", "TabContainer", true, false)[0]
	tabs.current_tab = 2
	await get_tree().create_timer(0.4).timeout
	get_viewport().get_texture().get_image().save_png(path + "_settings.png")
	print("access: saved")
	get_tree().quit()


func _replay_test(path: String) -> void:
	_connect_pressed()
	while not (mode == PLAYING and have_state):
		await get_tree().process_frame
	await get_tree().create_timer(25.0).timeout
	var rec_frags := frags.duplicate()
	bot = false  # so leaving does not quit the test
	_disconnect("")
	var files := Replay.list()
	print("replay: ", files.size(), " recordings, newest ", files[0] if files.size() > 0 else "none", " (",
		FileAccess.get_file_as_bytes(Replay.DIR.path_join(files[0])).size() / 1024, " KB)")
	_start_replay(files[0])
	print("replay: ", rp["packets"].size(), " updates over ", snappedf(rp["times"][-1], 0.1), " s; map ", map_name, "; mode ", mode)
	await get_tree().create_timer(3.0).timeout
	print("replay: after 3 s at x1 the clock reads ", snappedf(rp_time, 0.1), " s, showing ", players.size(), " players")
	_replay_seek(rp_time + 10.0)
	rp_speed = 2.0
	await get_tree().create_timer(2.0).timeout
	print("replay: skipped 10 s and played 2 s at x2: clock ", snappedf(rp_time, 0.1), " s")
	_replay_seek(rp_time - 6.0)
	await get_tree().create_timer(0.3).timeout
	print("replay: back 6 s: clock ", snappedf(rp_time, 0.1), " s, ", players.size(), " players")
	spec_follow = players.keys()[0] if players.size() > 0 else -1
	pitch = -0.3
	await get_tree().create_timer(1.5).timeout
	get_viewport().get_texture().get_image().save_png(path)
	_replay_seek(9999.0)
	await get_tree().create_timer(0.2).timeout
	print("replay: at the end: paused ", rp_paused, ", frags match the live match: ", frags == rec_frags or frags.size() > 0)
	print("replay: saved ", path)
	get_tree().quit()


func _offline_test(path: String) -> void:
	var server := Offline.find_server()
	print("offline: server ", server.get("cmd", "none"), " ", server.get("args", []))
	var maps := Offline.list_maps(server["dir"])
	print("offline: maps ", maps.keys())
	_start_offline(server, maps["crossfire"], "ctf", 5, 3)
	var pid := offline_pid
	var t0 := _now()
	while not (mode == PLAYING and have_state) and mode != MENU and _now() - t0 < 90.0:
		await get_tree().process_frame
	if mode == MENU:
		print("offline: back at the menu after ", snappedf(_now() - t0, 0.1), " s: ", menu_msg.text)
		get_tree().quit()
		return
	print("offline: joined after ", snappedf(_now() - t0, 0.1), " s, mode ", mode, ", ", names.size(), " in the game")
	await get_tree().create_timer(6.0).timeout
	get_viewport().get_texture().get_image().save_png(path)
	print("offline: saved ", path, "; ", _match_line())
	_disconnect("")
	await get_tree().create_timer(1.0).timeout
	print("offline: server still running after leaving: ", OS.is_process_running(pid))
	get_tree().quit()


func _powers_test(path: String) -> void:
	_connect_pressed()
	while not (mode == PLAYING and have_state):
		await get_tree().process_frame
	await get_tree().create_timer(0.5).timeout
	var eye := Vector3(state[0], state[1] + EYE, state[2])
	var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
	var side := Vector3(cos(yaw), 0, -sin(yaw))
	for k in 4:  # the four power-ups in a row
		var n := MapDraw.item_node(3 + k)
		n.position = eye + fwd * 6.0 + side * ((k - 1.5) * 1.6) + Vector3(0, 0.3, 0)
		add_child(n)
	# a white-hot burn-in trail sweeping past, and an ordinary one beside it for comparison
	var hot := _trail_new(Color(1.0, 0.4, 0.8), 0.0)
	var cool_trail := _trail_new(Color(1.0, 0.4, 0.8), 0.0)
	_trail_burn(hot, true, Color(1.0, 0.4, 0.8))
	var t0 := _now()
	for i in 40:
		var a := i / 39.0
		var p := eye + fwd * (2.6 + a * 1.2) + side * (-4.0 + a * 8.0) + Vector3(0, -1.2, 0)
		_trail_add(hot, p, 12.0, t0 - 1.2 + a * 1.2)
		_trail_add(cool_trail, p + fwd * 1.6, 12.0, t0 - 1.2 + a * 1.2)
	hot.mat.set_shader_parameter("now", t0)
	cool_trail.mat.set_shader_parameter("now", t0)
	my_powers = [12, 9, 0, 6]  # so the picture shows the power-up line in the HUD
	for i in 10:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(path)
	print("saved ", path)
	get_tree().quit()


## Test hook: pictures of the settings panel and the server browser.
func _ui_test(dir: String) -> void:
	_open_settings()
	for k in 20:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(dir + "/settings.png")
	settings_panel.closed.emit()
	_open_browser()
	await get_tree().create_timer(1.5).timeout
	var sb: Panels.ServerBrowser = browser
	print("ui: server list has ", sb.addresses, " | ", sb.status.text)
	get_viewport().get_texture().get_image().save_png(dir + "/browser.png")
	Settings.sens = 1.7
	Settings.keys["jump"] = KEY_F
	Settings.save_file()
	Settings.sens = 1.0
	Settings.keys["jump"] = KEY_SPACE
	Settings.load_file()
	print("ui: settings saved and reloaded: sens ", Settings.sens, " jump key ", Settings.key_name("jump"))
	Settings.sens = 1.0
	Settings.keys["jump"] = KEY_SPACE
	Settings.save_file()
	get_tree().quit()


func _open_editor() -> void:
	menu.visible = false
	editor = MapEditor.new()
	editor.closed.connect(_close_editor)
	add_child(editor)


func _close_editor() -> void:
	editor.queue_free()
	editor = null
	cam.make_current()
	_show_menu("")


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


func _open_replays() -> void:
	if replay_panel != null:
		return
	var rb := Panels.ReplayBrowser.new()
	replay_panel = rb
	var close := func() -> void:
		replay_panel.queue_free()
		replay_panel = null
		menu.visible = mode == MENU
	rb.closed.connect(close)
	rb.chosen.connect(func(file_name: String) -> void:
		close.call()
		_start_replay(file_name))
	menu.visible = false
	overlay.add_child(rb)


func _start_replay(file_name: String) -> void:
	var data := Replay.load_file(file_name, PROTO)
	if data.has("error"):
		_show_menu(data["error"])
		return
	if data["packets"].is_empty():
		_show_menu("That recording is empty")
		return
	udp.close()
	_reset_game()
	rp = data
	map_bytes = data["map"].to_utf8_buffer()
	loading_serial = 0
	for p: PackedByteArray in data["packets"]:
		if p[0] == 3 and p.size() > 9:
			loading_serial = p[9]  # the map number the server gave this map
			break
	my_id = 255  # nobody: everyone in the recording is shown as another player
	replaying = true
	rp_index = 0
	rp_time = 0.0
	rp_speed = 1.0
	rp_paused = false
	_start_playing()
	spectating = true
	spec_follow = -1
	var spawns: Array = world["spawns"]
	spec_pos = (spawns[0] if spawns.size() > 0 else Vector3.ZERO) + Vector3(0, 5, 0)
	have_state = true


## Feeds the recording to the game at its own pace.
func _replay_step(delta: float) -> void:
	if not rp_paused:
		rp_time += delta * rp_speed
	var times: PackedFloat32Array = rp["times"]
	while rp_index < times.size() and times[rp_index] <= rp_time:
		_handle_packet(rp["packets"][rp_index])
		rp_index += 1
	if rp_index >= times.size():
		rp_paused = true  # the end


## Jumps to a moment in the recording. Going back means starting over and
## skipping ahead quietly, since each update only says what changed.
func _replay_seek(t: float) -> void:
	var times: PackedFloat32Array = rp["times"]
	t = clampf(t, 0.0, times[-1] if times.size() > 0 else 0.0)
	if t < rp_time:
		for id: int in players.keys():
			_remove_player(id)
		names.clear()
		roster.clear()
		frags.clear()
		rp_index = 0
		last_snap_tick = 0
		last_event = 0
		server_tick = 0.0
		first_blood = false
		for i in term_states.size():
			term_states[i] = [0, 0, 0]
	announcer.muted = true
	sfx.muted = true
	while rp_index < times.size() and times[rp_index] <= t:
		_handle_packet(rp["packets"][rp_index])
		rp_index += 1
	announcer.muted = false
	sfx.muted = false
	rp_time = t
	# effects started while skipping would all show at once: drop them
	beams.clear()
	booms.clear()
	sparks.clear()
	debris.clear()
	marks.clear()
	feed.clear()
	for r in ripples.size():
		ripples[r] = [Vector3.ZERO, -100.0, 0.0]
	pizza_flash = 0.0
	flash = 0.0


# ---------------------------------------------------------------- tutorial

func _start_tutorial() -> void:
	var server := Offline.find_server()
	var map_path := "" if server.is_empty() else Offline.tutorial_map(server["dir"])
	if map_path == "":
		menu_msg.text = "The tutorial needs the game server and its tutorial map. They come with the downloads;\nfrom the source, install Go (or build server/ as phosphor-server)."
		return
	offline_extra = ["-pizza", "0", "-disco", "0", "-fraglimit", "0", "-timelimit", "0", "-name", "Tutorial"]
	tut_on = true
	tut_step = 0
	tut_since = _now()
	tut_hold = 0.0
	tut_start = Vector3.INF
	_start_offline(server, map_path, "ffa", 0, 1)


## A key's name for the keyboard, or the controller button, whichever was used last.
func _tut_keys(keyboard: String, pad: String) -> String:
	return pad if _now() - pad_used < 30.0 else keyboard


## The steps: what to show, and when it is done.
func _tut_text(step: int) -> String:
	var k := func(a: String) -> String: return Settings.key_name(a)
	match step:
		0: return "WELCOME TO PHOSPHOR\nMove with %s and look around with %s." % [
			_tut_keys("%s %s %s %s" % [k.call("forward"), k.call("left"), k.call("back"), k.call("right")], "the left stick"),
			_tut_keys("the mouse", "the right stick")]
		1: return "Jump with %s." % _tut_keys(k.call("jump"), "A")
		2: return "BUNNY HOP\nKeep jumping the moment you land, hold %s or %s, and turn the view the same way.\nYou gain speed in the air. Get past 13 metres a second on the open floor (your speed is bottom left)." % [
			_tut_keys(k.call("left"), "the stick left"), _tut_keys(k.call("right"), "right")]
		3: return "YOUR GLOW\nSpeed makes you glow and leave a trail, so everyone can see you coming.\nStand still for a few seconds and watch the GLOW bar fade."
		4: return "JUMP PADS\nRun onto the yellow pad to the north. It throws you up onto the platform."
		5: return "ROCKETS\nGrab the orange rockets by the tall box to the east (come down the ramp).\nSwitch weapons with %s." % _tut_keys("the mouse wheel or 1 to 4", "the bumpers")
		6: return "ROCKET JUMP\nGet on top of the tall box: look down at your feet, then jump and fire at the same moment.\nIt costs some health; there is health on top."
		7: return "ONE LAST THING\nA practice bot has arrived. Find it and frag it."
		_: return "TUTORIAL COMPLETE\nThat is all of it. Keep practising here, or press %s and Disconnect to leave.\nTip: Play offline gives you a real match against bots." % _tut_keys("Escape", "Start")


func _tut_done(step: int, delta: float) -> bool:
	var pos := Vector3(state[0], state[1] - Sim.HALF_H, state[2])  # feet
	var vel := Vector3(state[3], state[4], state[5])
	var flat := Vector2(vel.x, vel.z).length()
	match step:
		0:
			if tut_start == Vector3.INF:
				tut_start = pos
			return pos.distance_to(tut_start) > 8.0
		1: return vel.y > 4.0
		2: return flat > 13.0 and pos.z > -18.0  # on the open floor: a jump pad's throw does not count
		3:
			tut_hold = tut_hold + delta if flat < 0.5 else 0.0
			return tut_hold > 1.0 and my_glow < 0.15
		4: return pos.y > 3.5 and pos.z < -43.0
		5: return ammo[W_ROCKET] > 0
		6: return pos.y > 3.2 and pos.x > 14.0 and pos.x < 22.0 and pos.z > -30.0 and pos.z < -22.0 and absf(vel.y) < 0.5
		7: return frags.get(my_id, 0) >= 1
	return false


func _tutorial_update(delta: float) -> void:
	if not tut_on or spectating or not have_state:
		hud_tut.visible = false
		return
	hud_tut.visible = true
	hud_tut.text = _tut_text(tut_step)
	if tut_step >= 8:
		if _now() - tut_since > 20.0:
			hud_tut.visible = false  # done: get out of the way
		return
	if _now() - tut_since > 0.8 and _tut_done(tut_step, delta):  # a moment to read each step first
		tut_step += 1
		tut_since = _now()
		tut_hold = 0.0
		sfx.play("power")
		announcer.say("excellent" if tut_step < 8 else "impressive")
		if bot:
			print("tutorial: step ", tut_step - 1, " done")
		if tut_step == 7:
			_chat_send("/bots 2")  # you and one practice bot (the offline server lets this computer run commands)


func _open_offline() -> void:
	if offline_panel != null:
		return
	var server := Offline.find_server()
	if server.is_empty():
		menu_msg.text = "Play Offline needs the game server. It comes with the downloadable builds;\nfrom the source, install Go (or build server/ as phosphor-server)."
		return
	var maps := Offline.list_maps(server["dir"])
	var panel := Panels.OfflinePanel.new(maps)
	offline_panel = panel
	var close := func() -> void:
		offline_panel.queue_free()
		offline_panel = null
		menu.visible = mode == MENU
	panel.closed.connect(close)
	panel.start.connect(func(map_path: String, game_mode: String, bots: int, skill: int) -> void:
		close.call()
		offline_extra = []
		tut_on = false
		_start_offline(server, map_path, game_mode, bots, skill))
	menu.visible = false
	overlay.add_child(panel)


func _start_offline(server: Dictionary, map_path: String, game_mode: String, bots: int, skill: int, tries := 0) -> void:
	_stop_offline()
	offline_retry = [server, map_path, game_mode, bots, skill, tries]
	var started := Offline.start(server, map_path, game_mode, bots, skill, offline_extra)
	offline_pid = started[0]
	if offline_pid <= 0:
		menu_msg.text = "Could not start the game server"
		return
	_connect_to("127.0.0.1", started[1], "")
	if mode == JOINING:
		menu_msg.text = "Starting the offline match..." + ("\n(the first time, Go builds the server: this can take a little while)" if server["cmd"] == "go" else "")


func _stop_offline() -> void:
	Offline.stop(offline_pid)
	offline_pid = -1


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_PREDELETE:
		_stop_offline()


func _connect_pressed() -> void:
	var addr := addr_edit.text.strip_edges()
	var host := addr
	var port := DEFAULT_PORT
	var colon := addr.rfind(":")
	if colon > 0:
		host = addr.substr(0, colon)
		port = addr.substr(colon + 1).to_int()
	if not host.is_valid_ip_address():
		host = IP.resolve_hostname(host, IP.TYPE_IPV4)
	if host == "" or port <= 0:
		menu_msg.text = "Could not find that server address"
		return
	_stop_offline()
	_connect_to(host, port, addr)


## Joins a server. addr is remembered as the last server, unless it is empty.
func _connect_to(host: String, port: int, addr: String) -> void:
	udp.close()
	udp = PacketPeerUDP.new()
	if udp.connect_to_host(host, port) != OK:
		menu_msg.text = "Could not open a connection"
		return
	Settings.nick = name_edit.text.strip_edges()
	if addr != "" and test_server == "":  # a test run's address is not remembered
		Settings.address = addr
	Settings.save_file()
	mode = JOINING
	auth_packet = PackedByteArray()
	menu_msg.text = "Connecting..."
	last_heard = _now()
	resend = 0.0
	_reset_game()


func _reset_game() -> void:
	sfx.stop_all()
	for id: int in players.keys():
		_remove_player(id)
	names.clear()
	pending.clear()
	_trail_clear(my_trail)
	low_grav = false
	sparks.clear()
	flash = 0.0
	for g in guns:
		g.visible = false
	_clear_map()
	map_serial = -1
	roster.clear()
	chat_log.clear()
	match_phase = 0
	ballot.clear()
	_chat_close()
	ammo = [0, 0, 0, 0]
	my_powers = [0, 0, 0, 0]
	pizza_state = 0
	pizza_flash = 0.0
	pizza_node.visible = false
	weapon = 0
	known_ids.clear()
	roster_seen = false
	streaks.clear()
	i_lead = false
	rockets.clear()
	beams.clear()
	booms.clear()
	feed.clear()
	frags.clear()
	last_event = 0
	cool = 0
	health = 100
	death_time = -10.0
	seq = 0
	last_snap_tick = 0
	have_state = false
	my_glow = 0.0
	next_chunk = 0
	map_bytes = PackedByteArray()


## Removes everything that belongs to the loaded map.
func _clear_map() -> void:
	for c in map_root.get_children():
		c.queue_free()
	for n in item_nodes:
		n.queue_free()
	item_nodes.clear()
	items.clear()
	for n in term_nodes:
		n.queue_free()
	term_nodes.clear()
	terminals.clear()
	term_states.clear()
	for fn in flag_nodes:
		fn.visible = false
	for root in board_roots:
		root.queue_free()
	board_roots.clear()
	board_nodes.clear()
	board_shown = ["", "", ""]
	for rm in board_rows:
		rm.clear_surfaces()
	marks.clear()
	debris.clear()
	disco_node.visible = false
	world = Sim.empty_world()
	rockets.clear()
	beams.clear()
	booms.clear()
	sparks.clear()
	_trail_clear(my_trail)
	for id: int in players:
		var tr: Trail = players[id]["trail"]
		_trail_clear(tr)
		players[id]["snaps"].clear()


## The server changed maps: fetch the new one, keeping our place in the game.
func _reload_map() -> void:
	recorder.finish()
	_clear_map()
	pending.clear()
	have_state = false
	auth_packet = PackedByteArray()
	mode = JOINING  # a repeated hello makes the server send its welcome (and map size) again
	resend = 0.0
	hud_over.text = "LOADING THE NEXT MAP"


func _disconnect(msg: String) -> void:
	if mode != MENU:
		udp.put_packet(PackedByteArray([4]))
	udp.close()
	_stop_offline()
	recorder.finish()
	tut_on = false
	if hud_tut != null:
		hud_tut.visible = false
	if replaying:
		replaying = false
		spectating = false
		announcer.muted = false
		sfx.muted = false
		my_id = -1
	_reset_game()
	_show_menu(msg)
	if bot:
		print("disconnected: ", msg)
		get_tree().quit()


func _send_hello() -> void:
	var b := StreamPeerBuffer.new()
	b.put_u8(1)
	b.put_u8(PROTO)
	b.put_data(_hello_fields())
	udp.put_packet(b.data_array)


## Our nickname and public key, as the server reads them in HELLO and AUTH.
func _hello_fields() -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	var n := name_edit.text.strip_edges().to_ascii_buffer().slice(0, 16)
	b.put_u8(n.size())
	b.put_data(n)
	var pub := key.save_to_string(true).to_ascii_buffer()
	b.put_u16(pub.size())
	b.put_data(pub)
	return b.data_array


func _request_chunk() -> void:
	var b := StreamPeerBuffer.new()
	b.put_u8(2)
	b.put_u16(next_chunk)
	udp.put_packet(b.data_array)


func _poll() -> void:
	while udp.get_available_packet_count() > 0:
		var p := udp.get_packet()
		if p.size() == 0:
			continue
		last_heard = _now()
		if not _handle_packet(p):
			return


## Acts on one packet from the server (or from a recording). Returns false when
## the connection has ended and nothing more should be read.
func _handle_packet(p: PackedByteArray) -> bool:
	if mode == PLAYING and not replaying:
		recorder.record(p)
	var b := StreamPeerBuffer.new()
	b.data_array = p
	match b.get_u8():
		1:
			if mode == JOINING and p.size() >= 9:
				my_id = b.get_u8()
				chunk_count = b.get_u16()
				b.get_u32()
				loading_serial = b.get_u8()
				if b.get_available_bytes() >= 1:  # the server's welcome message
					var motd := b.get_utf8_string(mini(b.get_u8(), b.get_available_bytes())).strip_edges()
					if motd != "":
						_chat_line("SERVER: " + motd)
				if chunk_count > 512:  # half a megabyte of map text is the server's own limit
					bad_welcomes += 1
					if bad_welcomes >= 3:
						_disconnect("That server's map is too large to load")
						return false
					return true  # possibly a damaged packet: the hello is repeated, so wait for another
				bad_welcomes = 0
				next_chunk = 0
				map_bytes = PackedByteArray()
				mode = LOADING
				menu_msg.text = "Loading map..."
				_request_chunk()
		2:
			if mode == LOADING and p.size() >= 3 and b.get_u16() == next_chunk:
				map_bytes.append_array(p.slice(3))
				next_chunk += 1
				if next_chunk >= chunk_count:
					_start_playing()
				else:
					_request_chunk()
		3:
			if mode == PLAYING:
				_on_snapshot(b, p.size())
		4:
			names.clear()
			roster.clear()
			for i in b.get_u8():
				var id := b.get_u8()
				var team := b.get_u8()
				var fr := b.get_16()
				var deaths := b.get_u16()
				var ping := b.get_u16()
				var n := b.get_u8()
				names[id] = _read_text(b, n)
				roster[id] = [team, fr, deaths, ping]
				if id == my_id and (team == 3) != spectating:
					_set_spectating(team == 3)
				if players.has(id):
					_recolor(id)
				if roster_seen and id != my_id and not known_ids.has(id):
					announcer.say(_nick(id) + " has entered the arena")
			known_ids = names.duplicate()
			roster_seen = mode == PLAYING or roster_seen
		6:
			if mode == JOINING and p.size() >= 33:
				# prove we hold the private key by signing the server's challenge
				var hc := HashingContext.new()
				hc.start(HashingContext.HASH_SHA256)
				hc.update(p.slice(1, 33))
				var sig := crypto.sign(HashingContext.HASH_SHA256, hc.finish(), key)
				var ab := StreamPeerBuffer.new()
				ab.put_u8(5)
				ab.put_u16(sig.size())
				ab.put_data(sig)
				ab.put_data(_hello_fields())  # the server keeps no record of our hello, so say it again
				var pw := pass_edit.text.to_utf8_buffer().slice(0, 64)
				if pw.size() > 0:
					ab.put_u8(pw.size())
					ab.put_data(pw)
				auth_packet = ab.data_array
				udp.put_packet(auth_packet)
		7:
			var why: int = p[1] if p.size() > 1 else 0
			_disconnect(DENY_REASONS[why] if why < DENY_REASONS.size() else "Server refused the login")
			return false
		5:
			_disconnect("Server is full")
			return false
		8:
			if p.size() >= 14:
				_on_match(b)
		10:  # stats for the match that just ended
			_on_stats(b)
		9:  # a notice for us alone
			if p.size() >= 2:
				_chat_line("SERVER: " + b.get_utf8_string(mini(b.get_u8(), b.get_available_bytes())))
				sfx.play("switch")
	return true


## Reads a string of n bytes, or what is left if the packet is shorter (a damaged one).
static func _read_text(b: StreamPeerBuffer, n: int) -> String:
	return b.get_utf8_string(mini(n, b.get_available_bytes()))


func _render_bench() -> void:
	_connect_pressed()
	while not (mode == PLAYING and have_state):
		await get_tree().process_frame
	await get_tree().create_timer(3.0).timeout
	spectating = true  # a fixed camera, looking across the map
	spec_follow = -1
	spec_pos = Vector3(0, 9, 24)
	yaw = 0.0
	pitch = -0.25
	var measure := func(label: String) -> void:
		await get_tree().create_timer(1.0).timeout
		var f0 := Engine.get_frames_drawn()
		var t0 := Time.get_ticks_usec()
		await get_tree().create_timer(6.0).timeout
		print("render: %-34s %.1f fps, %d draw calls, %d triangles, %d objects drawn" % [label, (Engine.get_frames_drawn() - f0) / ((Time.get_ticks_usec() - t0) / 1e6),
			Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME), Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME),
			Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)])
	await measure.call("as normal")
	var keep_ripple := func() -> void: _ripple(Vector3(0, 0, 0), 1.0)
	var t := Timer.new()
	t.wait_time = 0.3
	t.timeout.connect(keep_ripple)
	add_child(t)
	t.start()
	await measure.call("with ripples running all the time")
	t.stop()
	await get_tree().create_timer(2.0).timeout
	Settings.ripples = 0.0
	await measure.call("ripples off in settings")
	Settings.ripples = 1.0
	get_tree().quit()


func _perf(part: String, since_usec: int) -> void:
	if not perf_on:
		return
	var us := Time.get_ticks_usec() - since_usec
	var a: Array = perf_acc.get(part, [0, 0, 0])
	perf_acc[part] = [a[0] + us, maxi(a[1], us), a[2] + 1]


func _perf_report() -> void:
	if not perf_on or _now() - perf_since < 5.0:
		return
	perf_since = _now()
	var line := "perf:"
	var parts: Array = perf_acc.keys()
	parts.sort()
	for k: String in parts:
		var a: Array = perf_acc[k]
		line += "  %s avg %.2f ms max %.2f" % [k, a[0] / 1000.0 / maxf(a[2], 1), a[1] / 1000.0]
	line += "  | fps %d, nodes %d, players %d, trail lines %d" % [Engine.get_frames_per_second(), Performance.get_monitor(Performance.OBJECT_NODE_COUNT), players.size(), _trail_lines()]
	print(line)
	perf_acc.clear()


func _trail_lines() -> int:
	var n := my_trail.lines.verts.size() / 6
	for id: int in players:
		n += (players[id]["trail"] as Trail).lines.verts.size() / 6
	return n


func _chat_line(text: String) -> void:
	chat_log.append([text, _now()])
	if bot:
		print("chat: ", text)
	if chat_log.size() > 8:
		chat_log.pop_front()


func _start_playing() -> void:
	var m := Sim.parse_map(map_bytes.get_string_from_utf8())
	world = m
	map_serial = loading_serial
	hud_over.text = ""
	map_name = m["name"]
	items = m["items"]
	MapDraw.build(map_root, world)
	for t in 2:
		if m["flags"][t] != null:
			flag_nodes[t].position = m["flags"][t]
	for it: Array in items:
		var node := MapDraw.item_node(it[0])
		node.position = it[1] + Vector3(0, 0.7, 0)
		add_child(node)
		item_nodes.append(node)
	for bd: Array in m["boards"]:
		# each wall shows the same three rows of text: the rows are built once, in the wall's
		# own space, and every wall places and scales them with its transform
		var root := Node3D.new()
		var n: Vector3 = [Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD][bd[1]]  # the way it faces
		var right := (-n).cross(Vector3.UP)  # so the text reads left to right for someone facing it
		var h: float = bd[2]
		root.transform = Transform3D(Basis(right * h, Vector3.UP * h, n * h), bd[0] + n * 0.08)
		var mat := Lines.material(5.0)
		for row in 3:
			var bn := MeshInstance3D.new()
			bn.mesh = board_rows[row]
			bn.material_override = mat
			bn.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(bn)
			board_nodes.append(bn)
		add_child(root)
		board_roots.append(root)
	first_blood = false
	terminals = m["terminals"]
	for t: Array in terminals:
		var tn := MapDraw.terminal_node()
		tn.position = t[0]
		add_child(tn)
		term_nodes.append(tn)
		term_states.append([0, 0, 0])
	announcer.say("fight")
	if Settings.record and not replaying:
		recorder.begin(PROTO, map_name, map_bytes.get_string_from_utf8())
	if bot:
		print("loaded map ", map_name)
	mode = PLAYING
	menu.visible = false
	hud.visible = true
	if not bot:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


# ---------------------------------------------------------------- snapshots

func _on_snapshot(b: StreamPeerBuffer, size: int) -> void:
	var tick := b.get_u32()
	var ack := b.get_u32()
	if size < 76:
		return
	if b.get_u8() != map_serial:
		# the server has moved to another map; wait for a second snapshot to say so,
		# so one damaged packet cannot throw away the map
		serial_misses += 1
		if serial_misses >= 2:
			serial_misses = 0
			_reload_map()
		return
	serial_misses = 0
	if tick <= last_snap_tick:
		return
	for w: int in [W_ROCKET, W_RAIL]:
		var have := b.get_u8()
		if have > ammo[w]:
			sfx.play("ammo")
		if have > 0 and ammo[w] == 0:
			weapon = w  # just picked it up: switch to it
		ammo[w] = have
	if weapon != 0 and ammo[weapon] == 0:
		weapon = 0  # ran dry: back to the blaster
	for p in 4:
		var left := b.get_u8()
		if left > 0 and left <= 3 and left < my_powers[p]:
			sfx.play("power_end", 1.0 + (3 - left) * 0.15)  # running out: three rising beeps
		elif left == 0 and my_powers[p] > 0 and my_powers[p] <= 2:
			sfx.play("power_end", 0.6)
		my_powers[p] = left
	var mask_len := b.get_u8()
	for i in mask_len:
		var bits := b.get_u8()
		for k in 8:
			if i * 8 + k < item_nodes.size():
				item_nodes[i * 8 + k].visible = bits & (1 << k) != 0
	var nt := b.get_u8()
	for i in nt:
		var st := b.get_u8()
		var who := b.get_u8()
		var prog := b.get_u8()
		if i < term_states.size():
			if term_states[i][0] == 2 and st != 2:
				sfx.play("restored")
				announcer.say("system restored")
			term_states[i] = [st, who, prog]
	var pizza_before := pizza_state
	pizza_state = b.get_u8()
	pizza_who = b.get_u8()
	var pizza_pos := Vector3(b.get_float(), b.get_float(), b.get_float())
	pizza_arm = b.get_u8()
	pizza_node.visible = pizza_state == 1
	if pizza_state == 1:
		pizza_node.position = pizza_pos + Vector3(0, 0.6, 0)
	var holding := pizza_state == 2 and pizza_who == my_id
	if holding and ammo[W_PIZZA] == 0:
		weapon = W_PIZZA  # it goes straight into your hands
	ammo[W_PIZZA] = 1 if holding else 0
	for t in 2:
		var fs := b.get_u8()
		var carrier := b.get_u8()
		flag_state[t] = [fs, carrier, Vector3(b.get_float(), b.get_float(), b.get_float())]
	disco_state = b.get_u8()
	var disco_pos := Vector3(b.get_float(), b.get_float(), b.get_float())
	disco_left = b.get_u8()
	disco_node.visible = disco_state == 1
	if disco_state == 1:
		disco_node.position = disco_pos + Vector3(0, 1.0, 0)
	var n := b.get_u8()
	if size < 76 + mask_len + nt * 3 + n * 39:
		return
	last_snap_tick = tick
	base_tick = tick
	base_ack = ack
	if absf(server_tick - tick) > 12.0:
		server_tick = tick
	else:
		server_tick = lerpf(server_tick, tick, 0.1)
	var seen := {}
	for i in n:
		var id := b.get_u8()
		var pos := Vector3(b.get_float(), b.get_float(), b.get_float())
		var vel := Vector3(b.get_float(), b.get_float(), b.get_float())
		var pyaw := b.get_float()
		b.get_float()  # pitch, unused for now
		var flags := b.get_u8()
		var hp := b.get_u8()
		b.get_u8()  # weapon in hand, unused for now
		frags[id] = b.get_16()
		var pbits := b.get_u8()
		if id == my_id:
			if hp < health:
				flash = minf(0.5, 0.2 + (health - hp) * 0.01)
				sfx.play("hurt")
			elif hp > health and hp - health <= 25 and health > 0:
				health_gained = true
			health = hp
			_reconcile(pos, vel, flags, ack)
		else:
			seen[id] = true
			_player(id)["powers"] = pbits
			var pl: Dictionary = _player(id)
			var snaps: Array = pl["snaps"]
			snaps.append([tick, pos, vel, pyaw])
			if snaps.size() > 24:
				snaps.pop_front()
	for id: int in players.keys():
		if not seen.has(id):
			_remove_player(id)

	var now := _now()
	var live := {}
	var kills := false
	for i in b.get_u8():
		var rid := b.get_u16()
		var rp := Vector3(b.get_float(), b.get_float(), b.get_float())
		var rv := Vector3(b.get_float(), b.get_float(), b.get_float())
		live[rid] = [rp, rv, now]
	rockets = live
	# Events are resent for a few snapshots in case one is lost, so skip ones already seen.
	for i in b.get_u8():
		var eid := b.get_u32()
		var fresh := eid > last_event
		match b.get_u8():
			1:
				var shooter := b.get_u8()
				var w := b.get_u8()
				var from := Vector3(b.get_float(), b.get_float(), b.get_float())
				var to := Vector3(b.get_float(), b.get_float(), b.get_float())
				if fresh:
					_on_shot(shooter, w, from, to)
			2:
				var bp := Vector3(b.get_float(), b.get_float(), b.get_float())
				if fresh:
					booms.append([bp, now, Color(1.0, 0.5, 0.15)])
					sfx.play_at("boom", bp)
					_ripple(bp, 1.0)
					var drop := Sim.ray_world(bp + Vector3(0, 0.3, 0), Vector3.DOWN, world, 2.0, base_tick)
					if drop < 2.0:  # leave a scorch ring on the floor under the blast
						marks.append([bp + Vector3(0, 0.33 - drop, 0), now])
						if marks.size() > 24:
							marks.pop_front()
			3:
				var killer := b.get_u8()
				var dead := b.get_u8()
				var kw := b.get_u8()
				if fresh:
					kills = true
					_on_kill(killer, dead, kw)
			4:
				var attacker := b.get_u8()
				var target := b.get_u8()
				b.get_u8()
				if fresh and attacker == my_id and target != my_id:
					hit_time = now
					sfx.play("hit")
				if fresh and target == my_id and attacker != my_id and players.has(attacker):
					hurt_from.append([players[attacker]["node"].position, now])
					if hurt_from.size() > 6:
						hurt_from.pop_front()
				if fresh and target == my_id and attacker != my_id and _hit_by_burn(attacker):
					sfx.play("burn")
			5:
				b.get_u8()
				b.get_u8()
				if fresh:
					announcer.say("warning terminal breach")
					_banner("TERMINAL BREACH", 4.0)
			6:
				var ti := b.get_u8()
				var pid := b.get_u8()
				if fresh and ti < terminals.size():
					var eff: int = terminals[ti][1]
					announcer.say(_nick(pid) + " has breached the terminal")
					announcer.say(["all players revealed", "blackout", "low gravity"][eff])
					sfx.play("breach")
					feed.append(["%s breached a terminal: %s" % [_nick(pid), MapDraw.TERM_LABELS[eff]], now])
			7:
				if fresh and pizza_before == 2:  # its holder was fragged before opening it
					feed.append(["The Pizza Box was dropped", now])
					sfx.play("pizza_spawn")
					announcer.say("pizza denied")
					_banner("PIZZA DENIED", 4.0)
				elif fresh:
					pizza_note_time = now
					feed.append(["The Pizza Box has appeared", now])
					sfx.play("pizza_spawn")
					announcer.say("the pizza box has appeared")
			8:
				var taker := b.get_u8()
				if fresh:
					feed.append(["%s has the Pizza Box" % _nick(taker), now])
					sfx.play("pizza_taken")
					announcer.say(_nick(taker) + " has the pizza box")
			9:
				b.get_u8()
				if fresh:
					pizza_flash = 1.0
					_banner("PIZZA TIME!", 6.0)
					_ripple(cam.position + Vector3(0, -1.5, 0), 2.5)
					feed.append(["IT'S PIZZA TIME", now])
					sfx.play("pizza")
					announcer.say_now("its pizza time")
					for pid: int in players:  # everyone goes up in yellow
						var pn: MeshInstance3D = players[pid]["node"]
						booms.append([pn.position, now, MapDraw.PIZZA_COLOR])
			10:
				var from := b.get_u8()
				var text := _read_text(b, b.get_u8())
				if fresh:
					chat_log.append([("SERVER" if from == 255 else str(names.get(from, "?"))) + ": " + text, now])
					if bot:
						print("chat: ", chat_log[-1][0])
					if chat_log.size() > 8:
						chat_log.pop_front()
					sfx.play("switch")
			11:
				var ft := b.get_u8()
				var what := b.get_u8()
				var who := b.get_u8()
				if fresh and ft < 2:
					var team_name: String = MapDraw.TEAM_NAMES[ft]
					var by := "" if who == 255 else " by " + _nick(who)
					feed.append(["%s flag %s%s" % [team_name, ["taken", "dropped", "returned", "CAPTURED"][what], by], now])
					if what == 3:
						sfx.play("frag")
						announcer.say(MapDraw.TEAM_NAMES[1 - ft].to_lower() + " team scores")
					else:
						sfx.play("pizza_taken" if what == 0 else "ammo")
						announcer.say(team_name.to_lower() + " flag " + ["taken", "dropped", "returned"][what])
			12:
				if fresh:
					feed.append(["A disco ball has appeared", now])
					sfx.play("pizza_spawn", 1.4)
			13:
				var dj := b.get_u8()
				if fresh:
					feed.append(["%s started the disco" % _nick(dj), now])
					sfx.play("frag", 1.2)
					announcer.say("disco time")
			14:
				var joker := b.get_u8()
				var line := b.get_u8()
				if fresh:
					var words: String = TAUNTS[line % TAUNTS.size()]
					feed.append(["%s: %s" % [_nick(joker), words], now])
					announcer.say(words)
					if players.has(joker):
						players[joker]["spin"] = now + 0.8
					elif joker == my_id:
						gun_spin_until = now + 0.8
			15:
				var who := b.get_u8()
				var pw := b.get_u8() % 4
				if fresh:
					feed.append(["%s has %s" % [_nick(who), POWER_NAMES[pw]], now])
					if who == my_id:
						sfx.play("power")
						announcer.say_now(POWER_WORDS[pw])
					elif players.has(who):
						var pn: MeshInstance3D = players[who]["node"]
						sfx.play_at("power", pn.position)
			_:
				return
		if fresh:
			last_event = eid
	if kills:
		_check_lead()
	if health_gained and now - death_time > 0.5:  # a pickup, not a respawn
		sfx.play("health")
	health_gained = false


func _on_shot(shooter: int, w: int, from: Vector3, to: Vector3) -> void:
	if shooter == my_id:
		return  # our own shot was drawn the moment we fired
	sfx.play_at(["blaster", "rocket", "rail"][w] if w < 3 else "blaster", from)
	if w == W_RAIL:
		_ripple(to, 0.7)
	if players.has(shooter):
		players[shooter]["glow"] = 1.0  # firing lights you up
	if w != W_ROCKET and w < WEAPONS.size():
		var volt: bool = players.has(shooter) and int(players[shooter].get("powers", 0)) & (1 << P_OVERVOLT) != 0
		var bc := _beam_color(w, volt)
		beams.append([from + Vector3(0, -0.15, 0), to, bc, _now(), WEAPONS[w][3]])
		sparks.append([to, _now(), bc])


func _nick(id: int) -> String:
	return str(names.get(id, "player")).get_slice("#", 0)


func _check_lead() -> void:
	if match_mode != 0:
		return
	var best_other := -9999
	for id: int in frags:
		if id != my_id and names.has(id):
			best_other = max(best_other, frags[id])
	var lead: bool = best_other > -9999 and frags.get(my_id, 0) > best_other
	if lead != i_lead:
		announcer.say("you have taken the lead" if lead else "you have lost the lead")
	i_lead = lead


func _on_kill(killer: int, dead: int, kw: int) -> void:
	if not first_blood and killer != dead:
		first_blood = true
		announcer.say("first blood")
	if players.has(dead):  # they burst apart in their own colour, and the pieces lie about for a while
		var dn: MeshInstance3D = players[dead]["node"]
		booms.append([dn.position, _now(), players[dead]["color"]])
		sfx.play_at("burst", dn.position)
		_ripple(dn.position + Vector3(0, -0.9, 0), 0.5)
		for k in 14:
			var out := Vector3(sin(k * 2.4 + 0.3), 0.5 + 0.5 * cos(k * 1.9), cos(k * 2.4 + 0.3)).normalized()
			debris.append([dn.position, out * (3.0 + (k % 5)), players[dead]["color"], _now(), Vector3(cos(k * 3.1), sin(k * 1.3), sin(k * 3.1)).normalized()])
		while debris.size() > 120:
			debris.pop_front()
	streaks[dead] = 0
	if killer != dead:
		streaks[killer] = streaks.get(killer, 0) + 1
		if streaks[killer] == 5:
			announcer.say(_nick(killer) + " is on a killing spree")
		if killer == my_id and kw != W_PIZZA:
			if _now() - last_frag_time < 3.0:
				announcer.say("excellent")
			elif kw == W_RAIL:
				announcer.say("impressive")
			last_frag_time = _now()
	var kn := str(names.get(killer, "?"))
	var dn := str(names.get(dead, "?"))
	var verb := "burned" if kw == W_BURN else "fragged"
	feed.append([("%s blew up" % dn) if killer == dead else ("%s %s %s" % [kn, verb, dn]), _now()])
	if feed.size() > 5:
		feed.pop_front()
	if killer == my_id and dead != my_id and kw != W_PIZZA:
		sfx.play("frag")
	if killer == my_id and dead != my_id:
		death_streak = 0
	if dead == my_id and killer == my_id:
		_quip(["that was you", "nicely done", "user error"])
	elif dead == my_id:
		death_streak += 1
		if death_streak == 3 or death_streak == 6:
			_quip(["try moving", "have you considered dodging"])
	if dead == my_id:
		sfx.play("death")
		death_msg = "YOU BLEW YOURSELF UP" if killer == my_id else ("FRAGGED BY %s" % kn.to_upper())
		death_time = _now()


func _reconcile(pos: Vector3, vel: Vector3, flags: int, ack: int) -> void:
	if spectating:  # our body is parked while we watch: nothing to predict
		pending.clear()
		state[0] = pos.x
		state[1] = pos.y
		state[2] = pos.z
		return
	var before := Vector3(state[0], state[1], state[2])
	state[0] = pos.x
	state[1] = pos.y
	state[2] = pos.z
	state[3] = vel.x
	state[4] = vel.y
	state[5] = vel.z
	state[6] = 1.0 if flags & 1 else 0.0
	while pending.size() > 0 and pending[0][0] <= ack:
		pending.pop_front()
	for p: Array in pending:
		if match_phase == 0:  # each input runs on the tick it was first predicted on, as the server does
			Sim.step(state, p[1], p[3], world, Sim.LOW_GRAVITY if low_grav else Sim.GRAVITY, p[6], _my_speed())
	var after := Vector3(state[0], state[1], state[2])
	if have_state and before.distance_to(after) < 3.0:
		bot_fix = maxf(bot_fix, before.distance_to(after))  # how wrong our prediction was (test output)
		view_fix += before - after
		if view_fix.length() > 1.5:
			view_fix = view_fix.normalized() * 1.5
		if bot and before.distance_to(after) > 0.1:
			print("fix %.3f at %.1f,%.1f,%.1f vel %.1f,%.1f,%.1f flash=%.2f powers=%s lowgrav=%s pending=%d spec=%s ground=%d ack=%d" % [before.distance_to(after), pos.x, pos.y, pos.z, vel.x, vel.y, vel.z, flash, str(my_powers), low_grav, pending.size(), spectating, flags & 1, ack])
	if have_state and before.distance_to(after) > 3.0 and before.y < -20.0:
		_quip(["mind the gap"])  # fell out of the map
	if not have_state or before.distance_to(after) > 3.0:  # first spawn or respawn
		view_fix = Vector3.ZERO
		have_state = true
		prev_pos = after


func _player(id: int) -> Dictionary:
	if players.has(id):
		return players[id]
	var color := _color_for(id)
	var node := MeshInstance3D.new()
	node.mesh = player_mesh
	var mat := Lines.material(4.5, color)
	node.material_override = mat
	node.visible = false
	add_child(node)
	var pl := {"node": node, "mat": mat, "snaps": [], "trail": _trail_new(color, 0.0), "glow": 0.0, "color": color}
	players[id] = pl
	return pl


## An overvolted beam burns hotter: whiter and brighter.
func _beam_color(w: int, volt: bool) -> Color:
	var c: Color = WEAPONS[w][2]
	return Color(1.6, 0.6, 1.8) if volt else c


func _hit_by_burn(attacker: int) -> bool:
	return players.has(attacker) and int(players[attacker].get("powers", 0)) & (1 << P_BURN) != 0


## A trail looks white-hot while its owner has burn-in.
func _trail_burn(tr: Trail, burning: bool, color: Color) -> void:
	var c := BURN_TINT if burning else color
	tr.mat.set_shader_parameter("tint", Vector3(c.r, c.g, c.b))
	tr.mat.set_shader_parameter("width", 6.5 if burning else 3.5)
	tr.mat.set_shader_parameter("brightness", 1.6 if burning else 0.85)


func _color_for(id: int) -> Color:
	var team: int = roster[id][0] if roster.has(id) else 0
	if team == 1 or team == 2:
		return MapDraw.TEAM_COLORS[team - 1]
	# hues from purple through red to yellow, so nobody matches the cyan map lines
	return Color.from_hsv(fmod(0.78 + fmod(id * 0.381966, 1.0) * 0.4, 1.0), 0.8, 1.0)


## Called when the roster changes: a player's colour follows their team.
func _recolor(id: int) -> void:
	var color := _color_for(id)
	var pl: Dictionary = players[id]
	if pl["color"] == color:
		return
	pl["color"] = color
	var tint := Vector3(color.r, color.g, color.b)
	var mat: ShaderMaterial = pl["mat"]
	mat.set_shader_parameter("tint", tint)
	var tr: Trail = pl["trail"]
	tr.mat.set_shader_parameter("tint", tint)


func _on_match(b: StreamPeerBuffer) -> void:
	var was := match_phase
	match_mode = b.get_u8()
	var was_phase := match_phase
	match_phase = b.get_u8()
	if match_phase == 0 and was_phase == 1:
		match_stats.clear()  # a new match: last one's stats are done
	match_left = b.get_u16()
	frag_limit = b.get_u16()
	cap_limit = b.get_u8()
	team_score = [b.get_16(), b.get_16()]
	match_winner = b.get_u8()
	ballot.clear()
	for i in b.get_u8():
		var votes := b.get_u8()
		ballot.append([_read_text(b, b.get_u8()), votes])
	if match_phase == 1 and was == 0 and mode == PLAYING:
		sfx.play("restored")
		announcer.say_now(_winner_text().to_lower())
	if match_phase == 0 and match_left > 60:
		minute_called = false
	elif match_phase == 0 and match_left == 60 and not minute_called and mode == PLAYING:
		minute_called = true
		announcer.say("one minute remaining")


func _winner_text() -> String:
	if match_winner == 255:
		return "DRAW"
	if match_mode != 0:
		return "%s TEAM WINS THE MATCH" % MapDraw.TEAM_NAMES[clampi(match_winner - 1, 0, 1)]
	return "%s WINS THE MATCH" % _nick(match_winner).to_upper()


func _chat_open() -> void:
	chatting = true
	chat_edit.visible = true
	chat_edit.text = ""
	chat_edit.grab_focus()


func _chat_close() -> void:
	chatting = false
	if chat_edit != null:
		chat_edit.visible = false
		chat_edit.release_focus()


func _chat_send(text: String) -> void:
	var bytes := text.strip_edges().to_ascii_buffer()
	if bytes.size() > 0 and mode == PLAYING:
		var b := StreamPeerBuffer.new()
		b.put_u8(7)
		b.put_u8(min(bytes.size(), 120))
		b.put_data(bytes.slice(0, 120))
		udp.put_packet(b.data_array)
	_chat_close()


func _on_stats(b: StreamPeerBuffer) -> void:
	var n := b.get_u8()
	match_stats.clear()
	for i in n:
		if b.get_available_bytes() < 23:
			return
		var id := b.get_u8()
		var shots := [b.get_u16(), b.get_u16(), b.get_u16()]
		var hits := [b.get_u16(), b.get_u16(), b.get_u16()]
		match_stats[id] = {"shots": shots, "hits": hits, "damage": b.get_u16(), "top": b.get_u8(), "spree": b.get_u8(),
			"distance": b.get_u16(), "nemesis": b.get_u8(), "nemesis_n": b.get_u8(), "victim": b.get_u8(), "victim_n": b.get_u8()}


## Hits as a share of shots, as text ("-" if none were fired).
static func _accuracy(shots: Array, hits: Array, w := -1) -> String:
	var s := 0
	var h := 0
	for k in 3:
		if w < 0 or w == k:
			s += int(shots[k])
			h += int(hits[k])
	return "-" if s == 0 else "%d%%" % roundi(100.0 * h / s)


func _refresh_scores() -> void:
	for c in score_grid.get_children():
		score_grid.remove_child(c)
		c.queue_free()
	var cyan := Color(0.45, 1.0, 1.0)
	var with_stats := match_phase == 1 and not match_stats.is_empty()
	var heads := ["PLAYER", "FRAGS", "DEATHS", "ACCURACY", "DAMAGE", "TOP SPEED", "BEST SPREE"] if with_stats else ["PLAYER", "FRAGS", "DEATHS", "PING"]
	score_grid.columns = heads.size()
	for head: String in heads:
		_label(score_grid, 14, Color(0.4, 0.7, 0.7)).text = head
	var ids: Array = roster.keys()
	ids.sort_custom(func(a: int, c: int) -> bool:
		if roster[a][0] != roster[c][0]:
			return roster[a][0] < roster[c][0]
		return roster[a][1] > roster[c][1])
	for id: int in ids:
		var r: Array = roster[id]
		var color: Color = cyan
		if r[0] == 1 or r[0] == 2:
			color = MapDraw.TEAM_COLORS[r[0] - 1]
		elif r[0] == 3:
			color = Color(0.5, 0.5, 0.55)
		_label(score_grid, 18, color).text = ("> " if id == my_id else "") + str(names.get(id, "?")) + ("  (watching)" if r[0] == 3 else "")
		_label(score_grid, 18, color).text = str(frags.get(id, r[1]))
		_label(score_grid, 18, color).text = str(r[2])
		if with_stats:
			var st: Dictionary = match_stats.get(id, {})
			if st.is_empty():
				for k in 4:
					_label(score_grid, 18, color).text = "-"
			else:
				_label(score_grid, 18, color).text = _accuracy(st["shots"], st["hits"])
				_label(score_grid, 18, color).text = str(st["damage"])
				_label(score_grid, 18, color).text = "%d m/s" % st["top"]
				_label(score_grid, 18, color).text = str(st["spree"])
		else:
			_label(score_grid, 18, color).text = str(r[3])
	score_you.text = ""
	if with_stats and match_stats.has(my_id):
		var me: Dictionary = match_stats[my_id]
		var line := "You:  blaster %s   rockets %s   railgun %s   -   ran %d m" % [
			_accuracy(me["shots"], me["hits"], 0), _accuracy(me["shots"], me["hits"], 1), _accuracy(me["shots"], me["hits"], 2), me["distance"]]
		if me["nemesis"] != 255:
			line += "\nYour nemesis: %s (fragged you %d time%s)" % [names.get(me["nemesis"], "someone who left"), me["nemesis_n"], "" if me["nemesis_n"] == 1 else "s"]
		if me["victim"] != 255:
			line += ("   -   " if me["nemesis"] != 255 else "\n") + "Your favourite target: %s (%d time%s)" % [names.get(me["victim"], "someone who left"), me["victim_n"], "" if me["victim_n"] == 1 else "s"]
		score_you.text = line
	score_you.visible = score_you.text != ""
	var modes := ["FREE FOR ALL", "TEAM DEATHMATCH", "CAPTURE THE FLAG"]
	score_title.text = "%s  -  %s" % [modes[clampi(match_mode, 0, 2)], map_name]
	if match_mode != 0:
		score_title.text += "\nRED %d   BLUE %d" % [team_score[0], team_score[1]]


func _remove_player(id: int) -> void:
	var node: Node = players[id]["node"]
	node.queue_free()
	var tr: Trail = players[id]["trail"]
	tr.node.queue_free()
	players.erase(id)


func _unhandled_input(e: InputEvent) -> void:
	if mode != PLAYING:
		return
	if replaying and e is InputEventKey and e.pressed:
		match e.physical_keycode:
			KEY_SPACE:
				if rp_index >= rp["times"].size():
					_replay_seek(0.0)
				rp_paused = not rp_paused
				return
			KEY_LEFT:
				_replay_seek(rp_time - 10.0)
				return
			KEY_RIGHT:
				_replay_seek(rp_time + 10.0)
				return
			KEY_UP, KEY_DOWN:
				var k := RP_SPEEDS.find(rp_speed) + (1 if e.physical_keycode == KEY_UP else -1)
				rp_speed = RP_SPEEDS[clampi(k, 0, RP_SPEEDS.size() - 1)]
				return
			KEY_HOME:
				_replay_seek(0.0)
				return
	if e is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var sens := Settings.sens * Settings.BASE_SENS
		yaw = wrapf(yaw - e.relative.x * sens, -PI, PI)
		pitch = clampf(pitch - e.relative.y * sens * (-1.0 if Settings.invert_y else 1.0), -1.55, 1.55)
	elif e is InputEventKey and e.pressed and e.physical_keycode == KEY_ESCAPE:
		if chatting:
			_chat_close()
		else:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif replaying and e is InputEventKey:
		pass  # nothing else to do while watching a recording
	elif e is InputEventKey and e.pressed and not e.echo and not chatting and (e.physical_keycode == Settings.keys["chat"] or e.physical_keycode == KEY_ENTER):
		_chat_open()
		get_viewport().set_input_as_handled()
	elif e is InputEventKey and e.pressed and match_phase == 1 and e.physical_keycode >= KEY_1 and e.physical_keycode < KEY_1 + ballot.size():
		udp.put_packet(PackedByteArray([6, e.physical_keycode - KEY_1]))  # vote for the next map
	elif e is InputEventKey and e.pressed and e.physical_keycode >= KEY_1 and e.physical_keycode <= KEY_4:
		var want: int = e.physical_keycode - KEY_1
		if want == 0 or ammo[want] > 0:
			weapon = want
	elif e is InputEventKey and e.pressed and not e.echo and not chatting and e.physical_keycode == Settings.keys["watch"]:
		udp.put_packet(PackedByteArray([9, 0 if spectating else 1]))  # ask the server to let us watch, or play
	elif e is InputEventKey and e.pressed and not e.echo and not chatting and not spectating and e.physical_keycode == Settings.keys["taunt"]:
		udp.put_packet(PackedByteArray([8, randi() % TAUNTS.size()]))
	elif e is InputEventMouseButton and e.pressed and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and spectating:
		if e.button_index == MOUSE_BUTTON_LEFT:  # follow the next player
			var ids: Array = players.keys()
			ids.sort()
			spec_follow = -1 if ids.is_empty() else ids[(ids.find(spec_follow) + 1) % ids.size()]
		elif e.button_index == MOUSE_BUTTON_RIGHT:
			spec_follow = -1
	elif e is InputEventJoypadButton and e.pressed and not chatting:
		_pad_event(e)
	elif e is InputEventMouseButton and e.pressed and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		if e.button_index == MOUSE_BUTTON_WHEEL_UP:
			_weapon_step(-1)
		elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_weapon_step(1)
	elif e is InputEventMouseButton and e.pressed:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _buttons() -> int:
	if test_buttons >= 0:
		return test_buttons
	if bot:
		bot_ticks += 1
		if bot_use:
			return Sim.BTN_USE
		if bot_walk:
			yaw = wrapf(yaw + 0.02, -PI, PI)
			return Sim.BTN_FWD
		if shot_path != "":  # stand still, look at the middle of the map, save a picture
			yaw = atan2(state[0], state[2])
			if bot_ticks == 100:
				udp.put_packet(PackedByteArray([8, 1]))  # taunt once, for the test log
			if bot_ticks == shot_tick - 22:  # a ripple a few metres ahead, so the picture shows one
				_ripple(Vector3(state[0] - sin(yaw) * 9.0, state[1] - 0.9, state[2] - cos(yaw) * 9.0), 2.0)
			if bot_ticks == shot_tick:
				get_viewport().get_texture().get_image().save_png(shot_path)
				print("saved ", shot_path)
			return Sim.BTN_FIRE
		if bot_chaos and bot_ticks % 30 == 0:
			match randi() % 40:
				0, 1:
					_chat_send(["gg", "nice shot", "where is everyone", "pizza?", "x".repeat(randi() % 120)][randi() % 5])
				2:
					udp.put_packet(PackedByteArray([8, randi() % TAUNTS.size()]))
				3:
					udp.put_packet(PackedByteArray([9, 0 if spectating else 1]))  # as the spectate key does
				4:
					udp.put_packet(PackedByteArray([6, randi() % 4]))
				5, 6:
					weapon = randi() % 4
				7:
					pitch = randf_range(-1.4, 1.4)
				8:
					return Sim.BTN_USE
		yaw = wrapf(yaw + 0.02, -PI, PI)
		for w: int in [W_RAIL, W_ROCKET]:  # bots use the best weapon they have picked up
			if weapon == 0 and ammo[w] > 0:
				weapon = w
		var fast := Vector2(state[3], state[5]).length() > 9.0
		return Sim.BTN_FWD | Sim.BTN_FIRE | ((Sim.BTN_RIGHT | Sim.BTN_JUMP) if fast else 0)
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		return 0
	var b := 0
	if chatting or settings_panel != null:
		return 0
	if Settings.down("forward"): b |= Sim.BTN_FWD
	if Settings.down("back"): b |= Sim.BTN_BACK
	if Settings.down("left"): b |= Sim.BTN_LEFT
	if Settings.down("right"): b |= Sim.BTN_RIGHT
	if Settings.down("jump"): b |= Sim.BTN_JUMP
	if Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT): b |= Sim.BTN_FIRE
	if Settings.down("use"): b |= Sim.BTN_USE
	return b | _pad_buttons()


## Movement and buttons from a controller (any connected one).
func _pad_buttons() -> int:
	var b := 0
	var mv := Vector2(_pad_axis(JOY_AXIS_LEFT_X), _pad_axis(JOY_AXIS_LEFT_Y))
	if mv.length() > 0.35:  # movement is on or off, as with keys; the stick picks the direction
		var a := mv.angle()  # 0 is right, PI/2 is down (back)
		if absf(angle_difference(a, -PI / 2)) < PI * 3 / 8: b |= Sim.BTN_FWD
		if absf(angle_difference(a, PI / 2)) < PI * 3 / 8: b |= Sim.BTN_BACK
		if absf(angle_difference(a, 0.0)) < PI * 3 / 8: b |= Sim.BTN_RIGHT
		if absf(angle_difference(a, PI)) < PI * 3 / 8: b |= Sim.BTN_LEFT
	if _pad_pressed(JOY_BUTTON_A): b |= Sim.BTN_JUMP
	if _pad_axis(JOY_AXIS_TRIGGER_RIGHT) > 0.4: b |= Sim.BTN_FIRE
	if _pad_pressed(JOY_BUTTON_X): b |= Sim.BTN_USE
	return b


func _pad_axis(axis: JoyAxis) -> float:
	var v := 0.0
	for d in _pads():
		var x := Input.get_joy_axis(d, axis)
		if absf(x) > absf(v):
			v = x
	return v


func _pad_pressed(button: JoyButton) -> bool:
	for d in _pads():
		if Input.is_joy_button_pressed(d, button):
			return true
	return false


func _pads() -> Array:
	var p := Input.get_connected_joypads()
	return p if not p.is_empty() else [0]  # device 0 also carries simulated input (tests)


## Looking around with the right stick, with an optional pull towards enemies.
func _pad_look(delta: float) -> void:
	var v := Vector2(_pad_axis(JOY_AXIS_RIGHT_X), _pad_axis(JOY_AXIS_RIGHT_Y))
	var l := v.length()
	if l < PAD_DEAD:
		return
	pad_used = _now()
	# a curve: small movements aim finely, a full push turns fast
	v = v / l * pow((minf(l, 1.0) - PAD_DEAD) / (1.0 - PAD_DEAD), 2.0)
	var rate := 3.4 * Settings.pad_sens
	if Settings.aim_assist and not spectating and _enemy_near_crosshair():
		rate *= 0.45  # slows over a target, so it is easier to stay on
	yaw = wrapf(yaw - v.x * rate * delta, -PI, PI)
	pitch = clampf(pitch - v.y * rate * 0.7 * delta * (-1.0 if Settings.pad_invert else 1.0), -1.55, 1.55)


func _enemy_near_crosshair() -> bool:
	var eye := cam.global_position
	var fwd := -cam.global_transform.basis.z
	var mine: int = roster.get(my_id, [0])[0]
	for id: int in players:
		if match_mode != 0 and roster.get(id, [0])[0] == mine:
			continue
		var node: Node3D = players[id]["node"]
		if not node.visible:
			continue
		var to := node.position + Vector3(0, 0.3, 0) - eye
		var d := to.length()
		if d < 60.0 and d > 0.5 and fwd.angle_to(to) < maxf(0.05, 1.0 / d):  # about a body's width
			return true
	return false


## Lets controllers move around menus: d-pad or left stick to move, A to press, B to go back.
static func _pad_menus() -> void:
	var add := func(action: String, ev: InputEvent) -> void:
		if not InputMap.action_has_event(action, ev):
			InputMap.action_add_event(action, ev)
	for pair: Array in [["ui_accept", JOY_BUTTON_A], ["ui_cancel", JOY_BUTTON_B], ["ui_up", JOY_BUTTON_DPAD_UP],
			["ui_down", JOY_BUTTON_DPAD_DOWN], ["ui_left", JOY_BUTTON_DPAD_LEFT], ["ui_right", JOY_BUTTON_DPAD_RIGHT]]:
		var ev := InputEventJoypadButton.new()
		ev.button_index = pair[1]
		add.call(pair[0], ev)
	for pair: Array in [["ui_up", JOY_AXIS_LEFT_Y, -1.0], ["ui_down", JOY_AXIS_LEFT_Y, 1.0], ["ui_left", JOY_AXIS_LEFT_X, -1.0], ["ui_right", JOY_AXIS_LEFT_X, 1.0]]:
		var ev := InputEventJoypadMotion.new()
		ev.axis = pair[1]
		ev.axis_value = pair[2]
		add.call(pair[0], ev)


## The menu or panel a controller is working in, topmost first.
func _pad_target() -> Control:
	for p: Control in [settings_panel, replay_panel, offline_panel, browser]:
		if p != null and is_instance_valid(p) and p.is_visible_in_tree():
			return p
	if menu.visible:
		return menu
	if mode == PLAYING and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		return hud
	return null


func _input(e: InputEvent) -> void:
	if not (e is InputEventJoypadButton or (e is InputEventJoypadMotion and absf(e.axis_value) > 0.5)):
		return
	var target := _pad_target()
	if target == null:
		return
	if e is InputEventJoypadButton and e.pressed and e.button_index == JOY_BUTTON_B and target != menu and target != hud:
		target.emit_signal("closed")  # B backs out of a panel
		get_viewport().set_input_as_handled()
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus == null or not focus.is_visible_in_tree() or not target.is_ancestor_of(focus):
		var first: Control = null  # the first button, else the first thing that takes focus
		for c: Node in target.find_children("*", "Control", true, false):
			var ctl := c as Control
			if ctl.focus_mode == Control.FOCUS_ALL and ctl.is_visible_in_tree() and not (ctl is ScrollContainer) and not (ctl is TabContainer):
				if ctl is BaseButton:
					first = ctl
					break
				if first == null:
					first = ctl
		if first != null:
			first.grab_focus()
			get_viewport().set_input_as_handled()


## Weapon switching that skips weapons with no ammo.
func _weapon_step(step: int) -> void:
	for k in WEAPONS.size():  # all the way round, so with nothing else it comes back to the blaster
		weapon = posmod(weapon + step, WEAPONS.size())
		if weapon == 0 or ammo[weapon] > 0:
			break


## Controller buttons while playing.
func _pad_event(e: InputEventJoypadButton) -> void:
	pad_used = _now()
	if e.button_index == JOY_BUTTON_START:  # the in-game menu, as Escape
		if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
			leave_btn.grab_focus.call_deferred()
		elif settings_panel == null:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		return
	if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
		if e.button_index == JOY_BUTTON_B and settings_panel == null:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED  # back to the game
		return
	if match_phase == 1:  # the end screen: the d-pad votes (up, right, down, left = 1 to 4)
		var vote := [JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_DPAD_DOWN, JOY_BUTTON_DPAD_LEFT].find(e.button_index)
		if vote >= 0 and vote < ballot.size():
			udp.put_packet(PackedByteArray([6, vote]))
		return
	if spectating:
		if e.button_index == JOY_BUTTON_A or e.button_index == JOY_BUTTON_RIGHT_SHOULDER:
			var ids: Array = players.keys()
			ids.sort()
			spec_follow = -1 if ids.is_empty() else ids[(ids.find(spec_follow) + 1) % ids.size()]
		elif e.button_index == JOY_BUTTON_X or e.button_index == JOY_BUTTON_LEFT_SHOULDER:
			spec_follow = -1
		elif e.button_index == JOY_BUTTON_DPAD_DOWN:
			udp.put_packet(PackedByteArray([9, 0]))
		return
	match e.button_index:
		JOY_BUTTON_RIGHT_SHOULDER, JOY_BUTTON_DPAD_RIGHT:
			_weapon_step(1)
		JOY_BUTTON_LEFT_SHOULDER, JOY_BUTTON_DPAD_LEFT:
			_weapon_step(-1)
		JOY_BUTTON_Y:
			udp.put_packet(PackedByteArray([8, randi() % TAUNTS.size()]))
		JOY_BUTTON_DPAD_DOWN:
			udp.put_packet(PackedByteArray([9, 1]))


func _physics_process(delta: float) -> void:
	if mode == MENU:
		return
	if replaying:
		_replay_step(delta)
		return
	var pp := Time.get_ticks_usec()
	_poll()
	_perf("network+reconcile", pp)
	if mode == MENU:
		return
	if bot_chaos and spectating and randi() % 240 == 0:
		udp.put_packet(PackedByteArray([9, 0]))  # the chaos test client goes back to playing after a while
	var now := _now()
	# the offline server quit before we got in: most likely its port was taken, so try another
	if offline_pid > 0 and mode == JOINING and not OS.is_process_running(offline_pid):
		var r: Array = offline_retry
		offline_pid = -1
		if r.size() == 6 and r[5] < 2:
			_start_offline(r[0], r[1], r[2], r[3], r[4], r[5] + 1)
		else:
			_disconnect("The offline game server stopped before the match began")
		return
	# an offline server may still be starting (or being built by Go), so wait longer for it
	if now - last_heard > (60.0 if offline_pid > 0 and mode == JOINING else 5.0):
		_disconnect("No answer from the server" if mode == JOINING else "Lost connection to the server")
		return
	if mode != PLAYING:
		resend -= delta
		if resend <= 0.0:
			resend = 0.4
			if mode == JOINING and auth_packet.size() > 0:
				udp.put_packet(auth_packet)
			elif mode == JOINING:
				_send_hello()
			else:
				_request_chunk()
		return
	if spectating:  # nothing of ours to simulate: one empty input a tick keeps the connection alive
		seq += 1
		pending = [[seq, 0.0, 0.0, 0, 0, server_tick - INTERP_TICKS]]
		_send_inputs()
		return
	if not have_state:
		_send_inputs()  # keeps the connection alive until the first snapshot arrives
		return

	var buttons := _buttons()
	seq += 1
	# The server receives yaw as a 32-bit float, so predict with the same rounded value.
	var yaw32: float = PackedFloat32Array([yaw])[0]
	var step_tick := base_tick + (seq - base_ack)
	pending.append([seq, yaw32, pitch, buttons, weapon, server_tick - INTERP_TICKS, step_tick])
	if pending.size() > 120:
		pending.pop_front()
	prev_pos = Vector3(state[0], state[1], state[2])
	var was_ground := state[6] != 0.0
	var vy_before := state[4]
	if match_phase == 0:  # everyone is frozen during the intermission
		Sim.step(state, yaw32, buttons, world, Sim.LOW_GRAVITY if low_grav else Sim.GRAVITY, step_tick, _my_speed())
	if prev_pos.distance_to(Vector3(state[0], state[1], state[2])) > 3.0:
		prev_pos = Vector3(state[0], state[1], state[2])  # teleported: no smoothing across the jump
		sfx.play("pad", 1.6)
	if vy_before < -13.0 and state[6] != 0.0:
		_ripple(Vector3(state[0], state[1] - 0.9, state[2]), 0.6)  # a hard landing shakes the floor
	if buttons == 0 and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and match_phase == 0:
		idle_ticks += 1
		if idle_ticks == 20 * 60:
			_quip(["are you still there", "hello", "the arena is this way"])
	else:
		idle_ticks = 0
	if state[4] - vy_before > 9.0:
		_ripple(Vector3(state[0], state[1] - 0.9, state[2]), 0.4)
		sfx.play("pad")
	elif was_ground and buttons & Sim.BTN_JUMP:
		sfx.play("jump")
	_send_inputs()

	var pos := Vector3(state[0], state[1], state[2])
	var speed := Vector3(state[3], state[4], state[5]).length()
	var ghost: bool = my_powers[P_GHOST] > 0
	var burning: bool = my_powers[P_BURN] > 0
	my_glow = _glow_step(my_glow, 0.0 if ghost else speed, delta)  # a ghost does not light up by moving
	if not ghost or burning:
		_trail_add(my_trail, pos, speed, now)
	if burning != my_burn_shown:
		my_burn_shown = burning
		_trail_burn(my_trail, burning, Color(0.5, 1.0, 1.0))

	# Fire. The server does the real hit check; this only draws our own shot at once.
	if cool > 0:
		cool -= 1
	if buttons & Sim.BTN_FIRE and cool == 0 and (weapon == 0 or ammo[weapon] > 0) and match_phase == 0:
		cool = WEAPONS[weapon][1]
		my_glow = 1.0  # firing lights you up
		recoil = 0.1
		if weapon < 3:
			sfx.play(["blaster", "rocket", "rail"][weapon])
		if weapon == 0 or weapon == W_RAIL:
			var eye := pos + Vector3(0, EYE, 0)
			var dir := Vector3(-sin(yaw32) * cos(pitch), sin(pitch), -cos(yaw32) * cos(pitch))
			var gun := eye + Vector3(cos(yaw32), 0, -sin(yaw32)) * 0.25 + Vector3(0, -0.25, 0)
			var hit := eye + dir * Sim.ray_world(eye, dir, world, 300.0, step_tick)
			var bc := _beam_color(weapon, my_powers[P_OVERVOLT] > 0)
			beams.append([gun, hit, bc, now, WEAPONS[weapon][3]])
			sparks.append([hit, now, bc])
			if weapon == W_RAIL:
				_ripple(hit, 0.7)
	bot_worst = maxf(bot_worst, pos.distance_to(prev_pos))
	if bot and bot_ticks % 60 == 0:
		print("bot t=%ds pos=%.2f,%.2f,%.2f speed=%.1f unacked=%d others=%d biggest_step=%.2f biggest_correction=%.4f nodes=%d objects=%d mem=%dMB map=%s phase=%d" % [bot_ticks / 60, pos.x, pos.y, pos.z, speed, pending.size(), players.size(), bot_worst, bot_fix,
			Performance.get_monitor(Performance.OBJECT_NODE_COUNT), Performance.get_monitor(Performance.OBJECT_COUNT),
			Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576, map_name, match_phase])


func _my_speed() -> float:
	return Sim.AFTERBURNER if my_powers[P_AFTERBURNER] > 0 else 1.0


func _send_inputs() -> void:
	var b := StreamPeerBuffer.new()
	var n: int = min(pending.size(), 8)  # every unacked input, up to 8: covers lost and reordered packets
	b.put_u8(3)
	b.put_u8(n)
	for i in range(pending.size() - n, pending.size()):
		var p: Array = pending[i]
		b.put_u32(p[0])
		b.put_float(p[1])
		b.put_float(p[2])
		b.put_u8(p[3])
		b.put_u8(p[4])
		var vt: float = maxf(p[5], 0.0)
		b.put_u32(int(vt))
		b.put_u8(int((vt - floor(vt)) * 256.0))
		b.put_8(clampi(int(p[6]) - int(vt), -128, 127))  # the tick we predicted it on
	udp.put_packet(b.data_array)


# ---------------------------------------------------------------- glow and trails

func _glow_step(glow: float, speed: float, delta: float) -> float:
	var target := clampf((speed - 1.0) / (GLOW_FULL_SPEED - 1.0), 0.0, 1.0)
	return maxf(target, glow - GLOW_DECAY * delta)


func _trail_new(color: Color, min_age: float) -> Trail:
	var tr := Trail.new()
	tr.mat = Lines.material(3.5, color)
	tr.mat.set_shader_parameter("life", TRAIL_LIFE)
	tr.mat.set_shader_parameter("min_age", min_age)  # hides the part of your own trail right behind your eyes
	tr.mat.set_shader_parameter("brightness", 0.85)
	tr.node.mesh = tr.mesh
	tr.node.material_override = tr.mat
	tr.node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(tr.node)
	return tr


func _trail_clear(tr: Trail) -> void:
	tr.lines = Lines.new()
	tr.times.clear()
	tr.counts.clear()
	tr.mesh.clear_surfaces()


func _trail_add(tr: Trail, pos: Vector3, speed: float, now: float) -> void:
	var changed := false
	var drop := 0
	while tr.times.size() > 0 and now - tr.times[0] > TRAIL_LIFE:
		tr.times.pop_front()
		drop += tr.counts.pop_front()
	if drop > 0:
		tr.lines.drop_front(drop)
		changed = true
	if speed >= TRAIL_MIN_SPEED:
		var joined := false
		var far := true
		if tr.times.size() > 0:
			var d := pos.distance_to(tr.last)
			far = d >= TRAIL_SPACING
			joined = d <= 3.0 and now - tr.times[-1] <= 0.25  # otherwise a new stretch (respawn, or stopped for a while)
		if far:
			var n := 0
			if joined:
				var k := clampf(speed / GLOW_FULL_SPEED, 0.35, 1.0)
				var c := Color(k, k, k)
				var t0: float = tr.times[-1]
				var foot := Vector3(0, -0.85, 0)
				var top := Vector3(0, 0.85, 0)
				tr.lines.add_timed(tr.last + foot, pos + foot, c, t0, now)
				tr.lines.add_timed(tr.last + top, pos + top, c, t0, now)
				n = 2
				if tr.times.size() % 2 == 0:
					tr.lines.add_timed(pos + foot, pos + top, Color(k * 0.6, k * 0.6, k * 0.6), now, now)
					n = 3
			tr.times.append(now)
			tr.counts.append(n)
			tr.last = pos
			changed = true
	if changed:
		tr.lines.commit(tr.mesh)


# Directions and circle points the effects reuse every frame, worked out once.
static var FX_SPARK: Array[Vector3] = []
static var FX_SHARD: Array[Vector3] = []
static var FX_RING16: Array[Vector2] = []
static var FX_RING12: Array[Vector3] = []


static func _fx_tables() -> void:
	for k in 7:
		FX_SPARK.append(Vector3(sin(k * 2.4), cos(k * 1.7), sin(k * 4.1 + 1.0)).normalized())
	for k in 10:
		FX_SHARD.append(Vector3(sin(k * 2.4 + 0.5), cos(k * 1.3), sin(k * 3.7)).normalized())
	for k in 17:
		FX_RING16.append(Vector2(cos(k * TAU / 16.0), sin(k * TAU / 16.0)))
	for k in 13:
		FX_RING12.append(Vector3(cos(k * TAU / 12.0), 0, sin(k * TAU / 12.0)))


## Builds this frame's beams, sparks, bursts and rockets.
func _fx_draw(now: float) -> void:
	if FX_SPARK.is_empty():
		_fx_tables()
	fxl = Lines.new()
	beams = beams.filter(func(x: Array) -> bool: return now - x[3] < x[4])
	for bm: Array in beams:
		var f: float = (1.0 - (now - bm[3]) / bm[4]) * 1.4
		var c: Color = bm[2]
		fxl.add(bm[0], bm[1], Color(c.r * f, c.g * f, c.b * f))
	sparks = sparks.filter(func(x: Array) -> bool: return now - x[1] < 0.2)
	for sp: Array in sparks:
		var t: float = (now - sp[1]) / 0.2
		var c: Color = sp[2]
		var f := (1.0 - t) * 1.3
		var at: Vector3 = sp[0]
		var sc := Color(c.r * f, c.g * f, c.b * f)
		for d: Vector3 in FX_SPARK:  # a little star of lines flying outward
			fxl.add(at + d * t * 0.25, at + d * (0.1 + t * 0.6), sc)
	booms = booms.filter(func(x: Array) -> bool: return now - x[1] < 0.4)
	for bo: Array in booms:
		var t: float = (now - bo[1]) / 0.4
		var r := lerpf(0.4, 4.0, sqrt(t))
		var f := (1.0 - t) * 1.5
		var bc: Color = bo[2]
		var c := Color(bc.r * f, bc.g * f, bc.b * f)
		var centre: Vector3 = bo[0]
		for k in 16:  # three rings, one around each axis
			var p: Vector2 = FX_RING16[k] * r
			var q: Vector2 = FX_RING16[k + 1] * r
			fxl.add(centre + Vector3(0, p.x, p.y), centre + Vector3(0, q.x, q.y), c)
			fxl.add(centre + Vector3(p.y, 0, p.x), centre + Vector3(q.y, 0, q.x), c)
			fxl.add(centre + Vector3(p.x, p.y, 0), centre + Vector3(q.x, q.y, 0), c)
		for d: Vector3 in FX_SHARD:  # and shards thrown outward
			fxl.add(centre + d * r * 0.7, centre + d * r * 1.15, c)
	for rid: int in rockets:
		var rk: Array = rockets[rid]
		var vel: Vector3 = rk[1]
		var head: Vector3 = rk[0] + vel * (now - rk[2])
		var d := vel.normalized()
		fxl.add(head, head - d * 1.2, Color(1.4, 0.7, 0.25))
		fxl.add(head - d * 1.2, head - d * 6.0, Color(0.45, 0.18, 0.05))
	marks = marks.filter(func(x: Array) -> bool: return now - x[1] < 10.0)
	for mk: Array in marks:
		var f: float = 1.0 - (now - mk[1]) / 10.0
		var c := Color(0.55 * f, 0.2 * f, 0.05 * f)
		var at: Vector3 = mk[0]
		for k in 12:
			var e0: Vector3 = FX_RING12[k]
			fxl.add(at + e0 * 1.3, at + FX_RING12[k + 1] * 1.3, c)
			if k % 3 == 0:
				fxl.add(at + e0 * 0.3, at + e0, c)
	debris = debris.filter(func(x: Array) -> bool: return now - x[3] < 3.5)
	for db: Array in debris:
		var t: float = now - db[3]
		var start: Vector3 = db[0]
		var v: Vector3 = db[1]
		var p := start + v * t + Vector3(0, -0.5 * Sim.GRAVITY * t * t, 0)
		if p.y < start.y - 0.85:  # it has landed: lie where it fell
			var land := (v.y + sqrt(v.y * v.y + 2.0 * Sim.GRAVITY * 0.85)) / Sim.GRAVITY
			p = start + v * land + Vector3(0, -0.5 * Sim.GRAVITY * land * land, 0)
		var f := clampf(1.0 - t / 3.5, 0.0, 1.0)
		var bc: Color = db[2]
		var along: Vector3 = db[4]
		fxl.add(p - along * 0.22, p + along * 0.22, Color(bc.r * f, bc.g * f, bc.b * f))
	if perf_on:
		var k := "effects lines"
		var a: Array = perf_acc.get(k, [0, 0, 0])
		var n := fxl.verts.size() / 6
		perf_acc[k] = [a[0] + n * 1000, maxi(a[1], n * 1000), a[2] + 1]  # shown as "ms" but it is a count
		var m := "effects: marks"
		var b2: Array = perf_acc.get(m, [0, 0, 0])
		perf_acc[m] = [b2[0] + marks.size() * 1000, maxi(b2[1], marks.size() * 1000), b2[2] + 1]
	var pc := Time.get_ticks_usec()
	fxl.commit(fx_mesh)
	_perf("effects: upload", pc)


## Terminals: colours, the alert banner, prompts, and the effects of an active one.
func _terminals_update(now: float) -> Array:
	var alert := ""
	var breaching := false
	var prompt := ""
	var reveal_owner := -1
	var blackout := false
	low_grav = false
	var feet := Vector3(state[0], state[1] - 0.9, state[2])
	for i in terminals.size():
		var ts: Array = term_states[i]
		var eff: int = terminals[i][1]
		var tp: Vector3 = terminals[i][0]
		var tint := MapDraw.TERM_COLOR
		var near := Vector2(feet.x - tp.x, feet.z - tp.z).length() < 2.2 and absf(feet.y - tp.y) < 1.5
		match ts[0]:
			0:
				if near:
					prompt = "HOLD E TO BREACH TERMINAL  -  " + MapDraw.TERM_LABELS[eff]
			1:
				tint = Color(1.5, 0.2, 0.1) if fmod(now * 6.0, 1.0) < 0.5 else Color(1.5, 1.5, 1.5)
				alert = "!! TERMINAL BREACH IN PROGRESS !!"
				breaching = true
				if ts[1] == my_id:
					var bars := int(ts[2] / 255.0 * 12.0)
					prompt = "BREACHING  " + "#".repeat(bars) + "-".repeat(12 - bars)
			2:
				tint = Color(1.4, 0.15, 0.1)
				alert = "%s ACTIVE  -  %s" % [MapDraw.TERM_LABELS[eff], _nick(ts[1]).to_upper()]
				if eff == 0:
					reveal_owner = ts[1]
				elif eff == 1:
					blackout = blackout or ts[1] != my_id  # whoever breached it keeps their sight
				else:
					low_grav = true
			3:
				tint = Color(0.2, 0.2, 0.25)
		var mat: ShaderMaterial = term_nodes[i].material_override
		mat.set_shader_parameter("tint", Vector3(tint.r, tint.g, tint.b))
	if pizza_state == 2:
		var line := "%s HAS THE PIZZA BOX  -  %s" % [_nick(pizza_who).to_upper(), "ARMED" if pizza_arm == 0 else "ARMED IN %d" % pizza_arm]
		alert = line if alert == "" else line + "\n" + alert
	elif pizza_state == 1 and now - pizza_note_time < 5.0:
		alert = "THE PIZZA BOX HAS APPEARED" if alert == "" else "THE PIZZA BOX HAS APPEARED\n" + alert
	hud_alert.text = alert
	sfx.alarm(breaching)
	hud_alert.modulate.a = 0.65 + 0.35 * sin(now * 9.0)
	hud_prompt.text = prompt
	var grid := map_root.get_node_or_null("grid")
	var edges := map_root.get_node_or_null("edges")
	if grid != null and edges != null:
		grid.visible = not blackout
		var em: ShaderMaterial = edges.material_override
		em.set_shader_parameter("brightness", 0.06 if blackout else 1.0)
		# ripples of light through the floor and walls, and the disco ball's colours
		var centres := PackedColorArray()
		var powers := PackedFloat32Array()
		for r: Array in ripples:
			var c: Vector3 = r[0]
			centres.append(Color(c.x, c.y, c.z, r[1]))
			powers.append(r[2])
		var party := disco_state == 2
		var hue := Color.from_hsv(fmod(now * 0.35, 1.0), 0.7, 1.0) if party else Color.WHITE
		for mat: ShaderMaterial in [em, grid.material_override]:
			mat.set_shader_parameter("ripples", centres)
			mat.set_shader_parameter("ripple_power", powers)
			mat.set_shader_parameter("ripple_now", now)
			mat.set_shader_parameter("ripple_gain", 0.0 if blackout else Settings.ripples)
			mat.set_shader_parameter("tint", Vector3(hue.r, hue.g, hue.b))
	return [reveal_owner]


func _carries_flag(id: int) -> bool:
	for t in 2:
		if match_mode == 2 and flag_state[t][0] == 1 and flag_state[t][1] == id:
			return true
	return false


func _clock(seconds: int) -> String:
	return "%d:%02d" % [seconds / 60, seconds % 60]


func _match_line() -> String:
	var time := "" if match_left == 0 else "   " + _clock(match_left)
	if match_mode == 0:
		return "FREE FOR ALL%s%s" % [time, "" if frag_limit == 0 else "   first to %d" % frag_limit]
	var mine: int = roster[my_id][0] if roster.has(my_id) else 0
	var you := "   you are %s" % MapDraw.TEAM_NAMES[mine - 1] if mine == 1 or mine == 2 else ""
	return "%s   RED %d - %d BLUE%s%s" % ["CAPTURE THE FLAG" if match_mode == 2 else "TEAM DEATHMATCH", team_score[0], team_score[1], time, you]


## Flags, chat, scoreboard and the end-of-match screen.
func _match_update(now: float) -> void:
	for t in 2:
		var fs: Array = flag_state[t]
		var node := flag_nodes[t]
		node.visible = match_mode == 2 and world["flags"][t] != null and not (fs[0] == 1 and fs[1] == my_id)
		if fs[0] == 1 and players.has(fs[1]):
			var carrier: MeshInstance3D = players[fs[1]]["node"]
			node.position = carrier.position + Vector3(0, -0.9, 0)
		else:
			node.position = fs[2]
		node.rotation.y += 0.02
	if _carries_flag(my_id):
		my_glow = 1.0
		hud_prompt.text = "YOU HAVE THE FLAG  -  TAKE IT HOME"

	var lines := ""
	for item: Array in chat_log:
		if chatting or now - item[1] < 12.0:
			lines += str(item[0]) + "\n"
	hud_chat.text = lines

	var over := match_phase == 1
	var show := over or ((Settings.down("scores") or _pad_pressed(JOY_BUTTON_BACK)) and not chatting)
	if show and now - scores_at > 0.5:
		scores_at = now
		_refresh_scores()
		if over:  # the end-of-match screen: winner, map vote, then the scores
			var text := "MATCH OVER  -  %s\n" % _winner_text()
			if ballot.size() > 0:
				text += "\nVote for the next map:\n"
				for i in ballot.size():
					text += "    press %d for %s   (%d vote%s)\n" % [i + 1, ballot[i][0], ballot[i][1], "" if ballot[i][1] == 1 else "s"]
			score_title.text = text + "\nNext match in %d\n" % match_left
	score_panel.visible = show
	hud_feed.visible = not over  # it would sit on top of the end screen
	if now - board_at > 0.25:
		board_at = now
		var pb := Time.get_ticks_usec()
		_boards_update(now)
		_perf("scoreboards", pb)
	for bn in board_nodes:  # a headline makes the boards pulse
		var bm: ShaderMaterial = bn.material_override
		bm.set_shader_parameter("brightness", 1.0 + 0.5 * sin(now * 10.0) if now < banner_until else 1.0)


func _banner(text: String, seconds: float) -> void:
	banner = text
	banner_until = _now() + seconds


## Starts a ring of light running through the map's lines from a point.
func _ripple(at: Vector3, strength: float) -> void:
	ripples[ripple_next] = [at, _now(), strength]
	ripple_next = (ripple_next + 1) % ripples.size()


## One of the announcer's dry remarks, if they are switched on and it has not just made one.
func _quip(lines: Array) -> void:
	if Settings.chatter and _now() - quip_time > 8.0:
		quip_time = _now()
		announcer.say(lines[randi() % lines.size()])


func _set_spectating(on: bool) -> void:
	spectating = on
	spec_follow = -1
	spec_pos = cam.position
	pending.clear()
	_trail_clear(my_trail)
	if not on:
		have_state = false  # wait for the server to tell us where we spawned
		announcer.say("fight")


## The three lines shown on the scoreboard walls.
func _board_lines(now: float) -> Array:
	var top := ""
	if match_mode != 0:
		top = "RED %d - %d BLUE" % [team_score[0], team_score[1]]
	else:
		var best := -1
		for id: int in roster:
			if roster[id][0] != 3 and (best < 0 or frags.get(id, 0) > frags.get(best, 0)):
				best = id
		top = "NO ONE YET" if best < 0 else "1ST %s %d" % [_nick(best), frags.get(best, 0)]
	var mid := map_name
	if feed.size() > 0 and now - feed[-1][1] < 8.0:
		mid = str(feed[-1][0])
		var tag := mid.find("#")
		while tag >= 0:  # drop the #12345678 key tags to save room
			var stop := tag + 1
			while stop < mid.length() and mid[stop] != " " and mid[stop] != ":":
				stop += 1
			mid = mid.substr(0, tag) + mid.substr(stop)
			tag = mid.find("#")
	var low := _clock(match_left) if match_left > 0 else "PHOSPHOR"
	if now < banner_until:
		low = banner
	elif match_phase == 1:
		low = "MATCH OVER"
	elif disco_state == 2:
		low = "DISCO! %d" % disco_left
	elif pizza_state == 2:
		low = "%s HAS THE PIZZA" % _nick(pizza_who)
	return [VectorFont.clean(top, 22), VectorFont.clean(mid, 26), VectorFont.clean(low, 22)]


func _boards_update(now: float) -> void:
	if (world["boards"] as Array).is_empty():
		return
	var lines := _board_lines(now)
	var colours := [Color(0.6, 1.0, 1.0), Color(1.0, 0.8, 0.2), Color(1.0, 0.3, 0.25)]
	for row in 3:  # rebuild only a row whose text changed (most seconds, just the clock)
		if lines[row] == board_shown[row]:
			continue
		board_shown[row] = lines[row]
		var size := 1.0 if row != 1 else 0.75  # in units of the wall's letter height
		var l := Lines.new()
		VectorFont.write(l, lines[row], Vector3.UP * ((1 - row) * 1.6 - size * 0.5), Vector3.RIGHT, Vector3.UP, size, colours[row])
		l.commit(board_rows[row])


## Camera while watching: fly freely, or ride behind a player.
func _spectate_camera(delta: float) -> void:
	if spec_follow >= 0 and players.has(spec_follow):
		var node: MeshInstance3D = players[spec_follow]["node"]
		var back := Vector3(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
		cam.position = node.position + Vector3(0, 0.6, 0) + back * 4.5
		spec_pos = cam.position
	else:
		spec_follow = -1
		var fwd := Vector3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
		var side := Vector3(cos(yaw), 0, -sin(yaw))
		var move := Vector3.ZERO
		if not chatting:
			if Settings.down("forward"): move += fwd
			if Settings.down("back"): move -= fwd
			if Settings.down("right"): move += side
			if Settings.down("left"): move -= side
			if Settings.down("jump"): move += Vector3.UP
			if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:  # and the left stick
				move += fwd * -_pad_axis(JOY_AXIS_LEFT_Y) + side * _pad_axis(JOY_AXIS_LEFT_X)
		if move.length() > 0.0:
			spec_pos += move.normalized() * 14.0 * delta
		cam.position = spec_pos
	cam.rotation = Vector3(pitch, yaw, 0)


func _process(delta: float) -> void:
	var perf_frame := Time.get_ticks_usec()
	_process_frame(delta)
	_perf("frame (all)", perf_frame)
	_perf_report()


func _process_frame(delta: float) -> void:
	var hurry := 1.0
	if disco_state == 2:
		hurry = 1.3
	elif match_phase == 0 and match_left > 0 and match_left <= 60:
		hurry = 1.18  # the last minute
	music.update(mode == PLAYING, hurry)
	if mode != PLAYING:
		return
	var now := _now()
	var cur := Vector3(state[0], state[1], state[2])
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED and not chatting:
		_pad_look(delta)
	if tut_on:
		_tutorial_update(delta)
	if spectating:
		_spectate_camera(delta)
	else:
		view_fix *= exp(-delta * 12.0)  # gone in about a quarter of a second
		cam.position = prev_pos.lerp(cur, Engine.get_physics_interpolation_fraction()) + Vector3(0, EYE, 0) + view_fix
		cam.rotation = Vector3(pitch, yaw, 0)
	var hs := 0.0 if spectating else Vector2(state[3], state[5]).length()
	cam.fov = lerpf(cam.fov, Settings.fov + clampf((hs - 10.0) * 1.1, 0.0, 14.0) * Settings.speed_view, minf(1.0, delta * 5.0))  # widens with speed
	MapDraw.place_movers(map_root, world, base_tick + (seq - base_ack) - 1.0 + Engine.get_physics_interpolation_fraction())
	var pt := Time.get_ticks_usec()
	_match_update(now)
	_perf("match", pt)
	stars.position = cam.position
	recoil = maxf(0.0, recoil - delta * 0.7)
	for w in guns.size():
		guns[w].visible = w == weapon and not spectating
		guns[w].position = Vector3(0.3, -0.27, -0.42 + recoil)
		guns[w].rotation.z = (1.0 - (gun_spin_until - now) / 0.8) * TAU * 2.0 if now < gun_spin_until else 0.0  # a taunt twirls it
	if weapon != shown_weapon:
		shown_weapon = weapon
		sfx.play("switch")
	flash = maxf(0.0, flash - delta * 1.2)
	hud_flash.color.a = flash * Settings.flashes
	pt = Time.get_ticks_usec()
	var reveal_owner: int = _terminals_update(now)[0]
	_perf("terminals", pt)
	pt = Time.get_ticks_usec()
	if reveal_owner >= 0 and reveal_owner != my_id:
		my_glow = 1.0  # everyone but the intruder is lit up

	server_tick += delta * 60.0 * ((0.0 if rp_paused else rp_speed) if replaying else 1.0)
	var rt := server_tick - INTERP_TICKS
	for id: int in players:
		var pl: Dictionary = players[id]
		var snaps: Array = pl["snaps"]
		if snaps.is_empty():
			continue
		var a: Array = snaps[0]
		var b: Array = snaps[-1]
		if perf_on:  # how often we have nothing newer to move towards (the player would stall)
			var k := "others: stalled %"
			var st: Array = perf_acc.get(k, [0, 0, 0])
			var stalled: int = 100000 if rt > float(b[0]) + 0.5 else 0
			perf_acc[k] = [st[0] + stalled, maxi(st[1], stalled), st[2] + 1]
		for i in range(snaps.size() - 1, -1, -1):
			if snaps[i][0] <= rt:
				a = snaps[i]
				b = snaps[min(i + 1, snaps.size() - 1)]
				break
		var t := 0.0
		if b[0] > a[0]:
			t = clampf((rt - a[0]) / float(b[0] - a[0]), 0.0, 1.0)
		var pa: Vector3 = a[1]
		var pb: Vector3 = b[1]
		var pos := pa.lerp(pb, t) if pa.distance_to(pb) < 3.0 else pb
		var va: Vector3 = a[2]
		var vb: Vector3 = b[2]
		var speed := va.lerp(vb, t).length()
		var node: MeshInstance3D = pl["node"]
		node.visible = true
		node.position = pos
		node.rotation.y = lerp_angle(a[3], b[3], t)
		var spin: float = pl.get("spin", -10.0)
		if now < spin:  # taunting: a quick double pirouette
			node.rotation.y += (1.0 - (spin - now) / 0.8) * TAU * 2.0
		var pbits: int = pl.get("powers", 0)
		var ghost := pbits & (1 << P_GHOST) != 0
		var burning := pbits & (1 << P_BURN) != 0
		pl["glow"] = _glow_step(pl["glow"], 0.0 if ghost else speed, delta)
		if (reveal_owner >= 0 and reveal_owner != id) or _carries_flag(id) or disco_state == 2:
			pl["glow"] = 1.0  # a ghost can still be revealed, carry a flag, or get caught by the disco
		var mat: ShaderMaterial = pl["mat"]
		if disco_state == 2:  # everyone cycles through the rainbow, each a little out of step
			var dc := Color.from_hsv(fmod(now * 0.8 + id * 0.23, 1.0), 0.9, 1.0)
			mat.set_shader_parameter("tint", Vector3(dc.r, dc.g, dc.b))
		elif disco_was:
			var oc: Color = pl["color"]
			mat.set_shader_parameter("tint", Vector3(oc.r, oc.g, oc.b))
		var bright := lerpf(DIM * (0.4 if ghost else 1.0), 1.5, pl["glow"])
		if pbits & (1 << P_OVERVOLT):  # crackles with charge
			bright = maxf(bright, 1.2 + 0.8 * absf(sin(now * 23.0 + id)) * Settings.flashes)
		mat.set_shader_parameter("brightness", bright)
		var tr: Trail = pl["trail"]
		if not ghost or burning:
			_trail_add(tr, pos, speed, now)
		if burning != bool(pl.get("burn_shown", false)):
			pl["burn_shown"] = burning
			_trail_burn(tr, burning, pl["color"])
		tr.mat.set_shader_parameter("now", now)

	if bot_watch and have_state and not spectating and watch_time == 0.0:
		watch_time = 0.001
		udp.put_packet(PackedByteArray([9, 1]))
	elif bot_watch and spectating:
		watch_time += delta
		if watch_time > 3.0 and spec_follow < 0 and players.size() > 0:
			spec_follow = players.keys()[0]
			pitch = -0.25
		if watch_time > 6.0 and shot_path != "":
			get_viewport().get_texture().get_image().save_png(shot_path)
			print("saved ", shot_path, " while watching; following ", spec_follow, " of ", players.size())
			shot_path = ""
			udp.put_packet(PackedByteArray([9, 0]))  # and join the game again
	_perf("players+trails", pt)
	disco_was = disco_state == 2
	if disco_state == 2:
		my_glow = 1.0
	disco_node.rotation.y += delta * 2.5
	my_trail.mat.set_shader_parameter("now", now)
	pt = Time.get_ticks_usec()
	_fx_draw(now)
	_perf("effects", pt)

	hud_speed.text = "SPEED %3d" % int(round(hs * 32.0))  # shown in classic Quake units
	var bars := int(round(my_glow * 10.0))
	hud_glow.text = "GLOW " + "#".repeat(bars) + "-".repeat(10 - bars)
	hud_info.text = "%s  -  %d online\n%s" % [map_name, names.size(), _match_line()]
	cross.visible = not spectating
	if spectating:
		hud_speed.text = ""
		hud_glow.text = ""
		hud_prompt.text = "WATCHING  -  %s joins the game  -  click: follow a player, right click: fly free" % Settings.key_name("watch")
	var listing := ""
	for id: int in names:
		listing += "%s%s  %d\n" % ["> " if id == my_id else "", names[id], frags.get(id, 0)]
	var plist := ""
	for p in 4:
		if my_powers[p] > 0:
			plist += "%s%s %d" % ["   " if plist != "" else "", POWER_NAMES[p], my_powers[p]]
	hud_power.text = "" if spectating else plist
	hud_volt.color.a = (0.05 + 0.03 * sin(now * 9.0)) * Settings.flashes if my_powers[P_OVERVOLT] > 0 and not spectating else 0.0
	var count := "" if weapon == 0 else " %d" % ammo[weapon]
	if weapon == W_PIZZA:
		count = "  ARMED - FIRE TO OPEN" if pizza_arm == 0 else "  ARMING %d" % pizza_arm
	if replaying:
		var total: float = rp["times"][-1] if rp["times"].size() > 0 else 0.0
		hud_prompt.text = "REPLAY  %s / %s   x%s%s\nSpace pause  -  Left/Right skip 10 s  -  Up/Down speed  -  click: follow a player, right click: fly  -  Esc, Disconnect: leave" % [
			_clock(int(rp_time)), _clock(int(total)), str(rp_speed), "   PAUSED" if rp_paused else ""]
	hud_status.text = ("REPLAY" if replaying else "SPECTATING") if spectating else "%s%s   HP %d" % [WEAPONS[weapon][0], count, health]
	pizza_flash = maxf(0.0, pizza_flash - delta * 0.65)
	if shot_path != "" and shot_tick == -2 and match_phase == 1 and match_left <= 9 and ballot.size() > 0:  # test hook: picture of the intermission
		shot_tick = 0
		udp.put_packet(PackedByteArray([6, 0]))
		await get_tree().create_timer(1.0).timeout
		get_viewport().get_texture().get_image().save_png(shot_path)
		print("saved ", shot_path)
	if shot_path != "" and shot_tick == -3 and disco_state == 2 and disco_left <= 12 and players.size() > 0:  # test hook: picture of the disco
		shot_tick = 0
		get_viewport().get_texture().get_image().save_png(shot_path)
		print("saved ", shot_path)
	if shot_path != "" and shot_tick == -1 and pizza_flash > 0.0 and pizza_flash < 0.8:  # test hook: picture of pizza time
		shot_tick = 0
		get_viewport().get_texture().get_image().save_png(shot_path)
		print("saved ", shot_path)
	hud_pizza.color.a = pizza_flash * pizza_flash * Settings.flashes
	pizza_node.rotation.y += delta * 3.0
	for node in item_nodes:
		node.rotation.y += delta * 2.0
	cross.queue_redraw()
	var cap := ""
	if Settings.captions:
		for c: Array in captions:
			if now - c[1] < 3.5:
				var line := str(c[0])
				cap += ("\n" if cap != "" else "") + line.substr(0, 1).to_upper() + line.substr(1)
	hud_caption.text = cap
	hud_caption.visible = cap != ""
	var lines := ""
	for item: Array in feed:
		if now - item[1] < 5.0:
			lines += str(item[0]) + "\n"
	hud_feed.text = lines
	hud_center.text = death_msg if now - death_time < 2.0 else ""
	hud_roster.text = listing
	leave_btn.visible = Input.mouse_mode != Input.MOUSE_MODE_CAPTURED
	settings_btn.visible = leave_btn.visible
