#+vet !unused-procedures
package dom

import "lib:net/url"
import "lib:strings"
import "lib:web/html"
import "lib:web/js"

/*
The text tracks of an <audio> or <video>: those of its <track> elements, whose files vtt.odin reads, and those that a script adds.
https://html.spec.whatwg.org/multipage/media.html#timed-text-tracks

Left out: cues are not shown, and nobody is told when one begins or ends (`enter`, `exit`, `cuechange`), regions, tracks in the
file of a video, and a <track> in a player that came through `innerHTML` and is not in the page loads once a script asks for `textTracks`.
*/

// Of the record of a TextTrack. What a <track> has as attributes is not in here.
@(private = "file")
TRACK_ELEMENT, TRACK_KIND, TRACK_LABEL, TRACK_LANGUAGE, TRACK_MODE, TRACK_CUES, TRACK_ACTIVE, TRACK_OWNER :: 0, 1, 2, 3, 4, 5, 6, 7
@(private = "file")
TRACK_STATE, TRACK_STEP, TRACK_ADDRESS, TRACK_BLOB, TRACK_TURN :: 8, 9, 10, 11, 12 // the address is "" if there is none that can be used

// Of both kinds of lists
@(private = "file")
LIST_ITEMS :: 0
// Of a TextTrackList: the player, whether `change` is on its way, and whether some were chosen for the user, or are about to be
@(private = "file")
LIST_PLAYER, LIST_CHANGES, LIST_CHOSEN, LIST_CHOOSES :: 1, 2, 3, 4

@(private = "file")
Mode :: enum i32 {
	Disabled,
	Hidden,
	Showing,
}

@(private = "file", rodata)
MODES := [Mode]string{.Disabled = "disabled", .Hidden = "hidden", .Showing = "showing"}

// https://html.spec.whatwg.org/multipage/media.html#text-track-readiness-state
@(private = "file")
STATE_NONE, STATE_LOADING, STATE_LOADED, STATE_ERROR :: 0, 1, 2, 3

// How far a <track> is with its file. https://html.spec.whatwg.org/multipage/media.html#start-the-track-processing-model
@(private = "file")
Step :: enum i32 {
	Idle,
	Queued, // it begins once the script is over
	Loading,
	Settled, // until it has another address
	Aborting, // it got another address in between, and has to hear of that first
}

@(private = "file", rodata)
KIND_NAMES := [?]string{"subtitles", "captions", "descriptions", "chapters", "metadata"}

@(private = "file")
ITEMS_CLASS := js.Host_Class{find = items_find, keys = items_keys, trace = record_trace, items = items_all, is_fixed = true}

@(private = "file")
mode_of :: #force_inline proc "contextless" (t: ^js.Host) -> Mode {
	return Mode(js.as_int(slot(t, TRACK_MODE)^))
}

@(private = "file")
step_of :: #force_inline proc "contextless" (t: ^js.Host) -> Step {
	return Step(js.as_int(slot(t, TRACK_STEP)^))
}

@(private = "file")
step_set :: #force_inline proc "contextless" (t: ^js.Host, step: Step) {
	slot(t, TRACK_STEP)^ = js.int_value(i32(step))
}

@(private = "file")
is_track :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	n := &doc(d).nodes[id]
	return n.kind == .Element && n.tag == .Track && n.space == .None
}

// -- Lists --

@(private = "file")
items_all :: proc "contextless" (h: ^js.Host) -> ^js.Array {
	return (^js.Array)(js.as_object(slot(h, LIST_ITEMS)^))
}

@(private = "file")
items_in :: proc "contextless" (v: Value) -> []Value {
	h, _ := js.as_host(v)
	list := items_all(h)
	return list.items[:list.count]
}

@(private = "file")
items_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	if all := items_in(js.object_value(h)); js.is_int(key) && js.as_int(key) >= 0 && int(js.as_int(key)) < len(all) {
		return all[js.as_int(key)], {.Enumerable, .Configurable}, true, true
	}
	return js.UNDEFINED, {}, false, true
}

@(private = "file")
items_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	for i in 0 ..< len(items_in(js.object_value(h))) {
		js.array_push(vm, list, js.count_value(i)) or_return
	}
	return true
}

@(private)
tracks_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Track_List) or_return
	return js.count_value(len(items_in(js.object_value(h)))), true
}

@(private)
cues_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Cue_List) or_return
	return js.count_value(len(items_in(js.object_value(h)))), true
}

