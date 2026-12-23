/*
Calculator, with a mode for programmers. Services 43

  calc.odin  what the user does: typing, the history, the modes and the clipboard
  view.odin  the window
*/
package calc

import "lib:app"
import "lib:calc"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:ui"

ENTRIES_MOST :: 100 // our choice: in the history of each mode. The oldest one goes first
WHOLE_MOST   :: f64(1 << 53) // up to here an f64 has every whole number
#assert(calc.TEXT_MOST == ui.FIELD_BYTES)

Entry :: struct {
	text:         [calc.TEXT_MOST]u8,
	text_count:   int,
	result:       [calc.FORMAT_BYTES]u8, // as it was shown then, since another width or base would change it
	result_count: int,
}

// What each mode has of its own.
Page :: struct {
	entries: [ENTRIES_MOST]Entry,
	list:    ui.List, // `plain` while none of them is recalled
	ans:     calc.Value, // the bits are those of the same number in 64 bits, so any width can be read from them
	is_new:  bool, // it was worked out since the user came here
}

g_ui: ui.Context
g_pages: [calc.Mode]Page
g_mode: calc.Mode
g_width := uint(64)
g_signed := true
g_base: calc.Base // that is copied, and that the history gets
g_field: ui.Field
g_draft: ui.Field // what was typed before an entry was recalled
g_error: calc.Error // of the last Enter, until something is typed
g_error_at: int
g_note: ui.Phrase // in the status bar, until the next key

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "calc")
	view_open()
	for &page in g_pages {
		page.list.plain = true
	}
	window_draw()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			#partial switch event.kind {
			case .Key, .None:
				if key != 0 {
					key_take(key, event.kind == .None)
					stale = true
				}
			case .Paste:
				paste(string(ipc.clip_pasted()))
				stale = true
			case .Button: window_draw()
			}
		}
		if stale || idle { // waking for nothing may mean a new size
			window_draw()
		}
		app.wait()
	}
}

// A click on something in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for click := view_draw(); click.kind != .None; click = view_draw() {
		g_note = {}
		switch click.kind {
		case .None:
		case .Type:   pad_take(click.text)
		case .Mode:   mode_set(calc.Mode(click.number))
		case .Width:  g_width = uint(click.number)
		case .Signed: g_signed = !g_signed
		case .Recall: recall(click.number)
		case .Copy:   result_copy()
		case .Base:
			g_base = calc.Base(click.number)
			result_copy()
		}
	}
}

// Letters belong to what is typed, so all else is on Control. q and y begin no name, and so are free while the line
// is empty. Only typing and going through the history repeat.
key_take :: proc "contextless" (key: keys.Key, repeats: bool) {
	g_note = {}
	is_empty := g_field.count == 0
	switch key {
	case keys.UP:   recall_by(-1)
	case keys.DOWN: recall_by(1)
	case keys.PAGE_UP, keys.PAGE_DOWN:
		list := &g_pages[g_mode].list
		ui.list_key(list, key, letters = false)
		if !list.plain {
			recall(list.picked)
		}
	case keys.ENTER, '=':
		if !repeats {
			enter()
		}
	case keys.TAB, keys.ESCAPE, keys.CONTROL | 'y', keys.CONTROL | 'w', keys.CONTROL | 't', keys.CONTROL | 'b':
		if !repeats {
			command_take(key)
		}
	case:
		if is_empty && !repeats && key == 'q' {
			ipc.exit()
		} else if is_empty && !repeats && key == 'y' {
			result_copy()
		} else {
			type(key)
		}
	}
}

command_take :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.TAB:           mode_set(.Programmer if g_mode == .Standard else .Standard)
	case keys.CONTROL | 'y': result_copy()
	case keys.ESCAPE:
		if g_field.count == 0 {
			ipc.exit()
		}
		line_clear()
	}
	if g_mode != .Programmer {
		return
	}
	switch key {
	case keys.CONTROL | 'w': g_width = g_width * 2 if g_width < 64 else 8
	case keys.CONTROL | 't': g_signed = !g_signed
	case keys.CONTROL | 'b': g_base = calc.Base((int(g_base) + 1) % len(calc.Base))
	}
}

// -- The line --

line_clear :: proc "contextless" () {
	g_field.count = 0
	g_error = .None
	g_pages[g_mode].list.plain = true
}

// An operator at the start goes on with the last result, but for the minus, which may be a sign.
type :: proc "contextless" (key: keys.Key) {
	if g_field.count == 0 && g_pages[g_mode].list.count > 0 {
		switch key {
		case '+', '*', '/', '%', '^', '&', '|', '<', '>': g_field.count = copy(g_field.bytes[:], "ans")
		}
	}
	if g_field.count == calc.TEXT_MOST && key >= ' ' && key <= '~' {
		ui.phrase_add(&g_note, "The line is full")
		return
	}
	if ui.field_key(&g_field, key) {
		g_error = .None
	}
}

