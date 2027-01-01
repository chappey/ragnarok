#+vet !unused-procedures
package dom

import "lib:math"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
Transitions, which lib:web/css finds and this runs. https://drafts.csswg.org/css-transitions-2/

Each is an Animation with a few more slots. After every look at the styles `transitions_take` makes those that the sheets have
asked for since, and ends those that they take back. From then on one timer for all of them comes with each frame: it finds
what each property has by now, has the styles made again with that, and then tells the page what has begun and ended.

Before anything moves on, what a script has changed goes into the styles first, by `styles_flush`. Otherwise it would be taken
for a part of the movement, and start nothing.
*/

// Where one is, as its events say it. https://drafts.csswg.org/css-transitions-2/#transition-phase
@(private = "file")
Phase :: enum i32 {Idle, Before, Active, After}

@(private = "file")
Moment :: enum i32 {Run, Start, End, Cancel}

@(private = "file", rodata)
MOMENT_NAMES := [Moment]string{.Run = "transitionrun", .Start = "transitionstart", .End = "transitionend", .Cancel = "transitioncancel"}
@(private = "file", rodata)
PSEUDO_NAMES := [?]string{"", "::before", "::after"}

@(private = "file")
MOMENT_SLOTS :: 4 // in Dom.moments: the transition, which one it is, how long it ran, and when that was

@(private)
is_transition :: #force_inline proc "contextless" (h: ^js.Host) -> bool {
	return slot(h, A_PROPERTY)^ != js.UNDEFINED
}

@(private = "file")
property_in :: #force_inline proc "contextless" (h: ^js.Host) -> css.Property {
	return css.Property(int_of(h, A_PROPERTY))
}

// What its property is called. That of a variable is only in A_NAME.
@(private = "file")
name_of :: proc "contextless" (h: ^js.Host) -> string {
	p := property_in(h)
	return css.move_name(p) if p != css.CUSTOM else bytes_in(h, A_NAME)
}

@(private)
bytes_in :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> string {
	bytes, _ := js.vm_bytes(slot(h, index)^)
	return string(bytes)
}

@(private = "file")
bytes_make :: proc "contextless" (d: ^Dom, text: string) -> (v: Value, ok: bool) {
	b := js.vm_new_buffer(&d.vm, len(text)) or_return
	v = js.keep(&d.vm, js.object_value(b))
	into, _ := js.vm_bytes(v)
	copy(into, text)
	return v, true
}

// -- What the sheets have started --

// Has the styles made that a script has asked for by now, and starts what that starts.
@(private)
styles_flush :: proc "contextless" (d: ^Dom) {
	if d.view == nil || d.takes {
		return
	}
	if !d.sheets_due && !d.trees_due && d.view.c.is_made {
		spend(d, page.styles_refresh(d.view))
		if !page.lacks_rules(d.view) {
			transitions_take(d)
			return
		}
	}
	look_now(d)
}

// Whether the element of one that still runs is not shown any more. https://drafts.csswg.org/css-transitions-2/#starting
@(private = "file")
is_gone :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	if state := play_state(d, h); state != .Running && state != .Paused {
		return false
	}
	id, is_there := node_in(d, slot(h, A_ELEMENT)^)
	if !is_there || slot(h, A_LOST)^ == js.TRUE {
		return true
	}
	if !d.view.c.is_made || css.is_marked(&d.view.c) {
		return false // that is only known after the next look
	}
	s := page.style_of(d.view, id)
	if s == nil || s.word[.Display] == .None {
		return true
	}
	pseudo := int_of(h, A_PSEUDO)
	return pseudo == 1 && s.before == 0 || pseudo == 2 && s.after == 0
}

// After each look, so that what was found in one is never taken for a part of the next one. No script runs in here.
@(private)
transitions_take :: proc "contextless" (d: ^Dom) {
	if d.view == nil || d.takes || d.ended != .None {
		return
	}
	c := &d.view.c
	is_due := c.starts_count > 0
	if !is_due && d.transitions != nil {
		for v in d.transitions.items[:d.transitions.count] {
			h, _ := js.as_host(v)
			is_due ||= is_gone(d, h)
		}
	}
	if !is_due {
		return
	}
	d.takes = true
	as_native(d, take_work, nil)
	css.starts_clear(c)
	d.takes = false
	moves_show(d)
}

