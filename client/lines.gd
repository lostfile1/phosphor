extends RefCounted
## Thick glowing vector lines, like the beam of a vector display.
## Each line is a thin strip that always faces the camera, with a bright core
## and a soft halo, drawn additively so crossing lines get brighter.
##
##   var l := Lines.new()
##   l.add(a, b, Color(0.3, 1, 1))
##   l.commit(mesh)                       # mesh is an ArrayMesh
##   node.material_override = Lines.material(5.0)

const SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never%s;

uniform float width = 5.0;          // half-width of the glow in pixels
uniform float brightness = 1.0;
uniform vec3 tint = vec3(1.0);
uniform float now = 0.0;            // trails only: lines fade out over "life" seconds
uniform float life = 0.0;
uniform float min_age = 0.0;
uniform vec4 ripples[8];            // rings of light that run along the lines: centre xyz, start time w
uniform float ripple_power[8];
uniform float ripple_now = 0.0;
uniform float ripple_gain = 0.0;    // 0 = these lines ignore ripples
varying vec3 world_pos;
varying vec3 col;
varying float across_w;  // side * w and w: dividing them in the fragment shader gives a value that is
varying float pos_w;     // even across the screen, however steeply the line runs into the distance

void vertex() {
	// CUSTOM0: the other end of the line (xyz) and which side of it this corner is (w)
	// CUSTOM1: colour (rgb); a is +(1 + birth time) at the line's start, -(1 + birth time) at its end
	vec4 a = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	vec4 b = MODELVIEW_MATRIX * vec4(CUSTOM0.xyz, 1.0);
	float near = -0.12;
	if (a.z > near && b.z > near) {
		POSITION = vec4(2.0, 2.0, 2.0, 1.0);  // wholly behind the camera
		world_pos = vec3(0.0);
	} else {
		if (a.z > near) a = mix(b, a, (near - b.z) / (a.z - b.z));
		if (b.z > near) b = mix(a, b, (near - a.z) / (b.z - a.z));
		world_pos = (INV_VIEW_MATRIX * a).xyz;
		a.xyz *= 0.998;  // a hair nearer the eye, so lines never flicker against the black faces under them
		b.xyz *= 0.998;
		vec4 ca = PROJECTION_MATRIX * a;
		vec4 cb = PROJECTION_MATRIX * b;
		vec2 d = (cb.xy / cb.w - ca.xy / ca.w) * VIEWPORT_SIZE;
		float len = length(d);
		vec2 along = len > 0.0001 ? d / len : vec2(1.0, 0.0);
		vec2 side = vec2(-along.y, along.x) * CUSTOM0.w * sign(CUSTOM1.a);
		vec2 off = (side - along * 0.5) * width / VIEWPORT_SIZE;
		POSITION = ca + vec4(off * ca.w, 0.0, 0.0);
	}
	float fade = 1.0;
	if (life > 0.0) {
		float age = now - (abs(CUSTOM1.a) - 1.0);
		fade = pow(clamp(1.0 - age / life, 0.0, 1.0), 1.5) * smoothstep(min_age, min_age + 0.2, age);
	}
	col = CUSTOM1.rgb * tint * brightness * fade;
	across_w = CUSTOM0.w * POSITION.w;
	pos_w = POSITION.w;
}

void fragment() {
	float across = across_w / pos_w;
	float d = across * across;
	float beam = max(exp(-d * 6.0) + 0.25 * exp(-d * 1.6) - 0.05, 0.0);
	float lift = 0.0;
	if (ripple_gain > 0.0) {
		for (int i = 0; i < 8; i++) {
			float age = ripple_now - ripples[i].w;
			if (age >= 0.0 && age < 1.8) {
				float off = distance(world_pos, ripples[i].xyz) - age * 16.0;  // the ring spreads at 16 m/s
				lift += ripple_power[i] * exp(-off * off * 0.7) * (1.0 - age / 1.8);
			}
		}
	}
	ALBEDO = (col * (1.0 + lift * ripple_gain * 3.0) + vec3(lift * ripple_gain * 0.12)) * beam;
}
"""

const K_END := [false, false, true, false, true, true]
const K_SIDE := [-1.0, 1.0, 1.0, -1.0, 1.0, -1.0]

static var _shaders := {}

var verts := PackedVector3Array()
var c0 := PackedFloat32Array()
var c1 := PackedFloat32Array()


func add(a: Vector3, b: Vector3, c: Color) -> void:
	add_timed(a, b, c, 0.0, 0.0)


## Removes the oldest n lines (trails drop their faded tail this way).
func drop_front(n: int) -> void:
	verts = verts.slice(n * 6)
	c0 = c0.slice(n * 24)
	c1 = c1.slice(n * 24)


## A line whose two ends were "born" at different times, for fading trails.
## Two triangles, six corners; written in three bulk appends because this runs
## for every line of every effect, trail and letter.
func add_timed(a: Vector3, b: Vector3, c: Color, ta: float, tb: float) -> void:
	# corners 0..5 sit at a, a, b, a, b, b; each also carries the other end
	verts.append_array(PackedVector3Array([a, a, b, a, b, b]))
	c0.append_array(PackedFloat32Array([
		b.x, b.y, b.z, -1.0, b.x, b.y, b.z, 1.0, a.x, a.y, a.z, 1.0,
		b.x, b.y, b.z, -1.0, a.x, a.y, a.z, 1.0, a.x, a.y, a.z, -1.0]))
	var sa := 1.0 + ta
	var sb := -(1.0 + tb)
	c1.append_array(PackedFloat32Array([
		c.r, c.g, c.b, sa, c.r, c.g, c.b, sa, c.r, c.g, c.b, sb,
		c.r, c.g, c.b, sa, c.r, c.g, c.b, sb, c.r, c.g, c.b, sb]))


func is_empty() -> bool:
	return verts.is_empty()


## Replaces the mesh's contents with the lines added so far.
func commit(mesh: ArrayMesh) -> void:
	mesh.clear_surfaces()
	if verts.is_empty():
		return
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_CUSTOM0] = c0
	arr[Mesh.ARRAY_CUSTOM1] = c1
	var fmt := (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT) | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, fmt)


func to_mesh() -> ArrayMesh:
	var m := ArrayMesh.new()
	commit(m)
	return m


## A new material. on_top draws over everything (used for the gun and editor cursor).
static func material(width: float, tint := Color.WHITE, on_top := false) -> ShaderMaterial:
	if not _shaders.has(on_top):
		var sh := Shader.new()
		sh.code = SHADER % (", depth_test_disabled" if on_top else "")
		_shaders[on_top] = sh
	var mat := ShaderMaterial.new()
	mat.shader = _shaders[on_top]
	mat.set_shader_parameter("width", width)
	mat.set_shader_parameter("tint", Vector3(tint.r, tint.g, tint.b))
	return mat


static func node(lines: RefCounted, mat: ShaderMaterial) -> MeshInstance3D:  # lines: one of these builders
	var n := MeshInstance3D.new()
	n.mesh = lines.to_mesh()
	n.material_override = mat
	n.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return n
