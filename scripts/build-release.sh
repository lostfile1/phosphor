#!/usr/bin/env bash
# Builds the downloadable releases: one zip each for Linux, Windows and macOS,
# holding the game, the server (with the maps) and the master server.
#
#   scripts/build-release.sh VERSION GODOT
#
# VERSION is a name for the files (for example v0.1.0). GODOT is the Godot 4.8
# editor binary, with the 4.8 export templates installed. Go must be installed.
# The zips land in dist/.
set -euo pipefail

VERSION="${1:?usage: build-release.sh VERSION GODOT}"
GODOT="${2:?usage: build-release.sh VERSION GODOT}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
rm -rf "$DIST"
mkdir -p "$DIST/build"

echo "== exporting the game"
(cd "$ROOT/client" && "$GODOT" --headless --import >/dev/null 2>&1 || true)
export_one() { # preset, output
	mkdir -p "$(dirname "$2")"
	(cd "$ROOT/client" && "$GODOT" --headless --export-release "$1" "$2")
	[ -s "$2" ] || { echo "export of $1 failed" >&2; exit 1; }
}
export_one Linux "$DIST/build/linux/Phosphor.x86_64"
export_one Windows "$DIST/build/windows/Phosphor.exe"
export_one macOS "$DIST/build/macos/Phosphor.zip"

echo "== building the servers"
build_go() { # dir, goos, goarch, output
	(cd "$ROOT/$1" && CGO_ENABLED=0 GOOS="$2" GOARCH="$3" go build -trimpath -ldflags "-s -w" -o "$4" .)
}

pack() { # os label, folder holding the game
	local name="phosphor-$VERSION-$1"
	local out="$DIST/$name"
	mkdir -p "$out/server/maps" "$out/master"
	cp -R "$2"/. "$out/"
	cp "$ROOT"/server/maps/*.map "$out/server/maps/"
	mkdir -p "$out/server/tutorial"
	cp "$ROOT/server/tutorial/tutorial.map" "$out/server/tutorial/"
	cp "$ROOT/server/server.cfg.example" "$ROOT/server/phosphor-server.service" "$out/server/"
	cp "$ROOT/LICENSE" "$ROOT/README.md" "$out/"
	cat > "$out/HOW-TO-PLAY.txt" <<TXT
Phosphor $VERSION

Play alone: start the game and press "Play offline". It starts a private
server with bots on this computer.

Host a server for friends: open a terminal in the server folder and run
  ./phosphor-server -bots 4        (Windows: phosphor-server.exe -bots 4)
then friends connect to your address on UDP port 27960. Run it with -h for
every option. To keep your settings in a file, copy server/server.cfg.example
to server.cfg and start the server with -config server.cfg. The README
explains the rest.
TXT
	(cd "$DIST" && rm -f "$name.zip" && zip -qr "$name.zip" "$name" && rm -rf "$name")
	echo "built $DIST/$name.zip"
}

# Linux
mkdir -p "$DIST/stage/linux"
cp "$DIST/build/linux/Phosphor.x86_64" "$DIST/stage/linux/"
build_go server linux amd64 "$DIST/stage/linux/server/phosphor-server"
build_go master linux amd64 "$DIST/stage/linux/master/phosphor-master"
pack linux "$DIST/stage/linux"

# Windows
mkdir -p "$DIST/stage/windows"
cp "$DIST/build/windows/Phosphor.exe" "$DIST/stage/windows/"
build_go server windows amd64 "$DIST/stage/windows/server/phosphor-server.exe"
build_go master windows amd64 "$DIST/stage/windows/master/phosphor-master.exe"
pack windows "$DIST/stage/windows"

# macOS: the game is one app for both kinds of Mac; the servers come in two builds
mkdir -p "$DIST/stage/macos"
(cd "$DIST/stage/macos" && unzip -q "$DIST/build/macos/Phosphor.zip")
for arch in arm64 amd64; do
	label=$arch; [ "$arch" = amd64 ] && label=x86_64
	build_go server darwin $arch "$DIST/stage/macos/server/phosphor-server-$label"
	build_go master darwin $arch "$DIST/stage/macos/master/phosphor-master-$label"
done
pack macos "$DIST/stage/macos"

rm -rf "$DIST/stage" "$DIST/build"
ls -la "$DIST"
