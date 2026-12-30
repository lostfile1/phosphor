extends RefCounted
## The settings panel and the server browser.

const Settings = preload("res://settings.gd")
const Replay = preload("res://replay.gd")


class UI:
	static func label(parent: Node, text: String, size := 16, color := Color(0.45, 1.0, 1.0)) -> Label:
		var l := Label.new()
		l.text = text
		l.add_theme_font_size_override("font_size", size)
		l.add_theme_color_override("font_color", color)
		parent.add_child(l)
		return l


class SettingsPanel extends PanelContainer:
	signal closed
	var waiting := ""          # action being rebound, if any
	var key_buttons := {}

	func _init() -> void:
		var margin := MarginContainer.new()
		for side in ["left", "right", "top", "bottom"]:
			margin.add_theme_constant_override("margin_" + side, 18)
		add_child(margin)
		var outer := VBoxContainer.new()
		outer.custom_minimum_size = Vector2(560, 0)
		outer.add_theme_constant_override("separation", 6)
		margin.add_child(outer)
		UI.label(outer, "SETTINGS", 26)
		var tabs := TabContainer.new()
		tabs.custom_minimum_size = Vector2(560, 300)  # pages scroll; this keeps the panel inside a small window
		outer.add_child(tabs)
		var page := func(title: String) -> VBoxContainer:
			var scroll := ScrollContainer.new()
			scroll.name = title
			scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
			tabs.add_child(scroll)
			var p := VBoxContainer.new()
			p.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			p.add_theme_constant_override("separation", 6)
			scroll.add_child(p)
			return p

		# --- game
		var box: VBoxContainer = page.call("Game")
		_slider(box, "Mouse sensitivity", 0.1, 4.0, 0.05, Settings.sens, func(v: float) -> void: Settings.sens = v)
		_slider(box, "Field of view", 70, 130, 1, Settings.fov, func(v: float) -> void: Settings.fov = v)
		_check(box, "Invert mouse up and down", Settings.invert_y, func(on: bool) -> void: Settings.invert_y = on)
		_check(box, "Record matches for replays", Settings.record, func(on: bool) -> void: Settings.record = on)
		UI.label(box, "Controller", 18)
		_slider(box, "Look speed", 0.2, 4.0, 0.05, Settings.pad_sens, func(v: float) -> void: Settings.pad_sens = v)
		_check(box, "Invert the right stick up and down", Settings.pad_invert, func(on: bool) -> void: Settings.pad_invert = on)
		_check(box, "Aim assist: the view slows a little over an enemy", Settings.aim_assist, func(on: bool) -> void: Settings.aim_assist = on)
		UI.label(box, "Left stick move, right stick look, A jump, right trigger fire, X use,\nbumpers or d-pad left/right switch weapon, Y taunt, d-pad down watch,\nBack scores, Start menu. In menus: d-pad and A, B to go back.", 12, Color(0.4, 0.7, 0.7))

		# --- sound
		box = page.call("Sound")
		_slider(box, "Volume", 0, 1, 0.05, Settings.volume, func(v: float) -> void:
			Settings.volume = v
			Settings.apply_audio())
		_slider(box, "Announcer", 0, 1, 0.05, Settings.voice, func(v: float) -> void: Settings.voice = v)
		_slider(box, "Sound effects", 0, 1, 0.05, Settings.effects, func(v: float) -> void: Settings.effects = v)
		_slider(box, "Music", 0, 1, 0.05, Settings.music, func(v: float) -> void: Settings.music = v)
		_check(box, "Announcer makes remarks about how you are doing", Settings.chatter, func(on: bool) -> void: Settings.chatter = on)

		# --- accessibility
		box = page.call("Accessibility")
		UI.label(box, "Seeing", 18)
		_slider(box, "Screen flashes", 0, 1, 0.05, Settings.flashes, func(v: float) -> void: Settings.flashes = v)
		UI.label(box, "Hit flashes, the yellow pizza-time flash and the overvolt shimmer. 0 turns them off;\nthe text alerts still show.", 12, Color(0.4, 0.7, 0.7))
		_slider(box, "View widens at speed", 0, 1, 0.05, Settings.speed_view, func(v: float) -> void: Settings.speed_view = v)
		_slider(box, "Floor ripples", 0, 1, 0.05, Settings.ripples, func(v: float) -> void: Settings.ripples = v)
		_slider(box, "Text size", 0.75, 1.75, 0.05, Settings.text_size, func(v: float) -> void: Settings.text_size = v)
		UI.label(box, "Text size takes effect when you press Done.", 12, Color(0.4, 0.7, 0.7))
		_choice(box, "Team colours", Settings.PALETTES.map(func(p: Array) -> String: return p[0]), Settings.palette,
			func(i: int) -> void: Settings.palette = i)
		UI.label(box, "Flags and bases change colour from the next map.", 12, Color(0.4, 0.7, 0.7))
		UI.label(box, "Crosshair", 18)
		_choice(box, "Shape", Settings.CROSS_STYLES, Settings.cross_style, func(i: int) -> void: Settings.cross_style = i)
		_choice(box, "Colour", Settings.CROSS_COLORS.map(func(c: Array) -> String: return c[0]), Settings.cross_color,
			func(i: int) -> void: Settings.cross_color = i)
		_slider(box, "Size", 0.5, 3.0, 0.1, Settings.cross_size, func(v: float) -> void: Settings.cross_size = v)
		UI.label(box, "Hearing", 18)
		_check(box, "Captions: show what the announcer says", Settings.captions, func(on: bool) -> void: Settings.captions = on)
		_check(box, "Arrows around the crosshair point to whoever hits you", Settings.damage_arrows, func(on: bool) -> void: Settings.damage_arrows = on)

		# --- keys
		box = page.call("Keys")
		UI.label(box, "Click a key, then press the new one (Esc cancels)", 14)
		var grid := GridContainer.new()
		grid.columns = 4
		grid.add_theme_constant_override("h_separation", 12)
		box.add_child(grid)
		for def: Array in Settings.ACTIONS:
			UI.label(grid, def[1], 14)
			var b := Button.new()
			b.custom_minimum_size = Vector2(110, 0)
			b.pressed.connect(_rebind.bind(def[0]))
			grid.add_child(b)
			key_buttons[def[0]] = b
		_refresh_keys()
		UI.label(box, "Weapons are on 1-4 and the mouse wheel. Fire is the left mouse button.", 14, Color(0.4, 0.7, 0.7))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		outer.add_child(row)
		var reset := Button.new()
		reset.text = "Default keys"
		reset.pressed.connect(func() -> void:
			Settings.keys = Settings.DEFAULT_KEYS.duplicate()
			_refresh_keys())
		row.add_child(reset)
		var done := Button.new()
		done.text = "Done"
		done.pressed.connect(func() -> void:
			Settings.save_file()
			closed.emit())
		row.add_child(done)

	func _slider(box: Node, title: String, lo: float, hi: float, step: float, value: float, on_change: Callable) -> void:
		var row := HBoxContainer.new()
		box.add_child(row)
		var name_label := UI.label(row, title, 14)
		name_label.custom_minimum_size = Vector2(170, 0)
		var s := HSlider.new()
		s.min_value = lo
		s.max_value = hi
		s.step = step
		s.value = value
		s.custom_minimum_size = Vector2(260, 0)
		row.add_child(s)
		var shown := UI.label(row, str(snappedf(value, step)), 14)
		s.value_changed.connect(func(v: float) -> void:
			shown.text = str(snappedf(v, step))
			on_change.call(v))

	func _check(box: Node, title: String, value: bool, on_change: Callable) -> void:
		var c := CheckBox.new()
		c.text = title
		c.button_pressed = value
		c.toggled.connect(on_change)
		box.add_child(c)

	func _choice(box: Node, title: String, options: Array, value: int, on_change: Callable) -> void:
		var row := HBoxContainer.new()
		box.add_child(row)
		var name_label := UI.label(row, title, 14)
		name_label.custom_minimum_size = Vector2(170, 0)
		var pick := OptionButton.new()
		for o: String in options:
			pick.add_item(o)
		pick.selected = value
		pick.item_selected.connect(on_change)
		row.add_child(pick)

	func _refresh_keys() -> void:
		for action: String in key_buttons:
			key_buttons[action].text = Settings.key_name(action)

	func _rebind(action: String) -> void:
		waiting = action
		key_buttons[action].text = "press a key"

	func _input(e: InputEvent) -> void:
		if waiting == "" or not (e is InputEventKey) or not e.pressed:
			return
		if e.physical_keycode != KEY_ESCAPE:
			Settings.keys[waiting] = e.physical_keycode
		waiting = ""
		_refresh_keys()
		get_viewport().set_input_as_handled()


