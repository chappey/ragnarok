#+vet !unused-procedures
package dom

import "base:intrinsics"
import "lib:draw"
import "lib:net/url"
import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
<audio> and <video> as a script sees them: which file one takes, how far that is, and what it is told of it. The program has the
file itself and plays it: Hooks.sound_open and the ones after it.
https://html.spec.whatwg.org/multipage/media.html

Left out: every format but WAV, and for a <video> Matroska with MJPEG, the sound of a video, `controls`, `poster`, `data:` addresses,
a file that plays before all of it is there, `loop` without a short gap, `preservesPitch`, an `autoplay` or `preload`
that is set after the file was chosen, an <audio> with `loading=lazy` before a script plays it, as it is never seen, and an element
with `src` that comes into the page through `innerHTML`, which loads only once a script calls `load` or `play`.
*/

PLAYERS_MOST :: 32 // our choice: elements of a page that load or have a file

// How a sound is to be played
Sound_Wish :: struct {
	plays:  bool,
	volume: f32, // 0 to 1
	speed:  f64, // 1 is as it was recorded
}

@(private)
Player :: struct {
	element:  html.Ref, // {}: this place is free
	serial:   u32, // of the sound, for the program. Another one after each `load`, so that events from before it are not sent
	ask:      u32, // the request for the file, or 0
	ticks:    i32, // grows whenever it begins to play, so that only one timer goes on
	behind:   html.Ref, // the child after which the next <source> is looked for, or {} for the first one
	source:   html.Ref, // the <source> whose file is asked for, or {} if that is the one of `src`
	due:      bool, // player_select has to run
	is_out:   bool, // all its <source> were tried, so it waits for another one
	is_lazy:  bool, // with `loading=lazy`: nothing is chosen until it can be seen
	is_seen:  bool, // it was lazy until it could be seen, or a script had it play
	is_put_off: bool, // the file is only asked for once it is to play
	delays:   bool, // the `load` of the page waits for it
	is_there: bool, // the program has the sound
	paused:   bool,
	ended:    bool,
	network:  i32, // see PLAYER_CONSTANTS
	duration: f64, // in seconds, or NaN
	size:     [2]int, // of the picture of a <video>, or 0
	is_ours:  bool, // scripts may read its pixels
	address:  Value, // `currentSrc`
	error:    Value, // a MediaError, or NULL
	waiting:  ^js.Array, // promises of `play`, or nil
}

@(private)
NETWORK_EMPTY, NETWORK_IDLE, NETWORK_LOADING, NETWORK_NO_SOURCE :: 0, 1, 2, 3

@(private)
TICK_MS :: 250.0 // between two `timeupdate`: the standard wants 15 to 250

@(private)
this_tag :: proc "contextless" (vm: ^VM, this: Value, is_canvas: bool) -> (d: ^Dom, ok: bool) {
	d = of(vm)
	if id, is_node := node_in(d, this); is_node && doc(d).nodes[id].kind == .Element {
		#partial switch doc(d).nodes[id].tag {
		case .Canvas:        return d, is_canvas || js.throw_type(vm, "Illegal invocation")
		case .Audio, .Video: return d, !is_canvas || js.throw_type(vm, "Illegal invocation")
		}
	}
	return d, js.throw_type(vm, "Illegal invocation")
}

// -- Loading --

@(private)
players_open :: proc "contextless" (d: ^Dom) {
	d.players, d.player_serial, d.players_due = {}, 0, false
	d.tracks_loading, d.track_players, d.cue_serial = nil, {}, 0
}

@(private)
players_mark :: proc "contextless" (d: ^Dom) {
	for p in d.players {
		if p.element != {} {
			js.vm_mark(&d.vm, p.address)
			js.vm_mark(&d.vm, p.error)
			if p.waiting != nil {
				js.vm_mark(&d.vm, js.object_value(p.waiting))
			}
		}
	}
}

// Frees those whose element is gone. One that loads or plays is held by its request or its timer.
@(private)
players_sweep :: proc "contextless" (d: ^Dom) {
	for &p in d.players {
		if p.element != {} && html.find(doc(d), p.element) == 0 {
			player_stop(d, &p)
			p = {}
		}
	}
}

// nil if it was never loaded
@(private)
player_find :: proc "contextless" (d: ^Dom, id: Id) -> ^Player {
	ref := html.ref_of(doc(d), id)
	for &p in d.players {
		if p.element == ref {
			return &p
		}
	}
	return nil
}

@(private)
player_free :: proc "contextless" (d: ^Dom) -> ^Player {
	for &p in d.players {
		if p.element == {} {
			return &p
		}
	}
	return nil
}

// Gives up the request and the sound.
@(private)
player_stop :: proc "contextless" (d: ^Dom, p: ^Player) {
	ask_forget(d, p.ask)
	if p.is_there {
		d.hooks.sound_close(d.hooks.user_ptr, p.serial)
	}
	d.pictures_due ||= p.size != 0 // its box has another size now
	p.ask, p.is_there, p.size = 0, false, 0
}

