/*
Calculator, with a mode for programmers. [doc:services/43-calc#43]

  calc.odin  what the user does: typing, the history, the modes and the clipboard
  units.odin 5 km to mi
  view.odin  the window
  graph.odin functions of x, and plot.odin their picture
*/
package calc

import "lib:document/formulas"
import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

ENTRIES_MOST :: 100 // our choice: in the history of each mode. The oldest one goes first
WHOLE_MOST   :: f64(1 << 53) // up to here an f64 has every whole number
#assert(formulas.TEXT_MOST <= ui.FIELD_BYTES)

Entry :: struct {
	text:         [formulas.TEXT_MOST]u8,
	text_count:   int,
	result:       [formulas.FORMAT_BYTES]u8, // as it was shown then, since another width or base would change it
	result_count: int,
	number_count: int, // of that, without a unit
}

// What each mode has of its own.
Page :: struct {
	entries: [ENTRIES_MOST]Entry,
	list:    ui.List, // `plain` while none of them is recalled
	ans:     formulas.Value, // the bits are those of the same number in 64 bits, so any width can be read from them
	is_new:  bool, // it was worked out since the user came here
}

g_ui: ui.Context
g_pages: [formulas.Mode]Page
g_mode: formulas.Mode
g_width := uint(64)
g_signed := true
g_base: formulas.Base // that is copied, and that the history gets
g_field: ui.Field
g_draft: ui.Field // what was typed before an entry was recalled
g_why: string // what was wrong with the last Enter, until something is typed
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
		stale, idle := g_unfinished && g_graph_on, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if g_graph_on {
				stale |= graph_event(event)
			}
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
		app.wait(ipc.now_us() if g_unfinished && g_graph_on else 0)
	}
}

// A click on something in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for click := view_draw(); click.kind != .None; click = view_draw() {
		g_note = {}
		switch click.kind {
		case .None:
		case .Type:   pad_take(click.text)
		case .Mode:   screen_set(click.number)
		case .Width:  g_width = uint(click.number)
		case .Signed: g_signed = !g_signed
		case .Bit:    bit_change(uint(click.number))
		case .Recall: recall(click.number)
		case .Insert: result_insert(click.number)
		case .Function:
			if click.number == g_function && g_lines[g_function].count > 0 {
				g_functions[g_function].is_hidden = !g_functions[g_function].is_hidden
			}
			g_function = click.number
		case .Copy:   result_copy()
		case .Base:
			g_base = formulas.Base(click.number)
			result_copy()
		}
	}
}

// Letters belong to what is typed, so all else is on Control. q and y begin no name, and so are free while the line
// is empty. Only typing and going through the history repeat.
key_take :: proc "contextless" (key: keys.Key, repeats: bool) {
	g_note = {}
	if g_graph_on {
		graph_key(key, repeats)
		return
	}
	is_empty := g_field.count == 0
	if g_mode != .Programmer && (key == keys.CONTROL | 'w' || key == keys.CONTROL | 'b') { // they mean something else only there
		type(key)
		return
	}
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
	case keys.TAB:           screen_set(int(g_mode) + 1)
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
	case keys.CONTROL | 'b': g_base = formulas.Base((int(g_base) + 1) % len(formulas.Base))
	}
}

// -- The line --

line_clear :: proc "contextless" () {
	g_field.count = 0
	g_why = ""
	g_pages[g_mode].list.plain = true
}

// An operator at the start goes on with the last result, but for the minus, which may be a sign.
type :: proc "contextless" (key: keys.Key) {
	if g_field.count == 0 && g_pages[g_mode].list.count > 0 {
		switch key {
		case '+', '*', '/', '%', '^', '&', '|', '<', '>': ui.field_set(&g_field, "ans")
		}
	}
	if g_field.count == formulas.TEXT_MOST && key >= ' ' && key <= '~' {
		ui.phrase_add(&g_note, "The line is full")
		return
	}
	if ui.field_key(&g_field, key) {
		g_why = ""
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
	field := &g_lines[g_function] if g_graph_on else &g_field
	if len(text) > formulas.TEXT_MOST - field.count {
		ui.phrase_add(&g_note, "Too long to paste")
		return
	}
	clean: [formulas.TEXT_MOST]u8
	for i in 0 ..< len(text) {
		c := text[i]
		clean[i] = c if c >= ' ' && c <= '~' else ' ' if c == '\n' || c == '\r' || c == '\t' else '?'
	}
	ui.field_put(field, string(clean[:len(text)]))
	if g_graph_on {
		function_changed()
	}
	g_why = ""
}

setup :: proc "contextless" () -> formulas.Setup {
	return {mode = g_mode, width = g_width, signed = g_signed, ans = g_pages[g_mode].ans}
}

// What a line comes to.
Outcome :: struct {
	value: formulas.Value,
	unit:  ^Unit, // of the value, or nil
	why:   string, // there is no result
	at:    int, // the place of that in the text
}

line_evaluate :: proc "contextless" (text: string) -> (o: Outcome) {
	c: Conversion
	if g_mode == .Standard {
		is_conversion: bool
		if c, is_conversion = conversion_read(text); is_conversion && (c.unknown != "" || c.from.quantity != c.to.quantity) {
			if c.unknown != "" {
				return {why = "Unknown unit", at = int(uintptr(raw_data(c.unknown)) - uintptr(raw_data(text)))}
			}
			return {why = "These measure different things", at = len(c.number)}
		}
	}
	number := text if c.from == nil else c.number
	error: formulas.Error
	if c.from != nil && blank(number) {
		o.value.number = 1
	} else {
		o.value, error, o.at = formulas.evaluate(number, setup())
	}
	if c.from != nil && error == .None {
		x := o.value.number
		if c.from.quantity == .Temperature && unit_convert(x, c.from, unit_find("K")) < 0 {
			return {why = "Below absolute zero"}
		}
		o.value.number, o.unit = unit_convert(x, c.from, c.to), c.to
		error = .Too_Large if math.is_inf(o.value.number) else .None
	}
	o.why = formulas.error_text(error)
	return
}

blank :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		if text[i] != ' ' {
			return false
		}
	}
	return true
}