class ServerBrowser extends PanelContainer:
	signal chosen(address: String)
	signal closed
	const MODES := ["FFA", "TDM", "CTF"]
	var udp := PacketPeerUDP.new()
	var master_edit := LineEdit.new()
	var list := ItemList.new()
	var status: Label
	var addresses: Array[String] = []
	var asked_at := -10.0

	func _init() -> void:
		var margin := MarginContainer.new()
		for side in ["left", "right", "top", "bottom"]:
			margin.add_theme_constant_override("margin_" + side, 18)
		add_child(margin)
		var box := VBoxContainer.new()
		box.custom_minimum_size = Vector2(560, 0)
		box.add_theme_constant_override("separation", 8)
		margin.add_child(box)
		UI.label(box, "SERVERS", 26)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		box.add_child(row)
		UI.label(row, "List from", 14)
		master_edit.text = Settings.master
		master_edit.placeholder_text = "master server address"
		master_edit.custom_minimum_size = Vector2(260, 0)
		master_edit.text_submitted.connect(func(_t: String) -> void: refresh())
		row.add_child(master_edit)
		var again := Button.new()
		again.text = "Refresh"
		again.pressed.connect(refresh)
		row.add_child(again)
		list.custom_minimum_size = Vector2(0, 240)
		list.item_activated.connect(_pick)
		list.item_clicked.connect(func(i: int, _p: Vector2, _b: int) -> void: _pick(i))
		box.add_child(list)
		status = UI.label(box, "", 14, Color(1.0, 0.8, 0.3))
		var close := Button.new()
		close.text = "Back"
		close.pressed.connect(func() -> void: closed.emit())
		box.add_child(close)

	func _pick(i: int) -> void:
		if i >= 0 and i < addresses.size():
			chosen.emit(addresses[i])

	func refresh() -> void:
		list.clear()
		addresses.clear()
		Settings.master = master_edit.text.strip_edges()
		Settings.save_file()
		var host := Settings.master
		var port := 27950
		var colon := host.rfind(":")
		if colon > 0:
			port = host.substr(colon + 1).to_int()
			host = host.substr(0, colon)
		if not host.is_valid_ip_address():
			host = IP.resolve_hostname(host, IP.TYPE_IPV4)
		udp.close()
		udp = PacketPeerUDP.new()
		if host == "" or port <= 0 or udp.connect_to_host(host, port) != OK:
			status.text = "Could not reach that address"
			return
		var ask := PackedByteArray([76])  # 'L', padded: the master ignores short requests (see master/main.go)
		ask.resize(512)
		udp.put_packet(ask)
		asked_at = Time.get_ticks_msec() / 1000.0
		status.text = "Asking for the list..."

	func _process(_delta: float) -> void:
		if asked_at < 0.0:
			return
		while udp.get_available_packet_count() > 0:
			_parse(udp.get_packet())
			asked_at = -10.0
		if asked_at > 0.0 and Time.get_ticks_msec() / 1000.0 - asked_at > 2.5:
			asked_at = -10.0
			status.text = "No answer from the master server"

	func _parse(p: PackedByteArray) -> void:
		if p.size() < 2 or p[0] != 76:
			return
		var b := StreamPeerBuffer.new()
		b.data_array = p
		b.seek(2)
		for i in p[1]:
			if b.get_size() - b.get_position() < 11:
				break
			var ip := "%d.%d.%d.%d" % [b.get_u8(), b.get_u8(), b.get_u8(), b.get_u8()]
			var port := b.get_u16()
			var players := b.get_u8()
			var slots := b.get_u8()
			var mode := b.get_u8()
			var locked := mode & 0x80 != 0  # needs a password
			mode &= 0x7f
			var server_name := b.get_utf8_string(mini(b.get_u8(), b.get_available_bytes()))
			var map_name := b.get_utf8_string(mini(b.get_u8(), b.get_available_bytes()))
			addresses.append("%s:%d" % [ip, port])
			list.add_item("%s%s   -   %s   -   %s   -   %d/%d" % ["[password] " if locked else "", server_name, map_name, MODES[mode] if mode < 3 else "?", players, slots])
		status.text = "%d server%s. Click one to join." % [addresses.size(), "" if addresses.size() == 1 else "s"] if addresses.size() > 0 else "No servers are listed right now"


