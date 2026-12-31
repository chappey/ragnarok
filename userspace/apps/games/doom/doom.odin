// DOOM, from its data alone: a WAD, which is not a part of the system. [doc:services/32-doom#32]
// Try: put doom1.wad in /doom, and choose doom in the launcher
package doom

import "lib:draw"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:math"
import "lib:strings"
import "lib:ui/app"
import "lib:ui/game"

RATE      :: 35 // ticks in a second
WAD_BYTES :: 32 * 1024 * 1024 // our choice

State :: enum u8 {
	Title,
	Level,
	Tally, // of a level that is done
	Finale, // of an episode
}

g_state: State
g_wad: Wad
g_saves: ^ipc.Files // the folder for saved games, or nil
g_palettes: []Palette
g_screen: Screen
g_title_ticks: int
g_turn_ticks: int // for how long the player has been turning

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	game.open(start, "doom", {width = WIDTH, height = HEIGHT, rate = RATE, aspect = 4.0 / 3})
	wad_load()
	textures_open()
	sprites_open()
	sounds_open()
	music_open()
	title_open()
	for game.next() {
		for game.tick() {
			doom_tick()
		}
		if canvas, ok := game.draw_begin(); ok {
			doom_draw(canvas)
		}
	}
	ipc.exit()
}

title_open :: proc "contextless" () {
	g_state, g_title_ticks = .Title, 0
	music_start("D_INTRO", repeats = false)
}

game_begin :: proc "contextless" (episode, map_number: int, skill: Skill) {
	g_player.secret_done = false
	level_open(episode, map_number, skill, ipc.now_us(), true)
	g_state = .Level
}

player_lives :: proc "contextless" () -> bool {
	thing := dsa.pool_get(&g_things, g_player.thing)
	return thing != nil && thing.health > 0
}

doom_tick :: proc "contextless" () {
	defer game.mouse_capture(g_state == .Level && g_page == .Closed)
	if g_page != .Closed {
		menu_tick()
		return
	}
	if game.was_pressed(.Escape) || game.was_pressed(game.Pad.Start) {
		menu_open(.Main)
		return
	}
	switch g_state {
	case .Title:
		g_title_ticks += 1
		if key_goes_on() {
			menu_open(.Main)
		}
	case .Level:  level_tick()
	case .Tally:  tally_tick()
	case .Finale: finale_tick()
	}
}

@(private="file")
level_tick :: proc "contextless" () {
	map_tick()
	cheat_look()
	command := command_read()
	world_tick(&command)
	switch g_world.next {
	case .Here:
	case .Again:              level_open(g_level.episode, g_level.map_number, g_world.skill, ipc.now_us(), true)
	case .Exit, .Exit_Secret: tally_open()
	}
}

// From the keys, which begin to turn slowly so that one can aim, and the mouse, which turns by as much as it moves.
@(private="file")
command_read :: proc "contextless" () -> (c: Command) {
	if !map_has_arrows() {
		c.forward = game.axis(.Down, .Up)
		c.turn = game.axis(.Right, .Left)
	}
	c.forward = clamp(c.forward + game.axis(.S, .W), -1, 1)
	c.side = game.axis(.A, .D)
	if game.is_down(.Alt) { // the arrows step aside, as in 1993
		c.side, c.turn = clamp(c.side - c.turn, -1, 1), 0
	}
	stick := game.stick(.Left)
	c.forward = clamp(c.forward - stick.y, -1, 1)
	c.side = clamp(c.side + stick.x, -1, 1)
	c.runs = game.is_down(.Shift) || game.is_down(game.Pad.Trigger_Left) || game.is_down(game.Pad.Stick_Left)
	g_turn_ticks = g_turn_ticks + 1 if c.turn != 0 else 0
	c.turn *= math.TAU / 65536 * (320 if g_turn_ticks < 6 else 1280 if c.runs else 640)
	c.turn -= f32(game.motion().x) * math.radians(f32(g_mouse_speed + 1) / 100) // our choice
	aim := game.stick(.Right).x
	c.turn -= aim * abs(aim) * math.TAU / 65536 * 1280 // as fast as with the keys at most, and slower near the middle
	c.fires = game.is_down(.Control) || game.is_down(game.Button.Left) || game.is_down(game.Pad.Trigger_Right)
	c.uses = game.was_pressed(.Space) || game.was_pressed(.E) || game.was_pressed(game.Pad.South)
	if by := int(game.was_pressed(game.Pad.Shoulder_Right)) - int(game.was_pressed(game.Pad.Shoulder_Left)); by != 0 {
		c.weapon = weapon_beside(by)
	}
	for key in game.Key.One ..= game.Key.Seven {
		if game.was_pressed(key) {
			c.weapon = int(key) - int(game.Key.One) + 1
		}
	}
	return
}

@(private="file")
doom_draw :: proc "contextless" (canvas: draw.Surface) {
	screen := &g_screen
	shows_map := g_state == .Level && g_map_is_open && g_page == .Closed
	switch g_state {
	case .Title:
		if g_title_ticks / (11 * RATE) % 2 == 0 || !lump_draw(screen, 0, 0, "CREDIT") {
			lump_draw(screen, 0, 0, "TITLEPIC")
		}
	case .Level:
		if shows_map {
			for &color in screen[:WIDTH * VIEW_HEIGHT] {
				color = 0 // black. The map itself comes last, in colors of its own
			}
		} else {
			world_draw(screen)
		}
		hud_draw(screen)
		message_draw(screen)
	case .Tally:  tally_draw(screen)
	case .Finale: finale_draw(screen)
	}
	menu_draw(screen)
	if game.is_paused() {
		lump_draw(screen, (WIDTH - lump_width("M_PAUSE")) / 2, 4, "M_PAUSE")
	}
	light := screen_light(screen, palette_now())
	if shows_map {
		map_draw(light)
	}
	light_show(canvas)
}

