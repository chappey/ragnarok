package tetris

import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:system/config"
import "lib:ui/app"

// The best games. One that ends is new until the file has it, so it is not lost if another window writes that just then.

RESULTS_MOST :: 10 // our choice
RETRY_US     :: u64(2_000_000) // our choice
NUMBER_MOST  :: 1_000_000_000 // our choice: what is above that in the file is no result

Result :: struct {
	score, lines, level: int,
	is_new:              bool, // the file does not have it
	is_last:             bool, // the game that has just ended
}

Results :: struct {
	list:  [RESULTS_MOST]Result, // the best first
	count: int,
}

g_scores_file: ^ipc.Files // of all games, each with a section of its own. nil: it was not given, and what we know lasts as long as the window
g_results: Results
g_results_error: ipc.Fs_Error
g_results_us: u64 // when to try again. 0: there is nothing to write

results_load :: proc "contextless" () {
	g_scores_file = app.file_find("scores.ini")
	if g_scores_file != nil {
		text: string
		text, g_results_error = config.load(g_scores_file)
		results_read(&g_results, text)
	}
}

// Puts it in its place, if it is good enough.
result_add :: proc "contextless" (to: ^Results, r: Result) {
	at := to.count
	for at > 0 && to.list[at - 1].score < r.score {
		at -= 1
	}
	if at == RESULTS_MOST {
		return
	}
	to.count = min(to.count + 1, RESULTS_MOST)
	copy(to.list[at + 1:to.count], to.list[at:])
	to.list[at] = r
}

results_read :: proc "contextless" (to: ^Results, text: string) {
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section == "tetris" && key == "best" {
			if result, ok := result_parse(value); ok {
				result_add(to, result)
			}
		}
	}
}

// "12345 40 5": points, lines and the level
result_parse :: proc "contextless" (text: string) -> (r: Result, ok: bool) {
	rest := text
	numbers: [3]int
	for &number, i in numbers {
		value, digits := strconv.read_u64(rest)
		if digits == 0 || value > NUMBER_MOST || (len(rest) == digits) != (i == 2) || i < 2 && rest[digits] != ' ' {
			return
		}
		number = int(value)
		rest = rest[min(digits + 1, len(rest)):]
	}
	return {score = numbers[0], lines = numbers[1], level = numbers[2]}, true
}

// The game has ended, or the player gives it up.
result_keep :: proc "contextless" (g: ^Game) {
	for &r in g_results.list {
		r.is_last = false
	}
	if g.score > 0 {
		result_add(&g_results, {min(g.score, NUMBER_MOST), g.lines, g.level, true, true})
		results_save()
	}
}

results_save :: proc "contextless" () {
	g_results_us = 0
	if g_scores_file == nil {
		return
	}
	g_results_error = config.section_change(g_scores_file, "", "tetris", results_put)
	if g_results_error == .None {
		for &r in g_results.list {
			r.is_new = false
		}
	} else if g_results_error == .Busy {
		g_results_us = ipc.now_us() + RETRY_US
	}
}

// What the file has now, and what is new here
results_put :: proc "contextless" (text: string, w: ^ini.Writer, data: rawptr) -> ini.Error {
	joined: Results
	results_read(&joined, text)
	for r in g_results.list[:g_results.count] {
		if r.is_new {
			result_add(&joined, r)
		}
	}
	g_results = joined
	for r in joined.list[:joined.count] {
		line: [64]u8
		ini.put(w, "tetris", "best", fmt.bprintf(line[:], "%i %i %i", r.score, r.lines, r.level)) or_return
	}
	return .None
}