// The result as it is shown. `count` is how long the number in it is.
outcome_format :: proc "contextless" (buffer: ^[formulas.FORMAT_BYTES]u8, o: Outcome, base: formulas.Base) -> (text: string, count: int) {
	count = len(value_format(buffer, o.value, base))
	end := count
	if o.unit != nil {
		end += copy(buffer[end:], " ")
		end += copy(buffer[end:], unit_name(o.unit))
	}
	return string(buffer[:end]), count
}

// Works out the line. If that fails it stays, to be mended.
enter :: proc "contextless" () {
	if g_field.count == 0 {
		return
	}
	o := line_evaluate(ui.field_text(&g_field))
	if o.why != "" {
		g_why, g_error_at = o.why, o.at
		return
	}
	value := o.value
	page := &g_pages[g_mode]
	count := page.list.count
	if count == ENTRIES_MOST {
		copy(page.entries[:], page.entries[1:])
		count -= 1
	}
	entry := &page.entries[count]
	entry.text_count = copy(entry.text[:], ui.field_text(&g_field))
	// 64 digits would leave no room for the text.
	result: string
	result, entry.number_count = outcome_format(&entry.result, o, g_base if g_base != .Bin else .Hex)
	entry.result_count = len(result)
	page.list = {count = count + 1, top = count, plain = true}
	page.ans, page.is_new = {number = value.number, bits = formulas.bits_extend(value.bits, g_width, g_signed)}, true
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
	ui.field_set(&g_field, string(entry.text[:entry.text_count]))
	g_why = ""
}

// Puts a result into the line where a value can stand, or else in the place of the line.
result_insert :: proc "contextless" (index: int) {
	page := &g_pages[g_mode]
	if index < 0 || index >= page.list.count {
		return
	}
	entry := &page.entries[index]
	number := string(entry.result[:entry.number_count])
	last := ui.field_at(&g_field)
	for last > 0 && g_field.bytes[last - 1] == ' ' {
		last -= 1
	}
	if last > 0 {
		switch g_field.bytes[last - 1] {
		case '+', '-', '*', '/', '%', '^', '(', '&', '|', '~', '<', '>':
		case: g_field.count, last = 0, 0
		}
	}
	signed := last > 0 && number[0] == '-'
	if g_field.count + len(number) + 2 > len(g_field.bytes) {
		ui.phrase_add(&g_note, "The line is full")
		return
	}
	for part in ([3]string{"(" if signed else "", number, ")" if signed else ""}) {
		ui.field_put(&g_field, part)
	}
	g_why = ""
	page.list.plain = true
}

// Writes the number with one bit changed into the line.
bit_change :: proc "contextless" (bit: uint) {
	o := value_shown()
	if o.why != "" || bit >= g_width {
		return
	}
	buffer: [formulas.FORMAT_BYTES]u8
	text := formulas.bits_format(&buffer, o.value.bits ~ (1 << bit), g_width, g_signed, g_base if g_base != .Bin else .Hex)
	ui.field_set(&g_field, text)
	g_why = ""
	g_pages[g_mode].list.plain = true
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

// What the line comes to, or the last result while it is empty. It has none if it is no expression, or not yet.
value_shown :: proc "contextless" () -> Outcome {
	if g_field.count == 0 {
		ans := g_pages[g_mode].ans
		return {value = {number = ans.number, bits = ans.bits & formulas.mask(g_width)}}
	}
	return line_evaluate(ui.field_text(&g_field))
}

value_format :: proc "contextless" (buffer: ^[formulas.FORMAT_BYTES]u8, value: formulas.Value, base: formulas.Base) -> string {
	if g_mode == .Standard {
		return formulas.number_format(buffer, value.number)
	}
	return formulas.bits_format(buffer, value.bits, g_width, g_signed, base)
}

result_copy :: proc "contextless" () {
	if g_graph_on {
		ipc.clip_copy(g_lines[g_function].bytes[:g_lines[g_function].count])
		ui.phrase_add(&g_note, "Copied the function")
		return
	}
	o := value_shown()
	if o.why != "" {
		ui.phrase_add(&g_note, "There is no result to copy")
		return
	}
	buffer: [formulas.FORMAT_BYTES]u8
	text := value_format(&buffer, o.value, g_base)
	ipc.clip_copy(transmute([]u8)text)
	ui.phrase_add(&g_note, "Copied ", text)
}

// The modes in their order, of which the last one is that with graphs.
screen_set :: proc "contextless" (number: int) {
	g_graph_on, g_drags, g_traces = number == 2, false, false
	if !g_graph_on {
		mode_set(formulas.Mode(number))
	}
}

// A result that the user has just worked out goes along as `ans`, if the other mode can hold it exactly.
mode_set :: proc "contextless" (mode: formulas.Mode) {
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
			bits := formulas.bits_extend(from.ans.bits & formulas.mask(g_width), g_width, g_signed)
			x := f64(i64(bits)) if g_signed else f64(bits)
			if abs(x) <= WHOLE_MOST {
				to.ans.number = x
			}
		}
	}
	from.is_new, from.list.plain = false, true
	g_mode, g_why = mode, ""
}
