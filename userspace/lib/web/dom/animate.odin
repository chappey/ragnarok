#+vet !unused-procedures
package dom

import "lib:math"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
Animations that a script makes. https://www.w3.org/TR/web-animations-1/

Nothing of these moves, as with those of a sheet (lib:web/css, animate.odin): an element has at once what it has once the animation
is over, if that keeps it, and else what it has without one. The time still goes on, so that whoever waits for the end is
told when it is there. One that is paused shows what is there between its two keyframes, or the nearer end if it has more of them.
*/

ANIMATIONS_MOST :: 256 // our choice: that run or that are seen. Of more, the elements look as they do without

// The slots of an Animation
@(private)
A_EFFECT, A_ID, A_RATE, A_START, A_HOLD, A_READY, A_FINISHED, A_TOLD, A_TURN, A_SHOWN, A_PENDING :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10

// And those that only a CSSTransition has: what it is about, both ends and what is seen now as bytes, what
// https://drafts.csswg.org/css-transitions-2/#reversing-adjusted-start-value asks for, and where it was at the last frame. See transition.odin
@(private)
A_PROPERTY, A_ELEMENT, A_PSEUDO, A_FROM, A_TO, A_VALUE, A_ADJUSTED, A_FACTOR, A_SERIAL, A_PHASE, A_FRAMES, A_TRACKED, A_LOST, A_NAME :: 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24

// How far an Animation is between both ends of its effect, or undefined if it shows one of them as it is, which is A_SHOWN then
@(private)
A_PART :: 25

// The slots of a KeyframeEffect. FIRST and LAST are the declarations of both ends as bytes, or undefined.
@(private)
F_TARGET, F_PSEUDO, F_FRAMES, F_FIRST, F_LAST, F_COMPOSITE, F_OWNER, F_DELAY, F_END_DELAY, F_DURATION, F_FROM, F_COUNT, F_DIRECTION, F_FILL, F_EASING :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14

// What else is known of its keyframes: whether there are others than those at both ends, the easing of the first one, and how each of
// the two is put on top of what is there, as in COMPOSITE_NAMES, or -1 for as F_COMPOSITE says
@(private)
F_HAS_MORE, F_FIRST_EASING, F_FIRST_COMPOSITE, F_LAST_COMPOSITE :: 15, 16, 17, 18

@(private)
Direction :: enum i32 {Normal, Reverse, Alternate, Alternate_Reverse}
@(private)
Fill :: enum i32 {Auto, None, Forwards, Backwards, Both}
@(private)
Play_State :: enum i32 {Idle, Running, Paused, Finished}

@(private, rodata)
DIRECTION_NAMES := [?]string{"normal", "reverse", "alternate", "alternate-reverse"}
@(private, rodata)
FILL_NAMES := [?]string{"auto", "none", "forwards", "backwards", "both"}
@(private, rodata)
COMPOSITE_NAMES := [?]string{"replace", "add", "accumulate"}
@(private, rodata)
PLAY_NAMES := [Play_State]string{.Idle = "idle", .Running = "running", .Paused = "paused", .Finished = "finished"}

@(private)
f64_of :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> f64 {
	return js.as_number(slot(h, index)^)
}

// -- What it consists of --

// One of the names, or `other` if nothing is given
@(private = "file")
name_in :: proc "contextless" (vm: ^VM, v: Value, names: []string, other: i32) -> (index: i32, ok: bool) {
	if v == js.UNDEFINED {
		return other, true
	}
	buffer: [256]u8
	text, _ := name_take(js.to_string(vm, v) or_return, &buffer, false)
	for name, i in names {
		if name == text {
			return i32(i), true
		}
	}
	return 0, js.throw_type(vm, "An animation has no such setting")
}

@(private)
finite_in :: proc "contextless" (vm: ^VM, v: Value) -> (number: f64, ok: bool) {
	number = js.to_number(vm, v) or_return
	return number, number - number == 0 || js.throw_type(vm, "That is no finite number")
}

// https://www.w3.org/TR/web-animations-1/#update-the-timing-properties-of-an-animation-effect
@(private = "file")
timing_take :: proc "contextless" (vm: ^VM, h: ^js.Host, options: Value) -> bool {
	from := options
	if from == js.UNDEFINED {
		return true
	}
	if !js.is_object(from) {
		o := js.plain_new(vm)
		(o != nil) or_return
		js.keep(vm, js.object_value(o))
		js.define(vm, o, js.key_of(vm, "duration") or_return, from) or_return
		from = js.object_value(o)
	}
	parts: [F_EASING + 1]Value
	for i in F_DELAY ..= F_EASING {
		parts[i] = slot(h, i)^
	}
	for name, i in ([3]string{"delay", "endDelay", "iterationStart"}) {
		if v := option_get(vm, from, name) or_return; v != js.UNDEFINED {
			number := finite_in(vm, v) or_return
			if i == 2 && number < 0 {
				return js.throw_type(vm, "An animation cannot begin before its first round")
			}
			parts[F_FROM if i == 2 else F_DELAY + i] = js.number_value(number)
		}
	}
	if v := option_get(vm, from, "duration") or_return; v != js.UNDEFINED {
		if js.is_string(v) {
			name_in(vm, v, {"auto"}, 0) or_return
			parts[F_DURATION] = js.int_value(-1)
		} else {
			number := js.to_number(vm, v) or_return
			if !(number >= 0) {
				return js.throw_type(vm, "An animation cannot take that long")
			}
			parts[F_DURATION] = js.number_value(number)
		}
	}
	if v := option_get(vm, from, "iterations") or_return; v != js.UNDEFINED {
		number := js.to_number(vm, v) or_return
		if !(number >= 0) {
			return js.throw_type(vm, "An animation cannot have so many rounds")
		}
		parts[F_COUNT] = js.number_value(number)
	}
	direction := option_get(vm, from, "direction") or_return
	parts[F_DIRECTION] = js.int_value(name_in(vm, direction, DIRECTION_NAMES[:], js.as_int(parts[F_DIRECTION])) or_return)
	fill := option_get(vm, from, "fill") or_return
	parts[F_FILL] = js.int_value(name_in(vm, fill, FILL_NAMES[:], js.as_int(parts[F_FILL])) or_return)
	if v := option_get(vm, from, "easing") or_return; v != js.UNDEFINED {
		s := js.to_string(vm, v) or_return
		parts[F_EASING] = js.keep(vm, js.string_value(s))
	}
	for i in F_DELAY ..= F_EASING {
		slot(h, i)^ = parts[i]
	}
	return true
}

@(private)
Keyframe :: struct {
	offset, at: Value, // as it was given, and what came of it
	easing, composite: Value,
}

