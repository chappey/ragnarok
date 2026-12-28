package doom

import "lib:fmt"
import "lib:ui/game"

// Between two levels: how it went, and at the end of an episode what became of it. The words are ours.

@(private="file")
g_since: int // ticks of this page
@(private="file")
g_enters: bool // the second page: which level comes next

tally_open :: proc "contextless" () {
	g_since, g_enters = 0, false
	g_state = .Tally
	g_player.secret_done |= g_level.map_number == 9
	music_start("D_INTER")
}

tally_tick :: proc "contextless" () {
	g_since += 1
	if !key_goes_on() {
		return
	}
	if !g_enters && g_since < tally_ticks() {
		g_since = tally_ticks() // all at once
		return
	}
	episode, map_number := g_level.episode, g_level.map_number
	if !g_enters && map_number != 8 {
		g_enters, g_since = true, 0
		sound_everywhere(.SGTDTH)
		return
	}
	if map_number == 8 {
		finale_open()
		return
	}
	level_open(episode, map_after(), g_world.skill, game.ticks() + 1, false)
	g_state = .Level
}

key_goes_on :: proc "contextless" () -> bool {
	return game.was_pressed(game.Pad.South) || game.was_pressed(.Enter) || game.was_pressed(.Space) || game.was_pressed(.E) || game.was_pressed(.Control) || game.was_pressed(game.Button.Left)
}

@(private="file")
map_after :: proc "contextless" () -> (next: int) {
	backs := [5]int{0, 4, 6, 7, 3} // from the secret level of each episode
	switch {
	case g_level.map_number == 9:     next = backs[clamp(g_level.episode, 0, 4)]
	case g_world.next == .Exit_Secret: next = 9
	case:                             next = g_level.map_number + 1
	}
	return next if level_exists(g_level.episode, next) else 1
}

@(private="file")
percent :: proc "contextless" (part, all: int) -> int {
	return part * 100 / all if all > 0 else 100
}

@(private="file")
tally_ticks :: proc "contextless" () -> int {
	return 3 * 50 + 20
}

tally_draw :: proc "contextless" (screen: ^Screen) {
	name: [16]u8
	has_map := g_level.episode <= 3 && lump_draw(screen, 0, 0, fmt.bprintf(name[:], "WIMAP%i", g_level.episode - 1))
	if has_map {
		parts_draw(screen)
	} else {
		lump_draw(screen, 0, 0, "INTERPIC")
	}
	if g_enters {
		if has_map {
			places_draw(screen)
		}
		lump_center(screen, 2, "WIENTER")
		level_title_draw(screen, 20, map_after())
		return
	}
	level_title_draw(screen, 2, g_level.map_number)
	lump_center(screen, 20, "WIF")
	rows := [3]struct {
		lump: string,
		part: int,
	}{
		{"WIOSTK", percent(g_world.kills, g_world.kills_total)},
		{"WIOSTI", percent(g_world.items, g_world.items_total)},
		{"WISCRT2", percent(g_world.secrets, g_world.secrets_total)},
	}
	for row, i in rows {
		y := 50 + i * 18
		lump_draw(screen, 50, y, row.lump)
		if since := g_since - i * 50; since > 0 {
			number_put(screen, 270, y, "WINUM", min(row.part, since * 2 if row.part <= 100 else row.part))
			lump_draw(screen, 270, y, "WIPCNT")
		}
	}
	if g_since >= tally_ticks() {
		seconds := g_world.ticks / RATE
		lump_draw(screen, 16, 168, "WITIME")
		number_put(screen, 160, 168, "WINUM", seconds % 60)
		if seconds % 60 < 10 {
			number_put(screen, 160 - lump_width("WINUM0"), 168, "WINUM", 0)
		}
		colon := 160 - 2 * lump_width("WINUM0") - lump_width("WICOLON")
		lump_draw(screen, colon, 168, "WICOLON")
		number_put(screen, colon, 168, "WINUM", seconds / 60)
	}
}

// -- The map of an episode --

// Where each level is on its map, from looking at the pictures.
@(private="file", rodata)
g_places := [3][9][2]int {
	{{182, 166}, {148, 146}, {69, 126}, {214, 106}, {116, 94}, {176, 56}, {74, 58}, {135, 32}, {73, 28}},
	{{255, 27}, {92, 50}, {201, 68}, {129, 87}, {215, 98}, {136, 129}, {209, 135}, {154, 156}, {220, 166}},
	{{156, 166}, {57, 157}, {176, 104}, {266, 81}, {131, 50}, {280, 24}, {202, 48}, {140, 28}, {283, 140}},
}

// The parts of a map that move, in the order of their lumps. Each belongs where its picture is the same as the map's.
@(private="file", rodata)
g_parts := [3][][2]int {
	{{224, 104}, {184, 160}, {112, 136}, {72, 112}, {88, 96}, {64, 48}, {192, 40}, {136, 16}, {80, 16}, {64, 24}},
	{{128, 136}, {128, 136}, {128, 136}, {128, 136}, {128, 136}, {128, 136}, {128, 136}, {192, 144}},
	{{104, 168}, {40, 136}, {160, 96}, {104, 80}, {120, 32}, {40, 0}},
}

@(private="file")
parts_draw :: proc "contextless" (screen: ^Screen) {
	episode, next := g_level.episode - 1, map_after()
	for at, part in g_parts[episode] {
		if episode == 1 && part != next - 2 { // the tower grows from level to level, and the last part is the secret one
			continue
		}
		frame := (g_since / 12 + part) % 3
		name: [16]u8
		if !lump_draw(screen, at.x, at.y, fmt.bprintf(name[:], "WIA%i%i%i0%i", episode, part / 10, part % 10, frame)) {
			lump_draw(screen, at.x, at.y, fmt.bprintf(name[:], "WIA%i%i%i00", episode, part / 10, part % 10)) // it has one picture
		}
	}
}