@(private = "file")
take_work :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, c := &d.vm, &d.view.c
	mark := vm.temps_count
	if d.transitions != nil {
		for i := 0; i < int(d.transitions.count); i += 1 {
			h, _ := js.as_host(d.transitions.items[i])
			if is_gone(d, h) {
				animation_give_up(d, h) or_return
				vm.temps_count = mark
			}
		}
	}
	d.transition_serial += 1
	for i := 0; i < c.starts_count; i += 1 {
		if c.starts[i].id != 0 {
			transition_start(d, &c.starts[i]) or_return
			vm.temps_count = mark
		}
	}
	return true
}

// A node was taken out of the page, with all in it. What goes on there is over, even if it comes back at once. This is only noted, as
// the page is in the middle of a change.
@(private)
transitions_lose :: proc "contextless" (d: ^Dom, top: Id) {
	if d.transitions == nil {
		return
	}
	for v in d.transitions.items[:d.transitions.count] {
		h, _ := js.as_host(v)
		if id, is_there := node_in(d, slot(h, A_ELEMENT)^); is_there && html.is_within(doc(d), id, top) {
			slot(h, A_LOST)^ = js.TRUE
		}
	}
}

@(private = "file")
transition_find :: proc "contextless" (d: ^Dom, element: Value, pseudo: int, name: string) -> ^js.Host {
	if d.animations == nil {
		return nil
	}
	for v in d.animations.items[:d.animations.count] {
		h, _ := js.as_host(v)
		if is_transition(h) && slot(h, A_LOST)^ != js.TRUE && slot(h, A_ELEMENT)^ == element && int_of(h, A_PSEUDO) == pseudo && name_of(h) == name {
			return h
		}
	}
	return nil
}