@(private)
frame_new :: proc "contextless" (vm: ^VM, f: Keyframe) -> (o: ^js.Object, ok: bool) {
	o = js.plain_new(vm)
	(o != nil) or_return
	js.keep(vm, js.object_value(o))
	js.define(vm, o, js.key_of(vm, "offset") or_return, f.offset) or_return
	js.define(vm, o, js.key_of(vm, "computedOffset") or_return, f.at) or_return
	js.define(vm, o, js.key_of(vm, "easing") or_return, f.easing) or_return
	js.define(vm, o, js.key_of(vm, "composite") or_return, f.composite) or_return
	return o, true
}

// Whether a member of a keyframe is a property, and not about the keyframe itself
@(private = "file")
is_animated :: proc "contextless" (key: Value) -> bool {
	if !js.is_string(key) {
		return false
	}
	raw, buffer: [256]u8
	text, _ := name_take(js.as_string(key), &raw, false)
	switch text {
	case "offset", "easing", "composite", "computedOffset", "": return false
	}
	if len(text) > 2 && text[:2] == "--" {
		return true
	}
	name := property_name(key, &buffer)
	return css.is_property(name) && !is_fixed(name)
}

// Whether a property says of itself that it is "Animation type: not animatable"
// https://www.w3.org/TR/web-animations-1/#not-animatable
@(private = "file")
is_fixed :: proc "contextless" (name: string) -> bool {
	switch name {
	case "contain", "direction", "text-combine-upright", "text-orientation", "unicode-bidi", "will-change", "writing-mode": return true
	}
	for group in ([2]string{"animation", "transition"}) { // and all that they are short for
		if len(name) >= len(group) && name[:len(group)] == group && (len(name) == len(group) || name[len(group)] == '-') {
			return true
		}
	}
	return false
}

@(private = "file")
offset_in :: proc "contextless" (vm: ^VM, v: Value) -> (offset: Value, ok: bool) {
	if js.is_nullish(v) {
		return js.NULL, true
	}
	number := js.to_number(vm, v) or_return
	return js.number_value(number), number >= 0 && number <= 1 || js.throw_type(vm, "A keyframe has to be between 0 and 1")
}

// A list of keyframes, whichever way they were written. https://www.w3.org/TR/web-animations-1/#processing-a-keyframes-argument
@(private = "file")
frames_take :: proc "contextless" (d: ^Dom, v: Value) -> (frames: ^js.Array, ok: bool) {
	vm := &d.vm
	frames = js.array_new(vm)
	(frames != nil) or_return
	js.keep(vm, js.object_value(frames))
	if js.is_nullish(v) {
		return frames, true
	}
	if !js.is_object(v) {
		return nil, js.throw_type(vm, "Those are no keyframes")
	}
	linear := js.keep(vm, text_value(vm, "linear") or_return)
	auto := js.keep(vm, text_value(vm, "auto") or_return)
	if js.is_array(v) {
		return frames, frames_listed(d, v, frames, linear, auto)
	}
	return frames, frames_by_property(d, js.as_object(v), frames, linear, auto)
}

// `[{opacity: 0}, {opacity: 1}]`
@(private = "file")
frames_listed :: proc "contextless" (d: ^Dom, v: Value, frames: ^js.Array, linear, auto: Value) -> bool {
	vm := &d.vm
	list := js.list_from(vm, v) or_return
	js.keep(vm, js.object_value(list))
	last := 0.0
	mark := vm.temps_count
	for i := 0; i < int(list.count); i += 1 {
		vm.temps_count = mark
		one := list.items[i]
		if !js.is_object(one) && !js.is_nullish(one) {
			return js.throw_type(vm, "That is no keyframe")
		}
		f := Keyframe{offset = js.NULL, at = js.NULL, easing = linear, composite = auto}
		if js.is_object(one) {
			f.offset = offset_in(vm, option_get(vm, one, "offset") or_return) or_return
			if easing := option_get(vm, one, "easing") or_return; easing != js.UNDEFINED {
				f.easing = js.keep(vm, js.string_value(js.to_string(vm, easing) or_return))
			}
			if composite := option_get(vm, one, "composite") or_return; composite != js.UNDEFINED {
				f.composite = js.keep(vm, js.string_value(js.to_string(vm, composite) or_return))
			}
		}
		if f.offset != js.NULL {
			if js.as_number(f.offset) < last {
				return js.throw_type(vm, "The keyframes are not in their order")
			}
			last = js.as_number(f.offset)
		}
		f.at = f.offset
		o := frame_new(vm, f) or_return
		js.array_push(vm, frames, js.object_value(o)) or_return
		if !js.is_object(one) {
			continue
		}
		keys := js.own_keys(vm, js.as_object(one), .Strings) or_return
		js.keep(vm, js.object_value(keys))
		for key in keys.items[:keys.count] {
			if is_animated(key) {
				value := js.get(vm, one, key) or_return
				s := js.to_string(vm, value) or_return
				js.define(vm, o, key, js.string_value(s)) or_return
			}
		}
	}
	vm.temps_count = mark
	// https://www.w3.org/TR/web-animations-1/#compute-missing-keyframe-offsets
	at_key := js.key_of(vm, "computedOffset") or_return
	js.keep(vm, at_key)
	put :: proc "contextless" (vm: ^VM, frames: ^js.Array, i: int, key: Value, at: f64) -> bool {
		return js.define(vm, js.as_object(frames.items[i]), key, js.number_value(at))
	}
	count := int(frames.count)
	before, before_at := 0, 0.0
	for i in 0 ..< count {
		at := js.get(vm, frames.items[i], at_key) or_return
		if at == js.NULL && i != 0 && i != count - 1 {
			continue
		}
		here := js.as_number(at) if at != js.NULL else 1 if i == count - 1 else 0
		if at == js.NULL {
			put(vm, frames, i, at_key, here) or_return
		}
		for between in before + 1 ..< i {
			put(vm, frames, between, at_key, before_at + (here - before_at) * f64(between - before) / f64(i - before)) or_return
		}
		before, before_at = i, here
	}
	return true
}