// Begins anew with what the element names now. The file is only chosen once the script is over, which can still change that:
// player_select. https://html.spec.whatwg.org/multipage/media.html#media-element-load-algorithm
@(private)
player_load :: proc "contextless" (d: ^Dom, id: Id) -> (p: ^Player, ok: bool) {
	vm := &d.vm
	element := js.keep(vm, wrap(d, id) or_return)
	h := js.as_host(element) or_return
	p = player_find(d, id)
	if p == nil {
		p = player_free(d)
		if p == nil { // maybe no script has some of them any more
			js.vm_gc(vm)
			p = player_free(d)
		}
		if p == nil {
			return nil, throw_dom(d, .Not_Supported, "The page has too many players")
		}
		p^ = {address = vm.names[.Empty]}
	}
	network, address, waiting := p.network, p.address, p.waiting
	has_moved := p.is_there && d.hooks.sound_at(d.hooks.user_ptr, p.serial) > 0
	player_stop(d, p)
	d.player_serial = max((d.player_serial + 1) & 0x3FFF_FFFF, 1) // so that it fits into an Int
	p^ = {
		element = html.ref_of(doc(d), id), serial = d.player_serial, due = true, delays = true, paused = true, network = NETWORK_NO_SOURCE,
		duration = no_number(), address = address, error = js.NULL, waiting = waiting,
	}
	if network == NETWORK_LOADING || network == NETWORK_IDLE {
		player_tell(d, h, "abort") or_return
	}
	if network != NETWORK_EMPTY {
		player_tell(d, h, "emptied") or_return
	}
	if has_moved {
		player_tell(d, h, "timeupdate") or_return
	}
	player_refuse(d, p, .Abort, "Another file is loaded") or_return
	return p, player_select_later(d, p, element)
}

// Has player_select run once the script is over, which the standard calls a stable state.
@(private = "file")
player_select_later :: proc "contextless" (d: ^Dom, p: ^Player, element: Value) -> bool {
	p.due, d.players_due = true, true
	f := native_make(d, player_select) or_return
	return js.vm_queue_microtask(&d.vm, f, element, js.int_value(i32(p.serial)))
}

@(private)
no_number :: proc "contextless" () -> f64 {
	return transmute(f64)u64(0x7FF8_0000_0000_0000)
}

// The attribute `src` of one was set.
@(private)
player_note :: proc "contextless" (d: ^Dom, id: Id) {
	player_change(d, id, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		_, ok := player_load(d, (^Id)(data)^)
		return ok
	})
}

// Runs `work` with the element, which can be one within a player, while the tree may be in the middle of a change. What goes wrong is no fault of the script.
@(private)
player_change :: proc "contextless" (d: ^Dom, id: Id, work: Work) {
	id := id
	was, mark := d.is_changing, d.vm.temps_count
	d.is_changing = true
	if !as_native(d, work, rawptr(&id)) {
		error_forget(&d.vm)
		if p := player_find(d, id); p != nil {
			p.due, p.delays = false, false
		}
	}
	d.is_changing, d.vm.temps_count = was, mark
}

// Whether nothing is to be loaded until the player can be seen. https://html.spec.whatwg.org/multipage/urls-and-fetching.html#lazy-loading-attributes
@(private = "file")
is_lazy :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	how, _ := attr_of(d, id, "loading")
	return html.same(how, "lazy")
}

// Has a player that waits to be seen choose its file.
@(private = "file")
player_wake :: proc "contextless" (d: ^Dom, id: Id) {
	player_change(d, id, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		id := (^Id)(data)^
		p := player_find(d, id)
		p.is_lazy, p.is_seen = false, true
		return player_select_later(d, p, js.keep(&d.vm, wrap(d, id) or_return))
	})
}

// The attribute `loading` of one has changed.
@(private)
player_loading_note :: proc "contextless" (d: ^Dom, id: Id) {
	if p := player_find(d, id); p != nil && p.is_lazy && !is_lazy(d, id) {
		player_wake(d, id)
	}
}

// Wakes those that can be seen now. The places have to be up to date. True if there were any.
@(private)
players_look :: proc "contextless" (d: ^Dom) -> (any_: bool) {
	for &p in d.players {
		id := html.find(doc(d), p.element) if p.element != {} && p.is_lazy else 0
		if id == 0 {
			continue
		}
		r, steps, has := page.place(d.view, id)
		spend(d, steps)
		if !has {
			continue
		}
		seen, touches := both(r, d.view.view)
		if touches {
			_, touches = both(seen, page.clip_of(d.view, id))
		}
		if touches {
			player_wake(d, id)
			any_ = true
		}
	}
	return
}

// A node has come to where it is. If it is a <source>, the player around it may want it.
// https://html.spec.whatwg.org/multipage/embedded-content.html#the-source-element
@(private)
player_source_came :: proc "contextless" (d: ^Dom, id: Id) {
	n := &doc(d).nodes[id]
	up := n.parent
	if n.kind != .Element || n.tag != .Source || n.space != .None || !is_player(d, up) || has_attr(d, up, "src") {
		return
	}
	p := player_find(d, up)
	if p != nil && p.is_out {
		if p.due {
			return
		}
		player_change(d, up, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			id := (^Id)(data)^
			p := player_find(d, id)
			element := js.keep(&d.vm, wrap(d, id) or_return)
			return player_select_later(d, p, element)
		})
	} else if p == nil || p.network == NETWORK_EMPTY {
		player_note(d, up)
	}
}

// A child of a player is about to leave it. https://html.spec.whatwg.org/multipage/media.html#concept-media-load-algorithm
@(private)
player_child_leaves :: proc "contextless" (d: ^Dom, id, up: Id) {
	if !is_player(d, up) {
		return
	}
	if p := player_find(d, up); p != nil && p.behind == html.ref_of(doc(d), id) {
		before := doc(d).nodes[id].before
		p.behind = html.ref_of(doc(d), before) if before != 0 else {}
	}
}

