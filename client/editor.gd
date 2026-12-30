extends Node3D
## In-game map editor. Fly around, aim at a surface, click to build.
## Maps are saved as plain text in the user data folder (user://maps), in the
## same format the server reads.

const Sim = preload("res://sim.gd")
const MapCode = preload("res://mapcode.gd")
const Lines = preload("res://lines.gd")
const MapDraw = preload("res://map_draw.gd")
const Settings = preload("res://settings.gd")
const VectorFont = preload("res://vector_font.gd")

signal closed

const TOOLS := ["BOX", "JUMP PAD", "SPAWN", "HEALTH", "ROCKETS", "RAILGUN", "DELETE", "TERMINAL", "RAMP", "TELEPORTER", "PLATFORM", "FLAG", "SCOREBOARD", "POWER-UP"]
const T_BOX := 0
const T_PAD := 1
const T_SPAWN := 2
const T_DELETE := 6
const T_TERMINAL := 7
const T_RAMP := 8
const T_TELE := 9
const T_MOVER := 10
const T_FLAG := 11
const T_BOARD := 12
const T_POWER := 13
const MOVER_DIRS := [Vector3.UP, Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD]
const MOVER_DIR_NAMES := ["up", "+x", "-x", "+z", "-z"]
const HINTS := [
	"Click one corner, then the opposite corner. Wheel: height. Right click: cancel.",
	"Click to place. It throws players the way you are looking. Wheel: power. Shift+wheel: distance.",
	"Click to place a spawn point.", "Click to place a health pickup.",
	"Click to place rockets.", "Click to place a railgun.",
	"Click a block, pad, spawn, pickup or terminal to remove it.",
	"Click to place a terminal players can breach. Wheel: what it does.",
	"Click the two corners. It rises the way you are facing on the second click. Wheel: height.",
	"Click where players step in, then where they come out.",
	"Click the two corners of a moving platform. Wheel: how far. Shift+wheel: seconds per trip. R: direction.",
	"Click to place a team's flag base (capture the flag). Wheel: red or blue.",
	"Aim at a wall and click to hang a scoreboard there, facing you. Wheel: letter size.",
	"Click to place a power-up. Wheel: which one. Use them sparingly: one or two a map.",
]
const DEFAULT_MAP := """name My Arena
box -20 -1 -20 40 1 40
box -21 0 -21 42 6 1
box -21 0 20 42 6 1
box -21 0 -20 1 6 40
box 20 0 -20 1 6 40
spawn 0 0 0
"""

var boxes: Array = []    # [min, max]
var pads: Array = []     # [min, max, velocity]
var spawns: Array = []   # Vector3
var items: Array = []    # [kind, position]
var terminals: Array = []  # [position, effect]
var ramps: Array = []    # [min, max, direction]
var teles: Array = []    # [min, max, destination]
var movers: Array = []   # [min, max, travel, seconds]
var flags: Array = [null, null]  # red and blue flag bases
var world := Sim.empty_world()
var mover_dist := 4.0
var mover_secs := 4.0
var mover_dir := 0
var flag_team := 0
var boards: Array = []   # scoreboard walls: [position, facing, letter height]
var board_h := 1.6
var power_kind := 3  # item kind: 3 overvolt, 4 afterburner, 5 ghost, 6 burn-in
var walk_tick := 0
var term_effect := 1
var map_name := "My Arena"
var history: Array[String] = []

var tool := T_BOX
var corner_set := false
var corner := Vector3.ZERO
var box_h := 1.2
var pad_up := 16.0
var pad_out := 4.0
var cursor := Vector3.ZERO
var has_cursor := false

var cam := Camera3D.new()
var yaw := 0.0
var pitch := -0.3
var pos := Vector3(0, 6, 14)
var walking := false
var state := PackedFloat64Array([0, 0, 0, 0, 0, 0, 0])

var map_root := Node3D.new()
var marker_root := Node3D.new()
var preview := ArrayMesh.new()
var hud_tool: Label
var hud_hint: Label
var hud_info: Label
var panel: PanelContainer
var name_edit: LineEdit
var file_list: ItemList
var panel_msg: Label