@(private)
tracks_by_id :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d, h := this_record(vm, this, .Track_List) or_return
	wanted := js.string_utf8(vm, arg_string(vm, args, 0) or_return) or_return
	for v in items_in(js.object_value(h)) {
		t := js.as_host(v) or_return
		name := ""
		if id, has := node_in(d, slot(t, TRACK_ELEMENT)^); has {
			name, _ = attr_of(d, id, "id")
		}
		js.burn(vm, 1) or_return
		if name == wanted {
			return v, true
		}
	}
	return js.NULL, true
}

@(private)
cues_by_id :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, h := this_record(vm, this, .Cue_List) or_return
	wanted := arg_string(vm, args, 0) or_return
	if wanted.length == 0 {
		return js.NULL, true
	}
	for v in items_in(js.object_value(h)) {
		cue := js.as_host(v) or_return
		js.burn(vm, 1) or_return
		if js.string_equal(vm, js.as_string(slot(cue, CUE_ID)^), wanted) {
			return v, true
		}
	}
	return js.NULL, true
}

// -- What belongs to an element --

// What an element holds under a name that no script sees: a <track> its TextTrack, and a player its TextTrackList
@(private = "file")
held_by :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Host {
	h := d.wrappers[id]
	if h == nil || d.tracked == js.UNDEFINED {
		return nil
	}
	held, _ := js.as_host(js.hidden_get(h, d.tracked))
	return held
}

@(private = "file")
hold :: proc "contextless" (d: ^Dom, element: Value, held: ^js.Host) -> bool {
	if d.tracked == js.UNDEFINED {
		d.tracked = js.hidden_name(&d.vm) or_return
	}
	return js.hidden_set(&d.vm, js.as_host(element) or_return, d.tracked, js.object_value(held))
}

@(private = "file")
list_make :: proc "contextless" (d: ^Dom, which: Interface, what: What, rest: ..Value) -> (h: ^js.Host, ok: bool) {
	items := js.array_new(&d.vm)
	(items != nil) or_return
	js.keep(&d.vm, js.object_value(items))
	values: [5]Value
	values[LIST_ITEMS] = js.object_value(items)
	count := 1 + copy(values[1:], rest)
	h = record_new(d, which, what, &ITEMS_CLASS, ..values[:count]) or_return
	js.keep(&d.vm, js.object_value(h))
	return h, true
}

@(private = "file")
track_make :: proc "contextless" (d: ^Dom, element, kind, label, language: Value, mode: Mode, state: i32) -> (t: ^js.Host, ok: bool) {
	cues := list_make(d, .Cue_List, .Cue_List) or_return
	active := list_make(d, .Cue_List, .Cue_List) or_return
	t = record_new(d, .Text_Track, .Text_Track, &RECORD_CLASS, element, kind, label, language, js.int_value(i32(mode)), js.object_value(cues),
		js.object_value(active), js.NULL, js.int_value(state), js.int_value(i32(Step.Idle)), d.vm.names[.Empty], js.UNDEFINED, js.int_value(0)) or_return
	js.keep(&d.vm, js.object_value(t))
	return t, true
}

// That of a <track>, which has one from the beginning: a script can only tell once it asks for it
@(private = "file")
track_of :: proc "contextless" (d: ^Dom, id: Id) -> (t: ^js.Host, ok: bool) {
	if t = held_by(d, id); t != nil {
		js.keep(&d.vm, js.object_value(t))
		return t, true
	}
	element := js.keep(&d.vm, wrap(d, id) or_return)
	t = track_make(d, element, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, .Disabled, STATE_NONE) or_return
	hold(d, element, t) or_return
	return t, address_take(d, id, t)
}

// Notes where its file is, and the Blob that stands for that now, as its address can be given up before it is loaded.
// https://html.spec.whatwg.org/multipage/media.html#track-url
@(private = "file")
address_take :: proc "contextless" (d: ^Dom, id: Id, t: ^js.Host) -> bool {
	vm := &d.vm
	slot(t, TRACK_ADDRESS)^, slot(t, TRACK_BLOB)^ = vm.names[.Empty], js.UNDEFINED
	src, _ := attr_of(d, id, "src")
	buffer: [url.BYTES_MOST]u8
	if url.is_data(strings.trim_controls(src)) { // which can be longer than any address that we go to
		slot(t, TRACK_ADDRESS)^ = text_value(vm, strings.trim_controls(src)) or_return
		return true
	}
	if src == "" {
		return true
	}
	address, fine := address_in(d, buffer[:], id, src)
	if !fine {
		return true
	}
	slot(t, TRACK_ADDRESS)^ = text_value(vm, address) or_return
	if strings.starts_fold(address, "blob:") {
		if blob := blob_at(d, js.as_string(slot(t, TRACK_ADDRESS)^)); blob != nil {
			slot(t, TRACK_BLOB)^ = js.object_value(blob)
		}
	}
	return true
}