// Whether an animation that a script made has the property in its hands just now. As it is above what the sheets say, the property is
// the same before and after the change. https://drafts.csswg.org/css-transitions-2/#before-change-style
@(private = "file")
is_covered :: proc "contextless" (d: ^Dom, element: Value, s: ^css.Start) -> bool {
	if d.animations == nil || s.pseudo != 0 || s.property == css.CUSTOM { // our choice: only on elements
		return false
	}
	for v in d.animations.items[:d.animations.count] {
		h, _ := js.as_host(v)
		f := effect_of(h)
		if is_transition(h) || f == nil || slot(f, F_TARGET)^ != element || slot(f, F_PSEUDO)^ != js.NULL || int_of(f, F_COMPOSITE) != 0 {
			continue
		}
		time, has := time_of(d, h)
		if !has {
			continue
		}
		if _, _, is_there := progress_at(f, time, f64_of(h, A_RATE) < 0); !is_there {
			continue
		}
		for end in ([2]int{F_FIRST, F_LAST}) {
			if css.declares(&d.view.c, bytes_in(f, end), s.property) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
transition_start :: proc "contextless" (d: ^Dom, s: ^css.Start) -> bool {
	vm, c := &d.vm, &d.view.c
	element := js.keep(vm, wrap(d, s.id) or_return)
	old := transition_find(d, element, int(s.pseudo), s.name)
	if s.ends {
		return old == nil || animation_give_up(d, old)
	}
	if old == nil && is_covered(d, element, s) {
		moved(d, s.id)
		return true
	}
	from := bytes_make(d, css.start_text(c, s.from)) or_return
	to := bytes_make(d, css.start_text(c, s.to)) or_return
	// One that turns back in the middle takes as long as it took to get there
	// https://drafts.csswg.org/css-transitions-2/#reversing
	factor, adjusted := 1.0, from
	if old != nil {
		if bytes_in(old, A_ADJUSTED) == css.start_text(c, s.to) {
			was := f64_of(old, A_FACTOR)
			factor = clamp(abs(part_now(d, old) * was + 1 - was), 0, 1)
			adjusted = js.keep(vm, slot(old, A_TO)^)
		}
		animation_give_up(d, old) or_return
	}
	if d.animations != nil && d.animations.count >= ANIMATIONS_MOST {
		moved(d, s.id) // it is where it was, and goes on to the end at once
		return true
	}

	frames := js.array_new(vm)
	(frames != nil) or_return
	js.keep(vm, js.object_value(frames))
	linear := js.keep(vm, text_value(vm, "linear") or_return)
	auto := js.keep(vm, text_value(vm, "auto") or_return)
	key := js.keep(vm, member_of(vm, s.name) or_return)
	for text, i in ([2]css.Span{s.from, s.to}) {
		at := js.int_value(i32(i))
		o := frame_new(vm, {offset = at, at = at, easing = linear, composite = auto}) or_return
		js.define(vm, o, key, js.keep(vm, text_value(vm, css.start_text(c, text)) or_return)) or_return
		js.array_push(vm, frames, js.object_value(o)) or_return
	}
	pseudo := js.NULL
	if s.pseudo != 0 {
		pseudo = js.keep(vm, text_value(vm, PSEUDO_NAMES[s.pseudo]) or_return)
	}
	easing := js.keep(vm, text_value(vm, css.start_text(c, s.easing)) or_return)
	zero := js.int_value(0)
	delay := f64(s.delay) * (factor if s.delay < 0 else 1)
	f := record_on(d, proto_of(d, .Keyframe_Effect) or_return, .Motion_Effect, &RECORD_CLASS,
		element, pseudo, js.object_value(frames), js.UNDEFINED, js.UNDEFINED, zero, js.NULL,
		js.number_value(delay), zero, js.number_value(max(f64(s.duration), 0) * factor), zero, js.int_value(1), zero, js.int_value(i32(Fill.Backwards)), easing,
		js.FALSE, js.UNDEFINED, js.int_value(-1), js.int_value(-1)) or_return
	h := animation_make(d, proto_of(d, .Css_Transition) or_return, js.object_value(f), vm.names[.Empty]) or_return

	ready := js.promise_pending(vm) // it only starts with the next frame
	(ready != nil) or_return
	slot(h, A_READY)^, slot(h, A_PENDING)^, slot(h, A_HOLD)^ = js.object_value(ready), js.TRUE, zero
	slot(h, A_PROPERTY)^, slot(h, A_ELEMENT)^, slot(h, A_PSEUDO)^ = js.int_value(i32(s.property)), element, js.int_value(i32(s.pseudo))
	slot(h, A_FROM)^, slot(h, A_TO)^, slot(h, A_ADJUSTED)^, slot(h, A_FACTOR)^ = from, to, adjusted, js.number_value(factor)
	slot(h, A_SERIAL)^, slot(h, A_PHASE)^, slot(h, A_FRAMES)^ = js.int_value(i32(d.transition_serial & 0x3FFF_FFFF)), zero, js.object_value(frames)
	slot(h, A_VALUE)^ = bytes_make(d, css.start_text(c, s.from)) or_return // as the styles have it already
	if s.property == css.CUSTOM {
		slot(h, A_NAME)^ = bytes_make(d, s.name) or_return
	}
	return animation_update(d, h)
}

// What a property is called in a keyframe: `marginLeft`. https://drafts.csswg.org/web-animations-1/#animation-property-name-to-idl-attribute-name
@(private = "file")
member_of :: proc "contextless" (vm: ^VM, name: string) -> (key: Value, ok: bool) {
	if name == "float" {
		return js.key_of(vm, "cssFloat")
	}
	if len(name) > 2 && name[:2] == "--" {
		return js.key_of(vm, name)
	}
	buffer: [64]u8
	count := 0
	is_large := false
	for c in transmute([]u8)name {
		if c == '-' || count == len(buffer) {
			is_large = true
			continue
		}
		buffer[count] = c - 'a' + 'A' if is_large && c >= 'a' && c <= 'z' else c
		count += 1
		is_large = false
	}
	return js.key_of(vm, string(buffer[:count]))
}

// -- What they show --

// How far one is on its way, which can be outside of 0 to 1
@(private = "file")
part_now :: proc "contextless" (d: ^Dom, h: ^js.Host) -> f64 {
	f := effect_of(h)
	time, has := time_of(d, h)
	if f == nil || !has {
		return 1
	}
	progress, round, is_there := progress_at(f, time, f64_of(h, A_RATE) < 0)
	if !is_there {
		return 1
	}
	return eased_of(d, f, progress, round, time)
}

// What the property has now because of it, or "" if that is nothing. A script can have given it other keyframes, or none at all: then
// it is for `animated` to say.
@(private = "file")
value_now :: proc "contextless" (d: ^Dom, h: ^js.Host, into: []u8) -> string {
	f := effect_of(h)
	time, has := time_of(d, h)
	if f == nil || !has || slot(f, F_FRAMES)^ != slot(h, A_FRAMES)^ || slot(f, F_TARGET)^ != slot(h, A_ELEMENT)^ || int_of(f, F_COMPOSITE) != 0 {
		return ""
	}
	if _, _, is_there := progress_at(f, time, f64_of(h, A_RATE) < 0); !is_there {
		return ""
	}
	return css.value_between(&d.view.c, property_in(h), bytes_in(h, A_FROM), bytes_in(h, A_TO), part_now(d, h), into)
}

@(private = "file")
moved :: proc "contextless" (d: ^Dom, id: Id) {
	css.moves_on(&d.view.c, id)
	d.moves = true
}

// Makes the styles of all that has moved on.
@(private)
moves_show :: proc "contextless" (d: ^Dom) {
	if d.moves && !d.takes && !d.ticks {
		d.moves = false
		d.version += 1
		spend(d, page.styles_move(d.view))
	}
}

// After everything that can change where one is
@(private)
transition_update :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	buffer: [css.VALUE_BYTES]u8
	text := value_now(d, h, buffer[:])
	if before := bytes_in(h, A_VALUE); text != before {
		if len(text) == len(before) {
			bytes, _ := js.vm_bytes(slot(h, A_VALUE)^)
			copy(bytes, text)
		} else {
			slot(h, A_VALUE)^ = bytes_make(d, text) or_return if text != "" else js.UNDEFINED
		}
		if id, is_there := node_in(d, slot(h, A_ELEMENT)^); is_there {
			moved(d, id)
			moves_show(d)
		}
	}
	if d.ticks {
		return true
	}
	if slot(h, A_TRACKED)^ != js.TRUE {
		if d.transitions == nil {
			d.transitions = js.array_new(&d.vm)
			(d.transitions != nil) or_return
		}
		js.array_push(&d.vm, d.transitions, js.object_value(h)) or_return
		slot(h, A_TRACKED)^ = js.TRUE
	}
	return tick_due(d, 0)
}

// For lib:web/css, as Sheets.transitioned
@(private)
transitioned :: proc "contextless" (user_ptr: rawptr, id: Id, pseudo, index: int) -> (name, value, end: string) {
	d := (^Dom)(user_ptr)
	if d.transitions == nil || d.animations == nil || d.wrappers[id] == nil {
		return
	}
	element, left := js.object_value(d.wrappers[id]), index
	for v in d.animations.items[:d.animations.count] {
		h, _ := js.as_host(v)
		if !is_transition(h) || slot(h, A_LOST)^ == js.TRUE || slot(h, A_ELEMENT)^ != element || int_of(h, A_PSEUDO) != pseudo {
			continue
		}
		if left == 0 {
			return name_of(h), bytes_in(h, A_VALUE), bytes_in(h, A_TO)
		}
		left -= 1
	}
	return
}

// -- With each frame --

// Adds a timer that comes before all others of its time, as what moves is brought on before a script draws the next frame.
// https://html.spec.whatwg.org/multipage/webappapis.html#update-animations-and-send-events
@(private = "file")
first_add :: proc "contextless" (d: ^Dom, native: js.Native_Proc, due: f64) -> (id: u32, ok: bool) {
	for &t in d.timers {
		if t.id == 0 {
			f := native_make(d, native) or_return
			d.timer_serial += 1
			t = {callback = f, args = js.UNDEFINED, due = due, every = -1, id = d.timer_serial, frame = true}
			return t.id, true
		}
	}
	return 0, true // no room: the next change to one of them asks again
}

// Has `tick_run` come with the next frame, or later if nothing happens until then.
@(private = "file")
tick_due :: proc "contextless" (d: ^Dom, at: f64) -> (ok: bool) {
	due := max(frame_next(d), at)
	for &t in d.timers {
		if d.tick != 0 && t.id == d.tick {
			t.due = min(t.due, due)
			return true
		}
	}
	d.tick, ok = first_add(d, tick_run, due)
	return
}

@(private = "file")
tick_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	d.tick = 0
	styles_flush(d)
	list := d.transitions
	if list == nil {
		return js.UNDEFINED, true
	}
	mark := vm.temps_count
	{
		d.ticks = true
		defer d.ticks = false
		for v in list.items[:list.count] {
			h, _ := js.as_host(v)
			if rate := f64_of(h, A_RATE); slot(h, A_PENDING)^ == js.TRUE {
				if rate != 0 {
					slot(h, A_START)^, slot(h, A_HOLD)^ = js.number_value(now(d) - f64_of(h, A_HOLD) / rate), js.NULL
				}
				pending_over(d, h) or_return
			}
			animation_update(d, h) or_return
			vm.temps_count = mark
		}
	}
	moves_show(d)
	motions_sort(d, list)
	next := math.INF
	left := 0
	for v in list.items[:list.count] {
		h, _ := js.as_host(v)
		moments_note(d, h) or_return
		state := play_state(d, h)
		if state != .Running && state != .Paused {
			slot(h, A_TRACKED)^ = js.FALSE
			continue
		}
		list.items[left] = v
		left += 1
		if rate := f64_of(h, A_RATE); state == .Running && rate != 0 {
			time, _ := time_of(d, h)
			wait := (f64_of(effect_of(h), F_DELAY) - time) / rate
			next = min(next, now(d) + (max(wait, 0) if rate > 0 else 0))
		}
	}
	list.count, list.length = u32(left), u32(left)
	if next < math.INF {
		tick_due(d, next) or_return
	}
	return js.UNDEFINED, moments_due(d)
}

// Whether `a` comes before `b`. Those that a script made are in their order behind all transitions.
// https://drafts.csswg.org/css-transitions-2/#animation-composite-order
@(private = "file")
is_ahead :: proc "contextless" (d: ^Dom, a, b: ^js.Host) -> bool {
	if !is_transition(a) || !is_transition(b) {
		return is_transition(a) && !is_transition(b)
	}
	if slot(a, A_ELEMENT)^ != slot(b, A_ELEMENT)^ {
		BEHIND :: 4 // DOCUMENT_POSITION_FOLLOWING
		first, has_first := node_in(d, slot(a, A_ELEMENT)^)
		second, has_second := node_in(d, slot(b, A_ELEMENT)^)
		spend(d, 1)
		return has_first && has_second && position(d, first, second) & BEHIND != 0
	}
	for at in ([2]int{A_PSEUDO, A_SERIAL}) {
		if x, y := int_of(a, at), int_of(b, at); x != y {
			return x < y
		}
	}
	return name_of(a) < name_of(b)
}

@(private)
motions_sort :: proc "contextless" (d: ^Dom, list: ^js.Array) {
	for i in 1 ..< int(list.count) { // mostly they are in order already
		one := list.items[i]
		h, _ := js.as_host(one)
		at := i
		for ; at > 0; at -= 1 {
			before, _ := js.as_host(list.items[at - 1])
			if !is_ahead(d, h, before) {
				break
			}
			list.items[at] = list.items[at - 1]
		}
		list.items[at] = one
	}
}

// -- What the page is told --

@(private = "file")
moment_add :: proc "contextless" (d: ^Dom, h: ^js.Host, what: Moment, elapsed, at: f64) -> bool {
	if d.moments == nil {
		d.moments = js.array_new(&d.vm)
		(d.moments != nil) or_return
	}
	for v in ([MOMENT_SLOTS]Value{js.object_value(h), js.int_value(i32(what)), js.number_value(elapsed / 1000), js.number_value(at)}) {
		js.array_push(&d.vm, d.moments, v) or_return
	}
	return true
}

// Finds out what has happened since the last frame. https://drafts.csswg.org/css-transitions-2/#event-dispatch
@(private = "file")
moments_note :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	delay, active := 0.0, 0.0
	if f := effect_of(h); f != nil {
		delay, active = f64_of(f, F_DELAY), active_of(f)
	}
	end, rate := end_of(h), f64_of(h, A_RATE)
	from, to := clamp(-delay, 0, active), clamp(end - delay, 0, active)
	phase := Phase.Active
	time, has := time_of(d, h)
	begins, ends := clamp(delay, 0, end), clamp(delay + active, 0, end)
	switch {
	case !has: phase = .Idle
	case time < begins || rate < 0 && time == begins: phase = .Before
	case time > ends || rate >= 0 && time == ends: phase = .After
	}
	was := Phase(int_of(h, A_PHASE))
	slot(h, A_PHASE)^ = js.int_value(i32(phase))
	start := f64_of(h, A_START) if slot(h, A_START)^ != js.NULL else now(d) - time
	first, last := start + delay + from, start + delay + to
	switch {
	case was == phase || phase == .Idle: return true // that it was given up is known already
	case was == .Idle:
		moment_add(d, h, .Run, from, start) or_return
		if phase != .Before {
			moment_add(d, h, .Start, from, first) or_return
		}
		if phase == .After {
			moment_add(d, h, .End, to, last) or_return
		}
	case was == .Before:
		moment_add(d, h, .Start, from, first) or_return
		if phase == .After {
			moment_add(d, h, .End, to, last) or_return
		}
	case was == .Active: moment_add(d, h, .End, to if phase == .After else from, last if phase == .After else first) or_return
	case was == .After:
		moment_add(d, h, .Start, to, last) or_return
		if phase == .Before {
			moment_add(d, h, .End, from, last) or_return
		}
	}
	return true
}

