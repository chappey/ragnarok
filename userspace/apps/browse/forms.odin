package browse

import "base:intrinsics"
import "lib:crypto/random"
import "lib:encoding/charset"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:net/url"
import "lib:strings"
import "lib:ui/keys"
import "lib:web/dom"
import "lib:web/html"
import "lib:web/page"

/*
What the user does to the controls of a page. The tree stays as it came: what is different from it stands here, and
outlives the tree, so that a text is still there after a look at another tab.
*/

CHANGES_MOST :: 256 // our choice
KEPT_BYTES   :: 256 * 1024 // our choice: of all texts together
TYPED_BYTES  :: 64 * 1024 // our choice: of the one with the keyboard

// A line, or more of them, that is being typed
Typing :: struct {
	bytes: []u8,
	count: int,
	caret: int,
	all:   bool, // all of it is picked: the next character takes its place
}

@(private = "file")
Change :: struct {
	entry:     u32, // the serial of the page
	node:      html.Ref, // {}: it is free. The page can be read again since, and then has the same
	on:        bool, // of a checkbox or radio button
	choice:    html.Ref, // of a <select>
	at, count: int, // the text, in g_kept
}

@(private = "file")
g_changes: [CHANGES_MOST]Change
@(private = "file")
g_change_next: int
@(private = "file")
g_kept: [^]u8
@(private = "file")
g_kept_count: int
g_typed: Typing // of the control with the keyboard
@(private = "file")
g_choosing: html.Ref // the <select> whose list is open

// The <select> or the control for files whose list is open, or 0
choosing :: proc "contextless" () -> html.Id {
	return html.find(&g_page.d, g_choosing)
}

choosing_end :: proc "contextless" () {
	g_choosing = {}
}

forms_open :: proc "contextless" () {
	g_kept = ipc.memory_new(KEPT_BYTES)
	g_typed.bytes = ipc.memory_new(TYPED_BYTES)[:TYPED_BYTES]
}

typing_text :: proc "contextless" (t: ^Typing) -> string {
	return string(t.bytes[:t.count])
}

typing_set :: proc "contextless" (t: ^Typing, text: string, all := false) {
	t.count = copy(t.bytes, text)
	t.caret = t.count
	t.all = all && t.count > 0
}

typing_add :: proc "contextless" (t: ^Typing, text: string, lines: bool) {
	if t.all {
		t.count, t.caret, t.all = 0, 0, false
	}
	for c in transmute([]u8)text {
		c := c
		if t.count == len(t.bytes) {
			return
		}
		if c < ' ' && c != '\n' || c == 0x7F {
			if c != '\t' {
				continue
			}
			c = ' '
		}
		if c == '\n' && !lines {
			c = ' '
		}
		copy(t.bytes[t.caret + 1:], t.bytes[t.caret:t.count])
		t.bytes[t.caret] = c
		t.caret += 1
		t.count += 1
	}
}