@(private = "file")
tracks_of :: proc "contextless" (d: ^Dom, id: Id) -> (list: ^js.Host, ok: bool) {
	if list = held_by(d, id); list != nil {
		js.keep(&d.vm, js.object_value(list))
		return list, true
	}
	player := js.keep(&d.vm, wrap(d, id) or_return)
	list = list_make(d, .Text_Track_List, .Track_List, player, js.FALSE, js.FALSE, js.FALSE) or_return
	return list, hold(d, player, list)
}

/*
Brings the list of a player up to date: first the tracks of its <track> children as they stand there, then those that a script added.
https://html.spec.whatwg.org/multipage/media.html#list-of-text-tracks
*/
@(private = "file")
tracks_sync :: proc "contextless" (d: ^Dom, id: Id) -> (list: ^js.Host, ok: bool) {
	vm := &d.vm
	list = tracks_of(d, id) or_return
	self := js.object_value(list)
	now_ := js.array_new(vm)
	(now_ != nil) or_return
	js.keep(vm, js.object_value(now_))
	for at := doc(d).nodes[id].first; at != 0; at = doc(d).nodes[at].next {
		js.burn(vm, 1) or_return
		if is_track(d, at) {
			t := track_of(d, at) or_return
			js.array_push(vm, now_, js.object_value(t)) or_return
		}
	}
	before := items_in(self)
	for v in before {
		if t, _ := js.as_host(v); slot(t, TRACK_ELEMENT)^ == js.NULL {
			js.array_push(vm, now_, v) or_return
		}
	}
	is_same := len(before) == int(now_.count)
	for i := 0; i < len(before) && is_same; i += 1 {
		is_same = before[i] == now_.items[i]
	}
	if is_same {
		return list, true
	}
	js.keep(vm, slot(list, LIST_ITEMS)^)
	slot(list, LIST_ITEMS)^ = js.object_value(now_)
	for v in before {
		t, _ := js.as_host(v)
		if at, is_element := node_in(d, slot(t, TRACK_ELEMENT)^); is_element && doc(d).nodes[at].parent != id && slot(t, TRACK_OWNER)^ == self {
			slot(t, TRACK_OWNER)^ = js.NULL
			track_tell(d, list, "removetrack", v) or_return
		}
	}
	is_new := false
	for v in now_.items[:now_.count] {
		t, _ := js.as_host(v)
		if slot(t, TRACK_OWNER)^ != self {
			slot(t, TRACK_OWNER)^, is_new = self, true
			track_tell(d, list, "addtrack", v) or_return
			track_start(d, t) or_return
		}
	}
	return list, !is_new || choose_later(d, id, list)
}

// Tells a list that it has got or lost a track, once the script is over.
@(private = "file")
track_tell :: proc "contextless" (d: ^Dom, list: ^js.Host, type: string, track: Value) -> bool {
	name := js.keep(&d.vm, text_value(&d.vm, type) or_return)
	_ = later(d, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		h, _ := js.as_host(args[0])
		e := event_make(d, .Track_Event, args[1], {.Ready, .Trusted}) or_return
		field_put(e, .Track_Event, "track", args[2])
		_ = dispatch(d, h, e) or_return
		return js.UNDEFINED, true
	}, js.object_value(list), name, track) or_return
	return true
}

// -- Where the tree changes --

// Nothing that goes wrong here is the fault of whoever changed the tree.
@(private = "file")
tracks_look :: proc "contextless" (d: ^Dom, player: Id) {
	player_change(d, player, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		_, ok := tracks_sync(d, (^Id)(data)^)
		return ok
	})
}

// A node is in the tree now: a <track>, or a player with some in it.
@(private)
track_came :: proc "contextless" (d: ^Dom, id: Id) {
	up := doc(d).nodes[id].parent
	if is_track(d, id) && up != 0 && is_player(d, up) {
		if t := held_by(d, id); t == nil || slot(t, TRACK_OWNER)^ == js.NULL {
			tracks_look(d, up)
		}
	} else if is_player(d, id) {
		for at := doc(d).nodes[id].first; at != 0; at = doc(d).nodes[at].next {
			spend(d, 1)
			if is_track(d, at) {
				track_came(d, at)
				return // with all others
			}
		}
	}
}