@(private)
is_player :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	n := &doc(d).nodes[id]
	return n.kind == .Element && n.space == .None && (n.tag == .Audio || n.tag == .Video)
}

// The parser has made this node.
@(private)
player_came :: proc "contextless" (d: ^Dom, id: Id) {
	if is_player(d, id) && has_attr(d, id, "src") && is_in_page(d, id) && player_find(d, id) == nil {
		player_note(d, id)
	} else if doc(d).nodes[id].tag == .Source && is_in_page(d, id) {
		player_source_came(d, id)
	}
}

// Those that stand in the page as it was sent, and were not seen by `player_came`
@(private)
players_find :: proc "contextless" (d: ^Dom) {
	doc := doc(d)
	spend(d, doc.node_count / 16)
	for id in html.ROOT + 1 ..< Id(doc.node_count) {
		if is_player(d, id) && is_in_page(d, id) && player_find(d, id) == nil && player_has_source(d, id) {
			player_note(d, id)
		}
	}
}

// Whether the `load` of the page has to wait. https://html.spec.whatwg.org/multipage/media.html#delaying-the-load-event-flag
// A file that is on its way is not waited for, unlike in the standard: nothing can be shown before all of it is there.
@(private)
players_loading :: proc "contextless" (d: ^Dom) -> bool {
	for &p in d.players {
		if p.element != {} && p.delays {
			if id := html.find(doc(d), p.element); id != 0 && owner_of(d, id) == html.ROOT {
				return true
			}
		}
	}
	return false
}

@(private)
player_has_source :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	return has_attr(d, id, "src") || source_next(d, doc(d).nodes[id].first) != 0
}

// The first <source> among a node and those after it, or 0
@(private = "file")
source_next :: proc "contextless" (d: ^Dom, from: Id) -> Id {
	for at := from; at != 0; at = doc(d).nodes[at].next {
		spend(d, 1)
		if n := &doc(d).nodes[at]; n.kind == .Element && n.tag == .Source && n.space == .None {
			return at
		}
	}
	return 0
}

// The player that a native was made for, or nil if it has loaded something else since.
@(private = "file")
player_of :: proc "contextless" (d: ^Dom, args: []Value) -> (h: ^js.Host, id: Id, p: ^Player) {
	h, _ = js.as_host(args[0])
	id = node_in(d, args[0]) or_else 0
	p = player_find(d, id) if id != 0 else nil
	if p != nil && p.serial != u32(js.as_int(args[1])) {
		p = nil
	}
	return
}

// https://html.spec.whatwg.org/multipage/media.html#concept-media-load-algorithm
@(private = "file")
player_select :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, id, p := player_of(d, args)
	if p == nil || !p.due {
		return js.UNDEFINED, true
	}
	p.due = false
	defer if !ok { // there is no room for its events, which is no reason for the page to wait
		p.delays = false
	}
	if p.is_out { // another <source> has come
		p.is_out = false
		return js.UNDEFINED, player_next(d, h, id, p)
	}
	if !p.is_seen && is_lazy(d, id) {
		p.is_lazy, p.delays, d.sights_new = true, false, true
		return js.UNDEFINED, true
	}
	has_src := has_attr(d, id, "src")
	if !has_src && source_next(d, doc(d).nodes[id].first) == 0 {
		p.network, p.delays = NETWORK_EMPTY, false // and what `play` has promised waits for a file
		return js.UNDEFINED, true
	}
	p.network = NETWORK_LOADING
	player_tell(d, h, "loadstart") or_return
	if !has_src {
		return js.UNDEFINED, player_next(d, h, id, p)
	}
	begins := player_ask(d, h, id, p, id) or_return
	return js.UNDEFINED, begins || player_fail(d, h, p)
}

// Goes on with the next <source> that can be tried.
@(private = "file")
player_next :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id, p: ^Player) -> bool {
	for {
		from := doc(d).nodes[id].first
		if p.behind != {} {
			behind := html.find(doc(d), p.behind)
			from = doc(d).nodes[behind].next if behind != 0 else 0
		}
		at := source_next(d, from)
		if at == 0 {
			break
		}
		p.network, p.delays = NETWORK_LOADING, !p.is_seen // a lazy one never delays the page
		p.source = html.ref_of(doc(d), at)
		p.behind = p.source
		if player_ask(d, h, id, p, at) or_return {
			return true
		}
		source_fail(d, h, id, p) or_return
	}
	p.source, p.is_out, p.network = {}, true, NETWORK_NO_SOURCE
	player_release(d, h) or_return
	return player_refuse(d, p, .Not_Supported, "There is no file that can be played")
}

// Tells a <source> that its file cannot be played, unless it was taken out of its player.
@(private = "file")
source_fail :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id, p: ^Player) -> bool {
	at := html.find(doc(d), p.source)
	if at == 0 || doc(d).nodes[at].parent != id {
		return true
	}
	mark := d.vm.temps_count
	defer d.vm.temps_count = mark
	source := js.as_host(js.keep(&d.vm, wrap(d, at) or_return)) or_return
	return player_tell(d, h, "error", source)
}

