/*
What this machine is and how it does, beside an emblem. Nothing here is a fixed text that only looks like a fact: what
cannot be found out is not shown. Services 68

  splash.odin  the words, and putting it on the screen
  facts.odin   finding out
  bench.odin   measuring, for --bench
  art.odin     the emblem
*/
package splash

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:system/utility"

GAP :: 3 // our choice: columns between the emblem and the facts

g_colors: bool // the output is a screen that shows them

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	utility.open(start)
	columns, rows := utility.screen_size()
	_, plain := utility.option("plain")
	_, small := utility.option("small")
	_, bare := utility.option("no-logo")
	g_colors = columns > 0 && !plain
	columns = max(columns - 1, 0) // a full row would have an empty one behind it
	if _, measures := utility.option("bench"); measures {
		bench_run()
	} else {
		facts_find()
	}

	art := &g_large
	if small || !fits(art, columns, rows) {
		art = &g_small
	}
	if bare || (columns > 0 && art.columns + GAP + widest() > columns) {
		art = nil
	}
	show(art, columns)
	utility.finish()
}

// Whether there is room. A pipe or a file has any.
fits :: proc "contextless" (art: ^Art, columns, rows: int) -> bool {
	return columns == 0 || (art.columns + GAP + widest() <= columns && art.rows < rows)
}

show :: proc "contextless" (art: ^Art, columns: int) {
	left := art.columns + GAP if art != nil else 0
	room := columns - left if columns > 0 else max(int)
	strips := 2 if g_colors && room >= STRIP_COLUMNS else 0
	facts := g_fact_count + (strips + 1 if strips > 0 else 0)
	// The shorter of the two stands in the middle of the other.
	above_art, above_facts := 0, 0
	rows := facts
	if art != nil {
		rows = max(facts, art.rows)
		above_art, above_facts = (rows - art.rows) / 2, (rows - facts) / 2
	}
	utility.put("\n")
	marks, parts := 0, 0
	for row in 0 ..< rows {
		fact := row - above_facts
		if art != nil {
			if at := row - above_art; at >= 0 && at < art.rows {
				art_row_put(art, at, &marks, &parts)
			} else {
				spaces_put(art.columns)
			}
			if fact >= 0 && fact < facts {
				spaces_put(GAP)
			}
		}
		switch {
		case fact < 0 || fact >= facts || fact == g_fact_count:
		case fact < g_fact_count: fact_put(&g_facts[fact], room)
		case: strip_put(fact - g_fact_count - 1)
		}
		utility.put("\n")
	}
	utility.put("\n")
}

// -- The emblem --

// Slate, dark slate and ice: 0xRRGGBB at the top, matching the desktop theme. Toward the bottom they go dark, down to FADE percent.
g_part_colors := [3]u32{0x6B7385, 0x4A5366, 0x62B0FF}
FADE :: 76

art_row_put :: proc "contextless" (art: ^Art, row: int, marks, parts: ^int) {
	part := u8(' ')
	for _ in 0 ..< art.columns {
		if now := art.parts[parts^]; now != part && now != ' ' {
			part = now
			percent := u32(100 - (100 - FADE) * row / art.rows)
			color := g_part_colors[part - 'a']
			direct_color_put(color >> 16 * percent / 100, color >> 8 & 0xFF * percent / 100, color & 0xFF * percent / 100)
		}
		bytes := rune_bytes(art.marks[marks^])
		utility.put(art.marks[marks^:][:bytes])
		marks^ += bytes
		parts^ += 1
	}
	marks^, parts^ = marks^ + 1, parts^ + 1 // the ends of the lines
	color_put("0")
}

// -- The facts --

LABEL_COLUMNS :: 9 // our choice
STRIP_COLUMNS :: 24 // 8 blocks of 3
BAR_COLUMNS   :: 12 // our choice

fact_put :: proc "contextless" (f: ^Fact, room: int) {
	switch f.kind {
	case .Title:
		direct_color_put(0x62, 0xB0, 0xFF)
		cut_put(f.label, room)
	case .Rule:
		color_put("90")
		for _ in 0 ..< min(RULE_COLUMNS, room) {
			utility.put("─")
		}
	case .Fact, .Memory:
		direct_color_put(0x62, 0xB0, 0xFF)
		cut_put(f.label, room)
		spaces_put(LABEL_COLUMNS - len(f.label))
		color_put("0")
		cut_put(fact_text(f), room - LABEL_COLUMNS)
		if f.kind == .Memory && room >= fact_columns(f) {
			utility.put(" ")
			full := clamp(int(f.percent * BAR_COLUMNS + 50) / 100, 0, BAR_COLUMNS)
			direct_color_put(0x62, 0xB0, 0xFF)
			for i in 0 ..< BAR_COLUMNS {
				if i == full {
					color_put("90")
				}
				utility.put("█" if i < full else "░")
			}
		}
	}
	color_put("0")
}

// Half of the 16 colors that the terminal has names for.
strip_put :: proc "contextless" (half: int) {
	codes := [2]u8{'3', '9'}
	for i in 0 ..< 8 {
		color_put(string([]u8{codes[half & 1], '0' + u8(i)}))
		utility.put("███")
	}
	color_put("0")
}

fact_columns :: proc "contextless" (f: ^Fact) -> int {
	switch f.kind {
	case .Title:  return rune_count(f.label)
	case .Rule:   return RULE_COLUMNS
	case .Fact:   return LABEL_COLUMNS + rune_count(fact_text(f))
	case .Memory: return LABEL_COLUMNS + rune_count(fact_text(f)) + 1 + BAR_COLUMNS
	}
	return 0
}

widest :: proc "contextless" () -> (columns: int) {
	for &f in g_facts[:g_fact_count] {
		columns = max(columns, fact_columns(&f))
	}
	return
}

// -- Putting it out --

// ECMA-48, 8.3.117
color_put :: proc "contextless" (code: string) {
	if g_colors {
		utility.put("\x1B[")
		utility.put(code)
		utility.put("m")
	}
}

direct_color_put :: proc "contextless" (r, g, b: u32) {
	buffer: [24]u8
	color_put(fmt.bprintf(buffer[:], "38;2;%i;%i;%i", r, g, b))
}

spaces_put :: proc "contextless" (count: int) {
	for _ in 0 ..< count {
		utility.put(" ")
	}
}

// As much of a text as there is room for.
cut_put :: proc "contextless" (text: string, room: int) {
	if rune_count(text) <= room {
		utility.put(text)
		return
	}
	at := 0
	for _ in 0 ..< room - 1 {
		at += rune_bytes(text[at])
	}
	if room > 0 {
		utility.put(text[:at])
		utility.put("…")
	}
}

rune_bytes :: proc "contextless" (first: u8) -> int {
	return 1 if first < 0x80 else int(intrinsics.count_leading_zeros(~first))
}
rune_count :: proc "contextless" (text: string) -> (count: int) {
	for i in 0 ..< len(text) {
		count += 1 if text[i] & 0xC0 != 0x80 else 0
	}
	return
}
