package terminal

import "lib:dsa"
import "lib:fmt"
import "lib:strings"
import "lib:terminal/line"
import "lib:ui/keys"
import "lib:ui/theme"

/*
Ctrl+R in a window: the lines that were typed before, here and in other windows, of which those that fit what is typed
stand above that, the best one lowest. At COM1, lib:terminal/line looks for one after another instead.
[doc:services/09-terminal#9] (9.20)
*/

RECALL_ROWS :: 12 // our choice: lines on show at most
RECALL_MOST :: PAST_LINES + 256

@(private="file")
Score :: struct {
	score, index: i32,
}

g_recall: struct {
	on:      bool,
	query:   line.Text,
	lines:   [RECALL_MOST]string, // the newest first. They are in g_past and g_line, which stay as they are meanwhile
	count:   int,
	shown:   [RECALL_MOST]Score, // those that fit, the best first
	fitting: int,
	picked:  int,
	top:     int, // the lowest one on show
	rows:    int, // on show
	failed:  bool, // a line could not be taken out
}

recall_open :: proc "contextless" () {
	r := &g_recall
	r.on, r.query.count = true, 0
	if g_find.on {
		g_find.on = false
	}
	history_load()
	recall_collect()
}

recall_collect :: proc "contextless" () {
	r := &g_recall
	r.count, r.failed = 0, false
	e := &g_line
	// Those of this window that are not in the file
	for number := e.lines - 1; number >= max(e.lines - len(e.history), 0); number -= 1 {
		text := &e.history[number % len(e.history)]
		recall_add(string(text.bytes[:text.count]), known = true)
	}
	for i in 0 ..< g_past.count {
		recall_add(past_line(g_past, i), known = false)
	}
	recall_fit()
}

// With `known`, only if the file does not have it, and no other one here.
@(private="file")
recall_add :: proc "contextless" (text: string, known: bool) {
	r := &g_recall
	if known {
		for i in 0 ..< g_past.count {
			if past_line(g_past, i) == text {
				return
			}
		}
		for other in r.lines[:r.count] {
			if other == text {
				return
			}
		}
	}
	if text != "" && r.count < RECALL_MOST {
		r.lines[r.count] = text
		r.count += 1
	}
}

// Finds out which ones fit, after what is typed has changed.
@(private="file")
recall_fit :: proc "contextless" () {
	r := &g_recall
	r.fitting, r.picked, r.top = 0, 0, 0
	query := string(r.query.bytes[:r.query.count])
	for text, i in r.lines[:r.count] {
		if score, ok := fuzzy_score(text, query); ok {
			r.shown[r.fitting] = {score, i32(i)}
			r.fitting += 1
		}
	}
	dsa.sort(r.shown[:r.fitting], proc "contextless" (a, b: ^Score) -> bool {
		return a.score > b.score if a.score != b.score else a.index < b.index
	})
	g_changed = true
}

@(private="file")
recall_move :: proc "contextless" (by: int) {
	r := &g_recall
	r.picked = clamp(r.picked + by, 0, max(r.fitting - 1, 0))
	g_changed = true
}

// Puts the picked line at the prompt.
@(private="file")
recall_take :: proc "contextless" () {
	r := &g_recall
	r.on, g_changed = false, true
	if r.fitting > 0 {
		g_line.at = g_line.count
		line.replace(&g_line, 0, r.lines[r.shown[r.picked].index])
	}
}

// Returns the key if it is for the line now, or 0.
recall_key :: proc "contextless" (key: keys.Key) -> keys.Key {
	r := &g_recall
	g_changed, r.failed = true, false
	page := max(r.rows - 1, 1)
	switch key {
	case keys.ESCAPE, keys.CONTROL | 'g', keys.CONTROL | 'c': r.on = false
	case keys.UP, keys.CONTROL | 'p', keys.CONTROL | 'r':     recall_move(1)
	case keys.DOWN, keys.CONTROL | 'n':                       recall_move(-1)
	case keys.PAGE_UP:                                        recall_move(page)
	case keys.PAGE_DOWN:                                      recall_move(-page)
	case keys.TAB:                                            recall_take()
	case keys.BACKSPACE, keys.CONTROL | 'h':
		r.query.count = max(r.query.count - 1, 0)
		recall_fit()
	case keys.CONTROL | 'u':
		r.query.count = 0
		recall_fit()
	case keys.DELETE:
		if r.fitting > 0 {
			picked := r.picked
			ok := history_forget(r.lines[r.shown[r.picked].index])
			history_load() // the lines are where they are now
			recall_collect()
			recall_move(picked)
			r.failed = !ok
		}
	case ' ' ..= '~':
		if r.query.count < len(r.query.bytes) {
			r.query.bytes[r.query.count] = u8(key)
			r.query.count += 1
		}
		recall_fit()
	case:
		if key == keys.ENTER && r.fitting == 0 { // or it would run what was typed before
			return 0
		}
		recall_take()
		return key
	}
	return 0
}