// Asks for the file that `from` names, which is the player or a <source> of it. False if it cannot be one that is played.
@(private = "file")
player_ask :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id, p: ^Player, from: Id) -> (begins, ok: bool) {
	vm := &d.vm
	src, _ := attr_of(d, from, "src")
	if src == "" {
		return false, true
	}
	if from != id {
		if type, _ := attr_of(d, from, "type"); type != "" && media_type(type, doc(d).nodes[id].tag == .Video) == .No {
			return false, true
		}
		if media, _ := attr_of(d, from, "media"); media != "" && !css.media_matches(&d.view.c, media) {
			return false, true
		}
	}
	buffer: [url.BYTES_MOST]u8
	address, fine := address_in(d, buffer[:], from, src)
	if !fine {
		return false, true
	}
	p.address = text_value(vm, address) or_return
	how, _ := attr_of(d, id, "preload")
	if html.same(how, "none") && !has_attr(d, id, "autoplay") && p.paused {
		p.network, p.is_put_off = NETWORK_IDLE, true
		player_tell(d, h, "suspend") or_return
		return true, player_release(d, h)
	}
	return true, player_fetch(d, h, id, p)
}

// Asks for the file at the address that was chosen. That it cannot be had is only found out later, as if a server had said so.
@(private = "file")
player_fetch :: proc "contextless" (d: ^Dom, h: ^js.Host, id: Id, p: ^Player) -> bool {
	vm := &d.vm
	p.network, p.is_put_off = NETWORK_LOADING, false
	cross, shares := attr_of(d, id, "crossorigin")
	address := js.string_utf8(vm, js.as_string(p.address)) or_return
	if authority := url.split(address).authority; host_of(authority) == authority { // not with a name and a password
		c := Call {
			address     = address,
			method      = "GET",
			mode        = .Cors if shares else .No_Cors,
			credentials = .Same_Origin if shares && !html.same(cross, "use-credentials") else .Include,
			is_media    = true,
			is_video    = doc(d).nodes[id].tag == .Video,
		}
		fields := js.array_new(vm)
		(fields != nil) or_return
		js.keep(vm, js.object_value(fields))
		if serial, sent := ask_send(d, c, fields, js.NULL, js.object_value(h), nil); sent {
			p.ask = serial
			return player_release(d, h)
		}
		(vm.error == .Thrown) or_return
		error_forget(vm)
	}
	_ = later(d, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		h, _, p := player_of(d, args)
		if p == nil || player_lose(d, h, p) {
			return js.UNDEFINED, true
		}
		p.delays = false
		return js.UNDEFINED, false
	}, js.object_value(h), js.int_value(i32(p.serial))) or_return
	return true
}

// The `load` of the page does not wait for this player any more, once it was told what it has to hear until then.
@(private = "file")
player_release :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	_ = later(d, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		if _, _, p := player_of(of(vm), args); p != nil {
			p.delays = false
		}
		return js.UNDEFINED, true
	}, js.object_value(h), js.int_value(player_serial(d, js.object_value(h)))) or_return
	return true
}

// What stands for the file that an element has now, or 0
@(private = "file")
player_serial :: proc "contextless" (d: ^Dom, element: Value) -> i32 {
	id := node_in(d, element) or_else 0
	p := player_find(d, id) if id != 0 else nil
	return i32(p.serial) if p != nil else 0
}

// The file came, or did not.
@(private)
player_answered :: proc "contextless" (d: ^Dom, h: ^js.Host, serial: u32, a: ^Answer) -> bool {
	id := node_in(d, js.object_value(h)) or_else 0
	p := player_find(d, id) if id != 0 else nil
	if p == nil || p.ask != serial {
		return true
	}
	p.ask = 0
	if !a.is_there || a.status < 200 || a.status > 299 || d.hooks.sound_open == nil {
		return player_lose(d, h, p)
	}
	seconds, size, opened := d.hooks.sound_open(d.hooks.user_ptr, p.serial, a.body, doc(d).nodes[id].tag == .Video)
	if !opened {
		return player_lose(d, h, p)
	}
	p.is_there, p.duration, p.network = true, seconds, NETWORK_IDLE
	p.size, p.is_ours = size, a.kind == .Basic || a.kind == .Cors
	d.pictures_due ||= size != 0
	for name in ([?]string{"progress", "suspend", "durationchange", "resize", "loadedmetadata", "loadeddata", "canplay", "canplaythrough"}) {
		if name != "resize" || size != 0 {
			player_tell(d, h, name) or_return
		}
	}
	// https://html.spec.whatwg.org/multipage/media.html#default-playback-start-position
	if from := player_stored(d, h, "currentTime") or_return; js.is_number(from) && js.as_number(from) > 0 {
		player_store(d, h, "currentTime", js.int_value(0)) or_return
		player_seek(d, h, p, js.as_number(from)) or_return
	}
	if _, starts := attr_of(d, id, "autoplay"); starts && p.paused && (player_may(d, h) or_return) {
		p.paused = false
		player_tell(d, h, "play") or_return
	}
	return p.paused || player_go(d, h, p)
}

// The file did not come, or cannot be played. Goes on with the next <source>, if it was the one of a <source>.
@(private = "file")
player_lose :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^Player) -> bool {
	if p.source == {} {
		return player_fail(d, h, p)
	}
	id := node_in(d, js.object_value(h)) or_return
	source_fail(d, h, id, p) or_return
	return player_next(d, h, id, p)
}

// https://html.spec.whatwg.org/multipage/media.html#dedicated-media-source-failure-steps
@(private = "file")
player_fail :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^Player) -> bool {
	MESSAGE :: "The file is not there, or this browser cannot play it"
	p.network = NETWORK_NO_SOURCE
	message := text_value(&d.vm, MESSAGE) or_return
	js.keep(&d.vm, message)
	// 4 is MEDIA_ERR_SRC_NOT_SUPPORTED, which also stands for a file that is not there
	error := record_new(d, .Media_Error, .Media_Error, &RECORD_CLASS, js.int_value(4), message) or_return
	p.error = js.object_value(error)
	player_tell(d, h, "error") or_return
	player_release(d, h) or_return
	return player_refuse(d, p, .Not_Supported, MESSAGE)
}

