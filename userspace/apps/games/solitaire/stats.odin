package solitaire

import "lib:draw"
import "lib:encoding/ini"
import "lib:ipc"
import "lib:strconv"
import "lib:system/config"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

/*
How the games went. One counts once a card has been moved in it: as won, or as lost if the player deals anew or leaves.
Other windows count too, so a game that has ended waits here until it is added to what the file has just then.
*/

RETRY_US   :: u64(2_000_000) // our choice
COUNT_MOST :: 1_000_000_000 // our choice: a larger number in the file counts as none
ENDED_MOST :: 32 // our choice: games that can wait for the file. Then only this window knows of more

Stats :: struct {
	played, won:  int,
	streak, best: int, // games won in a row, now and the most ever
	fewest:       int, // moves of a game that was won. 0: none was
}

g_stats: Stats
g_scores_file: ^ipc.Files // of all games, each with a section of its own. nil: it was not given, and what we know lasts as long as the window
g_ended: [ENDED_MOST]int // the moves of games that the file does not know of, or 0 for one that was lost
g_ended_count: int
g_is_begun: bool // a card was moved in the game on the table, also if that was undone
g_is_counted: bool
g_stats_lost: bool // the file could not be written, and trying again soon would not help
g_stats_us: u64 // when to try again to write them. 0: there is nothing to write

@(private="file", rodata)
KEYS := [5]string{"played", "won", "streak", "best_streak", "fewest_moves"}

@(private="file")
stat_of :: proc "contextless" (s: ^Stats, key: int) -> ^int {
	return ([5]^int{&s.played, &s.won, &s.streak, &s.best, &s.fewest})[key]
}

stats_load :: proc "contextless" () {
	g_scores_file = app.file_find("scores.ini")
	if g_scores_file != nil {
		text, _ := config.load(g_scores_file)
		g_stats = stats_read(text)
	}
}

// Numbers that cannot be true together are made so.
stats_read :: proc "contextless" (text: string) -> (s: Stats) {
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section != "solitaire" {
			continue
		}
		for name, i in KEYS {
			if number, ok := strconv.parse_u64(value); ok && key == name && number <= COUNT_MOST {
				stat_of(&s, i)^ = int(number)
			}
		}
	}
	s.won = min(s.won, s.played)
	s.streak = min(s.streak, s.won)
	s.best = clamp(s.best, s.streak, s.won)
	return
}

stats_add :: proc "contextless" (s: ^Stats, moves: int) {
	s.played += 1
	if moves == 0 {
		s.streak = 0
		return
	}
	s.won += 1
	s.streak += 1
	s.best = max(s.best, s.streak)
	s.fewest = min(s.fewest, moves) if s.fewest > 0 else moves
}

// The game on the table is over, one way or the other.
game_count :: proc "contextless" () {
	if g_is_counted || !g_is_begun {
		return
	}
	g_is_counted = true
	moves := max(g_table.moves, 1) if is_won(&g_table) else 0
	stats_add(&g_stats, moves)
	if g_scores_file != nil && g_ended_count < ENDED_MOST {
		g_ended[g_ended_count] = moves
		g_ended_count += 1
		stats_save()
	}
}

stats_save :: proc "contextless" () {
	g_stats_us = 0
	error := config.section_change(g_scores_file, "", "solitaire", stats_put)
	g_stats_lost = error != .None && error != .Busy
	#partial switch error {
	case .None: g_ended_count = 0
	case .Busy: g_stats_us = ipc.now_us() + RETRY_US
	}
}

@(private="file")
stats_put :: proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
	s := stats_read(text)
	for moves in g_ended[:g_ended_count] {
		stats_add(&s, moves)
	}
	g_stats = s
	for name, i in KEYS {
		digits: [20]u8
		ini.put(w, "solitaire", name, strconv.format_u64(&digits, u64(stat_of(&s, i)^))) or_return
	}
	return .None
}

// Over the table, until the next key or click. Returns where.
stats_draw :: proc "contextless" (area: draw.Rect) -> (r: draw.Rect) {
	c := &g_ui
	line := ui.line_height(c)
	w, h := min(ui.columns(c, 28), area.w), min(5 * line + 2 * theme.PADDING, area.h)
	r = {area.x + (area.w - w) / 2, area.y + (area.h - h) / 2, w, h}
	inside := ui.panel(c, r, theme.SURFACE, theme.BORDER_HI)
	if h >= 5 * line + 2 * theme.PADDING {
		ui.label(c, ui.line_take(c, &inside), "Statistics, not saved" if g_stats_lost else "Statistics", theme.FG_HI, .Center)
	}
	s := &g_stats
	@(static, rodata) NAMES := [4]string{"Won", "Streak", "Longest streak", "Fewest moves"}
	for number, i in ([4]int{s.won, s.streak, s.best, s.fewest}) {
		place := ui.line_take(c, &inside)
		ui.label(c, place, NAMES[i], theme.MUTED_HI)
		text: ui.Phrase
		if i == 3 && number == 0 {
			ui.phrase_add(&text, "-")
		} else {
			ui.phrase_number(&text, u64(number))
		}
		if i == 0 {
			ui.phrase_add(&text, " of ")
			ui.phrase_number(&text, u64(s.played))
			ui.phrase_add(&text, ", ")
			ui.phrase_number(&text, u64(s.won * 100 / max(s.played, 1)))
			ui.phrase_add(&text, " %")
		}
		ui.label(c, place, ui.phrase_text(&text), theme.FG_HI, .Right)
	}
	return
}
