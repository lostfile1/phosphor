extends RefCounted
## Vector drawing of maps, pickups and terminals, shared by the game and the map editor.

const Lines = preload("res://lines.gd")

const EDGE_COLOR := Color(0.3, 0.9, 1.0)
const GRID_COLOR := Color(0.08, 0.3, 0.4)
const PAD_COLOR := Color(1.0, 0.8, 0.15)
const ITEM_COLORS := [Color(1.0, 0.2, 0.2), Color(1.0, 0.5, 0.12), Color(0.3, 1.0, 0.45),
	Color(0.95, 0.2, 1.0), Color(0.25, 0.55, 1.0), Color(0.8, 0.85, 0.95), Color(1.0, 0.45, 0.2)]
const ITEM_NAMES := ["HEALTH", "ROCKETS", "RAILGUN", "OVERVOLT", "AFTERBURNER", "GHOST", "BURN-IN"]
const POWER_FIRST := 3  # item kinds from here on are power-ups
const TERM_LABELS := ["REVEAL", "BLACKOUT", "LOW GRAVITY"]
const TERM_COLOR := Color(1.0, 0.25, 0.95)
const PIZZA_COLOR := Color(1.0, 0.85, 0.1)
const TELE_COLOR := Color(0.7, 0.35, 1.0)
const MOVER_COLOR := Color(0.75, 1.0, 0.95)
static var TEAM_COLORS := [Color(1.0, 0.22, 0.15), Color(0.3, 0.5, 1.0)]  # set from the colour setting
const TEAM_NAMES := ["RED", "BLUE"]


static func line(l: Lines, a: Vector3, b: Vector3, c: Color) -> void:
	l.add(a, b, c)


static func box_edges(l: Lines, mn: Vector3, mx: Vector3, c: Color) -> void:
	for a in 3:
		var u := (a + 1) % 3
		var v := (a + 2) % 3
		for cu: float in [mn[u], mx[u]]:
			for cv: float in [mn[v], mx[v]]:
				var p := Vector3.ZERO
				var q := Vector3.ZERO
				p[a] = mn[a]
				q[a] = mx[a]
				p[u] = cu
				q[u] = cu
				p[v] = cv
				q[v] = cv
				l.add(p, q, c)


static func box_grid(l: Lines, mn: Vector3, mx: Vector3, c: Color) -> void:
	for a in 3:  # the two faces at each end of this axis
		for face: float in [mn[a], mx[a]]:
			for k in 2:
				var u := (a + 1 + k) % 3  # lines step along u and run along v
				var v := (a + 2 - k) % 3
				var x: float = ceil(mn[u] / 2.0) * 2.0
				while x < mx[u] - 0.01:
					if x > mn[u] + 0.01:
						var p := Vector3.ZERO
						var q := Vector3.ZERO
						p[a] = face
						q[a] = face
						p[u] = x
						q[u] = x
						p[v] = mn[v]
						q[v] = mx[v]
						l.add(p, q, c)
					x += 2.0


## A spinning pickup: 0 health (a cross), 1 rockets (a dart), 2 railgun (a long needle).
static func item_node(kind: int) -> MeshInstance3D:
	var l := Lines.new()
	var pts: Array = []
	if kind == 0:
		for a in 3:
			var p := Vector3.ZERO
			p[a] = 0.35
			pts.append_array([p, -p])
		pts.append_array([Vector3(-0.35, 0.12, 0), Vector3(-0.35, -0.12, 0), Vector3(0.35, 0.12, 0), Vector3(0.35, -0.12, 0)])
		pts.append_array([Vector3(-0.12, 0.35, 0), Vector3(0.12, 0.35, 0), Vector3(-0.12, -0.35, 0), Vector3(0.12, -0.35, 0)])
	elif kind == 1:
		var tip := Vector3(0, 0.45, 0)
		for k in 4:
			var a := Vector3(cos(k * PI / 2.0), 0, sin(k * PI / 2.0)) * 0.14
			var b := Vector3(cos((k + 1) * PI / 2.0), 0, sin((k + 1) * PI / 2.0)) * 0.14
			pts.append_array([tip, a + Vector3(0, 0.15, 0), a + Vector3(0, 0.15, 0), a + Vector3(0, -0.3, 0)])
			pts.append_array([a + Vector3(0, -0.3, 0), b + Vector3(0, -0.3, 0), a + Vector3(0, -0.3, 0), a * 2.2 + Vector3(0, -0.45, 0)])
	elif kind == 2:
		for k in 4:
			var a := Vector3(0, cos(k * PI / 2.0), sin(k * PI / 2.0)) * 0.1
			var b := Vector3(0, cos((k + 1) * PI / 2.0), sin((k + 1) * PI / 2.0)) * 0.1
			pts.append_array([Vector3(0.6, 0, 0), a, Vector3(-0.6, 0, 0), a, a, b])
	else:
		pts = _power_shape(kind)
	for i in range(0, pts.size(), 2):
		l.add(pts[i], pts[i + 1], Color.WHITE)
	return Lines.node(l, Lines.material(4.0, ITEM_COLORS[kind]))