@(private)
media_error_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Media_Error) or_return
	return slot(h, int(js.as_int(vm.callee.data[0])))^, true
}

// -- Playing --

// Whether a page may make itself heard: only after the user did something in it. In a program without sound it may always try, and
// hears that no file can be played.
@(private)
sound_may :: proc "contextless" (d: ^Dom) -> bool {
	return d.hooks.sound_open == nil || d.hooks.sound_may != nil && d.hooks.sound_may(d.hooks.user_ptr)
}

// Whether it may begin to play. A muted <video> always may, as in other browsers.
@(private)
player_may :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (may, ok: bool) {
	id := node_in(d, js.object_value(h)) or_return
	if sound_may(d) || doc(d).nodes[id].tag != .Video {
		return sound_may(d), true
	}
	return player_muted(d, h)
}

// The picture that a <video> shows now, until the next one is asked for, and its size for the page, which is 0 if it has none.
// Without `looks` only the size.
video_surface :: proc "contextless" (d: ^Dom, id: Id, looks := true) -> (s: draw.Surface, size: [2]int, is_ours: bool) {
	p := player_find(d, id)
	if p == nil || !p.is_there || p.size == 0 {
		return
	}
	if looks {
		s = d.hooks.video_frame(d.hooks.user_ptr, p.serial)
	}
	return s, p.size, p.is_ours
}

@(private)
player_wish :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^Player) -> bool {
	wish := Sound_Wish{plays = !p.paused, volume = 1, speed = 1}
	if v := player_stored(d, h, "volume") or_return; js.is_number(v) {
		wish.volume = f32(js.as_number(v))
	}
	if v := player_stored(d, h, "playbackRate") or_return; js.is_number(v) {
		wish.speed = js.as_number(v)
	}
	if muted := player_muted(d, h) or_return; muted || !sound_may(d) { // a script can end the first by itself
		wish.volume = 0
	}
	d.hooks.sound_play(d.hooks.user_ptr, p.serial, wish)
	return true
}

@(private)
player_muted :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (muted, ok: bool) {
	v := player_stored(d, h, "muted") or_return
	if v == js.UNDEFINED {
		id := node_in(d, js.object_value(h)) or_return
		_, muted = attr_of(d, id, "muted")
		return muted, true
	}
	return js.to_boolean(v), true
}

// Lets the sound be heard from where it is.
@(private)
player_go :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^Player) -> bool {
	vm := &d.vm
	player_wish(d, h, p) or_return
	player_tell(d, h, "playing") or_return
	if list := p.waiting; list != nil {
		p.waiting = nil
		js.keep(vm, js.object_value(list))
		for v in list.items[:list.count] {
			js.promise_resolve(vm, (^js.Promise)(js.as_object(v)), js.UNDEFINED) or_return
		}
	}
	p.ticks = (p.ticks + 1) & 0x3FFF_FFFF
	return player_tick_later(d, h, p)
}

@(private)
player_tick_later :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^Player) -> bool {
	wait := TICK_MS
	speed := 1.0
	if v := player_stored(d, h, "playbackRate") or_return; js.is_number(v) {
		speed = js.as_number(v)
	}
	if speed > 0 {
		left := p.duration - d.hooks.sound_at(d.hooks.user_ptr, p.serial)
		wait = clamp(left * 1000 / speed, 4, TICK_MS)
	}
	_ = later_by(d, wait, player_tick, js.object_value(h), js.int_value(i32(p.serial)), js.int_value(p.ticks)) or_return
	return true
}

@(private)
player_tick :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, _ := js.as_host(args[0])
	id := node_in(d, args[0]) or_else 0
	p := player_find(d, id) if id != 0 else nil
	if p == nil || p.paused || !p.is_there || p.serial != u32(js.as_int(args[1])) || p.ticks != js.as_int(args[2]) {
		return js.UNDEFINED, true
	}
	if d.hooks.sound_at(d.hooks.user_ptr, p.serial) < p.duration {
		player_tell(d, h, "timeupdate") or_return
		return js.UNDEFINED, player_tick_later(d, h, p)
	}
	if _, again := attr_of(d, id, "loop"); again {
		player_seek(d, h, p, 0) or_return
		return js.UNDEFINED, player_tick_later(d, h, p)
	}
	p.ended, p.paused = true, true
	player_wish(d, h, p) or_return
	for name in ([?]string{"timeupdate", "pause", "ended"}) {
		player_tell(d, h, name) or_return
	}
	return js.UNDEFINED, true
}

@(private)
player_seek :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^Player, to: f64) -> bool {
	d.hooks.sound_seek(d.hooks.user_ptr, p.serial, clamp(to, 0, p.duration))
	p.ended = false
	for name in ([?]string{"seeking", "timeupdate", "seeked"}) {
		player_tell(d, h, name) or_return
	}
	return true
}

// Fails what `play` has promised.
@(private)
player_refuse :: proc "contextless" (d: ^Dom, p: ^Player, error: Error, message: string) -> bool {
	list := p.waiting
	if list == nil {
		return true
	}
	p.waiting = nil
	js.keep(&d.vm, js.object_value(list))
	v := error_make(d, error, message) or_return
	js.keep(&d.vm, v)
	for one in list.items[:list.count] {
		js.promise_reject(&d.vm, (^js.Promise)(js.as_object(one)), v) or_return
	}
	return true
}