func _ready() -> void:
	cam.fov = 95.0
	cam.near = 0.08
	cam.far = 600.0
	add_child(cam)
	cam.make_current()
	add_child(map_root)
	add_child(marker_root)
	var mat := Lines.material(4.0, Color.WHITE, true)
	var pv := MeshInstance3D.new()
	pv.mesh = preview
	pv.material_override = mat
	pv.custom_aabb = AABB(Vector3(-2000, -2000, -2000), Vector3(4000, 4000, 4000))
	add_child(pv)
	_build_ui()
	_load_text(DEFAULT_MAP)
	history.clear()
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _label(parent: Node, size: int, color: Color) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	parent.add_child(l)
	return l


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var cyan := Color(0.45, 1.0, 1.0)
	var cross := _label(layer, 22, cyan)
	cross.text = "+"
	cross.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	hud_tool = _label(layer, 24, Color(1.0, 0.8, 0.3))
	hud_tool.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	hud_hint = _label(layer, 16, cyan)
	hud_hint.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 16)
	hud_hint.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hud_info = _label(layer, 16, cyan)
	hud_info.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT, Control.PRESET_MODE_MINSIZE, 16)
	hud_info.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	hud_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(center)
	panel = PanelContainer.new()
	panel.visible = false
	center.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 18)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.custom_minimum_size = Vector2(460, 0)
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)
	_label(box, 26, cyan).text = "MAP EDITOR"
	name_edit = LineEdit.new()
	name_edit.placeholder_text = "Map name"
	name_edit.max_length = 32
	box.add_child(name_edit)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	for def: Array in [["Resume", _resume], ["Save", _save], ["New", _new_map], ["Exit to menu", func() -> void: closed.emit()]]:
		var b := Button.new()
		b.text = def[0]
		b.pressed.connect(def[1])
		row.add_child(b)
	var share := HBoxContainer.new()
	share.add_theme_constant_override("separation", 8)
	box.add_child(share)
	for def: Array in [["Copy share code", _copy_code], ["Paste share code", _paste_code]]:
		var b := Button.new()
		b.text = def[0]
		b.pressed.connect(def[1])
		share.add_child(b)
	_label(box, 14, cyan).text = "Saved maps (click one to load it):"
	file_list = ItemList.new()
	file_list.custom_minimum_size = Vector2(0, 150)
	file_list.item_selected.connect(_load_selected)
	box.add_child(file_list)
	panel_msg = _label(box, 14, Color(1.0, 0.8, 0.3))
	panel_msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel_msg.custom_minimum_size = Vector2(460, 0)


# ---------------------------------------------------------------- map data

func _load_text(text: String) -> void:
	var m := Sim.parse_map(text)
	map_name = m["name"]
	boxes.clear()
	pads.clear()
	var b: PackedFloat64Array = m["boxes"]
	for i in b.size() / 6:
		boxes.append([Vector3(b[i * 6], b[i * 6 + 1], b[i * 6 + 2]), Vector3(b[i * 6 + 3], b[i * 6 + 4], b[i * 6 + 5])])
	var p: PackedFloat64Array = m["pads"]
	for i in p.size() / 9:
		var o := i * 9
		pads.append([Vector3(p[o], p[o + 1], p[o + 2]), Vector3(p[o + 3], p[o + 4], p[o + 5]), Vector3(p[o + 6], p[o + 7], p[o + 8])])
	ramps.clear()
	teles.clear()
	movers.clear()
	var r: PackedFloat64Array = m["ramps"]
	for i in r.size() / 7:
		var o := i * 7
		ramps.append([Vector3(r[o], r[o + 1], r[o + 2]), Vector3(r[o + 3], r[o + 4], r[o + 5]), int(r[o + 6])])
	var tl: PackedFloat64Array = m["teles"]
	for i in tl.size() / 9:
		var o := i * 9
		teles.append([Vector3(tl[o], tl[o + 1], tl[o + 2]), Vector3(tl[o + 3], tl[o + 4], tl[o + 5]), Vector3(tl[o + 6], tl[o + 7], tl[o + 8])])
	var mvs: PackedFloat64Array = m["movers"]
	for i in mvs.size() / 10:
		var o := i * 10
		movers.append([Vector3(mvs[o], mvs[o + 1], mvs[o + 2]), Vector3(mvs[o + 3], mvs[o + 4], mvs[o + 5]), Vector3(mvs[o + 6], mvs[o + 7], mvs[o + 8]), mvs[o + 9] / 60.0])
	flags = m["flags"]
	boards = m["boards"]
	spawns = Array(m["spawns"])
	items = m["items"]
	terminals = m["terminals"]
	corner_set = false
	_rebuild()


func _num(x: float) -> String:
	return str(snappedf(x, 0.01))


func _v(v: Vector3) -> String:
	return "%s %s %s" % [_num(v.x), _num(v.y), _num(v.z)]