## The Pizza Box: a flat box with a sliced pizza drawn on the lid, under a tall beacon.
static func pizza_node() -> MeshInstance3D:
	var l := Lines.new()
	var w := Color.WHITE
	box_edges(l, Vector3(-0.45, -0.06, -0.45), Vector3(0.45, 0.06, 0.45), w)
	for k in 12:
		var a := Vector3(cos(k * TAU / 12.0), 0, sin(k * TAU / 12.0)) * 0.36 + Vector3(0, 0.07, 0)
		var b := Vector3(cos((k + 1) * TAU / 12.0), 0, sin((k + 1) * TAU / 12.0)) * 0.36 + Vector3(0, 0.07, 0)
		l.add(a, b, w)
		if k % 2 == 0:
			l.add(a, Vector3(0, 0.07, 0), w)
	l.add(Vector3(0, 0.6, 0), Vector3(0, 30.0, 0), Color(0.35, 0.35, 0.35))  # beacon, so it can be found
	return Lines.node(l, Lines.material(4.5, PIZZA_COLOR))


## The disco ball: a faceted ball hanging under a beacon.
static func disco_node() -> MeshInstance3D:
	var l := Lines.new()
	var w := Color.WHITE
	for ring in 3:  # three rings of latitude and six meridians make the facets
		var y := (ring - 1) * 0.3
		var r := sqrt(0.2025 - y * y)
		for k in 8:
			l.add(Vector3(cos(k * TAU / 8.0) * r, y, sin(k * TAU / 8.0) * r), Vector3(cos((k + 1) * TAU / 8.0) * r, y, sin((k + 1) * TAU / 8.0) * r), w)
	for k in 6:
		var a := k * TAU / 6.0
		for seg in 6:
			var p0 := -PI / 2.0 + seg * PI / 6.0
			var p1 := -PI / 2.0 + (seg + 1) * PI / 6.0
			l.add(Vector3(cos(a) * cos(p0), sin(p0), sin(a) * cos(p0)) * 0.45, Vector3(cos(a) * cos(p1), sin(p1), sin(a) * cos(p1)) * 0.45, w)
	l.add(Vector3(0, 0.45, 0), Vector3(0, 30.0, 0), Color(0.3, 0.3, 0.3))
	return Lines.node(l, Lines.material(4.5, Color(0.9, 0.5, 1.0)))