// `{opacity: [0, 1], width: '3px'}`
@(private = "file")
frames_by_property :: proc "contextless" (d: ^Dom, from: ^js.Object, frames: ^js.Array, linear, auto: Value) -> bool {
	vm := &d.vm
	listed :: proc "contextless" (vm: ^VM, v: Value) -> (list: ^js.Array, ok: bool) {
		if js.is_array(v) {
			list = js.list_from(vm, v) or_return
		} else {
			list = js.array_of(vm, v)
			(list != nil) or_return
		}
		js.keep(vm, js.object_value(list))
		return list, true
	}
	all := js.object_value(from)
	at_key := js.keep(vm, js.key_of(vm, "computedOffset") or_return)
	easings := listed(vm, option_get(vm, all, "easing") or_return) or_return
	easing := linear
	if easings.count > 0 && easings.items[0] != js.UNDEFINED {
		easing = js.keep(vm, js.string_value(js.to_string(vm, easings.items[0]) or_return))
	}
	offsets := listed(vm, option_get(vm, all, "offset") or_return) or_return
	keys := js.own_keys(vm, from, .Strings) or_return
	js.keep(vm, js.object_value(keys))
	mark := vm.temps_count
	for key in keys.items[:keys.count] {
		vm.temps_count = mark
		if !is_animated(key) {
			continue
		}
		values := listed(vm, js.get(vm, all, key) or_return) or_return
		for i := 0; i < int(values.count); i += 1 {
			s := js.to_string(vm, values.items[i]) or_return
			value := js.keep(vm, js.string_value(s))
			offset := js.NULL
			if i < int(offsets.count) {
				offset = offset_in(vm, offsets.items[i]) or_return
			}
			at := js.as_number(offset) if offset != js.NULL else 1 if values.count == 1 else f64(i) / f64(values.count - 1)
			js.burn(vm, int(frames.count)) or_return
			place := 0
			found: ^js.Object
			for place < int(frames.count) {
				theirs := js.as_number(js.get(vm, frames.items[place], at_key) or_return)
				if theirs == at {
					found = js.as_object(frames.items[place])
				}
				if theirs >= at {
					break
				}
				place += 1
			}
			if found == nil {
				found = frame_new(vm, {offset = offset, at = js.number_value(at), easing = easing, composite = auto}) or_return
				js.array_push(vm, frames, js.object_value(found)) or_return
				copy(frames.items[place + 1:frames.count], frames.items[place:frames.count - 1])
				frames.items[place] = js.object_value(found)
			}
			js.define(vm, found, key, value) or_return
		}
	}
	return true
}

// What a keyframe at one of the ends says, as the text of a `style`
@(private = "file")
frame_text :: proc "contextless" (d: ^Dom, frames: ^js.Array, at: f64) -> (text: Value, ok: bool) {
	vm := &d.vm
	at_key := js.key_of(vm, "computedOffset") or_return
	js.keep(vm, at_key)
	found := js.UNDEFINED
	for one in frames.items[:frames.count] {
		if js.as_number(js.get(vm, one, at_key) or_return) == at {
			found = one
		}
	}
	if found == js.UNDEFINED {
		return js.UNDEFINED, true
	}
	keys := js.own_keys(vm, js.as_object(found), .Strings) or_return
	js.keep(vm, js.object_value(keys))
	b := &d.block
	css.block_open(b, &d.view.c, "")
	fits := true
	mark := vm.temps_count
	for key in keys.items[:keys.count] {
		if !fits || !is_animated(key) {
			continue
		}
		buffer: [256]u8
		value, has := js.get(vm, found, key) // nobody else is asked, so no other script can run
		said: string
		if has {
			said, has = js.string_utf8(vm, js.as_string(value))
		}
		fits &&= has
		if has {
			css.block_set(b, property_name(key, &buffer), said)
		}
		vm.temps_count = mark
	}
	said := css.block_text(b)
	bytes: ^js.Buffer
	if fits && css.block_fits(b) && said != "" {
		if bytes, fits = js.vm_new_buffer(vm, len(said)); fits {
			into, _ := js.vm_bytes(js.object_value(bytes))
			copy(into, said)
		}
	}
	spend(d, b.work)
	css.block_close(b)
	return js.object_value(bytes) if bytes != nil else js.UNDEFINED, fits || vm.error == .None
}

@(private = "file")
frames_set :: proc "contextless" (d: ^Dom, h: ^js.Host, v: Value) -> bool {
	frames := frames_take(d, v) or_return
	first := js.keep(&d.vm, frame_text(d, frames, 0) or_return)
	last := js.keep(&d.vm, frame_text(d, frames, 1) or_return)
	slot(h, F_FRAMES)^, slot(h, F_FIRST)^, slot(h, F_LAST)^ = js.object_value(frames), first, last
	return ends_note(d, h, frames)
}

// Fills the slots from F_HAS_MORE on.
@(private = "file")
ends_note :: proc "contextless" (d: ^Dom, h: ^js.Host, frames: ^js.Array) -> bool {
	vm := &d.vm
	slot(h, F_HAS_MORE)^, slot(h, F_FIRST_EASING)^ = js.FALSE, js.UNDEFINED
	slot(h, F_FIRST_COMPOSITE)^, slot(h, F_LAST_COMPOSITE)^ = js.int_value(-1), js.int_value(-1)
	at_key := js.keep(vm, js.key_of(vm, "computedOffset") or_return)
	easing_key := js.keep(vm, js.key_of(vm, "easing") or_return)
	composite_key := js.keep(vm, js.key_of(vm, "composite") or_return)
	for one in frames.items[:frames.count] { // all of these are ours, so no script runs
		at := js.as_number(js.get(vm, one, at_key) or_return)
		if at != 0 && at != 1 {
			slot(h, F_HAS_MORE)^ = js.TRUE
			continue
		}
		if at == 0 {
			slot(h, F_FIRST_EASING)^ = js.get(vm, one, easing_key) or_return
		}
		said := js.get(vm, one, composite_key) or_return
		number := -1
		if js.is_string(said) {
			buffer: [256]u8
			text, _ := name_take(js.as_string(said), &buffer, false)
			for name, i in COMPOSITE_NAMES {
				number = i if name == text else number
			}
		}
		slot(h, F_FIRST_COMPOSITE if at == 0 else F_LAST_COMPOSITE)^ = js.int_value(i32(number))
	}
	return true
}

// How the first or the last keyframe is put on top of what is there
@(private = "file")
compose_of :: proc "contextless" (f: ^js.Host, at: int) -> css.Compose {
	own := int_of(f, at)
	return css.Compose(own if own >= 0 else int_of(f, F_COMPOSITE))
}