// The same for all that is within a node
@(private)
tracks_placed :: proc "contextless" (d: ^Dom, top: Id) {
	for at := top; at != 0; at = html.following(doc(d), at, top) {
		spend(d, 1)
		track_came(d, at)
	}
}

// A node has just left a player.
@(private)
track_left :: proc "contextless" (d: ^Dom, id, up: Id) {
	if d.tracked != js.UNDEFINED && is_track(d, id) && held_by(d, id) != nil && is_player(d, up) {
		tracks_look(d, up)
	}
}

// The attribute `src` of a <track> was `before`. https://html.spec.whatwg.org/multipage/media.html#sourcing-out-of-band-text-tracks
@(private)
track_note :: proc "contextless" (d: ^Dom, id: Id, before: string) {
	if src, _ := attr_of(d, id, "src"); src == before || !is_track(d, id) {
		return
	}
	player_change(d, id, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		id := (^Id)(data)^
		t := track_of(d, id) or_return
		address_take(d, id, t) or_return
		cues := items_in(slot(t, TRACK_CUES)^)
		for v in cues {
			cue, _ := js.as_host(v)
			slot(cue, CUE_TRACK)^ = js.NULL
		}
		spend(d, len(cues))
		items_drop_all(slot(t, TRACK_CUES)^)
		items_drop_all(slot(t, TRACK_ACTIVE)^)
		#partial switch step_of(t) {
		case .Settled: step_set(t, .Idle)
		case .Loading:
			step_set(t, .Aborting)
			return settle_later(d, t, js.NULL)
		}
		return track_start(d, t)
	})
}

@(private = "file")
items_drop_all :: proc "contextless" (v: Value) {
	h, _ := js.as_host(v)
	list := items_all(h)
	list.count, list.length = 0, 0
}

// -- Which are on -- https://html.spec.whatwg.org/multipage/media.html#honor-user-preferences-for-automatic-text-track-selection

// Whether the parser may still put something into an element
@(private = "file")
is_being_read :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	for i := 0; d.view != nil && d.is_loading; i += 1 {
		at := html.held(&d.view.parser, i) or_break
		spend(d, 1)
		if at == id {
			return true
		}
	}
	return false
}

// Has the tracks of a player chosen once the script is over or, if the parser is still in it, once that has left it.
@(private = "file")
choose_later :: proc "contextless" (d: ^Dom, id: Id, list: ^js.Host) -> bool {
	if slot(list, LIST_CHOSEN)^ == js.TRUE || slot(list, LIST_CHOOSES)^ == js.TRUE {
		return true
	}
	if is_being_read(d, id) {
		ref := html.ref_of(doc(d), id)
		for &one in d.track_players {
			if one == ref || one == {} {
				one = ref
				return true
			}
		}
	}
	slot(list, LIST_CHOOSES)^ = js.TRUE
	_ = later(d, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		list, _ := js.as_host(args[0])
		slot(list, LIST_CHOOSES)^ = js.FALSE
		return js.UNDEFINED, tracks_choose(of(vm), list)
	}, js.object_value(list)) or_return
	return true
}

// The parser has read something more, or is over. What it has left by now can choose.
@(private)
tracks_read :: proc "contextless" (d: ^Dom) {
	if d.track_players == {} {
		return
	}
	as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		kept := 0
		players := d.track_players
		d.track_players = {}
		for ref in players {
			id := html.find(doc(d), ref) if ref != {} else 0
			if id == 0 {
				continue
			}
			if is_being_read(d, id) {
				d.track_players[kept] = ref
				kept += 1
			} else {
				tracks_choose(d, tracks_sync(d, id) or_return) or_return
			}
		}
		return true
	}, nil)
	error_forget(&d.vm)
}