func to_text() -> String:
	var t := "name %s\n" % map_name
	for b: Array in boxes:
		t += "box %s  %s\n" % [_v(b[0]), _v(b[1] - b[0])]
	for p: Array in pads:
		t += "pad %s  %s  %s\n" % [_v(p[0]), _v(p[1] - p[0]), _v(p[2])]
	for r: Array in ramps:
		t += "ramp %s  %s  %s\n" % [_v(r[0]), _v(r[1] - r[0]), Sim.RAMP_DIRS[r[2]]]
	for tl: Array in teles:
		t += "tele %s  %s  %s\n" % [_v(tl[0]), _v(tl[1] - tl[0]), _v(tl[2])]
	for mv: Array in movers:
		t += "mover %s  %s  %s  %s\n" % [_v(mv[0]), _v(mv[1] - mv[0]), _v(mv[2]), _num(mv[3])]
	for team in 2:
		if flags[team] != null:
			t += "flag %s %s\n" % [Sim.TEAMS[team], _v(flags[team])]
	for bd: Array in boards:
		t += "board %s %s %s\n" % [_v(bd[0]), Sim.RAMP_DIRS[bd[1]], _num(bd[2])]
	for s: Vector3 in spawns:
		t += "spawn %s\n" % _v(s)
	for it: Array in items:
		t += "item %s %s\n" % [Sim.ITEM_KINDS[it[0]], _v(it[1])]
	for tm: Array in terminals:
		t += "terminal %s %s\n" % [_v(tm[0]), Sim.TERM_EFFECTS[tm[1]]]
	return t


func _rebuild() -> void:
	world = Sim.empty_world()
	world["name"] = map_name
	for b: Array in boxes:
		world["boxes"].append_array([b[0].x, b[0].y, b[0].z, b[1].x, b[1].y, b[1].z])
	for p: Array in pads:
		world["pads"].append_array([p[0].x, p[0].y, p[0].z, p[1].x, p[1].y, p[1].z, p[2].x, p[2].y, p[2].z])
	for r: Array in ramps:
		world["ramps"].append_array([r[0].x, r[0].y, r[0].z, r[1].x, r[1].y, r[1].z, float(r[2])])
	for tl: Array in teles:
		world["teles"].append_array([tl[0].x, tl[0].y, tl[0].z, tl[1].x, tl[1].y, tl[1].z, tl[2].x, tl[2].y, tl[2].z])
	for mv: Array in movers:
		world["movers"].append_array([mv[0].x, mv[0].y, mv[0].z, mv[1].x, mv[1].y, mv[1].z, mv[2].x, mv[2].y, mv[2].z, round(mv[3] * 60.0)])
	MapDraw.build(map_root, world)
	for c in marker_root.get_children():
		marker_root.remove_child(c)
		c.queue_free()
	for it: Array in items:
		var node := MapDraw.item_node(it[0])
		node.position = it[1] + Vector3(0, 0.7, 0)
		marker_root.add_child(node)
	for tm: Array in terminals:
		var tn := MapDraw.terminal_node()
		tn.position = tm[0]
		marker_root.add_child(tn)
	for team in 2:
		if flags[team] != null:
			var fnode := MapDraw.flag_node(team)
			fnode.position = flags[team]
			marker_root.add_child(fnode)
	if boards.size() > 0:  # scoreboards, with sample text so their size can be judged
		var bl := Lines.new()
		for bd: Array in boards:
			_board_sample(bl, bd[0], bd[1], bd[2], 1.0)
		marker_root.add_child(Lines.node(bl, Lines.material(5.0)))
	if movers.size() > 0:  # show where each platform travels to
		var ml := Lines.new()
		for mv: Array in movers:
			MapDraw.box_edges(ml, mv[0] + mv[2], mv[1] + mv[2], MapDraw.MOVER_COLOR * 0.35)
			ml.add((mv[0] + mv[1]) * 0.5, (mv[0] + mv[1]) * 0.5 + mv[2], MapDraw.MOVER_COLOR * 0.35)
		marker_root.add_child(Lines.node(ml, Lines.material(3.0)))
	if spawns.size() > 0:  # spawn points: a player-sized outline
		var l := Lines.new()
		for s: Vector3 in spawns:
			MapDraw.box_edges(l, s + Vector3(-0.4, 0, -0.4), s + Vector3(0.4, 1.8, 0.4), Color.WHITE)
			l.add(s + Vector3(-0.4, 0, -0.4), s + Vector3(0.4, 1.8, 0.4), Color.WHITE)
		marker_root.add_child(Lines.node(l, Lines.material(3.5)))


func _change() -> void:
	# call BEFORE editing: remembers the map so Z can undo
	history.append(to_text())
	if history.size() > 100:
		history.pop_front()


func _undo() -> void:
	if history.size() > 0:
		_load_text(history.pop_back())


# ---------------------------------------------------------------- files

func _maps_dir() -> String:
	DirAccess.make_dir_recursive_absolute("user://maps")
	return "user://maps"


func _file_name() -> String:
	var safe := ""
	for ch in map_name.to_lower():
		safe += ch if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") else "_"
	return (safe if safe != "" else "map") + ".map"