// False if the key does nothing there.
typing_key :: proc "contextless" (t: ^Typing, key: keys.Key, lines := false) -> bool {
	was := t.all
	t.all = false
	back :: proc "contextless" (t: ^Typing, from: int) -> int { // a whole character of UTF-8
		at := max(from - 1, 0)
		for at > 0 && t.bytes[at] & 0xC0 == 0x80 {
			at -= 1
		}
		return at
	}
	on :: proc "contextless" (t: ^Typing, from: int) -> int {
		at := min(from + 1, t.count)
		for at < t.count && t.bytes[at] & 0xC0 == 0x80 {
			at += 1
		}
		return at
	}
	remove :: proc "contextless" (t: ^Typing, from, to: int) {
		copy(t.bytes[from:], t.bytes[to:t.count])
		t.count -= to - from
		t.caret = from
	}
	start, end := t.caret, t.caret // of the line
	for start > 0 && t.bytes[start - 1] != '\n' {
		start -= 1
	}
	for end < t.count && t.bytes[end] != '\n' {
		end += 1
	}
	switch key {
	case keys.LEFT:  t.caret = back(t, t.caret)
	case keys.RIGHT: t.caret = on(t, t.caret)
	case keys.HOME:  t.caret = start
	case keys.END:   t.caret = end
	case keys.CONTROL | 'a':
		t.all = t.count > 0
		t.caret = t.count
	case keys.BACKSPACE:
		if was {
			t.count, t.caret = 0, 0
		} else {
			remove(t, back(t, t.caret), t.caret)
		}
	case keys.DELETE:
		if was {
			t.count, t.caret = 0, 0
		} else {
			remove(t, t.caret, on(t, t.caret))
		}
	case keys.CONTROL | 'u': remove(t, start, t.caret)
	case keys.CONTROL | keys.BACKSPACE:
		from := t.caret
		for from > start && t.bytes[from - 1] == ' ' {
			from -= 1
		}
		for from > start && t.bytes[from - 1] != ' ' {
			from -= 1
		}
		remove(t, from, t.caret)
	case keys.UP:
		if !lines || start == 0 {
			return false
		}
		column := t.caret - start
		above := start - 1
		for above > 0 && t.bytes[above - 1] != '\n' {
			above -= 1
		}
		t.caret = min(above + column, start - 1)
	case keys.DOWN:
		if !lines || end == t.count {
			return false
		}
		column := t.caret - start
		below := end + 1
		stop := below
		for stop < t.count && t.bytes[stop] != '\n' {
			stop += 1
		}
		t.caret = min(below + column, stop)
	case keys.ENTER:
		if !lines {
			return false
		}
		t.all = was
		typing_add(t, "\n", true)
	case ' ' ..= '~':
		t.all = was
		c := [1]u8{u8(key)}
		typing_add(t, string(c[:]), lines)
	case: return false
	}
	for t.caret < t.count && t.bytes[t.caret] & 0xC0 == 0x80 { // a line up or down can end in a character
		t.caret += 1
	}
	return true
}

// -- What controls hold --

@(private = "file")
change_of :: proc "contextless" (node: html.Id) -> ^Change {
	e := entry()
	if e == nil {
		return nil
	}
	whose := html.ref_of(&g_page.d, node)
	for &c in g_changes {
		if c.node == whose && c.entry == e.serial {
			return &c
		}
	}
	return nil
}

// The same page has another entry now, and what was typed goes with it.
forms_follow :: proc "contextless" (from, to: u32) {
	for &c in g_changes {
		if c.node != {} && c.entry == from {
			c.entry = to
		}
	}
}

@(private = "file")
change_make :: proc "contextless" (node: html.Id) -> ^Change {
	if c := change_of(node); c != nil {
		return c
	}
	c := &g_changes[g_change_next % CHANGES_MOST] // the oldest one goes
	g_change_next += 1
	e := entry()
	c^ = {entry = e.serial if e != nil else 0, node = html.ref_of(&g_page.d, node)}
	return c
}

@(private = "file")
text_keep :: proc "contextless" (c: ^Change, text: string) {
	c.count = 0
	if g_kept_count + len(text) > KEPT_BYTES { // all move to the start, in their order
		to := 0
		from := 0
		for {
			next: ^Change
			for &other in g_changes {
				if other.count > 0 && other.at >= from && (next == nil || other.at < next.at) {
					next = &other
				}
			}
			if next == nil {
				break
			}
			from = next.at + next.count
			copy(g_kept[to:KEPT_BYTES], g_kept[next.at:from])
			next.at = to
			to += next.count
		}
		g_kept_count = to
	}
	c.at = g_kept_count
	c.count = copy(g_kept[g_kept_count:KEPT_BYTES], text)
	g_kept_count += c.count
}

has_text :: proc "contextless" (node: html.Id) -> bool {
	#partial switch html.control_of(&g_page.d, node) {
	case .Text, .Password, .Area: return true
	}
	return false
}