// The rows of the window that it covers: from `top` up to the last one.
@(private="file")
recall_top :: proc "contextless" () -> int {
	r := &g_recall
	r.rows = clamp(min(r.fitting, RECALL_ROWS, g_grid.rows - 2), 0, RECALL_ROWS)
	return g_grid.rows - 1 - r.rows
}

// A click puts the line at the prompt. False if it was somewhere else.
recall_click :: proc "contextless" (row: int) -> bool {
	r := &g_recall
	top := recall_top()
	if !r.on || row < top {
		return false
	}
	if place := r.top + (g_grid.rows - 2 - row); row < g_grid.rows - 1 && place < r.fitting {
		r.picked = place
		recall_take()
		line.draw(&g_line, out_putc)
	}
	return true
}

recall_draw :: proc "contextless" () {
	r := &g_recall
	if !r.on {
		return
	}
	top := recall_top()
	r.top = clamp(r.top, max(r.picked - r.rows + 1, 0), r.picked)
	r.top = clamp(r.top, 0, max(r.fitting - r.rows, 0))
	query := string(r.query.bytes[:r.query.count])
	for y in top ..< g_grid.rows - 1 {
		place := r.top + (g_grid.rows - 2 - y)
		bar_begin(y, theme.SELECTED if place == r.picked else theme.SURFACE)
		text := r.lines[r.shown[place].index]
		marks: [line.BYTES_MOST]bool
		fuzzy_mark(text, query, &marks)
		at := 1
		for i in 0 ..< len(text) {
			bar_put(y, &at, text[i:i + 1], theme.ACCENT if marks[i] else theme.FG_HI if place == r.picked else theme.FG)
		}
		if len(text) + 1 > g_grid.columns { // it goes on
			at = g_grid.columns - 1
			bar_put(y, &at, ">", theme.WARN)
		}
	}
	y := g_grid.rows - 1
	bar_begin(y, theme.SURFACE)
	at := 1
	bar_put(y, &at, "History ", theme.ACCENT)
	bar_put(y, &at, query[max(len(query) - max(g_grid.columns - 12, 1), 0):], theme.FG_HI)
	bar_cursor(y, at)
	at += 2
	count: [64]u8
	if r.fitting > 0 {
		bar_put(y, &at, fmt.bprintf(count[:], "%i of %i", r.picked + 1, r.fitting), theme.FG)
	} else {
		bar_put(y, &at, "nothing" if r.count > 0 else "nothing was typed yet", theme.WARN)
	}
	at += 2
	if r.failed {
		bar_put(y, &at, "It is still in the file, which cannot be written now", theme.WARN)
	} else {
		bar_put(y, &at, "Enter runs  Tab edits  Del forgets  Esc", theme.MUTED_HI)
	}
}

// -- How well a line fits --

/*
All characters of a word have to come in that order, and count more where they are next to each other, or begin a word.
Of what is typed, each word is looked for by itself. As in the picker of `edit`.
*/
fuzzy_score :: proc "contextless" (text, wanted: string) -> (score: i32, ok: bool) {
	for from := 0; from < len(wanted); {
		word := word_at(wanted, from)
		from += len(word) + 1
		if word != "" {
			start := word_find(text, word) or_return
			score += word_score(text, word, start, nil)
		}
	}
	return score - i32(len(text) / 8), true
}

// Which characters of a line make it fit
fuzzy_mark :: proc "contextless" (text, wanted: string, marks: ^[line.BYTES_MOST]bool) {
	for from := 0; from < len(wanted); {
		word := word_at(wanted, from)
		from += len(word) + 1
		if start, ok := word_find(text, word); ok && word != "" {
			word_score(text, word, start, marks)
		}
	}
}

@(private="file")
word_at :: proc "contextless" (text: string, from: int) -> string {
	to := from
	for to < len(text) && text[to] != ' ' {
		to += 1
	}
	return text[from:to]
}

// The word as it is, if it is in there, and else the first place where all its characters have come: from there back to
// where they begin the latest.
@(private="file")
word_find :: proc "contextless" (text, word: string) -> (start: int, ok: bool) {
	if at := strings.find_fold(text, word); at >= 0 {
		return at, true
	}
	at, found := 0, 0
	for ; at < len(text) && found < len(word); at += 1 {
		found += 1 if strings.lower(text[at]) == strings.lower(word[found]) else 0
	}
	if found < len(word) {
		return
	}
	for found > 0 {
		at -= 1
		found -= 1 if strings.lower(text[at]) == strings.lower(word[found - 1]) else 0
	}
	return at, true
}

@(private="file")
word_score :: proc "contextless" (text, word: string, start: int, marks: ^[line.BYTES_MOST]bool) -> (score: i32) {
	found := 0
	run := i32(0)
	for i := start; i < len(text) && found < len(word); i += 1 {
		if strings.lower(text[i]) != strings.lower(word[found]) {
			run = 0
			score -= 1
			continue
		}
		found += 1
		score += 16 + min(run, 4) * 6
		run += 1
		if i == 0 || strings.contains_byte(" /_-.:|", text[i - 1]) {
			score += 12
		}
		if marks != nil && i < len(marks) {
			marks[i] = true
		}
	}
	return
}
