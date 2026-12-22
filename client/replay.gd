extends RefCounted
## Match recordings. The client writes down every update the server sends it
## (snapshots, the player list and the match state) with the time it arrived,
## so a match can be watched again later from any angle.
##
## File (zstd-compressed): "PHRP", version u8, protocol u8, map text (u32 length +
## bytes), then entries of {seconds since start f32, length u16, packet}.

const DIR := "user://replays"
const MAGIC := "PHRP"
const VERSION := 1
const KEEP := 20                # older recordings are deleted
const RECORDED := [3, 4, 8]     # packet types worth keeping: snapshot, roster, match

var file: FileAccess
var start_time := 0.0


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


## Starts a recording of a match on a map. Returns false if it could not.
func begin(protocol: int, map_name: String, map_text: String) -> bool:
	finish()
	DirAccess.make_dir_recursive_absolute(DIR)
	var stamp := Time.get_datetime_string_from_system().replace(":", "-").replace("T", "_")
	var safe := ""
	for ch in map_name.to_lower():
		safe += ch if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9") else "-"
	file = FileAccess.open_compressed("%s/%s_%s.phr" % [DIR, stamp, safe], FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if file == null:
		return false
	file.store_buffer(MAGIC.to_ascii_buffer())
	file.store_8(VERSION)
	file.store_8(protocol)
	var text := map_text.to_utf8_buffer()
	file.store_32(text.size())
	file.store_buffer(text)
	start_time = _now()
	_prune()
	return true


func record(p: PackedByteArray) -> void:
	if file != null and p.size() > 0 and p[0] in RECORDED and p.size() < 65536:
		file.store_float(_now() - start_time)
		file.store_16(p.size())
		file.store_buffer(p)


func finish() -> void:
	if file != null:
		file.close()
		file = null


static func _prune() -> void:
	var files := list()
	while files.size() > KEEP:
		DirAccess.remove_absolute(DIR.path_join(files.pop_back()))


## Recording file names, newest first.
static func list() -> Array:
	if not DirAccess.dir_exists_absolute(DIR):
		return []
	var files: Array = []
	for f in DirAccess.get_files_at(DIR):
		if f.ends_with(".phr"):
			files.append(f)
	files.sort()
	files.reverse()
	return files


## Reads a recording: {"map": text, "times": PackedFloat32Array, "packets": Array}
## or {"error": why}.
static func load_file(name: String, protocol: int) -> Dictionary:
	var f := FileAccess.open_compressed(DIR.path_join(name), FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		return {"error": "Could not open that recording"}
	if f.get_buffer(4).get_string_from_ascii() != MAGIC or f.get_8() != VERSION:
		return {"error": "That is not a recording this game can read"}
	if f.get_8() != protocol:
		return {"error": "That recording was made with a different version of the game"}
	var n := f.get_32()
	if n > 600000:
		return {"error": "That recording is damaged"}
	var text := f.get_buffer(n).get_string_from_utf8()
	var times := PackedFloat32Array()
	var packets: Array[PackedByteArray] = []
	while f.get_position() + 6 <= f.get_length():
		var t := f.get_float()
		var size := f.get_16()
		var p := f.get_buffer(size)
		if p.size() != size:
			break  # cut short: the game was closed mid-match
		times.append(t)
		packets.append(p)
	return {"map": text, "times": times, "packets": packets}