@(private = "file")
effect_make :: proc "contextless" (d: ^Dom, proto: ^js.Object, target, frames, options: Value) -> (h: ^js.Host, ok: bool) {
	vm := &d.vm
	zero := js.int_value(0)
	h = record_on(d, proto, .Motion_Effect, &RECORD_CLASS,
		target, js.NULL, js.NULL, js.UNDEFINED, js.UNDEFINED, zero, js.NULL,
		zero, zero, js.int_value(-1), zero, js.int_value(1), zero, zero, text_value(vm, "linear") or_return,
		js.FALSE, js.UNDEFINED, js.int_value(-1), js.int_value(-1)) or_return
	js.keep(vm, js.object_value(h))
	timing_take(vm, h, options) or_return
	if js.is_object(options) {
		composite := option_get(vm, options, "composite") or_return
		slot(h, F_COMPOSITE)^ = js.int_value(name_in(vm, composite, COMPOSITE_NAMES[:], 0) or_return)
		if pseudo := option_get(vm, options, "pseudoElement") or_return; !js.is_nullish(pseudo) {
			slot(h, F_PSEUDO)^ = js.string_value(js.to_string(vm, pseudo) or_return)
		}
	}
	return h, frames_set(d, h, frames)
}

// -- Time --

@(private)
effect_of :: proc "contextless" (h: ^js.Host) -> ^js.Host {
	f, _ := host_in(slot(h, A_EFFECT)^, .Motion_Effect)
	return f
}

@(private)
active_of :: proc "contextless" (f: ^js.Host) -> f64 {
	duration, count := f64_of(f, F_DURATION), f64_of(f, F_COUNT)
	return 0 if duration <= 0 || count == 0 else duration * count
}

@(private)
end_of :: proc "contextless" (h: ^js.Host) -> f64 {
	f := effect_of(h)
	return max(0, f64_of(f, F_DELAY) + active_of(f) + f64_of(f, F_END_DELAY)) if f != nil else 0
}

// https://www.w3.org/TR/web-animations-1/#the-current-time-of-an-animation
@(private)
time_of :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (time: f64, has: bool) {
	if slot(h, A_HOLD)^ != js.NULL {
		return f64_of(h, A_HOLD), true
	}
	if slot(h, A_START)^ == js.NULL {
		return 0, false
	}
	return (now(d) - f64_of(h, A_START)) * f64_of(h, A_RATE), true
}

@(private)
play_state :: proc "contextless" (d: ^Dom, h: ^js.Host) -> Play_State {
	time, has := time_of(d, h)
	rate := f64_of(h, A_RATE)
	switch {
	case !has: return .Idle
	case slot(h, A_START)^ == js.NULL && slot(h, A_PENDING)^ != js.TRUE: return .Paused
	case rate > 0 && time >= end_of(h) || rate < 0 && time <= 0: return .Finished
	}
	return .Running
}

// How far the effect is at that time, or false if it has none then.
// https://www.w3.org/TR/web-animations-1/#calculating-the-simple-iteration-progress
@(private)
progress_at :: proc "contextless" (f: ^js.Host, time: f64, backwards: bool) -> (progress, round: f64, has: bool) {
	delay, active, duration := f64_of(f, F_DELAY), active_of(f), f64_of(f, F_DURATION)
	from, count, fill := f64_of(f, F_FROM), f64_of(f, F_COUNT), Fill(int_of(f, F_FILL))
	overall: f64
	is_after := false
	switch {
	case time < delay || backwards && time == delay:
		if fill != .Backwards && fill != .Both {
			return
		}
		overall = from
	case time > delay + active || !backwards && time == delay + active:
		if fill != .Forwards && fill != .Both {
			return
		}
		overall, is_after = from + count, true
	case:
		overall = from + (time - delay) / duration
	}
	if overall - overall != 0 { // a round that never comes
		return 1, overall, true
	}
	round = math.floor(overall)
	progress = overall - round
	if progress == 0 && is_after && count != 0 && overall > 0 {
		progress, round = 1, round - 1
	}
	is_odd := math.mod(round, 2) != 0
	switch Direction(int_of(f, F_DIRECTION)) {
	case .Normal:
	case .Reverse:           progress = 1 - progress
	case .Alternate:         progress = 1 - progress if is_odd else progress
	case .Alternate_Reverse: progress = progress if is_odd else 1 - progress
	}
	return progress, round, true
}

// That progress by its easing. https://www.w3.org/TR/web-animations-1/#calculating-the-transformed-progress
@(private)
eased_of :: proc "contextless" (d: ^Dom, f: ^js.Host, progress, round, time: f64) -> f64 {
	easing, _ := js.string_utf8(&d.vm, js.as_string(slot(f, F_EASING)^))
	return css.eased(&d.view.c, easing, progress, before = is_before(f, round, time))
}

// Whether a step that is just there is still to come: before it all begins, or behind its end if it runs backwards.
// https://www.w3.org/TR/web-animations-1/#calculating-the-transformed-progress
@(private = "file")
is_before :: proc "contextless" (f: ^js.Host, round, time: f64) -> bool {
	is_odd := math.mod(round, 2) != 0
	is_back := false
	switch Direction(int_of(f, F_DIRECTION)) {
	case .Normal:
	case .Reverse:           is_back = true
	case .Alternate:         is_back = is_odd
	case .Alternate_Reverse: is_back = !is_odd
	}
	delay := f64_of(f, F_DELAY)
	return time > delay + active_of(f) if is_back else time < delay
}

// The declarations that are seen because of it, as bytes, or undefined, and how far it is between both ends: see A_PART
@(private = "file")
seen_of :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (seen, part: Value) {
	seen, part = js.UNDEFINED, js.UNDEFINED
	f := effect_of(h)
	if f == nil || slot(f, F_TARGET)^ == js.NULL || slot(f, F_PSEUDO)^ != js.NULL || slot(f, F_FIRST)^ == js.UNDEFINED && slot(f, F_LAST)^ == js.UNDEFINED {
		return
	}
	rate := f64_of(h, A_RATE)
	time, _ := time_of(d, h)
	switch play_state(d, h) {
	case .Idle: return
	case .Paused:
	case .Finished:
	case .Running:
		if is_transition(h) { // with other keyframes
			break
		}
		time = end_of(h) if rate >= 0 else 0
		if time - time != 0 { // it never ends
			return
		}
	}
	progress, round, has := progress_at(f, time, rate < 0)
	if !has {
		return
	}
	is_plain := compose_of(f, F_FIRST_COMPOSITE) == .Replace && compose_of(f, F_LAST_COMPOSITE) == .Replace
	if slot(f, F_HAS_MORE)^ == js.TRUE {
		return slot(f, F_LAST if progress >= 0.5 else F_FIRST)^ if is_plain else js.UNDEFINED, js.UNDEFINED
	}
	at := eased_of(d, f, progress, round, time)
	if js.is_string(slot(f, F_FIRST_EASING)^) {
		easing, _ := js.string_utf8(&d.vm, js.as_string(slot(f, F_FIRST_EASING)^))
		at = css.eased(&d.view.c, easing, at, before = is_before(f, round, time))
	}
	if !is_plain || at != 0 && at != 1 || css.has_size_word(bytes_in(f, F_FIRST)) || css.has_size_word(bytes_in(f, F_LAST)) {
		part = js.number_value(at)
	}
	return slot(f, F_LAST if at >= 0.5 else F_FIRST)^, part
}

