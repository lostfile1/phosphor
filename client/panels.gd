extends RefCounted
## The settings panel and the server browser.

const Settings = preload("res://settings.gd")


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
		var box := VBoxContainer.new()
		box.custom_minimum_size = Vector2(520, 0)
		box.add_theme_constant_override("separation", 6)
		margin.add_child(box)
		UI.label(box, "SETTINGS", 26)
		_slider(box, "Mouse sensitivity", 0.1, 4.0, 0.05, Settings.sens, func(v: float) -> void: Settings.sens = v)
		_slider(box, "Field of view", 70, 130, 1, Settings.fov, func(v: float) -> void: Settings.fov = v)
		_slider(box, "Volume", 0, 1, 0.05, Settings.volume, func(v: float) -> void:
			Settings.volume = v
			Settings.apply_audio())
		_slider(box, "Announcer", 0, 1, 0.05, Settings.voice, func(v: float) -> void: Settings.voice = v)
		_slider(box, "Sound effects", 0, 1, 0.05, Settings.effects, func(v: float) -> void: Settings.effects = v)
		_slider(box, "Music", 0, 1, 0.05, Settings.music, func(v: float) -> void: Settings.music = v)
		var quips := CheckBox.new()
		quips.text = "Announcer makes remarks about how you are doing"
		quips.button_pressed = Settings.chatter
		quips.toggled.connect(func(on: bool) -> void: Settings.chatter = on)
		box.add_child(quips)
		var inv := CheckBox.new()
		inv.text = "Invert mouse up and down"
		inv.button_pressed = Settings.invert_y
		inv.toggled.connect(func(on: bool) -> void: Settings.invert_y = on)
		box.add_child(inv)
		UI.label(box, "Keys (click one, then press the new key; Esc cancels)", 14)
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
		box.add_child(row)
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
			var server_name := b.get_utf8_string(b.get_u8())
			var map_name := b.get_utf8_string(b.get_u8())
			addresses.append("%s:%d" % [ip, port])
			list.add_item("%s   -   %s   -   %s   -   %d/%d" % [server_name, map_name, MODES[mode] if mode < 3 else "?", players, slots])
		status.text = "%d server%s. Click one to join." % [addresses.size(), "" if addresses.size() == 1 else "s"] if addresses.size() > 0 else "No servers are listed right now"