@(private = "file")
tracks_choose :: proc "contextless" (d: ^Dom, list: ^js.Host) -> bool {
	all := items_all(list)
	if slot(list, LIST_CHOSEN)^ == js.TRUE || all.count == 0 {
		return true
	}
	slot(list, LIST_CHOSEN)^ = js.TRUE
	js.keep(&d.vm, js.object_value(all))
	// Of the first two kinds together and of the third, one is shown if none is yet
	first: [2]^js.Host
	shows: [2]bool
	for v in all.items[:all.count] {
		t, _ := js.as_host(v)
		kind, mode := kind_of(d, t), mode_of(t)
		spend(d, 1)
		id, has := node_in(d, slot(t, TRACK_ELEMENT)^)
		is_wanted := has && mode == .Disabled && has_attr(d, id, "default")
		if kind > 2 {
			if is_wanted {
				mode_set(d, t, .Hidden) or_return
			}
			continue
		}
		group := 1 if kind == 2 else 0
		shows[group] ||= mode == .Showing
		if is_wanted && first[group] == nil {
			first[group] = t
		}
	}
	for t, i in first {
		if t != nil && !shows[i] {
			mode_set(d, t, .Showing) or_return
		}
	}
	return true
}

@(private = "file")
mode_set :: proc "contextless" (d: ^Dom, t: ^js.Host, mode: Mode) -> bool {
	if mode_of(t) == mode {
		return true
	}
	slot(t, TRACK_MODE)^ = js.int_value(i32(mode))
	if list, _ := js.as_host(slot(t, TRACK_OWNER)^); list != nil && slot(list, LIST_CHANGES)^ != js.TRUE {
		slot(list, LIST_CHANGES)^ = js.TRUE
		_ = later(d, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
			list, _ := js.as_host(args[0])
			slot(list, LIST_CHANGES)^ = js.FALSE
			return js.UNDEFINED, event_give(of(vm), list, .Event, "change", {.Ready, .Trusted})
		}, js.object_value(list)) or_return
	}
	return track_start(d, t)
}

// -- Loading -- https://html.spec.whatwg.org/multipage/media.html#start-the-track-processing-model

// Has a <track> ask for its file, if it is on, in a player, and did not do so yet.
@(private = "file")
track_start :: proc "contextless" (d: ^Dom, t: ^js.Host) -> bool {
	id, has := node_in(d, slot(t, TRACK_ELEMENT)^)
	if !has || mode_of(t) == .Disabled || slot(t, TRACK_OWNER)^ == js.NULL || step_of(t) != .Idle || scope_of(d, id) == nil {
		return true
	}
	step_set(t, .Queued)
	d.players_due = true
	f := native_make(d, track_begin) or_return
	return js.vm_queue_microtask(&d.vm, f, js.object_value(t))
}

@(private = "file")
track_begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	t := js.as_host(args[0]) or_return
	id := node_in(d, slot(t, TRACK_ELEMENT)^) or_return
	step_set(t, .Loading)
	slot(t, TRACK_STATE)^ = js.int_value(STATE_LOADING)
	address := js.string_utf8(vm, js.as_string(slot(t, TRACK_ADDRESS)^)) or_return
	blob := slot(t, TRACK_BLOB)^
	is_ours := blob != js.UNDEFINED || url.is_data(address)
	switch {
	case is_ours && (!is_allowed(d, .Media, id, address) || d.hooks.allows == nil && has_policy(d, owner_of(d, id))):
	case blob != js.UNDEFINED:
		bytes := part_bytes(vm, blob) or_return
		return js.UNDEFINED, track_take(d, t, string(bytes))
	case is_ours:
		data := url.data_open(address) or_break
		spend(d, len(address) / 16)
		b := js.vm_new_buffer(vm, len(data.rest) + 3) or_return
		js.keep(vm, js.object_value(b))
		count := url.data_next(&data, b.bytes[:b.length]) or_break
		return js.UNDEFINED, track_take(d, t, string(b.bytes[:count]))
	case d.hooks.fetch != nil && (strings.starts_fold(address, "http://") || strings.starts_fold(address, "https://")):
		if d.tracks_loading == nil {
			list := js.array_new(vm)
			(list != nil) or_return
			d.tracks_loading = list
		}
		list_forget(d.tracks_loading, t)
		js.array_push(vm, d.tracks_loading, js.object_value(t)) or_return
		d.hooks.fetch(d.hooks.user_ptr, html.ref_of(doc(d), id))
		return js.UNDEFINED, true
	}
	return js.UNDEFINED, settle_later(d, t, js.NULL)
}