## Power-ups: a symbol inside a spinning cage, larger than ordinary pickups.
static func _power_shape(kind: int) -> Array:
	var pts: Array = []
	var zig := func(path: Array) -> void:  # a connected run of points, as line pairs
		for i in range(1, path.size()):
			pts.append_array([path[i - 1], path[i]])
	match kind:
		3:  # overvolt: a lightning bolt
			zig.call([Vector3(0.12, 0.5, 0), Vector3(-0.15, 0.05, 0), Vector3(0.1, 0.05, 0), Vector3(-0.12, -0.5, 0)])
			zig.call([Vector3(0.22, 0.5, 0), Vector3(-0.05, 0.12, 0), Vector3(0.2, 0.12, 0), Vector3(-0.02, -0.38, 0)])
		4:  # afterburner: three chevrons
			for k in 3:
				var y := 0.3 - k * 0.3
				zig.call([Vector3(-0.35, y - 0.2, 0), Vector3(0, y, 0), Vector3(0.35, y - 0.2, 0)])
		5:  # ghost: a player outline drawn in broken lines
			var ring := [Vector3(0.3, 0.05, 0), Vector3(0, 0.05, 0.3), Vector3(-0.3, 0.05, 0), Vector3(0, 0.05, -0.3)]
			for k in 4:
				var a: Vector3 = ring[k]
				var b: Vector3 = ring[(k + 1) % 4]
				pts.append_array([a, a.lerp(b, 0.4), a.lerp(b, 0.6), b])
				pts.append_array([Vector3(0, -0.5, 0), Vector3(0, -0.5, 0).lerp(a, 0.5)])
				pts.append_array([Vector3(0, 0.5, 0).lerp(a, 0.5), Vector3(0, 0.5, 0)])
		6:  # burn-in: a flame
			zig.call([Vector3(0, -0.45, 0), Vector3(-0.3, -0.2, 0), Vector3(-0.22, 0.1, 0), Vector3(-0.08, -0.02, 0), Vector3(-0.05, 0.5, 0), Vector3(0.12, 0.15, 0), Vector3(0.22, 0.28, 0), Vector3(0.3, -0.2, 0), Vector3(0, -0.45, 0)])
			zig.call([Vector3(0, -0.3, 0), Vector3(-0.1, -0.12, 0), Vector3(0.02, 0.1, 0), Vector3(0.1, -0.12, 0), Vector3(0, -0.3, 0)])
	# the cage: an octahedron
	var tips := [Vector3(0.62, 0, 0), Vector3(-0.62, 0, 0), Vector3(0, 0, 0.62), Vector3(0, 0, -0.62)]
	for k in 4:
		var a: Vector3 = tips[[0, 2, 1, 3][k]]
		var b: Vector3 = tips[[2, 1, 3, 0][k]]
		pts.append_array([a, b, a, Vector3(0, 0.75, 0), a, Vector3(0, -0.75, 0)])
	return pts


## A terminal: a console on a stand with a slanted screen and an aerial.
static func terminal_node() -> MeshInstance3D:
	var l := Lines.new()
	var w := Color.WHITE
	box_edges(l, Vector3(-0.2, 0, -0.15), Vector3(0.2, 0.9, 0.15), w)
	var scr := [Vector3(-0.45, 0.9, 0.25), Vector3(0.45, 0.9, 0.25), Vector3(0.45, 1.45, -0.2), Vector3(-0.45, 1.45, -0.2)]
	for k in 4:
		l.add(scr[k], scr[(k + 1) % 4], w)
	for k in 3:  # lines of "text" on the screen
		var t := 0.25 + k * 0.25
		l.add(scr[0].lerp(scr[3], t) + Vector3(0.1, 0, 0), scr[1].lerp(scr[2], t) - Vector3(0.1 + k * 0.2, 0, 0), w)
	l.add(Vector3(0.35, 1.37, -0.13), Vector3(0.35, 2.1, -0.13), w)
	l.add(Vector3(0.25, 2.1, -0.13), Vector3(0.45, 2.1, -0.13), w)
	return Lines.node(l, Lines.material(4.0, TERM_COLOR))


## A team flag: a pole with a pennant, standing in a ring.
static func flag_node(team: int) -> MeshInstance3D:
	var l := Lines.new()
	var w := Color.WHITE
	l.add(Vector3.ZERO, Vector3(0, 2.3, 0), w)
	l.add(Vector3(0, 2.3, 0), Vector3(0.9, 2.0, 0), w)
	l.add(Vector3(0.9, 2.0, 0), Vector3(0, 1.7, 0), w)
	for k in 10:
		l.add(Vector3(cos(k * TAU / 10.0), 0.02, sin(k * TAU / 10.0)) * 0.6, Vector3(cos((k + 1) * TAU / 10.0), 0.02, sin((k + 1) * TAU / 10.0)) * 0.6, w)
	return Lines.node(l, Lines.material(5.0, TEAM_COLORS[team]))