func _refresh_files() -> void:
	file_list.clear()
	for f in DirAccess.get_files_at(_maps_dir()):
		if f.ends_with(".map"):
			file_list.add_item(f)


func _save() -> void:
	map_name = name_edit.text.strip_edges() if name_edit.text.strip_edges() != "" else "My Arena"
	var path := _maps_dir() + "/" + _file_name()
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		panel_msg.text = "Could not save the map."
		return
	f.store_string(to_text())
	f.close()
	var full := ProjectSettings.globalize_path(path)
	panel_msg.text = "Saved. To host it, run the server with:\n  -map \"%s\"" % full
	if spawns.is_empty():
		panel_msg.text += "\nThis map has no spawn point yet, so the server will refuse it."
	_refresh_files()


func _load_selected(index: int) -> void:
	var f := FileAccess.open(_maps_dir() + "/" + file_list.get_item_text(index), FileAccess.READ)
	if f == null:
		return
	_change()
	_load_text(f.get_as_text())
	name_edit.text = map_name
	panel_msg.text = "Loaded %s." % file_list.get_item_text(index)


## Puts this map on the clipboard as one line of text to send to a friend.
func _copy_code() -> void:
	map_name = name_edit.text.strip_edges() if name_edit.text.strip_edges() != "" else map_name
	var code := MapCode.encode(to_text())
	DisplayServer.clipboard_set(code)
	panel_msg.text = "Share code copied (%d characters). Paste it to a friend: they press Paste share code in their editor.\nA server can play it too:  -map \"%s...\" (the whole code)." % [code.length(), code.substr(0, 16)]
	if spawns.is_empty():
		panel_msg.text += "\nThis map has no spawn point yet, so it cannot be played."


## Loads a map from a share code on the clipboard.
func _paste_code() -> void:
	load_code(DisplayServer.clipboard_get())


func load_code(code: String) -> bool:
	var text := MapCode.decode(code)
	if text == "":
		panel_msg.text = "The clipboard does not hold a map share code (they start with %s)." % MapCode.PREFIX
		return false
	_change()
	_load_text(text)
	name_edit.text = map_name
	panel_msg.text = "Loaded \"%s\" from the share code. Press Save to keep it; Play offline will then list it." % map_name
	return true


func _new_map() -> void:
	_change()
	_load_text(DEFAULT_MAP)
	name_edit.text = map_name
	panel_msg.text = "Started a new map."


func _open_panel() -> void:
	panel.visible = true
	name_edit.text = map_name
	panel_msg.text = ""
	_refresh_files()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _resume() -> void:
	map_name = name_edit.text.strip_edges() if name_edit.text.strip_edges() != "" else map_name
	panel.visible = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


# ---------------------------------------------------------------- input

func _look_dir() -> Vector3:
	return Vector3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo and e.physical_keycode == KEY_ESCAPE:
		if panel.visible:
			_resume()
		else:
			_open_panel()
		return
	if panel.visible:
		return
	if e is InputEventMouseMotion:
		var sens := Settings.sens * Settings.BASE_SENS
		yaw = wrapf(yaw - e.relative.x * sens, -PI, PI)
		pitch = clampf(pitch - e.relative.y * sens * (-1.0 if Settings.invert_y else 1.0), -1.55, 1.55)
	elif e is InputEventKey and e.pressed and not e.echo:
		var k: int = e.physical_keycode
		if k >= KEY_1 and k <= KEY_9:
			tool = k - KEY_1
			corner_set = false
		elif k == KEY_0:
			tool = T_TELE
			corner_set = false
		elif k == KEY_Q or k == KEY_E:  # step through every tool, including the ones past 0
			tool = posmod(tool + (1 if k == KEY_E else -1), TOOLS.size())
			corner_set = false
		elif k == KEY_R:
			mover_dir = (mover_dir + 1) % MOVER_DIRS.size()
		elif k == KEY_Z:
			_undo()
		elif k == KEY_TAB:
			walking = not walking
			if walking:
				state = PackedFloat64Array([pos.x, pos.y - 0.7, pos.z, 0, 0, 0, 0])
	elif e is InputEventMouseButton and e.pressed and not walking:
		if e.button_index == MOUSE_BUTTON_LEFT:
			_click()
		elif e.button_index == MOUSE_BUTTON_RIGHT:
			corner_set = false
		elif e.button_index == MOUSE_BUTTON_WHEEL_UP or e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			var d := 1.0 if e.button_index == MOUSE_BUTTON_WHEEL_UP else -1.0
			if tool == T_BOX or tool == T_RAMP:
				box_h = clampf(snappedf(box_h + d * (1.0 if e.shift_pressed else 0.2), 0.2), 0.2, 40.0)
			elif tool == T_MOVER and e.shift_pressed:
				mover_secs = clampf(mover_secs + d * 0.5, 1.0, 30.0)
			elif tool == T_MOVER:
				mover_dist = clampf(mover_dist + d, 1.0, 60.0)
			elif tool == T_FLAG:
				flag_team = 1 - flag_team
			elif tool == T_BOARD:
				board_h = clampf(snappedf(board_h + d * 0.2, 0.2), 0.4, 8.0)
			elif tool == T_POWER:
				power_kind = 3 + posmod(power_kind - 3 + int(d), 4)
			elif tool == T_PAD and e.shift_pressed:
				pad_out = clampf(pad_out + d, 0.0, 30.0)
			elif tool == T_PAD:
				pad_up = clampf(pad_up + d, 6.0, 40.0)
			elif tool == T_TERMINAL:
				term_effect = posmod(term_effect + int(d), Sim.TERM_EFFECTS.size())