// What `Hooks.fetch` was asked for has come, or did not. False if that was not for a <track>.
@(private)
track_answered :: proc "contextless" (d: ^Dom, id: Id, text: string, is_there: bool) -> bool {
	if !is_track(d, id) {
		return false
	}
	Came :: struct {
		id:       Id,
		text:     string,
		is_there: bool,
	}
	came := Came{id, text, is_there}
	if d.ended == .None && !as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		came := (^Came)(data)
		t := held_by(d, came.id)
		if t == nil {
			return true
		}
		js.keep(&d.vm, js.object_value(t))
		if d.tracks_loading != nil {
			list_forget(d.tracks_loading, t)
		}
		if step_of(t) != .Loading { // it has another address by now
			return true
		}
		return track_take(d, t, came.text) if came.is_there else settle_later(d, t, js.NULL)
	}, &came) {
		error_forget(&d.vm)
	}
	jobs_run(d)
	return true
}

@(private = "file")
track_take :: proc "contextless" (d: ^Dom, t: ^js.Host, text: string) -> bool {
	cues, is_fine := vtt_read(d, text) or_return
	return settle_later(d, t, js.object_value(cues) if is_fine else js.NULL)
}

// Ends the load with these cues, or NULL if there is no file that can be read, once the script is over. Only the last one of them counts.
@(private = "file")
settle_later :: proc "contextless" (d: ^Dom, t: ^js.Host, cues: Value) -> bool {
	js.keep(&d.vm, cues)
	turn := js.int_value((js.as_int(slot(t, TRACK_TURN)^) + 1) & 0x3FFF_FFFF)
	slot(t, TRACK_TURN)^ = turn
	_ = later(d, track_settle, js.object_value(t), turn, cues) or_return
	return true
}

@(private = "file")
track_settle :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	t := js.as_host(args[0]) or_return
	if slot(t, TRACK_TURN)^ != args[1] {
		return js.UNDEFINED, true
	}
	is_stale := step_of(t) == .Aborting
	step_set(t, .Idle if is_stale else .Settled)
	is_fine := args[2] != js.NULL
	slot(t, TRACK_STATE)^ = js.int_value(STATE_LOADED if is_fine else STATE_ERROR)
	if is_fine {
		list := (^js.Array)(js.as_object(args[2]))
		for v in list.items[:list.count] {
			cue_join(d, t, js.as_host(v) or_return) or_return
		}
	}
	element := js.as_host(slot(t, TRACK_ELEMENT)^) or_return
	event_give(d, element, .Event, "load" if is_fine else "error", {.Ready, .Trusted}) or_return
	return js.UNDEFINED, !is_stale || track_start(d, t)
}

// -- What a script calls --

@(private)
Track_Get :: enum i32 {
	Kind, Label, Language, Id, Dispatch, Mode, Cues, Active,
}

// Which of KIND_NAMES it has
@(private = "file")
kind_of :: proc "contextless" (d: ^Dom, t: ^js.Host) -> int {
	id, is_element := node_in(d, slot(t, TRACK_ELEMENT)^)
	if !is_element {
		return int(js.as_int(slot(t, TRACK_KIND)^))
	}
	text, has := attr_of(d, id, "kind")
	if !has {
		return 0
	}
	for name, i in KIND_NAMES {
		if html.same(text, name) {
			return i
		}
	}
	return len(KIND_NAMES) - 1
}

@(private)
track_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Track_Get(js.as_int(vm.callee.data[0]))
	d, t := this_record(vm, this, .Text_Track) or_return
	id, is_element := node_in(d, slot(t, TRACK_ELEMENT)^)
	text := ""
	switch what {
	case .Kind: text = KIND_NAMES[kind_of(d, t)]
	case .Label:
		if !is_element {
			return slot(t, TRACK_LABEL)^, true
		}
		text, _ = attr_of(d, id, "label")
	case .Language:
		if !is_element {
			return slot(t, TRACK_LANGUAGE)^, true
		}
		text, _ = attr_of(d, id, "srclang")
	case .Id:
		if is_element {
			text, _ = attr_of(d, id, "id")
		}
	case .Dispatch:
	case .Mode: text = MODES[mode_of(t)]
	case .Cues: return slot(t, TRACK_CUES)^ if mode_of(t) != .Disabled else js.NULL, true
	case .Active:
		if mode_of(t) == .Disabled {
			return js.NULL, true
		}
		return slot(t, TRACK_ACTIVE)^, active_find(d, t)
	}
	return text_value(vm, text)
}