// Blood on each level that is done, and an arrow that blinks at the next one.
@(private="file")
places_draw :: proc "contextless" (screen: ^Screen) {
	ARROW :: 64 // pixels that it needs to the right of a place
	places, next := &g_places[g_level.episode - 1], map_after()
	for at, i in places {
		done := i + 1 <= g_level.map_number if next == 9 else i + 1 < next || i + 1 == 9 && bool(g_player.secret_done)
		if done {
			lump_draw(screen, at.x, at.y, "WISPLAT")
		}
	}
	if at := places[next - 1]; g_since % 32 < 20 {
		lump_draw(screen, at.x, at.y, "WIURH0" if at.x + ARROW <= WIDTH else "WIURH1")
	}
}

@(private="file")
lump_center :: proc "contextless" (screen: ^Screen, y: int, name: string) {
	lump_draw(screen, (WIDTH - lump_width(name)) / 2, y, name)
}

@(private="file")
level_title_draw :: proc "contextless" (screen: ^Screen, y, map_number: int) {
	name: [16]u8
	lump_center(screen, y, fmt.bprintf(name[:], "WILV%i%i", g_level.episode - 1, map_number - 1))
}

// -- The end of an episode --

@(private="file", rodata)
g_finales := [4][]string {
	{
		"The two brothers are dead, and the", "gate on this moon is quiet at last.", "", "You step on the platform to be taken",
		"home. The light that comes for you", "is not the light you know.", "", "It smells of sulphur here. Whoever", "sent those things is still ahead.",
	},
	{
		"The lord of the tower lies in his own", "arena, and the base falls silent.", "", "From its edge you look down, and",
		"there is no ground: all of it hangs", "over a burning land.", "", "There is one way left to end this.", "You find a rope.",
	},
	{
		"The spider that thought of all this", "will not think again.", "", "A door opens, and behind it are green", "hills and a blue sky. You are home.",
		"", "Then you see the smoke over the city.", "Something was here before you.",
	},
	{
		"You have paid them back for what they", "did to your world, one by one.", "", "Nobody will ever know how many there", "were. You have stopped to count.",
		"", "It is time to reload, and to rest.",
	},
}

PICTURE :: 1 << 20 // of g_since: the words are over, and the picture is there

finale_open :: proc "contextless" () {
	g_since = 0
	g_state = .Finale
	music_start("D_VICTOR")
}

@(private="file")
finale_ticks :: proc "contextless" () -> (ticks: int) {
	for line in g_finales[clamp(g_level.episode - 1, 0, 3)] {
		ticks += (len(line) + 8) * 2
	}
	return
}

finale_tick :: proc "contextless" () {
	g_since += 1
	if shot, fresh := bunny_shot(); g_level.episode == 3 && fresh && shot > 0 {
		sound_everywhere(.PISTOL)
	}
	if !key_goes_on() {
		return
	}
	if whole := finale_ticks(); g_since < whole {
		g_since = whole
	} else if g_since < PICTURE {
		g_since = PICTURE
		if g_level.episode == 3 {
			music_start("D_BUNNY")
		}
	} else {
		title_open()
	}
}

finale_draw :: proc "contextless" (screen: ^Screen) {
	episode := clamp(g_level.episode, 1, 4)
	if g_since >= PICTURE {
		if episode == 3 && bunny_draw(screen) {
			return
		}
		pictures := [5]string{"", "CREDIT", "VICTORY2", "PFUB1", "ENDPIC"}
		if !lump_draw(screen, 0, 0, pictures[episode]) {
			lump_draw(screen, 0, 0, "TITLEPIC")
		}
		return
	}
	grounds := [5]string{"", "FLOOR4_8", "SFLR6_1", "MFLR8_4", "MFLR8_3"}
	flat := g_flats[flat_find(name_of(grounds[episode]))].pixels
	for &pixel, i in screen {
		pixel = flat[i / WIDTH % 64 * 64 + i % WIDTH % 64]
	}
	left := g_since / 2 // letters
	for line, i in g_finales[episode - 1] {
		if left <= 0 {
			return
		}
		text_put(screen, 16, 14 + i * 14, line[:min(left, len(line))])
		left -= len(line) + 8
	}
}

// A meadow, then along the picture to what is left of the city, and there the last words are shot into it.
@(private="file")
MEADOW :: 6 * RATE
@(private="file")
BUNNY_END :: MEADOW + 2 * WIDTH + 2 * RATE // two ticks for each column

// Which picture of the last words it is, from 0 to 6, and whether it has just come.
@(private="file")
bunny_shot :: proc "contextless" () -> (shot: int, fresh: bool) {
	since := g_since - PICTURE - BUNNY_END
	return clamp(since / 6, 0, 6), since >= 0 && since <= 36 && since % 6 == 0
}

@(private="file")
bunny_draw :: proc "contextless" (screen: ^Screen) -> bool {
	since := g_since - PICTURE
	along := clamp((since - MEADOW) / 2, 0, WIDTH)
	lump_draw(screen, along, 0, "PFUB1") or_return
	lump_draw(screen, along - WIDTH, 0, "PFUB2") or_return
	if since >= BUNNY_END {
		shot, _ := bunny_shot()
		name: [16]u8
		lump_draw(screen, (WIDTH - 104) / 2, 68, fmt.bprintf(name[:], "END%i", shot))
	}
	return true
}