// For lib:web/page: what a control shows.
control_shows :: proc "contextless" (_: rawptr, node: html.Id) -> (value: string, ok: bool) {
	d := &g_page.d
	if html.control_of(d, node) == .Select {
		option := choice_of(node)
		if option == 0 {
			return "", true
		}
		return label_of(option), true
	}
	return control_sends(nil, node)
}

// For lib:web/html: what it sends.
control_sends :: proc "contextless" (_: rawptr, node: html.Id) -> (value: string, ok: bool) {
	d := &g_page.d
	kind := html.control_of(d, node)
	c := change_of(node)
	#partial switch kind {
	case .Text, .Password, .Area:
		if node == page.focused(g_page) {
			return typing_text(&g_typed), true
		}
		if c != nil {
			return string(g_kept[c.at:][:c.count]), true
		}
		if kind == .Area {
			text := d.nodes[node].first
			return html.text_of(d, d.nodes[text].text) if text != 0 else "", true
		}
		value, _ = html.attr(d, node, "value")
		return value, true
	case .Checkbox, .Radio:
		named: bool
		value, named = html.attr(d, node, "value")
		if !named {
			value = "on"
		}
		if c != nil {
			return value, c.on
		}
		_, ok = html.attr(d, node, "checked")
		return
	case .Select:
		option := choice_of(node)
		if option == 0 {
			return
		}
		named: bool
		value, named = html.attr(d, option, "value")
		return value if named else label_of(option), true
	case .File: return string(g_kept[c.at:][:c.count]) if c != nil else "", true
	case .Custom:
		if g_scripts.dom != nil {
			return dom.field_sends(g_scripts.dom, node)
		}
		return
	}
	value, _ = html.attr(d, node, "value")
	return value, true
}

// The text of an <option>, which is one piece in all but the strangest pages
@(private = "file")
label_of :: proc "contextless" (option: html.Id) -> string {
	d := &g_page.d
	if label, ok := html.attr(d, option, "label"); ok && label != "" {
		return label
	}
	text := d.nodes[option].first
	for text != 0 && d.nodes[text].kind == .Comment {
		text = d.nodes[text].next
	}
	if text == 0 || d.nodes[text].kind != .Text {
		return ""
	}
	label := html.text_of(d, d.nodes[text].text)
	for label != "" && html.is_space(label[0]) {
		label = label[1:]
	}
	for label != "" && html.is_space(label[len(label) - 1]) {
		label = label[:len(label) - 1]
	}
	return label
}

// The option that counts, or 0. https://html.spec.whatwg.org/multipage/form-elements.html#selectedness-setting-algorithm
@(private = "file")
choice_of :: proc "contextless" (node: html.Id) -> (option: html.Id) {
	if c := change_of(node); c != nil {
		if option = html.find(&g_page.d, c.choice); option != 0 {
			return
		}
	}
	d := &g_page.d
	first := html.Id(0)
	for i in 0 ..< max(int) {
		at := option_at(node, i)
		if at == 0 {
			break
		}
		if _, picked := html.attr(d, at, "selected"); picked {
			option = at
		}
		if _, off := html.attr(d, at, "disabled"); !off && first == 0 {
			first = at
		}
	}
	return option if option != 0 else first
}

// The option with that number, or 0
option_at :: proc "contextless" (node: html.Id, number: int) -> html.Id {
	d := &g_page.d
	i := 0
	for at := html.following(d, node, node); at != 0; at = html.following(d, at, node) {
		if d.nodes[at].tag == .Option {
			if i == number {
				return at
			}
			i += 1
		}
	}
	return 0
}

options_open :: proc "contextless" (node: html.Id) {
	g_options = {}
	if html.control_of(&g_page.d, node) == .File {
		files_open(node)
		return
	}
	g_choosing = html.ref_of(&g_page.d, node)
	for option_at(node, g_options.count) != 0 {
		if option_at(node, g_options.count) == choice_of(node) {
			g_options.picked = g_options.count
		}
		g_options.count += 1
		if g_options.count == 2000 { // our choice
			break
		}
	}
}