class OfflinePanel extends PanelContainer:
	signal start(map_path: String, mode: String, bots: int, skill: int)
	signal closed
	const MODES := [["Free for all", "ffa"], ["Team deathmatch", "tdm"], ["Capture the flag", "ctf"]]
	var maps := {}
	var map_pick := OptionButton.new()
	var mode_pick := OptionButton.new()
	var bots := 5
	var skill := 3

	func _init(map_list: Dictionary) -> void:
		maps = map_list
		var margin := MarginContainer.new()
		for side in ["left", "right", "top", "bottom"]:
			margin.add_theme_constant_override("margin_" + side, 18)
		add_child(margin)
		var box := VBoxContainer.new()
		box.custom_minimum_size = Vector2(440, 0)
		box.add_theme_constant_override("separation", 8)
		margin.add_child(box)
		UI.label(box, "PLAY OFFLINE", 26)
		UI.label(box, "A private match against bots, on this computer only.", 14, Color(0.4, 0.7, 0.7))
		var names: Array = maps.keys()
		names.sort()
		for n: String in names:
			map_pick.add_item(n)
		box.add_child(_row("Map", map_pick))
		for m: Array in MODES:
			mode_pick.add_item(m[0])
		box.add_child(_row("Mode", mode_pick))
		box.add_child(_row("Bots", _slider(0, 15, bots, func(v: float) -> void: bots = int(v))))
		box.add_child(_row("Bot skill", _slider(1, 5, skill, func(v: float) -> void: skill = int(v))))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		box.add_child(row)
		var go := Button.new()
		go.text = "Start"
		go.pressed.connect(func() -> void:
			if map_pick.item_count > 0:
				start.emit(maps[map_pick.get_item_text(map_pick.selected)], MODES[mode_pick.selected][1], bots, skill))
		row.add_child(go)
		var back := Button.new()
		back.text = "Back"
		back.pressed.connect(func() -> void: closed.emit())
		row.add_child(back)

	func _row(title: String, control: Control) -> HBoxContainer:
		var row := HBoxContainer.new()
		var l := UI.label(row, title, 14)
		l.custom_minimum_size = Vector2(110, 0)
		control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(control)
		return row

	func _slider(lo: int, hi: int, value: int, on_change: Callable) -> HBoxContainer:
		var holder := HBoxContainer.new()
		var s := HSlider.new()
		s.min_value = lo
		s.max_value = hi
		s.step = 1
		s.value = value
		s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		holder.add_child(s)
		var shown := UI.label(holder, str(value), 14)
		shown.custom_minimum_size = Vector2(28, 0)
		s.value_changed.connect(func(v: float) -> void:
			shown.text = str(int(v))
			on_change.call(v))
		return holder