// For lib:web/css, which asks for all of them in their order: later ones win.
@(private)
animated :: proc "contextless" (user_ptr: rawptr, id: Id, index: int) -> (one: css.Animated) {
	d := (^Dom)(user_ptr)
	if d.animations == nil || d.wrappers[id] == nil {
		return
	}
	wrapper, left := js.object_value(d.wrappers[id]), index
	for v in d.animations.items[:d.animations.count] {
		h, _ := js.as_host(v)
		is_between := slot(h, A_PART)^ != js.UNDEFINED
		if !is_between && slot(h, A_SHOWN)^ == js.UNDEFINED || slot(effect_of(h), F_TARGET)^ != wrapper {
			continue
		}
		if left == 0 {
			one = {is_there = true, is_between = is_between, text = bytes_in(h, A_SHOWN)}
			if f := effect_of(h); is_between {
				one.ends = {bytes_in(f, F_FIRST), bytes_in(f, F_LAST)}
				one.compose = {compose_of(f, F_FIRST_COMPOSITE), compose_of(f, F_LAST_COMPOSITE)}
				one.part = f64_of(h, A_PART)
			}
			return
		}
		left -= 1
	}
	return
}

@(private = "file")
animation_listed :: proc "contextless" (d: ^Dom, h: ^js.Host, wanted: bool) -> bool {
	vm := &d.vm
	if d.animations == nil {
		if !wanted {
			return true
		}
		d.animations = js.array_new(vm)
		(d.animations != nil) or_return
	}
	list := d.animations
	drop :: proc "contextless" (list: ^js.Array, i: int) {
		copy(list.items[i:list.count], list.items[i + 1:list.count])
		list.count -= 1
		list.length = list.count
	}
	for v, i in list.items[:list.count] {
		if v == js.object_value(h) {
			if !wanted {
				drop(list, i)
			}
			return true
		}
	}
	if !wanted {
		return true
	}
	if list.count >= ANIMATIONS_MOST { // those of elements that are gone
		for i := int(list.count) - 1; i >= 0; i -= 1 {
			one, _ := js.as_host(list.items[i])
			id, has := node_in(d, slot(effect_of(one), F_TARGET)^)
			if !has || !is_in_page(d, id) {
				drop(list, i)
			}
		}
	}
	return list.count >= ANIMATIONS_MOST || js.array_push(vm, list, js.object_value(h))
}

// After all that can change when it ends or what is seen.
// https://www.w3.org/TR/web-animations-1/#updating-the-finished-state
@(private)
animation_update :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm := &d.vm
	rate := f64_of(h, A_RATE)
	time, has := time_of(d, h)
	state := play_state(d, h)
	if slot(h, A_HOLD)^ == js.NULL && state == .Finished {
		slot(h, A_HOLD)^ = js.number_value(end_of(h) if rate > 0 else 0)
	} else if slot(h, A_HOLD)^ != js.NULL && state == .Running && rate != 0 && slot(h, A_PENDING)^ != js.TRUE {
		slot(h, A_START)^, slot(h, A_HOLD)^ = js.number_value(now(d) - time / rate), js.NULL
	}
	was_told := slot(h, A_TOLD)^ == js.TRUE
	if state == .Finished && !was_told {
		slot(h, A_TOLD)^ = js.TRUE
		_ = later(d, animation_told, js.object_value(h), js.TRUE) or_return
		p := promise_in(slot(h, A_FINISHED)^)
		js.promise_resolve(vm, p, js.object_value(h)) or_return
	} else if state != .Finished && was_told {
		slot(h, A_TOLD)^ = js.FALSE
		p := js.promise_pending(vm)
		(p != nil) or_return
		slot(h, A_FINISHED)^ = js.object_value(p)
	}
	turn := (int_of(h, A_TURN) + 1) & 0x3FFF_FFFF
	slot(h, A_TURN)^ = js.int_value(i32(turn))
	if state == .Running && rate != 0 && !is_transition(h) {
		wait := (end_of(h) - time) / rate if rate > 0 else time / -rate
		if wait - wait == 0 {
			_ = later_by(d, wait, animation_run, js.object_value(h), js.int_value(i32(turn))) or_return
		}
	}
	seen, part := seen_of(d, h)
	before, part_before := slot(h, A_SHOWN)^, slot(h, A_PART)^
	is_wanted := has && effect_of(h) != nil && (state != .Finished || seen != js.UNDEFINED || part != js.UNDEFINED)
	slot(h, A_SHOWN)^, slot(h, A_PART)^ = seen, part
	animation_listed(d, h, is_wanted) or_return
	if seen != before || part != part_before {
		looks_again(d, effect_of(h))
	}
	return !is_transition(h) || transition_update(d, h)
}

@(private = "file")
looks_again :: proc "contextless" (d: ^Dom, f: ^js.Host) {
	if f == nil {
		return
	}
	id, has := node_in(d, slot(f, F_TARGET)^)
	if !has || !is_in_page(d, id) {
		return
	}
	d.version += 1
	s := page.style_of(d.view, id)
	has_transitions := s != nil && s.transitions != 0 // none of which starts because of this
	if has_transitions {
		styles_flush(d)
	}
	work := d.view.c.work
	page.attr_changed(d.view, id, "style", "")
	spend(d, d.view.c.work - work)
	if has_transitions {
		d.moves = true
		moves_show(d)
	}
}

@(private = "file")
animation_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	h, _ := host_in(args[0], .Motion)
	if slot(h, A_TURN)^ != args[1] {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, animation_update(of(vm), h)
}

// Whoever listens: that it is finished, or was given up
@(private = "file")
animation_told :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, _ := host_in(args[0], .Motion)
	is_finish := args[1] == js.TRUE
	if is_finish && slot(h, A_TOLD)^ != js.TRUE {
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, event_give(d, h, .Playback_Event, "finish" if is_finish else "cancel", {.Ready, .Trusted},
		{"currentTime", slot(h, A_HOLD)^ if is_finish else js.NULL}, {"timelineTime", js.number_value(now(d))})
}

// -- An Animation --