// Sends an event once the script is over, to `target` or else to the player. Not if that loads something else until then.
// https://html.spec.whatwg.org/multipage/media.html#media-element-event-task-source
@(private)
player_tell :: proc "contextless" (d: ^Dom, h: ^js.Host, type: string, target: ^js.Host = nil) -> bool {
	send :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		if player_serial(d, args[0]) != js.as_int(args[1]) {
			return js.UNDEFINED, true
		}
		target, _ := js.as_host(args[3])
		e := event_make(d, .Event, args[2], {.Ready, .Trusted}) or_return
		_ = dispatch(d, target, e) or_return
		return js.UNDEFINED, true
	}
	name := text_value(&d.vm, type) or_return
	js.keep(&d.vm, name)
	element := js.object_value(h)
	_ = later(d, send, element, js.int_value(player_serial(d, element)), name, js.object_value(target) if target != nil else element) or_return
	return true
}

// -- What a script has set --

// It is remembered in an object without a prototype that no script gets to see. UNDEFINED: it was never set.
@(private)
player_stored :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string) -> (v: Value, ok: bool) {
	if d.player == js.UNDEFINED {
		return js.UNDEFINED, true
	}
	set := js.hidden_get(h, d.player)
	if !js.is_object(set) {
		return js.UNDEFINED, true
	}
	return js.get(&d.vm, set, js.key_of(&d.vm, name) or_return)
}

@(private)
player_store :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string, v: Value) -> bool {
	vm := &d.vm
	js.keep(vm, v)
	if d.player == js.UNDEFINED {
		d.player = js.hidden_name(vm) or_return
	}
	set := js.hidden_get(h, d.player)
	if !js.is_object(set) {
		made := js.vm_new_object(vm)
		(made != nil) or_return
		set = js.keep(vm, js.object_value(made))
		js.vm_set_proto(vm, made, nil) or_return
		js.hidden_set(vm, h, d.player, set) or_return
	}
	return js.define(vm, js.as_object(set), js.key_of(vm, name) or_return, v)
}

// -- What a script calls --

@(private)
Player_Get :: enum i32 {
	Width, Height, False, True, Null,
	// What can be set
	Volume, Muted, Rate, Usual_Rate, Pitch, Object, Time,
	// What only the player knows
	Error, Address, Network, Ready, Paused, Ended, Duration, Held, Played,
}

@(private)
player_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Player_Get(js.as_int(vm.callee.data[0]))
	d := this_tag(vm, this, false) or_return
	id := node_in(d, this) or_return
	h := js.as_host(this) or_return
	p := player_find(d, id)
	is_there := p != nil && p.is_there
	if name := PLAYER_STORED[what]; name != "" && !(what == .Time && is_there) {
		if v := player_stored(d, h, name) or_return; v != js.UNDEFINED {
			return v, true
		}
	}
	switch what {
	case .Width:                      return js.int_value(i32(p.size.x if p != nil else 0)), true
	case .Height:                     return js.int_value(i32(p.size.y if p != nil else 0)), true
	case .Volume, .Rate, .Usual_Rate: return js.int_value(1), true
	case .True, .Pitch:               return js.TRUE, true
	case .False:                      return js.FALSE, true
	case .Null, .Object:              return js.NULL, true
	case .Muted:
		muted := player_muted(d, h) or_return
		return js.bool_value(muted), true
	case .Time:    return js.number_value(d.hooks.sound_at(d.hooks.user_ptr, p.serial) if is_there else 0), true
	case .Error:   return p.error if p != nil else js.NULL, true
	case .Address: return p.address if p != nil else vm.names[.Empty], true
	case .Network:
		if p == nil { // NETWORK_NO_SOURCE if there is something that it could have tried
			return js.int_value(NETWORK_NO_SOURCE if player_has_source(d, id) else NETWORK_EMPTY), true
		}
		return js.int_value(p.network), true
	case .Ready:    return js.int_value(4 if is_there else 0), true // all of the file is there at once
	case .Paused:   return js.bool_value(p == nil || p.paused), true
	case .Ended:    return js.bool_value(p != nil && p.ended), true
	case .Duration: return js.number_value(p.duration if p != nil else no_number()), true
	case .Held:     return ranges_new(vm, p.duration if is_there else 0)
	case .Played:   return ranges_new(vm, 0) // (Limit: it is not noted.)
	}
	return
}

// From the start to `end`, or nothing if that is 0. https://html.spec.whatwg.org/multipage/media.html#time-ranges
@(private="file")
ranges_new :: proc "contextless" (vm: ^VM, end: f64) -> (result: Value, ok: bool) {
	h := js.vm_new_object(vm)
	(h != nil) or_return
	js.keep(vm, js.object_value(h))
	prop(vm, h, "length", js.int_value(1 if end > 0 else 0)) or_return
	for name, i in ([2]string{"start", "end"}) {
		f := js.vm_define_native(vm, h, name, ranges_at, 1) or_return
		f.data = {js.number_value(end), js.int_value(i32(i))}
	}
	return js.object_value(h), true
}

@(private="file")
ranges_at :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	end, is_end := vm.callee.data[0], js.as_int(vm.callee.data[1]) == 1
	need(vm, args, 1) or_return
	index := js.to_number(vm, args[0]) or_return
	if index != 0 || js.as_number(end) <= 0 {
		return js.UNDEFINED, throw_dom(of(vm), .Index_Size, "There is no such range")
	}
	return end if is_end else js.int_value(0), true
}