func _pad_velocity() -> Vector3:
	var flat := Vector3(-sin(yaw), 0, -cos(yaw))
	return Vector3(snappedf(flat.x * pad_out, 0.1), pad_up, snappedf(flat.z * pad_out, 0.1))


func _box_from(a: Vector3, b: Vector3) -> Array:
	var mn := Vector3(min(a.x, b.x), a.y, min(a.z, b.z))
	var mx := Vector3(max(a.x, b.x), a.y + box_h, max(a.z, b.z))
	if mx.x - mn.x < 1.0:
		mx.x = mn.x + 1.0  # thin walls let fast players slip through, so keep 1 unit minimum
	if mx.z - mn.z < 1.0:
		mx.z = mn.z + 1.0
	return [mn, mx]


func _board_sample(l: Lines, at: Vector3, facing: int, h: float, bright: float) -> void:
	var n: Vector3 = [Vector3.RIGHT, Vector3.LEFT, Vector3.BACK, Vector3.FORWARD][facing]
	var right := (-n).cross(Vector3.UP)
	var rows := ["1ST PLAYER 12", "ZAX FRAGGED VEC", "8:32"]
	var colours := [Color(0.6, 1.0, 1.0), Color(1.0, 0.8, 0.2), Color(1.0, 0.3, 0.25)]
	for row in 3:
		var size := h if row != 1 else h * 0.75
		VectorFont.write(l, rows[row], at + n * 0.08 + Vector3.UP * ((1 - row) * h * 1.6 - size * 0.5), right, Vector3.UP, size, colours[row] * bright)


## Which way a board at a point should face to look at the camera (as Sim.RAMP_DIRS).
func _board_facing(at: Vector3) -> int:
	var d := pos - at
	if absf(d.x) > absf(d.z):
		return 0 if d.x > 0.0 else 1
	return 2 if d.z > 0.0 else 3


## The ramp direction (0 +x, 1 -x, 2 +z, 3 -z) nearest to where the camera faces.
func _facing_dir() -> int:
	var f := Vector3(-sin(yaw), 0, -cos(yaw))
	if absf(f.x) > absf(f.z):
		return 0 if f.x > 0.0 else 1
	return 2 if f.z > 0.0 else 3


func _click() -> void:
	if tool == T_DELETE:
		_delete_aimed()
		return
	if not has_cursor:
		return
	if tool == T_BOX or tool == T_RAMP or tool == T_MOVER or tool == T_TELE:
		if not corner_set:
			corner = cursor
			corner_set = true
			return
		_change()
		var b: Array = _box_from(corner, cursor)
		if tool == T_BOX:
			boxes.append(b)
		elif tool == T_RAMP:
			ramps.append([b[0], b[1], _facing_dir()])
		elif tool == T_MOVER:
			if movers.size() < 16:
				movers.append([b[0], Vector3(b[1].x, b[0].y + 0.5, b[1].z), MOVER_DIRS[mover_dir] * mover_dist, mover_secs])
		else:
			teles.append([corner + Vector3(-1, 0, -1), corner + Vector3(1, 0.3, 1), cursor])
		corner_set = false
		_rebuild()
		return
	_change()
	if tool == T_FLAG:
		flags[flag_team] = cursor
		_rebuild()
		return
	if tool == T_POWER:
		items.append([power_kind, cursor])
		_rebuild()
		return
	if tool == T_BOARD:
		if boards.size() < 8:
			boards.append([cursor, _board_facing(cursor), board_h])
		_rebuild()
		return
	if tool == T_PAD:
		pads.append([cursor + Vector3(-1, 0, -1), cursor + Vector3(1, 0.3, 1), _pad_velocity()])
	elif tool == T_SPAWN:
		spawns.append(cursor)
	elif tool == T_TERMINAL:
		if terminals.size() < 8:
			terminals.append([cursor, term_effect])
	else:
		items.append([tool - 3, cursor])
	_rebuild()