// Finds the cues for where the player is, which are none before it was played. (Limit: a list that a script holds is only brought up
// to date when it asks for `activeCues` again.) https://html.spec.whatwg.org/multipage/media.html#text-track-list-of-active-cues
@(private = "file")
active_find :: proc "contextless" (d: ^Dom, t: ^js.Host) -> bool {
	items_drop_all(slot(t, TRACK_ACTIVE)^)
	list, _ := js.as_host(slot(t, TRACK_OWNER)^)
	if list == nil {
		return true
	}
	id, _ := node_in(d, slot(list, LIST_PLAYER)^)
	p := player_find(d, id) if id != 0 else nil
	if p == nil || !p.is_there {
		return true
	}
	at := d.hooks.sound_at(d.hooks.user_ptr, p.serial)
	if at == 0 && p.ticks == 0 {
		return true
	}
	h, _ := js.as_host(slot(t, TRACK_ACTIVE)^)
	for v in items_in(slot(t, TRACK_CUES)^) {
		js.burn(&d.vm, 1) or_return
		cue, _ := js.as_host(v)
		if js.as_number(slot(cue, CUE_START)^) > at {
			break
		}
		if js.as_number(slot(cue, CUE_END)^) > at {
			js.array_push(&d.vm, items_all(h), v) or_return
		}
	}
	return true
}

@(private)
track_mode_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, t := this_record(vm, this, .Text_Track) or_return
	s := arg_string(vm, args, 0) or_return
	buffer: [32]u8
	text := js.string_text(s, buffer[:]) if s.length <= 10 else ""
	for name, mode in MODES {
		if name == text {
			return js.UNDEFINED, mode_set(d, t, mode)
		}
	}
	return js.UNDEFINED, true
}

@(private = "file")
arg_cue :: proc "contextless" (vm: ^VM, args: []Value) -> (cue: ^js.Host, ok: bool) {
	need(vm, args, 1) or_return
	is_cue: bool
	cue, is_cue = host_in(args[0], .Cue)
	return cue, is_cue || js.throw_type(vm, "Argument 1 is not a TextTrackCue")
}

// Puts a cue where its times want it: the earlier one is first, then the longer one, and then the one that was added first.
// https://html.spec.whatwg.org/multipage/media.html#text-track-cue-order
@(private = "file")
cue_place :: proc "contextless" (d: ^Dom, t, cue: ^js.Host) -> bool {
	goes_before :: proc "contextless" (a, b: ^js.Host) -> bool {
		a_start, b_start := js.as_number(slot(a, CUE_START)^), js.as_number(slot(b, CUE_START)^)
		a_end, b_end := js.as_number(slot(a, CUE_END)^), js.as_number(slot(b, CUE_END)^)
		if a_start != b_start {
			return a_start < b_start
		}
		return a_end > b_end || a_end == b_end && js.as_number(slot(a, CUE_SERIAL)^) < js.as_number(slot(b, CUE_SERIAL)^)
	}
	h, _ := js.as_host(slot(t, TRACK_CUES)^)
	list := items_all(h)
	from, until := 0, int(list.count)
	for from < until {
		middle := (from + until) / 2
		if other, _ := js.as_host(list.items[middle]); goes_before(other, cue) {
			from = middle + 1
		} else {
			until = middle
		}
	}
	js.array_push(&d.vm, list, js.object_value(cue)) or_return
	copy(list.items[from + 1:list.count], list.items[from:list.count - 1])
	list.items[from] = js.object_value(cue)
	return js.burn(&d.vm, (int(list.count) - from) >> 5)
}

// Takes a cue out of the track that it is in. It may come back there.
@(private = "file")
cue_take :: proc "contextless" (d: ^Dom, cue: ^js.Host) -> (t: ^js.Host) {
	t, _ = js.as_host(slot(cue, CUE_TRACK)^)
	if t != nil {
		h, _ := js.as_host(slot(t, TRACK_CUES)^)
		spend(d, items_all(h).count)
		list_forget(items_all(h), cue)
	}
	return
}

@(private = "file")
cue_join :: proc "contextless" (d: ^Dom, t, cue: ^js.Host) -> bool {
	d.cue_serial += 1
	slot(cue, CUE_TRACK)^, slot(cue, CUE_SERIAL)^ = js.object_value(t), js.number_value(f64(d.cue_serial))
	return cue_place(d, t, cue)
}

// The times of a cue are others now.
@(private)
cue_moved :: proc "contextless" (d: ^Dom, cue: ^js.Host) -> bool {
	t := cue_take(d, cue)
	return t == nil || cue_place(d, t, cue)
}

@(private)
track_add_cue :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, t := this_record(vm, this, .Text_Track) or_return
	cue := arg_cue(vm, args) or_return
	cue_take(d, cue)
	return js.UNDEFINED, cue_join(d, t, cue)
}