class ReplayBrowser extends PanelContainer:
	signal chosen(file_name: String)
	signal closed
	var list := ItemList.new()
	var files: Array = []
	var status: Label

	func _init() -> void:
		var margin := MarginContainer.new()
		for side in ["left", "right", "top", "bottom"]:
			margin.add_theme_constant_override("margin_" + side, 18)
		add_child(margin)
		var box := VBoxContainer.new()
		box.custom_minimum_size = Vector2(520, 0)
		box.add_theme_constant_override("separation", 8)
		margin.add_child(box)
		UI.label(box, "REPLAYS", 26)
		UI.label(box, "Matches you play are recorded (Settings can turn this off). The newest %d are kept." % Replay.KEEP, 14, Color(0.4, 0.7, 0.7))
		list.custom_minimum_size = Vector2(0, 260)
		list.item_activated.connect(_play)
		box.add_child(list)
		status = UI.label(box, "", 14, Color(1.0, 0.8, 0.3))
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		box.add_child(row)
		for def: Array in [["Watch", func() -> void: _play(_picked())], ["Delete", _delete], ["Show folder", func() -> void: OS.shell_open(ProjectSettings.globalize_path(Replay.DIR))], ["Back", func() -> void: closed.emit()]]:
			var b := Button.new()
			b.text = def[0]
			b.pressed.connect(def[1])
			row.add_child(b)
		refresh()

	func refresh() -> void:
		list.clear()
		files = Replay.list()
		for f: String in files:
			# 2026-12-21_18-40-02_crossfire.phr -> 2026-12-21 18:40  crossfire
			var parts := f.get_basename().split("_")
			var shown := f
			if parts.size() >= 3:
				shown = "%s  %s   %s" % [parts[0], parts[1].substr(0, 5).replace("-", ":"), " ".join(parts.slice(2))]
			var kb := FileAccess.get_file_as_bytes(Replay.DIR.path_join(f)).size() / 1024
			list.add_item("%s   (%d KB)" % [shown, kb])
		status.text = "" if files.size() > 0 else "No recordings yet: play a match first."

	func _picked() -> int:
		var sel := list.get_selected_items()
		return sel[0] if sel.size() > 0 else (0 if files.size() > 0 else -1)

	func _play(i: int) -> void:
		if i >= 0 and i < files.size():
			chosen.emit(files[i])

	func _delete() -> void:
		var i := _picked()
		if i >= 0 and i < files.size():
			DirAccess.remove_absolute(Replay.DIR.path_join(files[i]))
			refresh()