// One is given up, while it still has its time.
@(private)
transition_give_up :: proc "contextless" (d: ^Dom, h: ^js.Host, time: f64) -> bool {
	phase := Phase(int_of(h, A_PHASE))
	slot(h, A_PHASE)^ = js.int_value(i32(Phase.Idle))
	if phase != .Before && phase != .Active {
		return true
	}
	f := effect_of(h)
	elapsed := clamp(time - f64_of(f, F_DELAY), 0, active_of(f)) if f != nil else 0
	return moment_add(d, h, .Cancel, elapsed, -math.INF) // before all that has begun since
}

@(private = "file")
moments_due :: proc "contextless" (d: ^Dom) -> bool {
	list := d.moments
	if list == nil || list.count == 0 {
		return true
	}
	for from := MOMENT_SLOTS; from < int(list.count); from += MOMENT_SLOTS {
		one := (^[MOMENT_SLOTS]Value)(&list.items[from])^
		at := from
		for ; at > 0 && js.as_number(list.items[at - 1]) > js.as_number(one[MOMENT_SLOTS - 1]); at -= MOMENT_SLOTS {
			copy(list.items[at:][:MOMENT_SLOTS], list.items[at - MOMENT_SLOTS:][:MOMENT_SLOTS])
		}
		copy(list.items[at:][:MOMENT_SLOTS], one[:])
	}
	_, ok := first_add(d, moment_run, now(d))
	return ok
}