@(private)
player_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Player_Get(js.as_int(vm.callee.data[0]))
	d := this_tag(vm, this, false) or_return
	v := js.arg(args, 0)
	#partial switch what {
	case .Volume, .Rate, .Usual_Rate, .Time:
		number := js.to_number(vm, v) or_return
		if !(abs(number) <= max(f64)) {
			return js.UNDEFINED, js.throw_type(vm, "The number is not finite")
		}
		if what == .Volume && (number < 0 || number > 1) {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "The volume is not from 0 to 1")
		}
		if what == .Rate && number != 0 && (number < 1.0 / 16 || number > 16) { // our choice, that of others as well
			return js.UNDEFINED, throw_dom(d, .Not_Supported, "The rate is not 0, or from 0.0625 to 16")
		}
		v = js.number_value(number)
	case .Muted, .Pitch: v = js.bool_value(js.to_boolean(v))
	}
	h := js.as_host(this) or_return // a script may have run just now
	id := node_in(d, this) or_return
	p := player_find(d, id)
	if what == .Time && p != nil && p.is_there {
		return js.UNDEFINED, player_seek(d, h, p, js.as_number(v))
	}
	before := player_stored(d, h, PLAYER_STORED[what]) or_return
	if before == js.UNDEFINED {
		#partial switch what {
		case .Muted:                      before = js.bool_value(player_muted(d, h) or_return)
		case .Volume, .Rate, .Usual_Rate: before = js.int_value(1)
		}
	}
	player_store(d, h, PLAYER_STORED[what], v) or_return
	if p != nil && p.is_there && (what == .Volume || what == .Muted || what == .Rate) {
		player_wish(d, h, p) or_return
	}
	#partial switch what {
	case .Volume, .Muted:
		if v != before {
			player_tell(d, h, "volumechange") or_return
		}
	case .Rate, .Usual_Rate:
		if v != before {
			player_tell(d, h, "ratechange") or_return
		}
	}
	return js.UNDEFINED, true
}

// https://www.rfc-editor.org/rfc/rfc2361.html has the numbers of codecs, of which 1 is PCM.
@(private)
media_type :: proc "contextless" (type: string, is_video: bool) -> enum {No, Maybe, Probably} {
	name, codecs := type, ""
	for i in 0 ..< len(type) {
		if type[i] == ';' {
			name, codecs = type[:i], strings.trim(type[i + 1:])
			break
		}
	}
	if is_video && strings.equal_fold(strings.trim(name), "video/x-matroska") {
		return .Maybe if codecs == "" else .No // MJPEG has no name of its own there
	}
	is_ours := false
	for one in ([?]string{"audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave"}) {
		is_ours ||= strings.equal_fold(strings.trim(name), one)
	}
	switch {
	case !is_ours:     return .No
	case codecs == "": return .Maybe
	case strings.equal_fold(codecs, "codecs=1") || strings.equal_fold(codecs, `codecs="1"`): return .Probably
	}
	return .No
}

@(private)
player_can_play :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := this_tag(vm, this, false) or_return
	type := js.string_utf8(vm, arg_string(vm, args, 0) or_return) or_return
	id := node_in(d, this) or_return
	if d.hooks.sound_open != nil {
		switch media_type(type, doc(d).nodes[id].tag == .Video) {
		case .No:
		case .Maybe:    return text_value(vm, "maybe")
		case .Probably: return text_value(vm, "probably")
		}
	}
	return vm.names[.Empty], true
}

@(private)
player_play :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := js.promise_pending(vm)
	(p != nil) or_return
	js.keep(vm, js.object_value(p))
	if !play_begin(vm, this, js.object_value(p)) {
		error := js.exception_take(vm) or_return
		js.keep(vm, error)
		js.promise_reject(vm, p, error) or_return
	}
	return js.object_value(p), true
}

// https://html.spec.whatwg.org/multipage/media.html#dom-media-play
@(private="file")
play_begin :: proc "contextless" (vm: ^VM, this, promise: Value) -> bool {
	d := this_tag(vm, this, false) or_return
	id := node_in(d, this) or_return
	h := js.as_host(this) or_return
	if may := player_may(d, h) or_return; !may {
		return throw_dom(d, .Not_Allowed, "Before the user did something in it, a page can only play a muted video")
	}
	p := player_find(d, id)
	if p != nil && p.error != js.NULL {
		return throw_dom(d, .Not_Supported, "The file is not there, or this browser cannot play it")
	}
	if p != nil && p.is_lazy { // what is to be heard need not be seen
		player_wake(d, id)
	} else if p == nil || p.network == NETWORK_EMPTY || p.network == NETWORK_NO_SOURCE && !p.due {
		p = player_load(d, id) or_return
	}
	if p.waiting == nil {
		list := js.array_new(vm)
		(list != nil) or_return
		p.waiting = list
	}
	js.array_push_all(vm, p.waiting, promise) or_return
	if p.ended {
		player_seek(d, h, p, 0) or_return
	}
	if p.paused {
		p.paused = false
		player_tell(d, h, "play") or_return
		if !p.is_there {
			player_tell(d, h, "waiting") or_return
			return !p.is_put_off || player_fetch(d, h, id, p)
		}
		return player_go(d, h, p)
	}
	return !p.is_there || player_go(d, h, p)
}