func _delete_aimed() -> void:
	var eye := cam.position
	var dir := _look_dir()
	var reach := Sim.ray_world(eye, dir, world, 300.0)
	# small things first: anything close to the line of sight, nearer than the wall behind it
	var best := -1
	var best_list: Array = []
	var best_d := reach + 0.5
	var lists: Array = [pads, spawns, items, terminals, teles, boards]
	var reach_of: Array = [1.3, 0.9, 0.8, 0.9, 1.3, 2.0]
	for team in 2:  # flags
		if flags[team] != null:
			var fc: Vector3 = flags[team] + Vector3(0, 1.1, 0)
			var fa := (fc - eye).dot(dir)
			if fa > 0.0 and fa < best_d and (eye + dir * fa).distance_to(fc) < 1.0:
				_change()
				flags[team] = null
				_rebuild()
				return
	for kind in 6:
		var list: Array = lists[kind]
		for i in list.size():
			var c: Vector3
			if kind == 0 or kind == 4:
				c = (list[i][0] + list[i][1]) * 0.5
			elif kind == 1:
				c = list[i] + Vector3(0, 0.9, 0)
			elif kind == 2:
				c = list[i][1] + Vector3(0, 0.7, 0)
			elif kind == 5:
				c = list[i][0]
			else:
				c = list[i][0] + Vector3(0, 0.8, 0)
			var along := (c - eye).dot(dir)
			if along > 0.0 and along < best_d and (eye + dir * along).distance_to(c) < reach_of[kind]:
				best = i
				best_list = list
				best_d = along
	if best >= 0:
		_change()
		best_list.remove_at(best)
		_rebuild()
		return
	if reach >= 300.0:
		return
	var hit := eye + dir * (reach + 0.02)
	for list: Array in [boxes, movers, ramps]:
		for i in list.size():
			var b: Array = list[i]
			if hit.x >= b[0].x and hit.x <= b[1].x and hit.y >= b[0].y and hit.y <= b[1].y and hit.z >= b[0].z and hit.z <= b[1].z:
				_change()
				list.remove_at(i)
				_rebuild()
				return


# ---------------------------------------------------------------- per frame

func _physics_process(_delta: float) -> void:
	if not walking or panel.visible:
		return
	var b := 0
	if Input.is_physical_key_pressed(KEY_W): b |= Sim.BTN_FWD
	if Input.is_physical_key_pressed(KEY_S): b |= Sim.BTN_BACK
	if Input.is_physical_key_pressed(KEY_A): b |= Sim.BTN_LEFT
	if Input.is_physical_key_pressed(KEY_D): b |= Sim.BTN_RIGHT
	if Input.is_physical_key_pressed(KEY_SPACE): b |= Sim.BTN_JUMP
	walk_tick += 1
	Sim.step(state, yaw, b, world, Sim.GRAVITY, walk_tick)
	if state[1] < -40.0:  # fell off the map: back to the first spawn
		var s: Vector3 = spawns[0] if spawns.size() > 0 else Vector3(0, 2, 0)
		state = PackedFloat64Array([s.x, s.y + 0.95, s.z, 0, 0, 0, 0])
	pos = Vector3(state[0], state[1] + 0.7, state[2])