// The files that one can be chosen of: those in downloads/, as this program can read no others. [doc:security#3] (3.22)
@(private = "file")
files_open :: proc "contextless" (node: html.Id) {
	if g_saves == nil {
		note_set("Sending files needs browse to be opened with Super+R")
		return
	}
	if _, error := saves_list(); error != .None && error != .Not_Found {
		note_set("The files cannot be listed: ", ipc.fs_error_text(error))
		return
	}
	if g_listed_count == 0 {
		note_set("Only a file in downloads/ can be sent, and there is none")
		return
	}
	g_choosing = html.ref_of(&g_page.d, node)
	g_options.count = 1 + g_listed_count
	name, _ := control_sends(nil, node)
	for &f, i in g_listed[:g_listed_count] {
		if string(f.name[:f.name_count]) == name {
			g_options.picked = 1 + i
		}
	}
}

// For lib:web/html: what a control for files sends.
@(private = "file")
file_sends :: proc "contextless" (_: rawptr, node: html.Id, into: []u8) -> (name, type: string, count: int, ok: bool) {
	name, _ = control_sends(nil, node)
	types := [?][2]string {
		{".png", "image/png"}, {".jpg", "image/jpeg"}, {".jpeg", "image/jpeg"}, {".gif", "image/gif"}, {".webp", "image/webp"}, {".svg", "image/svg+xml"},
		{".pdf", "application/pdf"}, {".txt", "text/plain"}, {".html", "text/html"}, {".json", "application/json"}, {".zip", "application/zip"},
	}
	for known in types {
		type = known[1] if strings.ends_fold(name, known[0]) else type
	}
	if name == "" || into == nil {
		return name, type, 0, true
	}
	error := ipc.fs_call(&g_saves.files, .Open, name)
	size := g_saves.files.channel.size
	if error == .None {
		count, error = ipc.fs_load(&g_saves.files, into)
	}
	return name, type, count, error == .None && u64(count) == size
}

// How many bytes the files of a form have. Not ok if one cannot be read.
@(private = "file")
files_size :: proc "contextless" (form: html.Id) -> (bytes: int, ok: bool) {
	d := &g_page.d
	for id := html.ROOT; id != 0; id = html.all_following(d, id) {
		if d.nodes[id].tag != .Input || html.control_of(d, id) != .File || html.form_of(d, id) != form {
			continue
		}
		name, _ := control_sends(nil, id)
		if name == "" {
			continue
		}
		if error := ipc.fs_call(&g_saves.files, .Open, name); error != .None {
			note_set(name, " cannot be sent: ", ipc.fs_error_text(error))
			return
		}
		bytes += int(min(g_saves.files.channel.size, 1 << 30))
	}
	return bytes, true
}

option_label :: proc "contextless" (number: int) -> string {
	if html.control_of(&g_page.d, choosing()) == .File {
		if number < 1 || number > g_listed_count {
			return "No file"
		}
		return string(g_listed[number - 1].name[:g_listed[number - 1].name_count])
	}
	return label_of(option_at(choosing(), number))
}

option_take :: proc "contextless" () {
	if html.control_of(&g_page.d, choosing()) == .File {
		name := option_label(g_options.picked) if g_options.picked > 0 else ""
		text_keep(change_make(choosing()), name)
		g_choosing = {}
		page_now(.Places)
		return
	}
	option := option_at(choosing(), g_options.picked)
	if _, off := html.attr(&g_page.d, option, "disabled"); option != 0 && !off {
		change_make(choosing()).choice = html.ref_of(&g_page.d, option)
		tell_control(choosing(), {.Input, .Change})
	}
	g_choosing = {}
}

// -- The keyboard --