// Each has a timer of its own, as what waits for a promise runs between them.
@(private = "file")
moment_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	list := d.moments
	if list.count < MOMENT_SLOTS {
		return js.UNDEFINED, true
	}
	one := (^[MOMENT_SLOTS]Value)(&list.items[0])^
	copy(list.items[:list.count], list.items[MOMENT_SLOTS:list.count])
	list.count -= MOMENT_SLOTS
	list.length = list.count
	js.keep(vm, one[0])
	if list.count > 0 {
		_ = first_add(d, moment_run, now(d)) or_return
	}
	h, _ := js.as_host(one[0])
	element, _ := js.as_host(slot(h, A_ELEMENT)^)
	name := js.keep(vm, text_value(vm, name_of(h)) or_return)
	pseudo := js.keep(vm, text_value(vm, PSEUDO_NAMES[int_of(h, A_PSEUDO)]) or_return)
	return js.UNDEFINED, event_give(d, element, .Transition_Event, MOMENT_NAMES[Moment(js.as_int(one[1]))], {.Ready, .Trusted, .Bubbles},
		{"propertyName", name}, {"elapsedTime", one[2]}, {"pseudoElement", pseudo}, {"animation", one[0]})
}

@(private)
transition_get_property :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Motion) or_return
	if !is_transition(h) {
		return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
	}
	return text_value(vm, name_of(h))
}