func _process(delta: float) -> void:
	if not walking and not panel.visible:
		var speed := 30.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 12.0
		var fwd := _look_dir()
		var right := Vector3(cos(yaw), 0, -sin(yaw))
		var move := Vector3.ZERO
		if Input.is_physical_key_pressed(KEY_W): move += fwd
		if Input.is_physical_key_pressed(KEY_S): move -= fwd
		if Input.is_physical_key_pressed(KEY_D): move += right
		if Input.is_physical_key_pressed(KEY_A): move -= right
		if Input.is_physical_key_pressed(KEY_SPACE): move += Vector3.UP
		if Input.is_physical_key_pressed(KEY_C) or Input.is_physical_key_pressed(KEY_CTRL): move -= Vector3.UP
		if move.length() > 0.0:
			pos += move.normalized() * speed * delta
	cam.position = pos
	cam.rotation = Vector3(pitch, yaw, 0)

	# Where the crosshair lands: on a block, or on ground level if aiming at empty space.
	var dir := _look_dir()
	MapDraw.place_movers(map_root, world, walk_tick if walking else 0)
	var reach := Sim.ray_world(pos, dir, world, 300.0, walk_tick if walking else 0)
	has_cursor = reach < 300.0
	if not has_cursor and dir.y < -0.01 and pos.y > 0.0:
		reach = -pos.y / dir.y
		has_cursor = reach < 300.0
	if has_cursor:
		var p := pos + dir * (reach - 0.02)
		cursor = Vector3(round(p.x), snappedf(p.y, 0.1), round(p.z))

	var pl := Lines.new()
	var white := Color(1.0, 1.0, 1.0)
	var gold := Color(1.0, 0.8, 0.15)
	if has_cursor and not walking:
		pl.add(cursor + Vector3(-0.5, 0, 0), cursor + Vector3(0.5, 0, 0), white)
		pl.add(cursor + Vector3(0, 0, -0.5), cursor + Vector3(0, 0, 0.5), white)
		pl.add(cursor, cursor + Vector3(0, 1.0, 0), white)
		if tool == T_BOX:
			var b: Array = _box_from(corner if corner_set else cursor, cursor)
			MapDraw.box_edges(pl, b[0], b[1], gold if corner_set else gold * 0.45)
		elif tool == T_RAMP:
			var b: Array = _box_from(corner if corner_set else cursor, cursor)
			MapDraw.ramp_edges(pl, PackedFloat64Array([b[0].x, b[0].y, b[0].z, b[1].x, b[1].y, b[1].z, float(_facing_dir())]), 0, gold if corner_set else gold * 0.45)
		elif tool == T_MOVER:
			var b: Array = _box_from(corner if corner_set else cursor, cursor)
			var top := Vector3(b[1].x, b[0].y + 0.5, b[1].z)
			var travel: Vector3 = MOVER_DIRS[mover_dir] * mover_dist
			MapDraw.box_edges(pl, b[0], top, gold if corner_set else gold * 0.45)
			MapDraw.box_edges(pl, b[0] + travel, top + travel, gold * 0.45)
		elif tool == T_BOARD:
			_board_sample(pl, cursor, _board_facing(cursor), board_h, 0.6)
		elif tool == T_TELE:
			var from := corner if corner_set else cursor
			MapDraw.box_edges(pl, from + Vector3(-1, 0, -1), from + Vector3(1, 0.3, 1), MapDraw.TELE_COLOR)
			if corner_set:
				pl.add(from + Vector3(0, 1, 0), cursor + Vector3(0, 1, 0), MapDraw.TELE_COLOR * 0.6)
				MapDraw.box_edges(pl, cursor + Vector3(-0.4, 0, -0.4), cursor + Vector3(0.4, 1.8, 0.4), MapDraw.TELE_COLOR)
		elif tool == T_PAD:
			MapDraw.box_edges(pl, cursor + Vector3(-1, 0, -1), cursor + Vector3(1, 0.3, 1), gold)
			# show where the pad throws a player
			var q := cursor + Vector3(0, 0.9, 0)
			var v := _pad_velocity()
			for i in 80:
				var nq := q + v * 0.04
				v.y -= Sim.GRAVITY * 0.04
				if i % 2 == 0:
					pl.add(q, nq, Color(1.0, 0.55, 0.15))
				if Sim.ray_world(q, (nq - q).normalized(), world, q.distance_to(nq)) < q.distance_to(nq) - 0.001 and i > 2:
					break
				q = nq
	pl.commit(preview)

	hud_tool.text = "WALK TEST" if walking else "%s  %s" % [str((tool + 1) % 10) if tool < 10 else "Q/E", TOOLS[tool]]
	var extra := ""
	if tool == T_BOX or tool == T_RAMP:
		extra = "   height %.1f" % box_h
	elif tool == T_MOVER:
		extra = "   moves %d %s, %.1f s per trip" % [int(mover_dist), MOVER_DIR_NAMES[mover_dir], mover_secs]
	elif tool == T_FLAG:
		extra = "   team: %s" % MapDraw.TEAM_NAMES[flag_team]
	elif tool == T_BOARD:
		extra = "   letter size %.1f" % board_h
	elif tool == T_POWER:
		extra = "   power-up: %s" % MapDraw.ITEM_NAMES[power_kind]
	elif tool == T_PAD:
		extra = "   power %d   distance %d" % [int(pad_up), int(pad_out)]
	elif tool == T_TERMINAL:
		extra = "   effect: %s" % MapDraw.TERM_LABELS[term_effect]
	hud_hint.text = "Tab: back to building" if walking else HINTS[tool] + extra + "\n1-9, 0 tools (Q/E for more)  -  WASD fly, Space up, C down, Shift fast  -  Z undo  -  Tab walk test  -  Esc save / load / exit"
	hud_info.text = "%s\n%d blocks  %d ramps  %d pads\n%d platforms  %d teleporters\n%d spawns  %d pickups  %d terminals  %d scoreboards" % [map_name, boxes.size(), ramps.size(), pads.size(), movers.size(), teles.size(), spawns.size(), items.size(), terminals.size(), boards.size()]