// Gives the keyboard to a control, or with 0 to the page. `quiet`: a script does it, and tells the others itself.
focus_set :: proc "contextless" (node: html.Id, by_keys := false, quiet := false) {
	old := page.focused(g_page)
	if old == node {
		return
	}
	if old != 0 && has_text(old) {
		before, _ := html.attr(&g_page.d, old, "value")
		if c := change_of(old); c != nil || typing_text(&g_typed) != before {
			text_keep(change_make(old), typing_text(&g_typed))
		}
	}
	if old != 0 && has_text(old) && g_typed_new {
		tell_control(old, {.Change})
	}
	if old != 0 && !quiet {
		tell_control(old, {.Blur})
	}
	if node != 0 && !quiet {
		tell_control(node, {.Focus})
	}
	g_typed_new = false
	g_page.by_keys = by_keys
	if node != 0 && has_text(node) {
		text, _ := control_sends(nil, node)
		typing_set(&g_typed, text)
		g_page.caret = g_typed.caret
	}
	g_states_due |= page.point(g_page, node, .Focus)
}

@(private = "file")
g_typed_new: bool // what has the keyboard was changed by the user

@(private = "file")
text_changed :: proc "contextless" (node: html.Id) {
	g_typed_new = true
	value_changed(node)
	tell_control(node, {.Input})
}

// Something was typed, or a checkbox pressed.
@(private = "file")
value_changed :: proc "contextless" (node: html.Id) {
	g_states_due |= page.value_changed(g_page, node)
}

// The next control that takes the keyboard, or the one before.
focus_next :: proc "contextless" (back: bool) {
	d := &g_page.d
	before, first, last: html.Id
	passed := page.focused(g_page) == 0
	for id := html.ROOT; id != 0; id = html.flat_following(d, id) {
		if d.nodes[id].user == 0 || !takes_keys(id) {
			continue
		}
		if first == 0 {
			first = id
		}
		if id == page.focused(g_page) {
			if back && before != 0 {
				focus_set(before, true)
				focus_reveal()
				return
			}
			passed = true
		} else if passed && !back {
			focus_set(id, true)
			focus_reveal()
			return
		}
		before, last = id, id
	}
	focus_set(last if back else first, true)
	focus_reveal()
}

@(private = "file")
takes_keys :: proc "contextless" (id: html.Id) -> bool {
	#partial switch html.control_of(&g_page.d, id) {
	case .None, .Hidden, .Custom: return false
	case .Button: return g_scripts.state == .On
	}
	return !html.is_disabled(&g_page.d, id) && !page.is_inert(g_page, id)
}

// A key for the control that has the keyboard. False if it does nothing there.
control_key :: proc "contextless" (key: keys.Key) -> bool {
	node := page.focused(g_page)
	d := &g_page.d
	kind := html.control_of(d, node)
	#partial switch kind {
	case .Text, .Password, .Area:
		if _, fixed := html.attr(d, node, "readonly"); fixed {
			return false
		}
		if key == keys.ENTER && kind != .Area {
			form_enter(node)
			return true
		}
		before := address_hash(typing_text(&g_typed))
		used := kind == .Area && area_key(node, key) || typing_key(&g_typed, key, kind == .Area)
		g_page.caret = g_typed.caret
		if address_hash(typing_text(&g_typed)) != before {
			text_changed(node)
		} else {
			value_changed(node)
		}
		return used
	case .Checkbox, .Radio:
		if key == ' ' {
			control_click(node)
			return true
		}
		if key == keys.ENTER {
			form_enter(node)
			return true
		}
	case .Select, .File:
		if key == ' ' || key == keys.ENTER || key == keys.DOWN || key == keys.UP {
			options_open(node)
			return true
		}
	case .Submit, .Image, .Reset, .Button:
		if key == ' ' || key == keys.ENTER {
			control_click(node)
			return true
		}
	}
	return false
}