@(private)
animation_make :: proc "contextless" (d: ^Dom, proto: ^js.Object, effect, id: Value) -> (h: ^js.Host, ok: bool) {
	vm := &d.vm
	js.keep(vm, effect)
	js.keep(vm, id)
	ready, finished := js.promise_pending(vm), (^js.Promise)(nil)
	(ready != nil) or_return
	js.keep(vm, js.object_value(ready))
	finished = js.promise_pending(vm)
	(finished != nil) or_return
	js.keep(vm, js.object_value(finished))
	h = record_on(d, proto, .Motion, &RECORD_CLASS, effect, id, js.int_value(1), js.NULL, js.NULL,
		js.object_value(ready), js.object_value(finished), js.FALSE, js.int_value(0), js.UNDEFINED, js.FALSE,
		js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.FALSE, js.FALSE, js.UNDEFINED, js.UNDEFINED) or_return
	js.keep(vm, js.object_value(h))
	js.promise_resolve(vm, ready, js.object_value(h)) or_return
	if f, is_effect := host_in(effect, .Motion_Effect); is_effect {
		if old, had := host_in(slot(f, F_OWNER)^, .Motion); had { // it can only be in one
			was_seen := slot(old, A_SHOWN)^ != js.UNDEFINED || slot(old, A_PART)^ != js.UNDEFINED
			slot(old, A_EFFECT)^, slot(old, A_SHOWN)^, slot(old, A_PART)^ = js.NULL, js.UNDEFINED, js.UNDEFINED
			animation_update(d, old) or_return
			if was_seen {
				looks_again(d, f)
			}
		}
		slot(f, F_OWNER)^ = js.object_value(h)
	}
	return h, true
}

// https://www.w3.org/TR/web-animations-1/#dom-animatable-animate
@(private)
element_animate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_element(vm, this) or_return
	need(vm, args, 1) or_return
	options := js.arg(args, 1)
	f := effect_make(d, proto_of(d, .Keyframe_Effect) or_return, this, args[0], options) or_return
	id := vm.names[.Empty]
	if js.is_object(options) {
		if v := option_get(vm, options, "id") or_return; v != js.UNDEFINED {
			id = js.string_value(js.to_string(vm, v) or_return)
		}
	}
	h := animation_make(d, proto_of(d, .Animation) or_return, js.object_value(f), id) or_return
	return js.object_value(h), animation_play(d, h)
}

@(private)
animation_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	effect := js.arg(args, 0)
	if _, is_effect := host_in(effect, .Motion_Effect); !is_effect {
		if !js.is_nullish(effect) {
			return js.UNDEFINED, js.throw_type(vm, "That is no KeyframeEffect")
		}
		effect = js.NULL
	}
	h := animation_make(of(vm), proto, effect, vm.names[.Empty]) or_return
	return js.object_value(h), true
}

@(private)
effect_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	need(vm, args, 1) or_return
	proto := proto_for_new(vm) or_return
	if from, is_effect := host_in(args[0], .Motion_Effect); is_effect && len(args) == 1 {
		h := record_on(d, proto, .Motion_Effect, &RECORD_CLASS, ..(^js.Array)(from.user_data).items[:F_LAST_COMPOSITE + 1]) or_return
		slot(h, F_OWNER)^ = js.NULL
		return js.object_value(h), true
	}
	need(vm, args, 2) or_return
	target := args[0]
	if id, is_node := node_in(d, target); is_node && doc(d).nodes[id].kind == .Element {
	} else if js.is_nullish(target) {
		target = js.NULL
	} else {
		return js.UNDEFINED, js.throw_type(vm, "That is no element")
	}
	h := effect_make(d, proto, target, args[1], js.arg(args, 2)) or_return
	return js.object_value(h), true
}

// https://www.w3.org/TR/web-animations-1/#playing-an-animation-section
@(private = "file")
animation_play :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	rate, end := f64_of(h, A_RATE), end_of(h)
	time, has := time_of(d, h)
	if rate >= 0 && (!has || time < 0 || time >= end) {
		time = 0
	} else if rate < 0 && (!has || time <= 0 || time > end) {
		if end - end != 0 {
			return throw_dom(d, .Invalid_State, "It has no end to begin from")
		}
		time = end
	}
	pending_over(d, h) or_return
	slot(h, A_START)^ = js.number_value(now(d) - (time / rate if rate != 0 else 0))
	slot(h, A_HOLD)^ = js.number_value(time) if rate == 0 else js.NULL
	return animation_update(d, h)
}

@(private = "file")
animation_seek :: proc "contextless" (d: ^Dom, h: ^js.Host, time: f64) -> bool {
	rate := f64_of(h, A_RATE)
	if slot(h, A_START)^ == js.NULL || rate == 0 {
		slot(h, A_HOLD)^ = js.number_value(time)
	} else {
		slot(h, A_START)^, slot(h, A_HOLD)^ = js.number_value(now(d) - time / rate), js.NULL
		if play_state(d, h) == .Finished {
			slot(h, A_HOLD)^ = js.number_value(time)
		}
	}
	return animation_update(d, h)
}

@(private)
Animation_Do :: enum i32 {Play, Pause, Finish, Cancel, Reverse, Commit, Persist, Rate}

@(private = "file")
animation_do :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: Animation_Do) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Motion) or_return
	if is_transition(h) {
		styles_flush(d)
	}
	rate, end := f64_of(h, A_RATE), end_of(h)
	time, has := time_of(d, h)
	switch what {
	case .Play: animation_play(d, h) or_return
	case .Pause:
		if !has {
			if rate < 0 && end - end != 0 {
				return js.UNDEFINED, throw_dom(d, .Invalid_State, "It has no end to begin from")
			}
			time = 0 if rate >= 0 else end
		}
		pending_over(d, h) or_return
		slot(h, A_HOLD)^, slot(h, A_START)^ = js.number_value(time), js.NULL
		animation_update(d, h) or_return
	case .Finish:
		if rate == 0 || rate > 0 && end - end != 0 {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "It never ends")
		}
		pending_over(d, h) or_return
		limit := end if rate > 0 else 0
		slot(h, A_HOLD)^, slot(h, A_START)^ = js.number_value(limit), js.number_value(now(d) - limit / rate)
		animation_update(d, h) or_return
	case .Cancel:
		animation_give_up(d, h) or_return
	case .Reverse:
		slot(h, A_RATE)^ = js.number_value(-rate)
		if has {
			slot(h, A_HOLD)^ = js.number_value(time)
		}
		if !animation_play(d, h) {
			slot(h, A_RATE)^ = js.number_value(rate)
			return
		}
	case .Rate:
		need(vm, args, 1) or_return
		animation_rate(d, h, args[0]) or_return
	case .Commit: // https://www.w3.org/TR/web-animations-1/#dom-animation-commitstyles
		f := effect_of(h)
		id, is_there := Id(0), false
		if f != nil {
			id, is_there = node_in(d, slot(f, F_TARGET)^)
		}
		if !is_there || slot(f, F_PSEUDO)^ != js.NULL {
			return js.UNDEFINED, throw_dom(d, .No_Modification_Allowed, "It has no element whose style could have that")
		}
		if bytes, is_seen := js.vm_bytes(slot(h, A_SHOWN)^); is_seen {
			before := js.keep(vm, attr_value(d, id, "style") or_return)
			all := js.as_string(js.keep(vm, text_value(vm, ";") or_return))
			if before != js.NULL {
				all = js.string_join(vm, js.as_string(before), all)
				(all != nil) or_return
				js.keep(vm, js.string_value(all))
			}
			all = js.string_join(vm, all, js.as_string(js.keep(vm, text_value(vm, string(bytes)) or_return)))
			(all != nil) or_return
			style_from(d, {id = id}, js.keep(vm, js.string_value(all))) or_return
		}
	case .Persist:
	}
	return js.UNDEFINED, true
}