# ---------------------------------------------------------------- self test

## Used by "--editor-test=picture.png": builds a few things, checks save and
## reload give the same map, and saves a screenshot.
func self_test(shot: String) -> void:
	# share codes: this map out and back in, and a code made by the server
	var before_code := to_text()
	var code := MapCode.encode(before_code)
	print("editor: share code %d characters, decodes to the same map: %s, rejects junk: %s" % [code.length(), MapCode.decode(code) == before_code, MapCode.decode("PHM1:junk!") == "" and MapCode.decode("hello") == ""])
	var server_code := FileAccess.get_file_as_string("/tmp/bunker.code").strip_edges()
	if server_code != "":
		var wrapped := server_code.substr(0, 30) + "\n " + server_code.substr(30)
		print("editor: server's code for Bunker loads: %s (name %s)" % [load_code(wrapped), map_name])
		FileAccess.open("/tmp/editor.code", FileAccess.WRITE).store_string(MapCode.encode(to_text()))
		_load_text(before_code)
	var start := to_text()
	has_cursor = true
	tool = T_BOX
	box_h = 2.4
	cursor = Vector3(-6, 0, -8)
	_click()
	cursor = Vector3(-2, 0, -5)
	_click()
	tool = T_PAD
	yaw = 0.6
	cursor = Vector3(3, 0, -6)
	_click()
	for k in 3:
		tool = 3 + k
		cursor = Vector3(-4 + k * 2, 2.4 if k == 0 else 0.0, -3 - k)
		_click()
	tool = T_TERMINAL
	term_effect = 2
	cursor = Vector3(3, 0, -2)
	_click()
	tool = T_RAMP
	box_h = 2.4
	yaw = PI / 2.0  # facing -x, so the ramp rises towards the block
	cursor = Vector3(2, 0, -8)
	_click()
	cursor = Vector3(-2, 0, -5)
	_click()
	yaw = 0.6
	tool = T_TELE
	cursor = Vector3(10, 0, 10)
	_click()
	cursor = Vector3(-10, 0, 10)
	_click()
	tool = T_MOVER
	cursor = Vector3(8, 0, -2)
	_click()
	cursor = Vector3(11, 0, 1)
	_click()
	tool = T_BOARD
	cursor = Vector3(0, 3, -20)
	_click()
	tool = T_POWER
	power_kind = 6
	cursor = Vector3(-8, 0, 8)
	_click()
	tool = T_FLAG
	cursor = Vector3(-15, 0, 0)
	_click()
	flag_team = 1
	cursor = Vector3(15, 0, 0)
	_click()
	tool = T_SPAWN
	cursor = Vector3(6, 0, 6)
	_click()
	_click()
	_undo()
	var built := to_text()
	_load_text(built)
	print("editor: counts ", boxes.size(), " boxes ", pads.size(), " pads ", spawns.size(), " spawns ", items.size(), " items ", terminals.size(), " terminals ", ramps.size(), " ramps ", teles.size(), " teleporters ", movers.size(), " platforms ", flags, " boards ", boards)
	print("editor: reload matches ", to_text() == built)
	name_edit.text = "Editor Test"
	_save()
	print("editor: ", panel_msg.text.replace("\n", " | "))
	_refresh_files()
	print("editor: files ", file_list.item_count)
	for k in 14:
		_undo()
	print("editor: undo back to start ", to_text() == start)
	_load_text(built)
	yaw = 0.35
	pitch = -0.35
	pos = Vector3(4, 5, 6)
	tool = T_PAD
	for k in 20:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(shot)
	# walk test: drop onto the floor and run forward
	walking = true
	state = PackedFloat64Array([0, 3, 0, 0, 0, 0, 0])
	for k in 60:
		Sim.step(state, 0.0, Sim.BTN_FWD, world)
	print("editor: walk test landed at height ", snappedf(state[1], 0.01), " moved ", snappedf(-state[2], 0.1))
	# run up the ramp onto the block, and ride the platform
	state = PackedFloat64Array([6, 0.9, -7.55, 0, 0, 0, 1])  # a line that misses the jump pad
	for k in 90:
		Sim.step(state, PI / 2.0, Sim.BTN_FWD if state[0] > -4.0 else 0, world)
	print("editor: ramp walk reached height ", snappedf(state[1] - 0.9, 0.01), " at x ", snappedf(state[0], 0.1))
	state = PackedFloat64Array([9.5, 1.4, -0.5, 0, 0, 0, 1])
	var top := 0.0
	for k in 240:
		Sim.step(state, 0.0, 0, world, Sim.GRAVITY, k + 1)
		top = maxf(top, state[1] - 0.9)
	print("editor: platform lifted the player to ", snappedf(top, 0.01))
	get_tree().quit()