// A click on a control, or what does the same.
control_press :: proc "contextless" (node: html.Id) {
	d := &g_page.d
	if html.is_disabled(d, node) {
		return
	}
	kind := html.control_of(d, node)
	#partial switch kind {
	case .Text, .Password, .Area: focus_set(node)
	case .Checkbox, .Radio:
		// told_mouse has turned it over
		focus_set(node)
		tell_control(node, {.Input, .Change})
	case .Select, .File:
		focus_set(node)
		options_open(node)
	case .Submit, .Image:
		if form := html.form_of(d, node); form != 0 {
			form_send(form, node)
		} else {
			told_button(node)
		}
	case .Reset:
		focus_set(0)
		form := html.form_of(d, node)
		if form == 0 {
			told_button(node)
			return
		}
		if g_scripts.state != .On || g_scripts.dom == nil {
			form_reset(form)
			return
		}
		ref := html.ref_of(d, form)
		if dom.reset_send(g_scripts.dom, form) {
			form = html.find(d, ref) // a script may have changed all of the page
			form_reset(form)
			dom.reset_over(g_scripts.dom, form)
		}
	case .Button:
		#partial switch g_scripts.state {
		case .On:
			focus_set(node)
			told_button(node) // and all else is up to the page
		case .Off: note_set("That button needs scripts, which J turns on for this site")
		case:      note_set("That button needs scripts, which do not run here")
		}
	}
}

@(private = "file")
form_reset :: proc "contextless" (form: html.Id) {
	d := &g_page.d
	e := entry()
	for &c in g_changes {
		one := html.find(d, c.node)
		if one != 0 && e != nil && c.entry == e.serial && html.form_of(d, one) == form {
			if html.control_of(d, one) == .File {
				page_due(.Places)
			}
			c = {}
			value_changed(one)
			if one == page.focused(g_page) && has_text(one) {
				before, _ := control_before(one)
				typing_set(&g_typed, before)
			}
		}
	}
}

// What a text had before anybody changed it
@(private = "file")
control_before :: proc "contextless" (node: html.Id) -> (value: string, ok: bool) {
	d := &g_page.d
	if html.control_of(d, node) == .Area {
		text := d.nodes[node].first
		return html.text_of(d, d.nodes[text].text) if text != 0 else "", true
	}
	return html.attr(d, node, "value")
}

// Turns a checkbox or a radio button on or off, and with the second the others of its group off.
check_set :: proc "contextless" (node: html.Id, on: bool) {
	d := &g_page.d
	if on && html.control_of(d, node) == .Radio {
		for i := 0; i < 64; i += 1 { // our choice: the tree itself can say that several are on
			other := html.radio_on(d, node, control_sends, nil)
			if other == 0 {
				break
			}
			change_make(other).on = false
			value_changed(other)
		}
	}
	change_make(node).on = on
	value_changed(node)
}

// -- For scripts, see dom.Act --

control_choice :: proc "contextless" (_: rawptr, list: html.Id) -> html.Id {
	return choice_of(list)
}

control_caret :: proc "contextless" (_: rawptr, node: html.Id) -> (from, to: int, ok: bool) {
	if node != page.focused(g_page) || !has_text(node) {
		return
	}
	return 0 if g_typed.all else g_typed.caret, g_typed.caret, true
}