// https://www.w3.org/TR/web-animations-1/#canceling-an-animation-section
@(private)
animation_give_up :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm := &d.vm
	time, has := time_of(d, h)
	if !has {
		return true
	}
	if is_transition(h) {
		transition_give_up(d, h, time) or_return
	}
	is_waiting := [2]bool{slot(h, A_PENDING)^ == js.TRUE, slot(h, A_TOLD)^ != js.TRUE}
	for at, i in ([2]int{A_READY, A_FINISHED}) {
		if !is_waiting[i] {
			continue
		}
		p := promise_in(slot(h, at)^)
		error := js.keep(vm, error_make(d, .Abort, "The animation was cancelled") or_return)
		p.is_handled = true // it is no mistake of the page
		js.promise_reject(vm, p, error) or_return
		next := js.promise_pending(vm)
		(next != nil) or_return
		slot(h, at)^ = js.object_value(next)
		if at == A_READY {
			slot(h, A_PENDING)^ = js.FALSE
			js.promise_resolve(vm, next, js.object_value(h)) or_return
		}
	}
	slot(h, A_HOLD)^, slot(h, A_START)^ = js.NULL, js.NULL
	_ = later(d, animation_told, js.object_value(h), js.FALSE) or_return
	return animation_update(d, h)
}

// It does not wait for its first frame any more.
@(private)
pending_over :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	if slot(h, A_PENDING)^ != js.TRUE {
		return true
	}
	slot(h, A_PENDING)^ = js.FALSE
	return js.promise_resolve(&d.vm, promise_in(slot(h, A_READY)^), js.object_value(h))
}

@(private = "file")
animation_rate :: proc "contextless" (d: ^Dom, h: ^js.Host, v: Value) -> bool {
	rate := finite_in(&d.vm, v) or_return
	time, has := time_of(d, h)
	slot(h, A_RATE)^ = js.number_value(rate)
	return animation_seek(d, h, time) if has else true
}

@(private)
animation_play_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Play)}
@(private)
animation_pause :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Pause)}
@(private)
animation_finish :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Finish)}
@(private)
animation_cancel :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Cancel)}
@(private)
animation_reverse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Reverse)}
@(private)
animation_commit :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Commit)}
@(private)
animation_persist :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Persist)}
@(private)
animation_update_rate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {return animation_do(vm, this, args, .Rate)}

@(private)
Animation_Get :: enum i32 {Id, Effect, Timeline, Start, Time, Rate, State, Pending, Replace, Ready, Finished}

@(private)
animation_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Animation_Get(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Motion) or_return
	switch what {
	case .Id:       return slot(h, A_ID)^, true
	case .Effect:   return slot(h, A_EFFECT)^, true
	case .Timeline: return timeline_of(d)
	case .Start:    return slot(h, A_START)^, true
	case .Time:
		time, has := time_of(d, h)
		return js.number_value(time) if has else js.NULL, true
	case .Rate:     return slot(h, A_RATE)^, true
	case .State:    return text_value(vm, PLAY_NAMES[play_state(d, h)])
	case .Pending:  return slot(h, A_PENDING)^, true
	case .Replace:  return text_value(vm, "active")
	case .Ready:    return slot(h, A_READY)^, true
	case .Finished: return slot(h, A_FINISHED)^, true
	}
	return js.UNDEFINED, true
}

@(private)
animation_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Animation_Get(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Motion) or_return
	if is_transition(h) {
		styles_flush(d)
	}
	v := js.arg(args, 0)
	#partial switch what {
	case .Id: slot(h, A_ID)^ = js.string_value(js.to_string(vm, v) or_return)
	case .Rate: animation_rate(d, h, v) or_return
	case .Time:
		time, has := time_of(d, h)
		if js.is_nullish(v) {
			return js.UNDEFINED, !has || js.throw_type(vm, "A time cannot be taken away")
		}
		time = finite_in(vm, v) or_return
		animation_seek(d, h, time) or_return
	case .Start:
		time, has := time_of(d, h)
		pending_over(d, h) or_return
		if js.is_nullish(v) {
			slot(h, A_START)^, slot(h, A_HOLD)^ = js.NULL, js.number_value(time) if has else js.NULL
		} else {
			slot(h, A_START)^, slot(h, A_HOLD)^ = js.number_value(finite_in(vm, v) or_return), js.NULL
		}
		animation_update(d, h) or_return
	case .Effect:
		f, is_effect := host_in(v, .Motion_Effect)
		if !is_effect && !js.is_nullish(v) {
			return js.UNDEFINED, js.throw_type(vm, "That is no KeyframeEffect")
		}
		if v == slot(h, A_EFFECT)^ {
			return js.UNDEFINED, true
		}
		if old := effect_of(h); old != nil {
			slot(old, F_OWNER)^ = js.NULL
			was_seen := slot(h, A_SHOWN)^ != js.UNDEFINED || slot(h, A_PART)^ != js.UNDEFINED
			slot(h, A_EFFECT)^, slot(h, A_SHOWN)^, slot(h, A_PART)^ = js.NULL, js.UNDEFINED, js.UNDEFINED
			if was_seen {
				looks_again(d, old)
			}
		}
		if is_effect {
			if other, had := host_in(slot(f, F_OWNER)^, .Motion); had {
				was_seen := slot(other, A_SHOWN)^ != js.UNDEFINED || slot(other, A_PART)^ != js.UNDEFINED
				slot(other, A_EFFECT)^, slot(other, A_SHOWN)^, slot(other, A_PART)^ = js.NULL, js.UNDEFINED, js.UNDEFINED
				if was_seen {
					looks_again(d, f)
				}
				animation_update(d, other) or_return
			}
			slot(f, F_OWNER)^, slot(h, A_EFFECT)^ = js.object_value(h), v
		}
		animation_update(d, h) or_return
	}
	return js.UNDEFINED, true
}