// What a key of the pad stands for: text, or one of the keys that do something
pad_take :: proc "contextless" (text: string) {
	switch text {
	case PAD_ENTER: enter()
	case PAD_CLEAR: line_clear()
	case:
		for i in 0 ..< len(text) {
			type(keys.Key(text[i]))
		}
	}
}

// All of it or nothing, since half of a number would be another one. What nobody can type becomes a ?, which is an error.
paste :: proc "contextless" (text: string) {
	g_note = {}
	text := text
	for len(text) > 0 && text[len(text) - 1] <= ' ' {
		text = text[:len(text) - 1]
	}
	if len(text) > calc.TEXT_MOST - g_field.count {
		ui.phrase_add(&g_note, "Too long to paste")
		return
	}
	for i in 0 ..< len(text) {
		c := text[i]
		g_field.bytes[g_field.count] = c if c >= ' ' && c <= '~' else ' ' if c == '\n' || c == '\r' || c == '\t' else '?'
		g_field.count += 1
	}
	g_error = .None
}

setup :: proc "contextless" () -> calc.Setup {
	return {g_mode, g_width, g_signed, g_pages[g_mode].ans}
}

// Works out the line. If that fails it stays, to be mended.
enter :: proc "contextless" () {
	if g_field.count == 0 {
		return
	}
	value, error, at := calc.evaluate(ui.field_text(&g_field), setup())
	if error != .None {
		g_error, g_error_at = error, at
		return
	}
	page := &g_pages[g_mode]
	count := page.list.count
	if count == ENTRIES_MOST {
		copy(page.entries[:], page.entries[1:])
		count -= 1
	}
	entry := &page.entries[count]
	entry.text_count = copy(entry.text[:], ui.field_text(&g_field))
	// 64 digits would leave no room for the text.
	entry.result_count = len(value_format(&entry.result, value, g_base if g_base != .Bin else .Hex))
	page.list = {count = count + 1, top = count, plain = true}
	page.ans, page.is_new = {value.number, calc.bits_extend(value.bits, g_width, g_signed)}, true
	line_clear()
}

// -- The history --

recall :: proc "contextless" (index: int) {
	page := &g_pages[g_mode]
	if index < 0 || index >= page.list.count {
		return
	}
	if page.list.plain {
		g_draft = g_field
	}
	page.list.plain, page.list.picked = false, index
	entry := &page.entries[index]
	g_field.count = copy(g_field.bytes[:], entry.text[:entry.text_count])
	g_error = .None
}

// Behind the last one is what was typed before.
recall_by :: proc "contextless" (by: int) {
	list := &g_pages[g_mode].list
	at := (list.count if list.plain else list.picked) + by
	if at < list.count {
		recall(max(at, 0))
	} else if !list.plain {
		line_clear()
		g_field = g_draft
	}
}

// -- The result --

// What the line comes to, or the last result while it is empty. Not ok if it is no expression, or not yet.
value_shown :: proc "contextless" () -> (value: calc.Value, ok: bool) {
	if g_field.count == 0 {
		ans := g_pages[g_mode].ans
		return {ans.number, ans.bits & calc.mask(g_width)}, true
	}
	error: calc.Error
	value, error, _ = calc.evaluate(ui.field_text(&g_field), setup())
	return value, error == .None
}

value_format :: proc "contextless" (buffer: ^[calc.FORMAT_BYTES]u8, value: calc.Value, base: calc.Base) -> string {
	if g_mode == .Standard {
		return calc.number_format(buffer, value.number)
	}
	return calc.bits_format(buffer, value.bits, g_width, g_signed, base)
}

result_copy :: proc "contextless" () {
	value, ok := value_shown()
	if !ok {
		ui.phrase_add(&g_note, "There is no result to copy")
		return
	}
	buffer: [calc.FORMAT_BYTES]u8
	text := value_format(&buffer, value, g_base)
	ipc.clip_copy(transmute([]u8)text)
	ui.phrase_add(&g_note, "Copied ", text)
}

// A result that the user has just worked out goes along as `ans`, if the other mode can hold it exactly.
mode_set :: proc "contextless" (mode: calc.Mode) {
	if mode == g_mode {
		return
	}
	from, to := &g_pages[g_mode], &g_pages[mode]
	if from.is_new {
		switch mode {
		case .Programmer:
			x := from.ans.number
			if math.trunc(x) == x && x >= -(1 << 63) && x < 1 << 64 {
				to.ans.bits = u64(i64(x)) if x < 0 else u64(x)
			}
		case .Standard:
			bits := calc.bits_extend(from.ans.bits & calc.mask(g_width), g_width, g_signed)
			x := f64(i64(bits)) if g_signed else f64(bits)
			if abs(x) <= WHOLE_MOST {
				to.ans.number = x
			}
		}
	}
	from.is_new, from.list.plain = false, true
	g_mode, g_error = mode, .None
}