@(private)
player_pause :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, false) or_return
	id := node_in(d, this) or_return
	h := js.as_host(this) or_return
	p := player_find(d, id)
	if p == nil || p.network == NETWORK_EMPTY {
		p = player_load(d, id) or_return
	}
	if p.paused {
		return js.UNDEFINED, true
	}
	p.paused = true
	if p.is_there {
		player_wish(d, h, p) or_return
	}
	player_tell(d, h, "timeupdate") or_return
	player_tell(d, h, "pause") or_return
	return js.UNDEFINED, player_refuse(d, p, .Abort, "It was paused")
}

@(private)
player_load_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, false) or_return
	id := node_in(d, this) or_return
	_ = player_load(d, id) or_return
	return js.UNDEFINED, true
}

@(private)
audio_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	id := element_make(d, "audio") or_return
	result = wrap(d, id) or_return
	js.vm_set_proto(vm, js.as_object(result), proto) or_return
	attr_from(d, id, "preload", js.key_of(vm, "auto") or_return) or_return
	if v := js.arg(args, 0); v != js.UNDEFINED {
		attr_from(d, id, "src", v) or_return
	}
	return result, true
}

// https://html.spec.whatwg.org/multipage/form-elements.html#dom-option
@(private)
option_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	id := element_make(d, "option") or_return
	result = wrap(d, id) or_return
	js.vm_set_proto(vm, js.as_object(result), proto) or_return
	put :: proc "contextless" (vm: ^VM, to: Value, name: string, v: Value) -> bool {
		js.vm_set_prop(vm, to, name, v)
		return vm.error == .None
	}
	if v := js.arg(args, 0); v != js.UNDEFINED {
		put(vm, result, "text", v) or_return
	}
	if v := js.arg(args, 1); v != js.UNDEFINED {
		put(vm, result, "value", v) or_return
	}
	if js.to_boolean(js.arg(args, 2)) {
		attr_from(d, id, "selected", vm.names[.Empty]) or_return
	}
	if js.to_boolean(js.arg(args, 3)) {
		put(vm, result, "selected", js.TRUE) or_return
	}
	return result, true
}

@(private, rodata)
PLAYER_METHODS := [?]js.Method {
	{"addTextTrack", player_add_track, 1}, {"canPlayType", player_can_play, 1}, {"load", player_load_native, 0}, {"pause", player_pause, 0}, {"play", player_play, 0},
	{"removeTextTrack", player_remove_track, 1},
}
// The names under which player_store has what a script has set
@(private, rodata)
PLAYER_STORED := #partial [Player_Get]string {
	.Volume = "volume", .Muted = "muted", .Rate = "playbackRate", .Usual_Rate = "defaultPlaybackRate", .Pitch = "preservesPitch", .Object = "srcObject", .Time = "currentTime",
}
@(private)
PLAYER_ROWS := [?]js.Accessor_Row {
	{"error", player_get, nil, i32(Player_Get.Error)}, {"currentSrc", player_get, nil, i32(Player_Get.Address)}, {"networkState", player_get, nil, i32(Player_Get.Network)},
	{"readyState", player_get, nil, i32(Player_Get.Ready)}, {"buffered", player_get, nil, i32(Player_Get.Held)}, {"seekable", player_get, nil, i32(Player_Get.Held)},
	{"played", player_get, nil, i32(Player_Get.Played)}, {"seeking", player_get, nil, i32(Player_Get.False)}, {"ended", player_get, nil, i32(Player_Get.Ended)},
	{"paused", player_get, nil, i32(Player_Get.Paused)}, {"duration", player_get, nil, i32(Player_Get.Duration)}, {"srcObject", player_get, player_set, i32(Player_Get.Object)},
	{"currentTime", player_get, player_set, i32(Player_Get.Time)}, {"volume", player_get, player_set, i32(Player_Get.Volume)}, {"muted", player_get, player_set, i32(Player_Get.Muted)},
	{"playbackRate", player_get, player_set, i32(Player_Get.Rate)}, {"defaultPlaybackRate", player_get, player_set, i32(Player_Get.Usual_Rate)},
	{"preservesPitch", player_get, player_set, i32(Player_Get.Pitch)}, {"textTracks", player_tracks, nil, 0},
}
@(private)
MEDIA_ERROR_ROWS := [?]js.Accessor_Row{{"code", media_error_get, nil, 0}, {"message", media_error_get, nil, 1}}
@(private, rodata)
MEDIA_ERROR_CONSTANTS := [?]js.Constant {
	{"MEDIA_ERR_ABORTED", 1}, {"MEDIA_ERR_NETWORK", 2}, {"MEDIA_ERR_DECODE", 3}, {"MEDIA_ERR_SRC_NOT_SUPPORTED", 4},
}
@(private)
VIDEO_ROWS := [?]js.Accessor_Row{{"videoWidth", player_get, nil, i32(Player_Get.Width)}, {"videoHeight", player_get, nil, i32(Player_Get.Height)}}
@(private, rodata)
PLAYER_CONSTANTS := [?]js.Constant {
	{"NETWORK_EMPTY", 0}, {"NETWORK_IDLE", 1}, {"NETWORK_LOADING", 2}, {"NETWORK_NO_SOURCE", 3},
	{"HAVE_NOTHING", 0}, {"HAVE_METADATA", 1}, {"HAVE_CURRENT_DATA", 2}, {"HAVE_FUTURE_DATA", 3}, {"HAVE_ENOUGH_DATA", 4},
}