// -- A KeyframeEffect --

@(private)
effect_get_timing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, f := this_record(vm, this, .Motion_Effect) or_return
	o := effect_timing(vm, f) or_return
	return js.object_value(o), true
}

@(private = "file")
effect_timing :: proc "contextless" (vm: ^VM, f: ^js.Host) -> (o: ^js.Object, ok: bool) {
	o = js.plain_new(vm)
	(o != nil) or_return
	js.keep(vm, js.object_value(o))
	for name, i in ([?]string{"delay", "endDelay", "duration", "iterationStart", "iterations", "direction", "fill", "easing"}) {
		at := F_DELAY + i
		v := slot(f, at)^
		switch at {
		case F_DURATION:  v = text_value(vm, "auto") or_return if js.as_number(v) < 0 else v
		case F_DIRECTION: v = text_value(vm, DIRECTION_NAMES[js.as_int(v)]) or_return
		case F_FILL:      v = text_value(vm, FILL_NAMES[js.as_int(v)]) or_return
		}
		js.keep(vm, v)
		js.define(vm, o, js.key_of(vm, name) or_return, v) or_return
	}
	return o, true
}

@(private)
effect_get_computed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, f := this_record(vm, this, .Motion_Effect) or_return
	o := effect_timing(vm, f) or_return
	time, progress, round := js.NULL, js.NULL, js.NULL
	active := active_of(f)
	if h, has := host_in(slot(f, F_OWNER)^, .Motion); has {
		if at, is_set := time_of(d, h); is_set {
			time = js.number_value(at)
			if how_far, which, is_there := progress_at(f, at, f64_of(h, A_RATE) < 0); is_there {
				progress, round = js.number_value(eased_of(d, f, how_far, which, at)), js.number_value(which)
			}
		}
	}
	end := max(0, f64_of(f, F_DELAY) + active + f64_of(f, F_END_DELAY))
	for name, i in ([?]string{"duration", "fill", "endTime", "activeDuration", "localTime", "progress", "currentIteration"}) {
		v: Value
		switch i {
		case 0: v = js.number_value(max(f64_of(f, F_DURATION), 0))
		case 1: v = js.keep(vm, text_value(vm, FILL_NAMES[max(int_of(f, F_FILL), 1)]) or_return)
		case 2: v = js.number_value(end)
		case 3: v = js.number_value(active)
		case 4: v = time
		case 5: v = progress
		case 6: v = round
		}
		js.define(vm, o, js.key_of(vm, name) or_return, v) or_return
	}
	return js.object_value(o), true
}

@(private = "file")
effect_changed :: proc "contextless" (d: ^Dom, f: ^js.Host) -> bool {
	h, has := host_in(slot(f, F_OWNER)^, .Motion)
	return !has || animation_update(d, h)
}

@(private)
effect_update_timing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, f := this_record(vm, this, .Motion_Effect) or_return
	timing_take(vm, f, js.arg(args, 0)) or_return
	return js.UNDEFINED, effect_changed(d, f)
}

@(private)
effect_get_frames :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, f := this_record(vm, this, .Motion_Effect) or_return
	list := [1]Value{slot(f, F_FRAMES)^}
	return js.structured_clone(vm, js.UNDEFINED, list[:])
}

@(private)
effect_set_frames :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, f := this_record(vm, this, .Motion_Effect) or_return
	need(vm, args, 1) or_return
	frames_set(d, f, args[0]) or_return
	return js.UNDEFINED, effect_changed(d, f)
}

@(private)
effect_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	at := int(js.as_int(vm.callee.data[0]))
	_, f := this_record(vm, this, .Motion_Effect) or_return
	if at == F_COMPOSITE {
		return text_value(vm, COMPOSITE_NAMES[int_of(f, at)])
	}
	return slot(f, at)^, true
}

@(private)
effect_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	at := int(js.as_int(vm.callee.data[0]))
	d, f := this_record(vm, this, .Motion_Effect) or_return
	v := js.arg(args, 0)
	h, has := host_in(slot(f, F_OWNER)^, .Motion)
	if has && (slot(h, A_SHOWN)^ != js.UNDEFINED || slot(h, A_PART)^ != js.UNDEFINED) { // the element that it was for
		slot(h, A_SHOWN)^, slot(h, A_PART)^ = js.UNDEFINED, js.UNDEFINED
		looks_again(d, f)
	}
	switch at {
	case F_TARGET:
		if id, is_node := node_in(d, v); is_node && doc(d).nodes[id].kind == .Element {
			slot(f, at)^ = v
		} else if js.is_nullish(v) {
			slot(f, at)^ = js.NULL
		} else {
			return js.UNDEFINED, js.throw_type(vm, "That is no element")
		}
	case F_PSEUDO: slot(f, at)^ = js.NULL if js.is_nullish(v) else js.string_value(js.to_string(vm, v) or_return)
	case F_COMPOSITE: slot(f, at)^ = js.int_value(name_in(vm, v, COMPOSITE_NAMES[:], 0) or_return)
	}
	return js.UNDEFINED, effect_changed(d, f)
}

// -- All of them --

@(private)
timeline_of :: proc "contextless" (d: ^Dom) -> (result: Value, ok: bool) {
	if h := kin_find(d, d.names, KIN_TIMELINE); h != nil {
		return js.object_value(h), true
	}
	h := record_new(d, .Document_Timeline, .Timeline, &RECORD_CLASS) or_return
	kin_note(d, d.names, KIN_TIMELINE, h)
	return js.object_value(h), true
}

@(private)
document_get_timeline :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_node(vm, this) or_return
	return timeline_of(d)
}

@(private)
timeline_time :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .Timeline) or_return
	return js.number_value(now(d)), true
}

// Those that @keyframes of a sheet make are not told, as they are over at once.
@(private)
node_get_animations :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_node(vm, this) or_return
	styles_flush(d)
	of_document := doc(d).nodes[id].kind != .Element
	below := of_document
	if options := js.arg(args, 0); !below && js.is_object(options) {
		below = js.to_boolean(option_get(vm, options, "subtree") or_return)
	}
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	if d.animations == nil {
		return js.object_value(list), true
	}
	for v in d.animations.items[:d.animations.count] {
		h, _ := js.as_host(v)
		target := node_in(d, slot(effect_of(h), F_TARGET)^) or_continue
		if !below && is_transition(h) && int_of(h, A_PSEUDO) != 0 {
			continue
		}
		at := target
		for below && at != id && at != 0 {
			at = html.flat_parent(doc(d), at)
		}
		if at == id {
			js.array_push(vm, list, v) or_return
		}
	}
	motions_sort(d, list)
	return js.object_value(list), true
}