// The words that everybody knew
@(private="file")
cheat_look :: proc "contextless" () {
	@(static) typed: [16]u8
	any := false
	for key in game.Key.A ..= game.Key.Zero {
		if !game.was_pressed(key) {
			continue
		}
		c := u8(key) - u8(game.Key.A) + 'a'
		if key >= .One {
			c = '0' if key == .Zero else u8(key) - u8(game.Key.One) + '1'
		}
		copy(typed[:], typed[1:])
		typed[len(typed) - 1] = c
		any = true
	}
	thing := dsa.pool_get(&g_things, g_player.thing)
	if !any || thing == nil || thing.health <= 0 {
		return
	}
	p, text := &g_player, string(typed[:])
	switch {
	case strings.ends_fold(text, "iddqd"):
		p.god = !p.god
		thing.health = 100
		message_show("Nothing hurts you" if p.god else "You can be hurt again")
	case strings.ends_fold(text, "idkfa"), strings.ends_fold(text, "idfa"):
		p.weapons = ~{}
		for &count, ammo in p.ammo {
			count = p.ammo_most[ammo]
		}
		p.armor, p.armor_kind = 200, 2
		if strings.ends_fold(text, "idkfa") {
			p.keys = {.Blue_Card, .Yellow_Card, .Red_Card}
		}
		message_show("You have everything")
	case strings.ends_fold(text, "idspispopd"):
		thing.flags ~= {.Ghost}
		message_show("Walls do not stop you" if .Ghost in thing.flags else "Walls stop you again")
	case strings.ends_fold(text, "iddt"):
		p.powers[.Map] = RATE
		message_show("You see the whole map")
	case strings.ends_fold(text[:len(text) - 2], "idclev"):
		episode, map_number := int(typed[14]) - '0', int(typed[15]) - '0'
		if level_exists(episode, map_number) {
			typed = {}
			game_begin(episode, map_number, g_world.skill)
		}
	case: return
	}
	typed = {}
}

level_song :: proc "contextless" (buffer: []u8) -> string {
	episode, map_number := g_level.episode, g_level.map_number
	if episode == 4 { // it has none of its own
		from := [10][2]int{{1, 1}, {3, 4}, {3, 2}, {3, 3}, {1, 5}, {2, 7}, {2, 4}, {2, 6}, {2, 5}, {1, 9}}
		episode, map_number = expand_values(from[clamp(map_number, 0, 9)])
	}
	return fmt.bprintf(buffer, "D_E%iM%i", episode, map_number)
}

// Without a good one the program ends here and says why.
wad_load :: proc "contextless" () {
	if app.g_folder_count == 0 {
		ipc.exit("It needs a WAD, such as doom1.wad")
	}
	files := &app.g_folders[0].files
	if app.g_folder_count > 1 {
		g_saves = &app.g_folders[1].files
	}
	if error := ipc.fs_call(files, .Open); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	if files.channel.is_directory {
		g_saves = g_saves if g_saves != nil else files
		wad_find(files)
	}
	size := files.channel.size
	if size > WAD_BYTES {
		ipc.exit("The WAD is larger than 32 MiB")
	}
	bytes := ipc.memory_new(max(int(size), 1))[:size]
	if _, error := ipc.fs_load(files, bytes); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	if wrong := wad_open(&g_wad, bytes); wrong != "" {
		ipc.exit(wrong)
	}
	g_palettes = lump_table(lump_need("PLAYPAL"), Palette)
	if len(g_palettes) == 0 {
		lump_refuse("PLAYPAL")
	}
	g_colormaps = lump_table(lump_need("COLORMAP"), [256]u8)
	if len(g_colormaps) <= COLORMAP_INVERSE {
		lump_refuse("COLORMAP")
	}
	lump_need("TITLEPIC")
	if !level_exists(1, 1) {
		ipc.exit("The WAD has no E1M1. The levels of DOOM 2 do not work yet")
	}
}

// Opens the first WAD by name in the open folder.
@(private="file")
wad_find :: proc "contextless" (files: ^ipc.Files) {
	ENTRIES_MOST :: 4096 // our choice, as a damaged folder may have no end
	first: [ipc.NAME_BYTES_MOST]u8
	count := 0
	for _ in 0 ..< ENTRIES_MOST {
		if ipc.fs_call(files, .Next) != .None {
			break
		}
		c := files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if !c.is_directory && strings.ends_fold(name, ".wad") && (count == 0 || name < string(first[:count])) {
			count = copy(first[:], name)
		}
	}
	if count == 0 {
		text: [ipc.STATUS_BYTES_MOST]u8
		folder := &app.g_folders[0]
		ipc.exit(fmt.bprintf(text[:], "Put a WAD of DOOM, such as doom1.wad, in the folder %i:/%s", folder.volume, string(folder.root[:folder.root_count])))
	}
	if error := ipc.fs_call(files, .Open, string(first[:count])); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
}

lump_need :: proc "contextless" (name: string) -> ^Lump {
	lump, ok := lump_find(&g_wad, name)
	if !ok {
		text: [64]u8
		ipc.exit(fmt.bprintf(text[:], "The WAD has no %s", name))
	}
	return lump
}

lump_refuse :: proc "contextless" (name: string) -> ! {
	text: [64]u8
	ipc.exit(fmt.bprintf(text[:], "The WAD is damaged: its %s makes no sense", name))
}
