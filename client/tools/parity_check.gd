extends SceneTree
## Replays a movement run recorded by the Go server and checks Godot gets the same result.
##   cd server && PARITY_OUT=/tmp/parity.txt go test -run WriteParity .
##   cd client && PARITY_OUT=/tmp/parity.txt godot --headless -s tools/parity_check.gd

const Sim = preload("res://sim.gd")
func _init() -> void:
	var parts := FileAccess.get_file_as_string(OS.get_environment("PARITY_OUT")).split("\n===\n")
	var w := Sim.parse_map(parts[0])
	var s := PackedFloat64Array([0, 3, 0, 0, 0, 0, 0])
	var worst := 0.0
	var n := 0
	var touched := {"ground": 0, "air": 0}
	for line in parts[1].split("\n", false):
		var f := line.split(" ")
		var tick := f[0].to_int()
		if tick % 4000 == 0:  # the Go side teleported; resync from its result of the previous tick is not possible, so take this tick's state
			for k in 6:
				s[k] = f[4 + k].to_float()
			s[6] = f[10].to_float()
			continue
		Sim.step(s, f[1].to_float(), f[2].to_int(), w, f[3].to_float(), tick, f[11].to_float() if f.size() > 11 else 1.0)
		n += 1
		for k in 6:
			var e := absf(s[k] - f[4 + k].to_float())
			if e > worst:
				worst = e
			if e > 1e-6:
				print("MISMATCH at tick ", tick, " field ", k, ": godot ", s[k], " go ", f[4 + k])
				quit(1)
				return
		if s[6] != f[10].to_float():
			print("GROUND MISMATCH at tick ", tick)
			quit(1)
			return
		touched["ground" if s[6] != 0.0 else "air"] += 1
		# keep in lockstep: adopt the Go values so tiny float differences never build up
		for k in 6:
			s[k] = f[4 + k].to_float()
	print("movement: ", n, " ticks match, worst difference ", worst, " ", touched)
	var rworst := 0.0
	var rn := 0
	var hits := 0
	for line in parts[2].split("\n", false):
		var f := line.split(" ")
		var o := Vector3(f[1].to_float(), f[2].to_float(), f[3].to_float())
		var d := Vector3(f[4].to_float(), f[5].to_float(), f[6].to_float())
		var got := Sim.ray_world(o, d, w, 200.0, f[0].to_int())
		var want := f[7].to_float()
		rworst = maxf(rworst, absf(got - want))
		rn += 1
		if want < 200.0:
			hits += 1
	print("rays: ", rn, " checked (", hits, " hit something), worst difference ", rworst)
	quit(0 if rworst < 1e-3 else 1)