## The six corners of a ramp: [low a, low b, high-bottom a, high-bottom b, high-top a, high-top b]
static func ramp_points(r: PackedFloat64Array, o: int) -> Array[Vector3]:
	var dir := int(r[o + 6])
	var a := 0 if dir < 2 else 2
	var other := 2 - a
	var low_a: float = r[o + a] if dir % 2 == 0 else r[o + 3 + a]
	var high_a: float = r[o + 3 + a] if dir % 2 == 0 else r[o + a]
	var pts: Array[Vector3] = []
	for spec: Array in [[low_a, r[o + 1], 0], [low_a, r[o + 1], 3], [high_a, r[o + 1], 0], [high_a, r[o + 1], 3], [high_a, r[o + 4], 0], [high_a, r[o + 4], 3]]:
		var p := Vector3.ZERO
		p[a] = spec[0]
		p.y = spec[1]
		p[other] = r[o + spec[2] + other]
		pts.append(p)
	return pts


static func ramp_edges(l: Lines, r: PackedFloat64Array, o: int, c: Color) -> void:
	var p := ramp_points(r, o)
	for pair: Array in [[0, 1], [2, 3], [0, 2], [1, 3], [4, 5], [0, 4], [1, 5], [2, 4], [3, 5]]:
		l.add(p[pair[0]], p[pair[1]], c)


static func _solid_box(solid: ImmediateMesh, mn: Vector3, mx: Vector3) -> void:
	# Black faces just inside the wireframe hide whatever is behind the box.
	var s0 := mn + Vector3.ONE * 0.03
	var s1 := mx - Vector3.ONE * 0.03
	for a in 3:
		var u := (a + 1) % 3
		var v := (a + 2) % 3
		for face: float in [s0[a], s1[a]]:
			var quad: Array[Vector3] = []
			for uv: Array in [[s0[u], s0[v]], [s1[u], s0[v]], [s1[u], s1[v]], [s0[u], s1[v]]]:
				var p := Vector3.ZERO
				p[a] = face
				p[u] = uv[0]
				p[v] = uv[1]
				quad.append(p)
			for idx: int in [0, 1, 2, 0, 2, 3]:
				solid.surface_add_vertex(quad[idx])


static func _black() -> StandardMaterial3D:
	var black := StandardMaterial3D.new()
	black.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	black.albedo_color = Color.BLACK
	black.cull_mode = BaseMaterial3D.CULL_DISABLED
	return black


