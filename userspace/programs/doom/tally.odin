package doom

import "lib:fmt"
import "lib:game"

// Between two levels: how it went, and at the end of an episode what became of it. The words are ours.

@(private="file")
g_since: int // ticks of this page
@(private="file")
g_enters: bool // the second page: which level comes next

tally_open :: proc "contextless" () {
	g_since, g_enters = 0, false
	g_state = .Tally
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
	return game.was_pressed(.Enter) || game.was_pressed(.Space) || game.was_pressed(.E) || game.was_pressed(.Control) || game.was_pressed(game.Button.Left)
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
	if g_level.episode > 3 || !lump_draw(screen, 0, 0, fmt.bprintf(name[:], "WIMAP%i", g_level.episode - 1)) {
		lump_draw(screen, 0, 0, "INTERPIC")
	}
	if g_enters {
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
	if !key_goes_on() {
		return
	}
	if whole := finale_ticks(); g_since < whole {
		g_since = whole
	} else if g_since < 1 << 20 {
		g_since = 1 << 20 // the picture
		if g_level.episode == 3 {
			music_start("D_BUNNY")
		}
	} else {
		title_open()
	}
}

finale_draw :: proc "contextless" (screen: ^Screen) {
	episode := clamp(g_level.episode, 1, 4)
	if g_since >= 1 << 20 {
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
