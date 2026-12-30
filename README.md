# Phosphor (working title)

[![Tests](https://github.com/lostfile1/phosphor/actions/workflows/tests.yml/badge.svg)](https://github.com/lostfile1/phosphor/actions/workflows/tests.yml)

Vector-style multiplayer arena shooter. Quake movement, and anything that moves
fast leaves a glowing afterimage: speed makes you visible, standing still makes
you fade. Firing also lights you up for a moment.

![A rocket bursts close by in a free-for-all on Test Arena](docs/screenshots/combat.png)

| | |
|---|---|
| ![Capture the flag on Crossfire](docs/screenshots/ctf.png) | ![Bridges and a high deck on Towers](docs/screenshots/towers.png) |
| Capture the flag on Crossfire | Towers: bridges, a lift and a high deck |
| ![The four power-ups, and a burn-in trail in front of an ordinary one](docs/screenshots/powerups.png) | ![The disco ball is on: the arena changes colour and the walls count down](docs/screenshots/disco.png) |
| Power-ups, and a white-hot burn-in trail beside an ordinary one | The disco ball: colours cycle and the scoreboard walls count down |
| ![End of the match: the winner, the map vote and the scores](docs/screenshots/vote.png) | ![The map editor](docs/screenshots/editor.png) |
| End of a match: the winner, the map vote and the scores | The map editor |
| ![Watching a replay from behind a player on Towers](docs/screenshots/replay.png) | ![The core and ring walkway on Reactor](docs/screenshots/reactor.png) |
| Watching a replay, riding behind a player | Reactor: a tall core and a ring walkway |

The screenshots come from bot matches rendered in software on a machine with
no graphics card, so the glow is softer than it is on real hardware.

## Download and play

Get the zip for your system from the
[Releases page](https://github.com/lostfile1/phosphor/releases), unpack it, and
start the game: `Phosphor.x86_64` on Linux, `Phosphor.exe` on Windows,
`Phosphor.app` on a Mac. Press **Play offline** to play against bots right
away; nothing else needs installing. `HOW-TO-PLAY.txt` in the zip says how to
host a server for friends.

The downloads are not signed, so the first time:

- Windows may show "Windows protected your PC": choose More info, then Run anyway.
- macOS may say the app can't be opened: right-click Phosphor.app, choose Open,
  then Open again. The servers in `server/` and `master/` may need the same
  once (or `xattr -dr com.apple.quarantine .` in a terminal in that folder).

## What is in this build

- Go server and Godot client, up to 16 players
- Quake-style movement: strafe-jumping, bunny hopping, jump pads, rocket jumps
- Phosphor glow and trails
- Three weapons, health, frags, kill feed
- Pickups: rockets, railgun slugs and health
- Key-based login: players show as nickname#12345678
- A robot announcer with a built-in speech synthesiser
- Sound effects synthesised in the style of an early-80s arcade sound chip
- The Pizza Box: a rare pickup (at most once a match) that frags everyone else in the arena
- Terminals players can breach to black out the map, reveal everyone, or lower gravity
- Matches with a frag limit and timer, a winner screen, and a vote for the next map
- Team deathmatch and capture the flag
- Bots that fight (and play capture the flag)
- Chat, a scoreboard, a settings menu with key bindings, and a server list
- Ramps, teleporters and moving platforms
- Admin tools: kick, ban, change map and more, from the server or from chat
- A living arena: rings of light ripple through the floor from explosions and
  hard landings, scoreboard walls show the leader and the latest frag in giant
  vector letters, rockets leave scorch rings and fragged players leave debris
- Power-ups: overvolt, afterburner, ghost and burn-in
- A disco ball, taunts, a spectator mode, generated chip-tune music, and an
  announcer with a few dry remarks
- Seven maps: Test Arena, Bunker, Canyon, Crossfire, Pipeline, Reactor and Towers
- Play Offline: one button starts a private match against bots
- A tutorial that teaches moving, bunny hopping, glow, jump pads and rocket jumps
- Match stats at the end: accuracy, damage, top speed, best spree, your nemesis
- Map share codes: a whole map as one line of text to paste to a friend
- Controller support, with aim assist
- Replays: matches are recorded and can be watched back from any angle
- Downloadable builds for Linux, Windows and macOS, and tests that run on every push
- Accessibility options: flash strength, motion, colour-blind team colours,
  text size, captions, damage arrows, crosshair choices
- Server hosting: config file, passwords, a welcome message, chat flood
  control, idle players moved to spectating, clean shutdown, a systemd service
- An in-game map editor

## Run it from the source

Needs Go 1.21 or newer and Godot 4.3 or newer.

1. Server: in `server/`, run `go run .`
2. Client: open `client/project.godot` in Godot and press Play, then Connect.

To play alone, press Play offline in the menu: with Go installed it builds and
starts the server for you (the first time takes a little while). Or start a
server with bots yourself: `go run . -bots 6`.

Server options:

    -port 27960            UDP port
    -map maps/arena.map    map to start on
    -maps a.map,b.map      maps to rotate through (default: every .map next to -map)
    -mode ffa              ffa (free for all), tdm (team deathmatch) or ctf (capture the flag)
    -fraglimit 20          frags to win (team total in tdm); 0 = none
    -caplimit 5            flag captures to win in ctf
    -timelimit 600         match length in seconds; 0 = none
    -players 16            player slots
    -bots 0                fill the server with bots up to this many players
    -botskill 3            1 (easy) to 5 (hard)
    -pizza 300             average seconds before the Pizza Box appears (once a match at most); 0 = never
    -disco 240             average seconds between disco ball appearances; 0 = never
    -name "My server"      name in the server list
    -master host:27950     master server to appear on
    -admins fp1,fp2        key fingerprints allowed to use /commands in chat
    -bind 127.0.0.1        listen on one address only (this keeps a server private to the computer)
    -exit-when-empty 20    shut down after this many seconds with nobody connected
    -password secret       players need it to join (see Hosting a server)
    -motd "Hello"          message shown to each player as they join
    -afk 120               seconds idle before a player is moved to spectating; 0 = never
    -config server.cfg     read any of these options from a file
    -sharecode file.map    print the share code for a map file, then exit
    -local-admins          players on this computer may use /commands (Play offline uses this)

## Matches, modes and bots

A match ends at the frag limit (or capture limit) or when the clock runs out.
Everyone freezes, the winner and scores are shown, and players vote for the
next map with the number keys. The map with the most votes loads after 12
seconds; clients fetch it automatically.

- Team deathmatch: red against blue, no friendly fire (shots and rockets pass
  through team-mates), team frags count.
- Capture the flag: take the enemy flag from its base and carry it to your own
  base while your own flag is home. A carrier is always fully lit. Fragged
  carriers drop the flag; touch your own dropped flag to send it home, or it
  returns by itself after 20 seconds. A map needs `flag red` and `flag blue`
  lines; without them a ctf server plays team deathmatch. Every shipped map
  has flags; `crossfire`, `pipeline` and `canyon` were built for it.
- Bots fill the server up to `-bots` players and make room when people join.
  They roam between pickups, chase and circle enemies, pick weapons by range,
  and in capture the flag split into attackers, flag hunters and base guards.
  They do not use terminals. Their brain is `server/bots.go`.

## Tutorial

![The tutorial's bunny hop lesson](docs/screenshots/tutorial.png)

**Tutorial** in the menu starts a private game on a training map and walks
you through eight short lessons, each ticked off when you do it: moving,
jumping, bunny hopping past 13 m/s, how speed makes you glow (and standing
still fades you), jump pads, picking up rockets, rocket jumping onto a tall
box, and fragging a practice bot that arrives for the last one. The
instructions name your keys, or the controller's buttons if you are using one.

It runs on the same private server as Play offline, so it needs the server
too. The map is `server/tutorial/tutorial.map`, kept out of the maps folder so
servers do not put it in their rotation.

## Play offline

The menu's **Play offline** asks for a map, a mode, how many bots and how good,
then starts a private server on this computer (listening on 127.0.0.1 only,
so nobody else can join) and connects to it. Leaving the match stops it; if
the game is closed abruptly the server notices nobody is there and stops by
itself 20 seconds later. Maps you made in the editor are on the list too.
Nobody is moved to watching for standing still in an offline game.

It looks for the server in a `server` folder next to the game (how the
downloads are laid out), then in `../server` next to the project as a built
program (`go build -o phosphor-server` there), then runs it from the source
with Go. The code is `client/offline.gd`.

## Replays

Every match you play is recorded (Settings can turn this off) and the newest
20 are kept. **Replays** in the menu lists them; pick one to watch it back:

    Space          pause, or play again from the start at the end
    Left / Right   skip back or forward 10 seconds
    Up / Down      slower or faster (a quarter speed to four times)
    Home           back to the start
    Mouse          look; movement keys fly the camera
    Left click     ride behind the next player; right click flies free again
    Esc            frees the mouse, then Disconnect leaves

A recording is what the server sent your game, so it shows everything you
could have seen, and a ten-minute match takes about 4 MB. Recordings are
stored in Godot's user data folder for Phosphor, under `replays` (the Show
folder button opens it); `client/replay.gd` describes the file. A recording
plays only in the version of the game that made it.

## Hosting a server

Put your settings in a file instead of on the command line: copy
`server/server.cfg.example` to `server.cfg`, edit it, and run
`phosphor-server -config server.cfg` (or `go run . -config server.cfg`). Each
line is `option = value`, with the same names as the options above; anything
given on the command line as well wins over the file.

- **Password:** with `-password`, the server list shows `[password]` before
  the name, and players type it in the Password box under the address. It
  travels without encryption, so treat it as a door lock for friends, not as
  security, and don't reuse a password you care about.
- **Welcome message:** `-motd` appears in each player's chat as they join.
- **Chat flood control:** more than 6 lines in 10 seconds mutes a player for
  30 seconds (admins are exempt). Lines are also limited to two a second.
- **Idle players:** after `-afk` seconds without moving, looking around or
  firing (120 by default), a player is moved to spectating and told why, so
  they stop filling a slot and feeding frags. The spectate key brings them back.
- **Shutting down:** Ctrl-C, `quit` typed into the server's terminal, or
  stopping the service tells every connected player "The server shut down",
  instead of leaving them waiting for a connection that has gone quiet.
- **Running it as a service on Linux:** `server/phosphor-server.service` is a
  systemd unit with the steps to install it written at the top. Logs then go
  to `journalctl -u phosphor-server`.

Open UDP port 27960 (or your `-port`) on your router and firewall so players
can reach you.

## Server list

`master/` is a tiny separate program that keeps the list. Run it on a machine
with a public address (`go run . -port 27950` in `master/`), start game servers
with `-master thathost:27950`, and enter the same address in the client's
Server list screen (it is remembered). There is no public master server; you
host your own.

## Admin tools

Type commands into the terminal the server is running in, or in game chat as
`/command` if your key fingerprint is listed in `-admins`:

    status                  players with id, frags, ping and key fingerprint
    kick <id or name>       remove a player
    ban <id or name>        remove a player and refuse their key from now on (saved in bans.txt)
    unban <fingerprint>     and: bans
    map <name>, next, maps  change map now
    restart                 restart the match
    mode <ffa|tdm|ctf>      switch game mode
    bots <n>                change the bot fill
    say <text>              message from the server
    quit                    shut the server down (only in the server's terminal, not chat)

Your own fingerprint is shown by `status`. The eight characters after the `#`
in a name are its start; `-admins` accepts those, but the full fingerprint is
safer.

## Controls

WASD move, mouse aim, left click fire, 1-4 or mouse wheel to switch weapons,
Space jump (hold it to keep hopping), E breaches a terminal, T or Enter chats,
Tab shows the scoreboard, G taunts, F2 switches between playing and watching,
Esc frees the mouse (and shows Disconnect and Settings).
Settings (in the menu or in game) has four tabs: Game (mouse sensitivity,
field of view, invert mouse, replays), Sound, Accessibility (below) and Keys,
where every key can be changed.

While watching (F2) you fly with the movement keys; click to ride behind the
next player, right click to fly free again. Spectators can chat and vote but
cannot be seen or hit. Up to 8 can watch.

### Controller

Any controller Godot recognises works (Xbox and PlayStation layouts, Steam
Deck), alongside the keyboard and mouse:

    Left stick        move               Right stick     look
    A                 jump               Right trigger   fire
    X                 breach a terminal  Y               taunt
    Bumpers or d-pad left/right          switch weapon
    D-pad down        watch / play       Back            scores (hold)
    Start             the game menu (B goes back to the game)
    End of a match    d-pad up, right, down, left vote for maps 1 to 4
    While watching    A or right bumper follows the next player, X flies free

Menus work with the d-pad (or left stick) and A, and B backs out of a panel.
Settings, Game has the look speed, invert, and **aim assist**, which slows the
view a little while the crosshair is over an enemy so it is easier to stay on
target (on by default; it never moves your aim by itself).

## Match stats

![The end of a match, with stats](docs/screenshots/stats.png)

The end-of-match screen adds, for everyone: accuracy, damage dealt, top speed
and best spree (frags without dying). Under it, for you: accuracy with each
weapon, how far you ran, your **nemesis** (who fragged you most) and your
**favourite target** (who you fragged most). A rocket counts as one hit
however many players it catches; damage counts only what the victim had left.
Older games that join a newer server simply do not show them.

## Accessibility

![Captions, a damage arrow, a larger circle crosshair and bigger text](docs/screenshots/accessibility.png)

In Settings, Accessibility:

- **Screen flashes:** strength of the red hit flash, the yellow pizza-time
  flash and the overvolt shimmer, from full to off. The text alerts still
  show when flashes are off.
- **View widens at speed:** how much the field of view stretches when you
  run fast; turn it down if the motion bothers you.
- **Floor ripples:** brightness of the rings of light that run through the map.
- **Text size:** scales the menus and the HUD, from 75% to 175%.
- **Team colours:** standard red and blue, red-green friendly orange and blue,
  or high contrast yellow and purple. Teams keep their names (RED and BLUE).
  Flags and bases take the new colours from the next map.
- **Crosshair:** cross, dot, circle, or cross and dot, in five colours and any
  size from half to three times. A hit still shows as a white X.
- **Captions:** what the announcer says, written above the bottom of the screen.
- **Damage arrows:** a red arc around the crosshair points to whoever hit you.

These are saved with the rest of the settings.

## Weapons and pickups

You spawn with the blaster only and lose the others when fragged.

- Blaster: fast, weak, instant hit, never runs out
- Rockets: splash damage and knockback; fire at your feet to rocket jump.
  A pickup gives 10 (25 max) and comes back after 10 seconds.
- Railgun: 80 damage, instant hit, slow. A pickup gives 5 slugs (15 max), back after 10 seconds.
- Health: +25 up to 100, back after 15 seconds. Left alone if you are at full health.
- Pizza Box (weapon 4): only while you hold one; see below.

The numbers are in `server/combat.go` (`weapons` and `itemRules`).

## Power-ups

Rare map pickups in a spinning cage. Each plays with the vector-screen look.
They first appear 30 seconds into a match and come back 60 seconds after
someone takes one. Dying loses them.

- Overvolt (20 s): double damage. You crackle with light, your beams burn
  violet-white, and your screen carries a faint charge.
- Afterburner (20 s): 35% faster running and stronger air control, so you
  build speed (and glow) quicker.
- Ghost (20 s): moving no longer makes you glow or leave a trail, so you can't
  be tracked. Firing still lights you up, and a reveal terminal, the disco ball
  or carrying a flag still give you away. Bots only notice a ghost up close.
- Burn-in (15 s): named after an image burned into an old screen. Your trail
  turns white-hot and thick, and enemies who cross it take 15 damage (at most
  twice a second). It never hurts you or your team-mates.

Your power-ups and their seconds left show above your weapon, with three beeps
as one runs out. Everyone sees who picked one up in the kill feed.

Every shipped map has two. Map line: `item overvolt x y z` (or `afterburner`,
`ghost`, `burnin`); the editor's POWER-UP tool places them. Durations and
respawn times are in `itemRules` in `server/combat.go`; the effects are in
`server/power.go`.

## The Pizza Box

Rarely, and at most once a match, a Pizza Box appears at a random spawn point,
under a tall beacon line, and everyone is told. It waits 45 seconds, then
vanishes.

- Walk over it to take it. Every player gets a banner and the announcer says
  who has it.
- It takes 5 seconds to arm; the banner counts down. That is everyone else's
  chance: frag the holder and they drop the box where they fell.
- Once armed, fire (it is weapon 4) to open it. Every other player is fragged
  at once, the screen flashes bright yellow, and the announcer says "it's
  pizza time". It is worth 3 frags however many players it wipes out, so it
  makes a moment without deciding the match.

How rare it is: the server's `-pizza` option is the average number of seconds
into a match before it appears (default 300; with ten-minute matches most
matches see it once, some never; 0 turns it off). Use `-pizza 5` to try it
out. The arming and waiting times and the frag value are in `server/combat.go`.

## The disco ball

The Pizza Box's harmless cousin. Now and then (`-disco`, default every four
minutes or so) a disco ball appears at a spawn point. Touch it and for 15
seconds every player glows at full brightness in cycling colours, the arena's
lines change colour, the music speeds up and nobody can hide. It hurts no one.

## Terminals

Stand at a terminal and hold E for 4 seconds to breach it. The moment a breach
starts, every player gets a flashing alert and the announcer says "warning,
terminal breach", so there is time to frag the intruder. Letting go, walking
off or dying cancels it. A finished breach runs the terminal's effect for 20
seconds, then the terminal cools down for 40 and the announcer says "system
restored":

- blackout: the map's lines go dark for everyone except whoever breached it
- reveal: everyone except whoever breached it is lit at full glow
- lowgrav: low gravity for the whole arena

Timings are at the bottom of `server/combat.go`.

## The living arena

- Ripples: explosions, railgun hits, jump pads, hard landings, frags and pizza
  time send a ring of light running through the map's lines. It is done in the
  line shader (`client/lines.gd`), so it costs nothing per line.
- Scoreboard walls: a map line `board x y z facing size` hangs three rows of
  vector text on a wall: the leader (or team scores), the latest frag, and the
  clock, which gives way to headlines such as PIZZA TIME! and TERMINAL BREACH.
  The letters are a stroke font in `client/vector_font.gd`.
- Scorch rings mark where rockets hit the floor for ten seconds, and fragged
  players scatter pieces that lie about for a few.
- Taunt (G): your wireframe pirouettes and the announcer says your line.
- Music: `client/music.gd` composes a chip-tune loop when the game starts, in
  the same style as the sound effects. It speeds up for the last minute.
- The announcer makes the odd dry remark: when you frag yourself, keep dying,
  stand still for too long, or fall out of the map. Switch it off in Settings.

## Login

The first time the client runs it makes a key file (`identity.key` in Godot's
user data folder for Phosphor). The server checks that you hold that key each
time you join, so nobody else can show up with your `#12345678` tag. Copy the
file to keep the same identity on another computer; delete it to get a new one.
The server keeps no record of half-finished logins, so it cannot be clogged
with fake ones. Details are at the top of `server/auth.go`.

## Announcer

`client/announcer.gd` is a small formant speech synthesiser written for this
game, in the spirit of early-80s computer speech. It is original code with no
recorded samples, so there is nothing to license.

    announcer.say("you have taken the lead")

It says: "fight" on joining, "first blood", "excellent" for two frags within
three seconds, "impressive" for a railgun frag, lead changes, a player's
five-frag spree, new players by name, the last minute and the winner, flag
events, terminal breaches, the Pizza Box (appeared, who has it, "it's pizza
time", "pizza denied"), the disco ball, the name of a power-up you pick up,
taunts, and the dry remarks described under The living arena. Known words use hand-written sounds (the `DICT` table);
player names go through spelling rules. Pitch, speed and crunch are constants
at the top of the file.

## Sound effects

`client/sfx.gd` builds every sound when the game starts from square waves and
stepped noise at 4-bit volume, the way early arcade and Vectrex sound chips
worked. There are no audio files. Each sound is one line in `build_all()`, for
example the blaster is a square wave sliding from 1500 Hz to 320 Hz in 0.11 s:

    s["blaster"] = to_stream(voice(0.11, 1500, 320, 0.5, 0.0))

Your own sounds play at full volume; other players' shots, explosions and
deaths come from where they happen. A two-tone siren loops while a terminal is
being breached.

## Map editor

Press "Map editor" in the menu.

**Share codes:** in the editor's panel (Esc), **Copy share code** puts the
whole map on the clipboard as one line of text (about 700 to 1,600
characters for the shipped maps), starting `PHM1:`. A friend presses **Paste
share code** in their editor to load it, then Save to keep it (Play offline
then lists it). Line breaks and spaces that a chat program adds are ignored.
A server can play a code directly: `phosphor-server -map "PHM1:..."`, and
`phosphor-server -sharecode maps/bunker.map` prints the code for a map file.

- 1-9 and 0 pick a tool: block, jump pad, spawn, health, rockets, railgun, delete,
  terminal, ramp, teleporter. Q and E step through all tools, which reaches the
  last four: moving platform, flag, scoreboard (aim at a wall and click; it
  faces you, and the wheel sets the letter size) and power-up (the wheel picks
  which).
- Ramps take two clicks like blocks and rise the way you are facing on the second
  click. Teleporters take two clicks: where players step in, then where they come
  out. Platforms take two clicks for their footprint; the wheel sets how far they
  travel, Shift+wheel how long a trip takes, and R the direction. The wheel picks
  a terminal's effect and a flag's team.
- Aim at a surface and click. Blocks take two clicks (opposite corners); the
  wheel sets height. Pads throw players the way you are looking; the wheel sets
  power, Shift+wheel sets distance, and a dotted arc shows the flight.
- WASD fly, Space up, C down, Shift fast. Z undo. Tab walks around the map with
  real game movement to try jumps.
- Esc opens save / load. Saving shows the full file path; host the map with
  `go run . -map "that path"`.

Maps are plain text, and the server sends the map to each player on join, so
players never install maps:

    box   minx miny minz  sizex sizey sizez            solid block
    pad   minx miny minz  sizex sizey sizez  vx vy vz  jump pad and its launch velocity
    spawn x y z                                         spawn point
    item  kind x y z                                    health, rockets, railgun, or a power-up:
                                                        overvolt, afterburner, ghost, burnin (64 max)
    terminal x y z effect                               reveal, blackout or lowgrav (8 max)
    ramp  minx miny minz  sizex sizey sizez  dir        slope filling the box, rising towards +x, -x, +z or -z
    tele  minx miny minz  sizex sizey sizez  x y z      teleporter pad and where it sends you
    mover minx miny minz  sizex sizey sizez  dx dy dz  seconds   platform gliding by dx dy dz and back (16 max)
    flag  red|blue x y z                                flag base for capture the flag
    board x y z facing [size]                           scoreboard wall facing +x, -x, +z or -z (8 max)

Keep walls and floors at least 1 unit thick. Every size must be greater than
zero, everything must sit within 4096 units of the origin, and a map file may
be at most 512 KB; the server refuses a map that breaks these, with the line number.

## Releases and tests

`.github/workflows/tests.yml` runs on every push: the server and master server
tests (with Go's race detector), three hours of bot matches fast-forwarded
through every map and mode with admin commands mixed in, a check that every
client script loads in Godot 4.8, and the check that client and server
movement agree.

More testing tools, for running by hand:

- Fuzzing: `go test -fuzz FuzzPackets` (or `FuzzParseMap`, `FuzzCommand`) in
  `server/` throws random packets, maps or admin commands at the server.
- A bad connection: `tools/badnet` is a proxy that adds delay, jitter, packet
  loss, duplicates and (with `-corrupt`) damaged packets. Run
  `go run . -delay 100ms -jitter 60ms -loss 0.08` in it and connect the game
  to `127.0.0.1:27999`.
- Test clients: the game run with `-- --bot` plays by itself and prints its
  position, prediction corrections, node count and memory every second;
  `-- --chaos` also chats, taunts, votes, switches weapons, breaches
  terminals and drops in and out of spectating; `-- --server=host:port`
  picks the server.
- Performance: `-- --bot --perf` prints, every 5 seconds, how long each part
  of the frame takes (average and worst), and `-- --render-bench` measures
  frames per second from a fixed spot. In `server/`, `go test -bench Step`
  times a full 16-player server tick, and `go test -run Bandwidth -v` shows
  how much each player receives. Measured: a 16-player tick takes about 40
  microseconds on the server, each player receives about 33 KB/s, and the
  game's own work per frame is about 1 ms (the rest is drawing, which is
  light: about 40 draw calls).

`.github/workflows/release.yml` builds the downloads. Push a version tag to
publish a release:

    git tag v0.1.0
    git push origin v0.1.0

Or make the release on GitHub: Releases, Draft a new release, type a new tag
such as v0.1.0, Publish. The workflow then builds the zips and adds them to
that release, which takes about five minutes.

Running the workflow by hand (Actions, Release, Run workflow) builds the same
zips and attaches them to the run without publishing anything. Both use
`scripts/build-release.sh`, which also works locally:

    scripts/build-release.sh v0.1.0 /path/to/Godot_v4.8-stable_linux.x86_64

It needs Go and Godot 4.8 with the 4.8 export templates installed, and writes
`dist/phosphor-VERSION-linux.zip`, `-windows.zip` and `-macos.zip`. Each holds
the game, the server with every map, the master server, this README and the
license. The export settings are in `client/export_presets.cfg`.

## Code layout

- `server/sim.go` and `client/sim.gd` are the same movement and map code in two
  languages. The client predicts its own movement with it and the server has
  the final say. Any change to one must be made to the other, then checked:

      cd server && PARITY_OUT=/tmp/parity.txt go test -run WriteParity .
      cd client && PARITY_OUT=/tmp/parity.txt godot --headless -s tools/parity_check.gd

  That replays 20,000 recorded ticks of the Go code in Godot and reports any
  difference.
- `server/combat.go`: weapons, rockets, damage, pickups, terminals, the Pizza
  Box. Cooldowns must match the `WEAPONS` table in `client/main.gd`. Hits are
  judged against where the shooter saw the target (lag compensation).
- `server/power.go`: power-ups.
- `server/polish.go`: config file, notices, idle players, shutdown.
- `server/stats.go`: match stats. `server/mapcode.go`: map share codes.
- `server/match.go`: matches, teams, capture the flag, map rotation and vote.
  `server/bots.go`: bots. `server/admin.go`: chat, commands, bans.
  `server/auth.go`: login. `server/main.go`: networking (UDP, 60 ticks a
  second, protocol described at the top).
- `master/main.go`: the server list.
- `client/main.gd` is the game: networking, trails, effects, HUD.
  `client/lines.gd` draws every line: a shader turns each one into a glowing
  beam of constant screen width. `client/map_draw.gd` draws maps, pickups,
  terminals and flags, `client/editor.gd` is the editor, `client/announcer.gd`
  the voice, `client/sfx.gd` the sound effects, `client/music.gd` the music,
  `client/vector_font.gd` the scoreboard lettering, `client/settings.gd` and
  `client/panels.gd` the menus (settings, server list, Play offline,
  replays), `client/offline.gd` Play offline, `client/replay.gd` recordings,
  `client/mapcode.gd` map share codes.
- `server/robust_test.go` holds the stress tests: random garbage packets,
  hostile view angles, broken maps, snapshot size, and a 45-minute unattended
  run across all modes and maps.
- `go test ./...` in `server/` and `master/` covers movement (including ramps,
  teleporters and platforms), login, client prediction, combat, pickups,
  terminals, power-ups, the Pizza Box, matches, teams and flags, bots, chat and admin
  commands, and the server list.

## License

MIT. See `LICENSE`.