## Rebuilds the wireframe map under map_root from a world (see Sim.parse_map).
## The children are named "solid", "grid" and "edges" so the game can dim them
## (blackout), and "mover0", "mover1"... which place_movers slides around.
static func build(map_root: Node3D, w: Dictionary) -> void:
	for c in map_root.get_children():
		map_root.remove_child(c)
		c.queue_free()
	var boxes: PackedFloat64Array = w["boxes"]
	var pads: PackedFloat64Array = w["pads"]
	var ramps: PackedFloat64Array = w["ramps"]
	var teles: PackedFloat64Array = w["teles"]
	var movers: PackedFloat64Array = w["movers"]
	var edges := Lines.new()
	var grid := Lines.new()
	var solid := ImmediateMesh.new()
	var any_solid := boxes.size() >= 6 or ramps.size() >= 7
	if any_solid:
		solid.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in boxes.size() / 6:
		var o := i * 6
		var mn := Vector3(boxes[o], boxes[o + 1], boxes[o + 2])
		var mx := Vector3(boxes[o + 3], boxes[o + 4], boxes[o + 5])
		box_grid(grid, mn, mx, GRID_COLOR)
		box_edges(edges, mn, mx, EDGE_COLOR)
		_solid_box(solid, mn, mx)
	for i in ramps.size() / 7:
		ramp_edges(edges, ramps, i * 7, EDGE_COLOR)
		var p := ramp_points(ramps, i * 7)
		var mid := (p[0] + p[1] + p[2] + p[3] + p[4] + p[5]) / 6.0
		for k in 6:
			p[k] = p[k].lerp(mid, 0.02)
		# lines up the slope so its tilt reads at a glance
		for k in range(1, 4):
			edges.add(p[0].lerp(p[1], k / 4.0), p[4].lerp(p[5], k / 4.0), GRID_COLOR * 1.6)
		for tri: Array in [[0, 1, 5], [0, 5, 4], [0, 2, 4], [1, 3, 5], [2, 3, 5], [2, 5, 4], [0, 1, 3], [0, 3, 2]]:
			for idx: int in tri:
				solid.surface_add_vertex(p[idx])
	if any_solid:
		solid.surface_end()
	for i in pads.size() / 9:
		var o := i * 9
		var mn := Vector3(pads[o], pads[o + 1], pads[o + 2])
		var mx := Vector3(pads[o + 3], pads[o + 4], pads[o + 5])
		box_edges(edges, mn, mx, PAD_COLOR)
		var y := mx.y
		var mid := (mn + mx) * 0.5
		# an arrow on top pointing where the pad throws you
		var dir := Vector3(pads[o + 6], 0, pads[o + 8])
		dir = dir.normalized() if dir.length() > 0.1 else Vector3(0, 0, -1)
		var side := Vector3(-dir.z, 0, dir.x)
		var r: float = min(mx.x - mn.x, mx.z - mn.z) * 0.35
		var tip := Vector3(mid.x, y, mid.z) + dir * r
		var tail := Vector3(mid.x, y, mid.z) - dir * r
		edges.add(tail, tip, PAD_COLOR)
		edges.add(tip, tip - dir * r * 0.7 + side * r * 0.6, PAD_COLOR)
		edges.add(tip, tip - dir * r * 0.7 - side * r * 0.6, PAD_COLOR)
	for i in teles.size() / 9:
		var o := i * 9
		var mn := Vector3(teles[o], teles[o + 1], teles[o + 2])
		var mx := Vector3(teles[o + 3], teles[o + 4], teles[o + 5])
		box_edges(edges, mn, mx, TELE_COLOR)
		# a doorway of light over the pad, and a marker where it sends you
		var mid := (mn + mx) * 0.5
		for k in 4:
			var c0 := Vector3(mn.x if k % 2 == 0 else mx.x, mx.y, mn.z if k < 2 else mx.z)
			edges.add(c0, Vector3(mid.x, mx.y + 2.4, mid.z), TELE_COLOR)
		var dest := Vector3(teles[o + 6], teles[o + 7] + 0.02, teles[o + 8])
		for k in 8:
			edges.add(dest + Vector3(cos(k * TAU / 8.0), 0, sin(k * TAU / 8.0)) * 0.5, dest + Vector3(cos((k + 1) * TAU / 8.0), 0, sin((k + 1) * TAU / 8.0)) * 0.5, TELE_COLOR * 0.6)

	var solid_node := MeshInstance3D.new()
	solid_node.name = "solid"
	solid_node.mesh = solid
	solid_node.material_override = _black()
	map_root.add_child(solid_node)
	var grid_node := Lines.node(grid, Lines.material(3.0))
	grid_node.name = "grid"
	map_root.add_child(grid_node)
	var edge_node := Lines.node(edges, Lines.material(5.0))
	edge_node.name = "edges"
	map_root.add_child(edge_node)

	for i in movers.size() / 10:
		var o := i * 10
		var mn := Vector3(movers[o], movers[o + 1], movers[o + 2])
		var mx := Vector3(movers[o + 3], movers[o + 4], movers[o + 5])
		var ml := Lines.new()
		box_edges(ml, mn, mx, MOVER_COLOR)
		ml.add(Vector3(mn.x, mx.y, mn.z), Vector3(mx.x, mx.y, mx.z), MOVER_COLOR * 0.5)
		ml.add(Vector3(mx.x, mx.y, mn.z), Vector3(mn.x, mx.y, mx.z), MOVER_COLOR * 0.5)
		var node := Lines.node(ml, Lines.material(5.0))
		node.name = "mover%d" % i
		var ms := ImmediateMesh.new()
		ms.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
		_solid_box(ms, mn, mx)
		ms.surface_end()
		var body := MeshInstance3D.new()
		body.mesh = ms
		body.material_override = _black()
		node.add_child(body)
		map_root.add_child(node)


## Slides the moving platforms to where they are at a (possibly fractional) tick.
static func place_movers(map_root: Node3D, w: Dictionary, tick: float) -> void:
	var movers: PackedFloat64Array = w["movers"]
	for i in movers.size() / 10:
		var node: Node3D = map_root.get_node_or_null("mover%d" % i)
		if node == null:
			continue
		var o := i * 10
		var period: float = movers[o + 9]
		var f := 0.5 - 0.5 * cos(TAU * fposmod(tick, period) / period)
		node.position = Vector3(movers[o + 6], movers[o + 7], movers[o + 8]) * f
