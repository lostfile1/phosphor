extends RefCounted
## Play Offline: finds the game server that came with the client, starts it
## privately on this computer with bots, and stops it again afterwards.
##
## Where the server is looked for, in order:
##   1. a "server" folder next to the game (how the downloadable builds are laid out;
##      on a Mac, next to Phosphor.app)
##   2. ../server next to this project, as a built program (go build -o phosphor-server)
##   3. ../server next to this project, run from source with Go (go -C ... run .)

const EXE := "phosphor-server"


static func _exe_names() -> Array[String]:
	if OS.get_name() == "Windows":
		return [EXE + ".exe"]
	if OS.get_name() == "macOS":  # the Mac download carries one server for each kind of Mac
		return [EXE + "-" + Engine.get_architecture_name(), EXE]
	return [EXE]


static func _has_maps(dir: String) -> bool:
	return DirAccess.dir_exists_absolute(dir.path_join("maps"))


## Returns {"cmd": program, "args": arguments before the server's own, "dir": the
## server folder} or an empty dictionary if no server can be found.
static func find_server() -> Dictionary:
	var exe_dir := OS.get_executable_path().get_base_dir()
	var candidates: Array[String] = [exe_dir.path_join("server")]
	if OS.get_name() == "macOS":  # inside Phosphor.app/Contents/MacOS
		candidates.append(exe_dir.path_join("../../../server").simplify_path())
	var project := ProjectSettings.globalize_path("res://").path_join("../server").simplify_path()
	candidates.append(project)
	for dir in candidates:
		for exe_name in _exe_names():
			var exe := dir.path_join(exe_name)
			if FileAccess.file_exists(exe) and _has_maps(dir):
				return {"cmd": exe, "args": [], "dir": dir}
	# running from the source: use Go if it is installed
	if _has_maps(project) and FileAccess.file_exists(project.path_join("main.go")):
		var out := []
		if OS.execute("go", ["version"], out) == 0:
			return {"cmd": "go", "args": ["-C", project, "run", "."], "dir": project}
	return {}


## The maps the server can play, as {name shown: full path}.
## The tutorial map, next to the server's maps folder.
static func tutorial_map(server_dir: String) -> String:
	var p := server_dir.path_join("tutorial").path_join("tutorial.map")
	return p if FileAccess.file_exists(p) else ""


static func list_maps(server_dir: String) -> Dictionary:
	var maps := {}
	var dir := server_dir.path_join("maps")
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".map"):
			maps[f.get_basename()] = dir.path_join(f)
	# maps the player made in the editor can be played offline too
	var own := ProjectSettings.globalize_path("user://maps")
	if DirAccess.dir_exists_absolute(own):
		for f in DirAccess.get_files_at(own):
			if f.ends_with(".map"):
				maps["my " + f.get_basename()] = own.path_join(f)
	return maps


## Starts a private server. Returns [process id, port], or [-1, 0] if it could not start.
static func start(server: Dictionary, map_path: String, mode: String, bots: int, skill: int, extra: Array = []) -> Array:
	var port := 27970 + randi() % 1000  # out of the way of a real server, and of an old offline one
	var args: Array = server["args"].duplicate()
	args.append_array([
		"-port", str(port), "-bind", "127.0.0.1", "-map", map_path, "-maps", map_path,
		"-mode", mode, "-bots", str(bots), "-botskill", str(skill),
		"-name", "Offline", "-exit-when-empty", "20", "-timelimit", "600",
		"-afk", "0",  # nobody should be moved to watching in their own game
		"-local-admins",  # so the game can run /commands on it (the tutorial adds its bot that way)
	])
	args.append_array(extra)  # later options win
	var pid := OS.create_process(server["cmd"], PackedStringArray(args))
	return [pid, port]


static func stop(pid: int) -> void:
	if pid > 0 and OS.is_process_running(pid):
		OS.kill(pid)