@(private)
track_remove_cue :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, t := this_record(vm, this, .Text_Track) or_return
	cue := arg_cue(vm, args) or_return
	if slot(cue, CUE_TRACK)^ != js.object_value(t) {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "The cue is not in this track")
	}
	cue_take(d, cue)
	slot(cue, CUE_TRACK)^ = js.NULL
	return js.UNDEFINED, true
}

@(private)
player_tracks :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, false) or_return
	list := tracks_sync(d, node_in(d, this) or_return) or_return
	return js.object_value(list), true
}

@(private)
player_add_track :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := this_tag(vm, this, false) or_return
	name := js.string_utf8(vm, arg_string(vm, args, 0) or_return) or_return
	kind := -1
	for one, i in KIND_NAMES {
		kind = i if one == name else kind
	}
	if kind < 0 {
		return js.UNDEFINED, js.throw_type(vm, "There is no such kind of text track")
	}
	texts := [2]Value{vm.names[.Empty], vm.names[.Empty]}
	for &text, i in texts {
		if js.arg(args, i + 1) != js.UNDEFINED {
			text = js.keep(vm, js.string_value(arg_string(vm, args, i + 1) or_return))
		}
	}
	list := tracks_sync(d, node_in(d, this) or_return) or_return
	t := track_make(d, js.NULL, js.int_value(i32(kind)), texts[0], texts[1], .Hidden, STATE_LOADED) or_return
	result = js.object_value(t)
	js.array_push(vm, items_all(list), result) or_return
	slot(t, TRACK_OWNER)^ = js.object_value(list)
	return result, track_tell(d, list, "addtrack", result)
}

// https://html.spec.whatwg.org/multipage/media.html#dom-media-removetexttrack
@(private)
player_remove_track :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := this_tag(vm, this, false) or_return
	t, is_track := host_in(args[0], .Text_Track)
	if !is_track {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a TextTrack")
	}
	list := tracks_sync(d, node_in(d, this) or_return) or_return
	if slot(t, TRACK_ELEMENT)^ != js.NULL || slot(t, TRACK_OWNER)^ != js.object_value(list) {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "No script has added this track here")
	}
	list_forget(items_all(list), t)
	slot(t, TRACK_OWNER)^ = js.NULL
	return js.UNDEFINED, track_tell(d, list, "removetrack", args[0])
}

// `track` and `readyState` of a <track>
@(private)
track_element_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	wants_state := js.as_int(vm.callee.data[0]) == 1
	d, id := this_element(vm, this) or_return
	if !is_track(d, id) {
		return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
	}
	t := track_of(d, id) or_return
	return slot(t, TRACK_STATE)^ if wants_state else js.object_value(t), true
}

@(private)
TRACK_METHODS := [?]js.Method{{"addCue", track_add_cue, 1}, {"removeCue", track_remove_cue, 1}}
@(private)
TRACK_ROWS := [?]js.Accessor_Row {
	{"kind", track_get, nil, i32(Track_Get.Kind)}, {"label", track_get, nil, i32(Track_Get.Label)}, {"language", track_get, nil, i32(Track_Get.Language)},
	{"id", track_get, nil, i32(Track_Get.Id)}, {"inBandMetadataTrackDispatchType", track_get, nil, i32(Track_Get.Dispatch)},
	{"mode", track_get, track_mode_set, i32(Track_Get.Mode)}, {"cues", track_get, nil, i32(Track_Get.Cues)}, {"activeCues", track_get, nil, i32(Track_Get.Active)},
}
@(private)
TRACK_LIST_METHODS := [?]js.Method{{"getTrackById", tracks_by_id, 1}}
@(private)
TRACK_LIST_ROWS := [?]js.Accessor_Row{{"length", tracks_length, nil, 0}}
@(private)
CUE_LIST_METHODS := [?]js.Method{{"getCueById", cues_by_id, 1}}
@(private)
CUE_LIST_ROWS := [?]js.Accessor_Row{{"length", cues_length, nil, 0}}
@(private)
TRACK_ELEMENT_ROWS := [?]js.Accessor_Row{{"track", track_element_get, nil, 0}, {"readyState", track_element_get, nil, 1}}
@(private, rodata)
TRACK_ELEMENT_CONSTANTS := [?]js.Constant{{"NONE", STATE_NONE}, {"LOADING", STATE_LOADING}, {"LOADED", STATE_LOADED}, {"ERROR", STATE_ERROR}}