control_act :: proc "contextless" (_: rawptr, node: html.Id, a: dom.Action) {
	d := &g_page.d
	g_view_due = true
	switch a.act {
	case .Text:
		if html.control_of(d, node) == .File {
			text_keep(change_make(node), "")
			page_due(.Places)
			return
		}
		c := change_make(node)
		text_keep(c, a.text)
		is_line := html.control_of(d, node) != .Area
		count := 0
		for at in 0 ..< c.count { // https://html.spec.whatwg.org/multipage/input.html#value-sanitization-algorithm
			b := g_kept[c.at + at]
			if b == '\r' && !is_line && (at + 1 == c.count || g_kept[c.at + at + 1] != '\n') {
				b = '\n'
			}
			if b == '\r' || b == '\n' && is_line {
				continue
			}
			g_kept[c.at + count] = b
			count += 1
		}
		c.count = count
		if node == page.focused(g_page) {
			if text := string(g_kept[c.at:][:c.count]); text != typing_text(&g_typed) {
				typing_set(&g_typed, text)
			}
			g_page.caret = g_typed.caret
		}
		value_changed(node)
	case .On, .Off: check_set(node, a.act == .On)
	case .Choice:
		change_make(node).choice = html.ref_of(d, a.other) if a.other != 0 else {}
		value_changed(node)
		page_due(.Places)
	case .Caret:
		if node == page.focused(g_page) && has_text(node) {
			g_typed.caret = clamp(a.to, 0, g_typed.count)
			g_typed.all = a.from == 0 && a.to >= g_typed.count && g_typed.count > 0
			g_page.caret = g_typed.caret
		}
	case .Focus:    focus_set(node, quiet = true)
	case .Press:    tell_control(node, {.Press})
	case .Send:     tell_control(node, {.Send})
	case .Reset:    form_reset(node)
	case .Report:   flaw_show(node, a.text)
	}
}

// Enter in a field presses the first button that sends the form.
// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#implicit-submission
@(private = "file")
form_enter :: proc "contextless" (node: html.Id) {
	d := &g_page.d
	form := html.form_of(d, node)
	if form == 0 {
		return
	}
	for id := html.ROOT; id != 0; id = html.all_following(d, id) {
		#partial switch html.control_of(d, id) {
		case .Submit, .Image:
			if html.form_of(d, id) == form {
				if !html.is_disabled(d, id) {
					form_send(form, id)
				}
				return
			}
		}
	}
	form_send(form, 0)
}

// Whether all that a form holds can be sent, or nobody minds. If not, the user has been told why.
@(private = "file")
form_checked :: proc "contextless" (form, by: ^html.Id) -> bool {
	d := &g_page.d
	if _, free := html.attr(d, form^, "novalidate"); free {
		return true
	}
	if _, free := html.attr(d, by^, "formnovalidate"); by^ != 0 && free {
		return true
	}
	if is_fine, asked := told_check(form, by); asked {
		return is_fine
	}
	id, flaws := html.flawed_first(d, form^, control_sends, nil)
	if id != 0 {
		flaw_show(id, html.flaw_text(d, id, flaws))
	}
	return id == 0
}

@(private = "file")
flaw_show :: proc "contextless" (node: html.Id, text: string) {
	if takes_keys(node) {
		focus_set(node, true)
		focus_reveal()
	}
	note_set(text)
}

// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#form-submission-algorithm
form_send :: proc "contextless" (form, by: html.Id, asks := true) {
	form, by := form, by
	if form == 0 || asks && (!form_checked(&form, &by) || !told_submit(&form, &by)) {
		return
	}
	if told_frame(form, by) {
		return
	}
	d := &g_page.d
	action, _ := html.attr(d, form, "action")
	method, _ := html.attr(d, form, "method")
	coding, _ := html.attr(d, form, "enctype")
	if by != 0 {
		if own, ok := html.attr(d, by, "formaction"); ok {
			action = own
		}
		if own, ok := html.attr(d, by, "formmethod"); ok {
			method = own
		}
		if own, ok := html.attr(d, by, "formenctype"); ok {
			coding = own
		}
	}
	if html.same(method, "dialog") {
		return
	}
	address: Address
	base := address_text(&g_base) if action != "" else page_address()
	coded: Address
	meant, fits_in := charset.query_encode(coded.bytes[:], action, d.charset)
	text, ok := url.resolve(address.bytes[:], base, meant)
	address.count = len(without_fragment(text))
	if !ok || !fits_in || !is_web(text) {
		note_set("This form leads nowhere")
		return
	}
	referer: Address
	address_set(&referer, page_address())
	if html.same(method, "post") {
		if post_waits() {
			note_set("Another form is still being sent")
			return
		}
		TYPE :: "multipart/form-data"
		boundary: [16 + 32]u8
		length := 0
		file_bytes := 0
		if html.same(coding, TYPE) { // https://www.rfc-editor.org/rfc/rfc7578.html#section-4.1
			dice: [16]u8
			if !random.fill(dice[:]) {
				note_set("There are no random numbers to send this form with")
				return
			}
			length = copy(boundary[:], "----RagnarokForm")
			length += len(hex.encode(boundary[length:], dice[:]))
			sized: bool
			if file_bytes, sized = files_size(form); !sized {
				return
			}
		}
		if !post_begin(file_bytes) {
			note_set("These files are more than a form can send from here")
			return
		}
		count, fits := html.form_encode(d, form, by, control_sends, nil, g_post, string(boundary[:length]), file_sends, html.form_encoding(d, form, d.charset))
		if !fits {
			post_drop()
			note_set("A file cannot be read, or that is more than a form can send")
			return
		}
		g_post_type_count = copy(g_post_type[:], TYPE if length > 0 else "application/x-www-form-urlencoded")
		if length > 0 {
			g_post_type_count += copy(g_post_type[g_post_type_count:], "; boundary=")
			g_post_type_count += copy(g_post_type[g_post_type_count:], boundary[:length])
		}
		g_post_count = count
		navigate(g_tab, address_text(&address), address_text(&referer), post = true)
		if g_post_key == {} { // nobody asks for that page, so nobody would drop it either
			post_drop()
		}
		return
	}
	// The query of the address goes: https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#submit-mutate-action
	for i in 0 ..< address.count {
		if address.bytes[i] == '?' {
			address.count = i
			break
		}
	}
	if address.count < len(address.bytes) {
		address.bytes[address.count] = '?'
		address.count += 1
	}
	count, fits := html.form_encode(d, form, by, control_sends, nil, address.bytes[address.count:], file = file_sends, encoding = html.form_encoding(d, form, d.charset))
	address.count += count
	if !fits {
		note_set("That is too long for an address")
		return
	}
	navigate(g_tab, address_text(&address), address_text(&referer), unkept = has_password(form))
}

// Whether what a form sends has a password in it, which then stands in the address.
@(private = "file")
has_password :: proc "contextless" (form: html.Id) -> bool {
	d := &g_page.d
	for id := html.ROOT; id != 0; id = html.all_following(d, id) {
		if d.nodes[id].tag == .Input && html.control_of(d, id) == .Password && html.form_of(d, id) == form {
			return true
		}
	}
	return false
}

// The control that a <label> is for, or 0. https://html.spec.whatwg.org/multipage/forms.html#labeled-control
labeled :: proc "contextless" (label: html.Id) -> html.Id {
	d := &g_page.d
	if name, ok := html.attr(d, label, "for"); ok {
		return html.named(d, name, label)
	}
	for at := html.following(d, label, label); at != 0; at = html.following(d, at, label) {
		if kind := html.control_of(d, at); kind != .None && kind != .Hidden {
			return at
		}
	}
	return 0
}

// What was pasted for the control that has the keyboard
control_paste :: proc "contextless" (text: string) {
	node := page.focused(g_page)
	if _, fixed := html.attr(&g_page.d, node, "readonly"); fixed || !has_text(node) {
		return
	}
	typing_add(&g_typed, text, html.control_of(&g_page.d, node) == .Area)
	g_page.caret = g_typed.caret
	text_changed(node)
}

// Copies all of what it holds, and takes it away if `cuts`.
control_copy :: proc "contextless" (cuts: bool) {
	node := page.focused(g_page)
	if !has_text(node) || html.control_of(&g_page.d, node) == .Password || g_typed.count == 0 {
		return
	}
	ipc.clip_copy(g_typed.bytes[:g_typed.count])
	if _, fixed := html.attr(&g_page.d, node, "readonly"); cuts && !fixed {
		typing_set(&g_typed, "")
		g_page.caret = 0
		text_changed(node)
	}
}

forms_forget :: proc "contextless" () {
	g_choosing = {}
	intrinsics.mem_zero(&g_options, size_of(g_options))
}
