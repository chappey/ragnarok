#+vet !unused-procedures
/*
What a script sees of a page: nodes, events, timers and the window, on top of lib:web/js, lib:web/html and lib:web/page. Services 87

DOM Standard, HTML Living Standard and Web IDL, of December 2026
https://dom.spec.whatwg.org/ https://html.spec.whatwg.org/multipage/ https://webidl.spec.whatwg.org/

A script is hostile. These rules keep it away from memory that is not its own any more:

- An object of a script that stands for a node, its wrapper, has the number and the serial of that node, never a pointer.
  Everything else that is about a node, such as a list or an event, has the wrapper.
- Nodes are freed in one place, `sweep`, which the collector calls: those of a tree of which nothing is kept. So whoever
  has a wrapper has a node.
- The collector runs whenever something is made in the VM. A node that has no wrapper yet and is in no tree must not be
  held over that, except in `Dom.held`. Whatever gives out an object that may have been there before notes it with
  `js.keep`, as only what is new is noted by itself: `wrap`, `kin_find` and `proto_for_new`. So a loop that asks for many
  has to set `temps_count` back.
- What the VM notes lasts for one native. The program is in none, so what it begins and what makes objects is done in one,
  by `as_native`.
- What a script can change says nothing about our objects. Which fields an event has is in its record, not in its prototype.
- Any call that can run a script can change all of the tree. After it, only what wrappers say is still true.
- No string of the page is held over anything that makes a node or a text, as `room_make` moves them.
- What looks at many things costs fuel for each of them, with `spend` or `js.burn`. Whoever can go on for longer than once
  through the page has to burn within the loop, and to stop when that says so.

Left out until browse needs them: observers, ranges, what a control holds,
styles and sizes, and everything that goes over the network. Of a click that a script makes nothing follows but the event.
*/
// [doc:services/87#87]
package dom

import "base:intrinsics"
import "lib:web/css"
import "lib:draw"
import "lib:web/csp"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"
import "lib:net/url"

Id :: html.Id
VM :: js.VM
Value :: js.Value

// Our choices
LISTENERS_MOST :: 8192
TIMERS_MOST    :: 1024
KIN_MOST       :: 1024

// What an object of the host is, as its tag
@(private)
What :: enum u32 {
	None,
	Node, // user_data is a Ref. That of all others is an Array with what they need, which is called a record here
	Target, // of `new EventTarget`
	Event,
	List, // of nodes
	Tokens, // of an attribute
	Dataset,
	Style,
	Attrs, // of an element
	Attr,
	Names, // what a name means that is no variable. For events it also stands for the window
	Location,
	History,
	Media,
	Controller, // of an AbortSignal
	Signal,
	Walker, // or a NodeIterator
	Error,
	Storage,
	Observer, // of changes to the tree
	Mutation, // one such change
	Headers,
	Request,
	Response,
	Sheet, // of styles
	Rule, // in one of those
	Form, // a FormData
	Blob, // or a File
	Xhr, // an XMLHttpRequest
	Channel, // two ports
	Canvas, // the context of one. See canvas.odin, also for the next ones
	Path, // a Path2D
	Gradient,
	Pattern,
	Pixels, // an ImageData
	Offscreen, // an OffscreenCanvas. See offscreen.odin
	Video_Frame, // see video_frame.odin, also for the next one
	Video_Space, // a VideoColorSpace
	Port, // one end of a MessageChannel
	Socket, // a WebSocket
	Motion, // an Animation
	Motion_Effect,
	Timeline,
	Fonts, // `document.fonts`. See font_set.odin
	Worker,
	Computed, // the styles that an element has
	Sees, // an IntersectionObserver
	Resizes, // a ResizeObserver
	Entry, // what one of those two tells
	Plain, // an object with nothing in it
	Internals, // of an element of a script
	Validity, // what is wrong with what that holds
	Media_Error, // its code, and a message
	Text_Track, // see track.odin, also for the next two
	Track_List,
	Cue_List,
	Cue, // see vtt.odin
	Range, // or a StaticRange
	Selection,
	File_Reader,
	Watcher, // a PerformanceObserver
	Watched, // what one of those is given
	Strategy, // for the queue of a stream
	Readable, // a stream
	Readable_Controller,
	Reader, // of such a stream
	Readable_Iterator, // for `for await`
	Tee, // two streams out of one
	Writable, // a stream
	Writable_Controller,
	Writer, // to such a stream
	Pipe, // from one stream to another
	Transform, // two streams
	Transform_Controller,
	Text_Decoder, // such a pair for text
	Text_Encoder,
	Text_List,
	Base_Factory, // of IndexedDB. See indexed.odin, also for the next ones
	Base_Request,
	Base_Link, // an IDBDatabase
	Base_Transaction,
	Base_Store,
	Base_Index,
	Base_Cursor,
	Base_Range,
	Crypto_Key,
	Window_Frame, // the window of an <iframe>. See frame.odin
}

Listener :: struct {
	host:     ^js.Host, // that it listens to, or nil if this place is free
	type:     Value, // a key
	callback: Value, // HOLE: a handler whose text is still in an attribute
	signal:   ^js.Host, // which ends it, or nil
	serial:   u32, // grows with each that is added
	next:     u16, // of the same host, in the order of `serial`, or of those that are free
	capture, once, passive, handler: bool,
}

@(private)
Timer :: struct {
	callback, args: Value, // `args` is an Array or UNDEFINED
	due:    f64, // in milliseconds of `Hooks.now`
	every:  f64, // for setInterval, or a negative number
	id:     u32, // 0: this place is free
	order:  u32,
	depth:  u32, // how many timers led to it
	frame:  bool, // of requestAnimationFrame
	about:  html.Ref, // the element that it tells of something of which once is enough, or {}
	topic:  Topic,
}

// Of an element, one of each of these can be on its way at a time.
@(private)
Topic :: enum u8 {
	Any,
	Details, // `toggle`, and the same of a popover
	Popover,
}

// Objects that are the same one each time while a script has them, such as `classList`
@(private)
Kin :: struct {
	of, host: ^js.Host,
	which:    u32,
}

// What this needs of the program around it. All but `now` may be nil.
Hooks :: struct {
	user_ptr:  rawptr,
	agent:     string, // what the program calls itself
	now:       proc "contextless" (user_ptr: rawptr) -> f64, // milliseconds since the page began
	// At least so many bytes right behind the memory that `open` got. How many it gives, or 0. Also in the middle of a script
	more:      proc "contextless" (user_ptr: rawptr, bytes: int) -> int,
	// A script that has an address is in the page or in a frame now. It is run with `script_run` when it is there, or else `script_fail` says
	// so. It can also be an <iframe> or <frame> whose `src` is of this site, and maybe in no document: then `script_run` wants its page. Or a
	// <track>, of which it wants the text of its file, in UTF-8 and whatever its type is, and maybe in no document either. Asked again for the
	// same one, only the last address counts. `script_address` has it.
	fetch:     proc "contextless" (user_ptr: rawptr, script: html.Ref),
	// The text of a module at that address, for which `module_came` is called later. `nonce` is that of the <script> that wants it,
	// up to NONCE_BYTES_MOST, or "".
	// With `shares` it is asked for with the cookies of its site, also if that is another one.
	module:    proc "contextless" (user_ptr: rawptr, module: int, address, nonce: string, by_parser, shares: bool) -> Module_Answer,
	// Whether the page may have this script, which is not one with an address. It must not use the VM. `node` is the element
	// that it stands in, or {}.
	allows:    proc "contextless" (user_ptr: rawptr, kind: csp.Kind, node: html.Ref, text: string) -> bool,
	// The text of the sheet that a <link> has brought
	sheet:     proc "contextless" (user_ptr: rawptr, link: html.Ref) -> (text: string, state: Sheet_State),
	// The picture of an <img>, also in the middle of a script. If it `asks`, somebody wants it who will not see it.
	// Of a <link>, only the state of its style sheet.
	picture:   proc "contextless" (user_ptr: rawptr, img: html.Ref, asks: bool) -> Picture,
	// Its pixels, until the next picture is asked for, and whether scripts of this page may read them. None if they are not there
	picture_pixels: proc "contextless" (user_ptr: rawptr, img: html.Ref) -> (pixels: draw.Surface, is_ours: bool),
	// What this site keeps, for good or, if not `lasts`, for as long as its tab is open. nil if it may not. The same one each
	// time while the page is there. Without this hook, both are in the memory of the scripts and go with the page.
	store:     proc "contextless" (user_ptr: rawptr, lasts: bool) -> ^Store,
	// What the site keeps for IndexedDB, or nil. With `room` it should be able to take so many bytes more, if there is memory
	// for them. It is always the same Base while the page is there.
	base:      proc "contextless" (user_ptr: rawptr, room: int) -> ^Base,
	// `document.cookie`: those that a script may know, and one that it sets
	cookies:   proc "contextless" (user_ptr: rawptr, into: []u8) -> string,
	cookie_set: proc "contextless" (user_ptr: rawptr, text: string),
	// An address that a script wants to go to
	go:        proc "contextless" (user_ptr: rawptr, address: string),
	// The page is at another address from now on, though it stays the same, and `push` if one can go back to where it was. It
	// has to set `Dom.address`. What it returns stands for that place, and is not 0.
	move:      proc "contextless" (user_ptr: rawptr, address: string, push: bool) -> (place: u32),
	walk:      proc "contextless" (user_ptr: rawptr, by: int), // by so many pages, when the script is over. 0 is this one again
	places:    proc "contextless" (user_ptr: rawptr) -> int, // how many there are to go to, with this one
	// Asks a server for a script, and `answered` is called later. False if it may not, or nothing more can be asked now.
	ask:       proc "contextless" (user_ptr: rawptr, call: ^Call) -> bool,
	ask_stop:  proc "contextless" (user_ptr: rawptr, serial: u32), // nobody waits for that any more
	// A WebSocket at a ws: or wss: address, with the names of protocols between commas. `socket_told` says what becomes of it, and
	// `socket_sent` how much of what a script sends is on its way. False if there can be none.
	socket_open: proc "contextless" (user_ptr: rawptr, serial: u32, address, protocols: string) -> bool,
	socket_send: proc "contextless" (user_ptr: rawptr, serial: u32, is_text: bool, data: []u8), // one message. If there is no room for it, the WebSocket fails
	socket_close: proc "contextless" (user_ptr: rawptr, serial: u32, code: u16, reason: string), // after what was sent, with the code or 0. It is still told of the end
	// A worker of the page. `worker_told` says what it does, until `worker_end` or the end of the page. False if there can be none.
	worker_open: proc "contextless" (user_ptr: rawptr, call: ^Worker_Call) -> bool,
	worker_send: proc "contextless" (user_ptr: rawptr, serial: u32, data: []u8) -> bool, // a message. False if there is no room for it
	worker_end: proc "contextless" (user_ptr: rawptr, serial: u32), // at once, and nothing is told of it any more
	// These are only asked in a worker: a message for its parent, an error that nobody caught, and a script that it needs at once.
	parent_send: proc "contextless" (user_ptr: rawptr, data: []u8) -> bool,
	parent_error: proc "contextless" (user_ptr: rawptr, news: ^Worker_News),
	import_script: proc "contextless" (user_ptr: rawptr, address: string) -> (text: string, ok: bool), // where it is until the next one
	sends:     html.Value, // what a control of a form holds and sends, as the user has left it
	choice:    proc "contextless" (user_ptr: rawptr, list: Id) -> Id, // the <option> that counts in a <select>, or 0
	caret:     proc "contextless" (user_ptr: rawptr, id: Id) -> (from, to: int, ok: bool), // the bytes picked in the control with the keyboard
	act:       proc "contextless" (user_ptr: rawptr, id: Id, a: Action), // see Act. It must not run a script
	// Brings the places of the page up to date, also in the middle of a script: `restyle`, and `look` for where it is scrolled
	// to. False if there is no window for it.
	look:      proc "contextless" (user_ptr: rawptr) -> bool,
	scroll:    proc "contextless" (user_ptr: rawptr, id: Id, to: [2]f32), // the box of an element, or the page if it is 0. In its pixels
	// Something that nobody caught, for the console
	complain:  proc "contextless" (user_ptr: rawptr, text: string),
	// What an <audio> or a <video> plays, by the serial of its player: see media.odin. The first takes a whole file, of which it makes
	// a copy, and says how long it is and how large its picture, or 0; not ok if it cannot be played. `sound_play` is told of each change, `sound_at` is what is heard now, in
	// seconds, `sound_may` is whether the page can begin to play something, and `video_frame` is the picture for now, as 0xAARRGGBB
	// and until the next call. All of them are there, or none.
	sound_open: proc "contextless" (user_ptr: rawptr, serial: u32, file: []u8, is_video: bool) -> (seconds: f64, size: [2]int, ok: bool),
	sound_play: proc "contextless" (user_ptr: rawptr, serial: u32, wish: Sound_Wish),
	sound_seek: proc "contextless" (user_ptr: rawptr, serial: u32, seconds: f64),
	sound_at:   proc "contextless" (user_ptr: rawptr, serial: u32) -> (seconds: f64),
	sound_close: proc "contextless" (user_ptr: rawptr, serial: u32),
	sound_may:  proc "contextless" (user_ptr: rawptr) -> bool,
	video_frame: proc "contextless" (user_ptr: rawptr, serial: u32) -> draw.Surface,
}

// A node without a wrapper that has to stay, for as long as what holds it goes on. There is one within the other when a
// script runs in between.
@(private)
Held :: struct {
	id:     Id,
	before: ^Held,
}

Dom :: struct {
	vm:        VM,
	view:      ^page.Page, // or nil in a worker
	tree:      ^html.Document, // that of the page, or `own_tree`, in which a worker finds nothing
	own_tree:  html.Document,
	own_nodes: [2]html.Node,
	scope_name: string, // of a worker
	is_closing: bool, // a worker has said that it is through
	hooks:     Hooks,
	parser:    html.Parser, // for parts of a page
	address:   string, // of the page
	version:   u32, // another one after each change to the tree
	sheets_due: bool, // a <style> or a <link> changed, so all sheets have to be given to the page again
	load_due:  bool, // all but the frames has loaded, so `load` comes once they have
	is_loading: bool, // the parser is not over, or what it waited for did not come yet
	state:     enum u8 {Loading, Interactive, Complete}, // of `document.readyState`

	names:     ^js.Host,
	event:     Value, // `window.event`
	script:    Value, // `document.currentScript`, or NULL
	entry:     int, // where the calls of the listener or <script> that runs begin: root_entered
	runner:    Value, // the native of `guarded`
	work:      Work, // what that is to do,
	work_data: rawptr, // and with what
	telling:   bool, // of an error
	ended:     js.Error, // .None, or what no script can be run after
	ended_at:  [200]u8, // and where that was, as `address:line:column`
	ended_at_count: int,
	held:      ^Held,
	sending:   ^Held, // forms that scripts are just asked about
	has_groups: bool, // some <details> has or had a name
	whole:     [6 * url.BYTES_MOST]u8, // where `resolve` works
	origin_room: [url.BYTES_MOST]u8, // for the target of postMessage
	marks:     ^js.Array, // of `performance`, or nil
	watchers:  ^js.Array, // each PerformanceObserver that wants to hear of something, or nil
	blobs:     ^js.Array, // addresses and the Blob of each, or nil
	blob_serial: u32,
	// Modules, see module.odin. The first one is none.
	modules:   [MODULES_MOST]Module,
	links:     [LINKS_MOST]Module_Link,
	roots:     [ROOTS_MOST]Module_Root,
	module_walk: [MODULES_MOST]u16, // where `module_reach` works
	module_count, link_count: int,
	module_stamp: u32,
	waits_for_text: bool, // some may be .Wanted
	module_names, imports, import_map, nonces: Value, // lists, or UNDEFINED
	// Elements of scripts, see custom.odin. The first definition is number 1.
	defs:      Value, // a list with DEF_VALUES for each of them, or UNDEFINED
	def_hashes: [DEFS_MOST]u64, // of their names
	def_places: [2 * DEFS_MOST]u16, // the definitions by that
	def_count: int,
	customs:   [page.NODES_MOST]Custom,
	building:  ^Building,
	typed:     Value, // the name that the text in a control has at its object, or UNDEFINED. See control.odin
	hidden:    Value, // the name that the record of an element has at its object, or UNDEFINED. See internals.odin
	player:    Value, // the same for what a script has set on an <audio> or <video>. See media.odin
	players:   [PLAYERS_MOST]Player,
	player_serial: u32,
	players_due: bool, // one of them, or a <track>, chooses its file in a microtask, which the parser has to let run
	tracked:   Value, // the name that text tracks have at the objects of their elements, or UNDEFINED. See track.odin
	tracks_loading: ^js.Array, // those whose file was asked for, which nobody else may hold, or nil
	track_players: [4]html.Ref, // players that the parser is in, and that choose their tracks once it has left them. Any more do not wait
	cue_serial: int, // of the last cue that was added to some track
	canvas:    Canvas_Tools,
	has_fields: bool, // some definition is for a control of forms
	styled:    html.Ref, // whose attribute `style` was last written by style.odin
	block:     css.Block, // for one `style` at a time: it is too large for the stack
	sheet_list: Value, // the sheets of elements that scripts have asked for, or UNDEFINED. See sheet.odin
	adopted:   Value, // `document.adoptedStyleSheets`, or UNDEFINED
	sheet_serial: i32,
	fonts:     Value, // `document.fonts`, or UNDEFINED if no script has asked for it. See font_set.odin
	framed: Framed_For, // see frame_style.odin
	sheet_links: [SHEET_LINKS_MOST]Sheet_Link, // those whose sheet is a module. See sheet_link.odin
	sheet_link_count: int, // places that were used
	sheet_link_at: Id, // up to where their sheets were given, or 0 for all of them,
	sheet_link_round: u32, // in that Page.style_rounds
	style_modules: [STYLE_MODULES_MOST]html.Ref, // see style_module.odin
	style_module_count: int,
	// Shadow trees, see shadow.odin
	adoptions: Value, // a list with one of sheets for each tree that a script gave some, or UNDEFINED
	adoptions_most: int, // when it is time to look for those of trees that are gone
	lives:       [LIVES_MOST]^js.Host, // ranges and iterators, which go along with the page: range.odin
	live_count:  int,
	selection:   ^js.Host, // or nil
	editing:     Editing, // see edit.odin
	slots_due, slots_run: Value, // slots that show others now, or UNDEFINED, and the native that tells them
	popovers:  [POPOVERS_MOST]Popover, // those that are shown. See popover.odin
	popover_count: int,
	popover_hides: int, // how many of them are about to go
	popover_shows: bool, // one is about to come
	popovers_due:  bool, // the attribute of one has changed, which takes it away
	popover_pressed: html.Ref, // around which the mouse went down
	clicked:   html.Ref, // what the user clicked last
	aimed:     Value, // the name that what a button is for has at its object, or UNDEFINED
	trees_due: bool, // some shadow tree is new or has other sheets, so page.trees_give has to run
	reactions: Value, // a list with REACTION_VALUES for each, or UNDEFINED
	awaited_names: Value, // names and promises of whenDefined, or UNDEFINED
	sights:    ^js.Array, // observers of places and sizes that look at something, or nil. See sight.odin
	sights_run: Value,
	sights_new: bool, // one of them looks at something new
	looks:     int, // Page.looks at the last time that they were told
	size:      [3]f32, // the window and the zoom at that time
	times:     [2]f64, // when the page was read, and when all of it was there, or 0

	protos:    [Interface]^js.Object, // or nil if no such object was made
	wrappers:  [page.NODES_MOST]^js.Host,
	kept:      [(page.NODES_MOST + 63) / 64]u64, // while collecting
	fresh:     [(page.NODES_MOST + 63) / 64]u64, // scripts that have not been run
	fresh_count: int,

	pictures_due: bool, // an <img> is new or wants another picture, so `pictures_tell` has to look at all of them,
	pictures_at: Id, // and this is the last that it looked at
	told:      [TOLD_PLACES]u32,
	told_count: int,
	awaited:   [(page.NODES_MOST + 63) / 64]u64, // <img> that a script waits for, and that are on their way

	listeners: [LISTENERS_MOST]Listener, // 0 is none
	listener_count: int,
	listener_free: u16,
	listener_serial: u32,
	kin:       [KIN_MOST]Kin,
	timers:    [TIMERS_MOST]Timer,
	timer_serial: u32,
	timer_depth: u32,

	watches:   [WATCHES_MOST]Watch,
	is_watched: bool, // there is one
	is_changing: bool, // the tree, so no node is freed now
	observer_serial: u32,
	observers_due, observers_run: Value, // an array of those that have something, or UNDEFINED, and the native that tells them

	animations: ^js.Array, // that run or are seen, or nil. See animate.odin
	transitions: ^js.Array, // those of all of them whose events are not all told yet, or nil. See transition.odin
	moments:    ^js.Array, // events of transitions that are due, or nil
	transition_serial: u32, // of the last look that has started some
	tick:       u32, // the timer that brings them on, or 0
	takes, ticks: bool, // some are being started, or brought on
	moves:      bool, // the styles of some elements are to be made again because of them
	size_functions: [2]Value, // of the two strategies for streams, or UNDEFINED

	asks:      [ASKS_MOST]Asked,
	ask_serial: u32,
	sockets:   [SOCKETS_MOST]Socket,
	base_live, base_opens, base_links: ^js.Array, // transactions, databases that are to be opened, and those that are open
	stores:    [2]struct {using store: Store, memory: ^js.Buffer}, // without Hooks.store, see own_store
	base_due:  bool, // base_run is on its way
	base_turn: int, // which of them had the last turn
	has_thrown: bool, // one who was told of an event did not get through
	socket_serial: u32,
	workers:   [WORKERS_MOST]Worker_Place,
	worker_serial: u32,

	// Other documents and frames, see frame.odin
	has_documents: bool, // there was one besides that of the page
	owners:    [page.NODES_MOST]Owner,
	frames:    [FRAMES_MOST]Frame,
	frame_count: int, // places that were used
	frame_serial: u32,
	frames_due: bool, // an <iframe> is new somewhere, so `scripts_start` has to look for it
	frames_seen: Id, // the first node that `frames_read` has not looked at

	place:     u32, // where the page is, as Hooks.move said, or 0 at first
	states:    [STATES_MOST]State,
	state_next: int,
	scroll_is_mine: bool, // `history.scrollRestoration` is "manual"
}

/*
Gets ready for the scripts of a page that `page.load` got with `scripts`. `memory` is all that the scripts have. False if
that is too small. What is in `d.vm` of fuel, console and clock can be set after this.
*/
open :: proc "contextless" (d: ^Dom, p: ^page.Page, memory: []u8, address: string, hooks: Hooks, seed: u64) -> bool {
	d.view, d.hooks, d.address = p, hooks, address
	d.version, d.sheets_due, d.is_loading, d.state = 1, false, true, .Loading
	d.names, d.event, d.script, d.runner = nil, js.UNDEFINED, js.NULL, js.UNDEFINED
	d.sheet_list, d.adopted, d.fonts, d.styled = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, {}
	d.work, d.work_data, d.telling, d.held, d.ended, d.ended_at_count = nil, nil, false, nil, .None, 0
	d.sending, d.has_groups = nil, false
	d.fresh_count, d.listener_count, d.listener_free, d.listener_serial = 0, 1, 0, 0
	d.timer_serial, d.timer_depth = 0, 0
	d.marks, d.times, d.animations = nil, {}, nil
	d.transitions, d.moments, d.transition_serial, d.tick = nil, nil, 0, 0
	d.takes, d.ticks, d.moves = false, false, false
	d.watchers, d.blobs, d.blob_serial = nil, nil, 0
	d.sights, d.sights_run, d.sights_new, d.looks, d.size = nil, js.UNDEFINED, false, 0, {}
	d.watches, d.is_watched, d.is_changing, d.observer_serial = {}, false, false, 0
	d.observers_due, d.observers_run = js.UNDEFINED, js.UNDEFINED
	d.place, d.states, d.state_next, d.scroll_is_mine, d.entry = 0, {}, 0, false, 0
	d.protos, d.size_functions = {}, {js.UNDEFINED, js.UNDEFINED}
	intrinsics.mem_zero(&d.wrappers, size_of(d.wrappers))
	intrinsics.mem_zero(&d.fresh, size_of(d.fresh))
	intrinsics.mem_zero(&d.kin, size_of(d.kin))
	intrinsics.mem_zero(&d.timers, size_of(d.timers))
	d.sheet_serial, d.framed = 0, {}
	sheet_links_open(d)
	d.style_module_count = 0
	shadows_open(d)
	d.live_count, d.selection = 0, nil
	editing_open(d)
	popovers_open(d)
	if d.has_documents {
		intrinsics.mem_zero(&d.owners, size_of(d.owners))
	}
	d.has_documents, d.frames, d.frame_count, d.frame_serial, d.load_due = false, {}, 0, 0, false
	d.frames_due, d.frames_seen = false, html.ROOT + 1
	pictures_open(d)
	asks_open(d)
	players_open(d)
	base_open_page(d)
	d.stores = {}
	d.sockets, d.socket_serial = {}, 0
	d.workers, d.worker_serial, d.is_closing = {}, 0, false
	if tree_open(d); p != nil {
		d.tree = &p.d
		p.c.animated, p.c.animated_user_ptr = animated, d
		p.c.transitioned, p.c.transitioned_user_ptr = transitioned, d
		css.starts_clear(&p.c)
	}
	modules_open(d)
	canvas_open(d)
	classes_fill()
	js.vm_init(&d.vm, memory, seed) or_return
	vm := &d.vm
	vm.host_user_ptr, vm.host_roots, vm.host_sweep, vm.on_uncaught, vm.host_error = d, roots, sweep, uncaught, named_error_make
	vm.on_import, vm.import_user_ptr = import_asked, d
	if hooks.more != nil {
		vm.on_more = proc "contextless" (vm: ^VM, user_ptr: rawptr, bytes: int) -> int {
			h := &(^Dom)(user_ptr).hooks
			return h.more(h.user_ptr, bytes)
		}
	}
	if is_secure(address) {
		vm.get_subtle = crypto_get_subtle
	}
	customs_open(d)
	return window_make(d)
}

// The page goes on without scripts, and must not ask them any more. Before the memory of a Dom is given back, also of one that
// was never opened.
close :: proc "contextless" (d: ^Dom) {
	base_close(d)
	if d.view != nil {
		d.view.is_defined, d.view.has_state, d.view.has_flaw, d.view.defined_user_ptr = nil, nil, nil, nil
		d.view.trees.scripts, d.view.trees.changed, d.view.trees.adopted = nil, nil, nil
		d.view.c.animated, d.view.c.animated_user_ptr = nil, nil
		d.view.c.transitioned, d.view.c.transitioned_user_ptr = nil, nil
		css.starts_clear(&d.view.c)
	}
}

of :: #force_inline proc "contextless" (vm: ^VM) -> ^Dom {
	return (^Dom)(vm.host_user_ptr)
}

@(private)
doc :: #force_inline proc "contextless" (d: ^Dom) -> ^html.Document {
	return d.tree
}

// Fuel for what was looked at. A script that has none left ends at its next step, so this is for what ends soon by itself.
@(private)
spend :: #force_inline proc "contextless" (d: ^Dom, #any_int steps: int) {
	d.vm.fuel -= i64(steps)
}

// An attribute, with what it costs to look for it. One list of them can belong to very many nodes, as copies share it.
@(private)
attr_of :: proc "contextless" (d: ^Dom, id: Id, name: string) -> (value: string, ok: bool) {
	doc := doc(d)
	spend(d, doc.nodes[id].attr_count >> 2)
	return html.attr(doc, id, name)
}

// -- Wrappers --

// The tag of an object has what it is, and above that the first of its listeners.
@(private)
LISTENER_SHIFT :: 16

#assert(LISTENERS_MOST <= 1 << (32 - LISTENER_SHIFT))

@(private)
what_of :: #force_inline proc "contextless" (h: ^js.Host) -> What {
	return What(h.tag & (1 << LISTENER_SHIFT - 1))
}

@(private)
first_listener :: #force_inline proc "contextless" (h: ^js.Host) -> u16 {
	return u16(h.tag >> LISTENER_SHIFT)
}

@(private)
NODE_CLASS := js.Host_Class{trace = node_trace}
@(private)
RECORD_CLASS := js.Host_Class{trace = record_trace}

@(private)
ref_pack :: #force_inline proc "contextless" (r: html.Ref) -> rawptr {
	return rawptr(uintptr(r.id) | uintptr(r.serial) << 32)
}

@(private)
ref_unpack :: #force_inline proc "contextless" (h: ^js.Host) -> html.Ref {
	bits := uintptr(h.user_data)
	return {Id(bits & 0xFFFF_FFFF), u16(bits >> 32)}
}

@(private)
proto_of :: proc "contextless" (d: ^Dom, which: Interface) -> (proto: ^js.Object, ok: bool) {
	if d.protos[which] == nil {
		_, d.protos[which] = js.vm_class(&d.vm, &classes[which]) or_return
	}
	return d.protos[which], true
}

// What a script has for a node, or null for none
@(private)
wrap :: proc "contextless" (d: ^Dom, id: Id) -> (v: Value, ok: bool) {
	if id == 0 {
		return js.NULL, true
	}
	h := d.wrappers[id]
	if h == nil {
		own := Held{id, d.held}
		d.held = &own
		defer d.held = own.before
		proto := proto_of(d, interface_of(doc(d), id)) or_return
		h = js.vm_new_object(&d.vm, proto, ref_pack(html.ref_of(doc(d), id)), u32(What.Node), &NODE_CLASS)
		(h != nil) or_return
		d.wrappers[id] = h
		return js.object_value(h), true
	}
	return js.keep(&d.vm, js.object_value(h)), true // maybe no script has it any more
}

// The prototype for what a native makes for `new`. A script could give the class another one while the arguments are read.
@(private)
proto_for_new :: proc "contextless" (vm: ^VM) -> (proto: ^js.Object, ok: bool) {
	proto = js.vm_proto_for_new(vm) or_return
	js.keep(vm, js.object_value(proto))
	return proto, true
}

// The node that a value stands for, if it does
@(private)
node_in :: proc "contextless" (d: ^Dom, v: Value) -> (id: Id, ok: bool) {
	h := js.as_host(v) or_return
	if what_of(h) != .Node {
		return
	}
	id = html.find(doc(d), ref_unpack(h))
	return id, id != 0
}

@(private)
this_node :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, id: Id, ok: bool) {
	d = of(vm)
	has: bool
	id, has = node_in(d, this)
	return d, id, has || js.throw_type(vm, "Illegal invocation")
}

@(private)
this_element :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, id: Id, ok: bool) {
	d, id = this_node(vm, this) or_return
	return d, id, doc(d).nodes[id].kind == .Element || js.throw_type(vm, "Illegal invocation")
}

@(private)
arg_node :: proc "contextless" (vm: ^VM, args: []Value, index: int) -> (id: Id, ok: bool) {
	has: bool
	id, has = node_in(of(vm), js.arg(args, index))
	return id, has || js.throw_type(vm, "Argument %i is not a Node", index + 1)
}

// 0 for null and undefined
@(private)
arg_node_or_null :: proc "contextless" (vm: ^VM, args: []Value, index: int) -> (id: Id, ok: bool) {
	if index < len(args) && js.is_nullish(args[index]) {
		return 0, true
	}
	return arg_node(vm, args, index)
}

@(private)
need :: proc "contextless" (vm: ^VM, args: []Value, count: int) -> bool {
	return len(args) >= count || js.throw_type(vm, "%i arguments are needed, but there are only %i", count, len(args))
}

// -- Records --

@(private)
record_new :: proc "contextless" (d: ^Dom, which: Interface, what: What, class: ^js.Host_Class, values: ..Value) -> (h: ^js.Host, ok: bool) {
	proto := proto_of(d, which) or_return
	return record_on(d, proto, what, class, ..values)
}

@(private)
record_on :: proc "contextless" (d: ^Dom, proto: ^js.Object, what: What, class: ^js.Host_Class, values: ..Value) -> (h: ^js.Host, ok: bool) {
	record := js.array_of(&d.vm, ..values)
	(record != nil) or_return
	h = js.vm_new_object(&d.vm, proto, record, u32(what), class)
	return h, h != nil
}

@(private)
slot :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> ^Value {
	record := (^js.Array)(h.user_data)
	if uint(index) >= uint(record.count) {
		intrinsics.trap() // a mistake of ours: what is behind the record is none of the script's business
	}
	return &record.items[index]
}

@(private)
this_record :: proc "contextless" (vm: ^VM, this: Value, what: What) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	is_host: bool
	h, is_host = js.as_host(this)
	return of(vm), h, is_host && what_of(h) == what || js.throw_type(vm, "Illegal invocation")
}

// What a node has, so that no two of them are taken for each other. An Attr has the hash of its name with the highest bit.
@(private)
KIN_LIST, KIN_TOKENS, KIN_DATASET, KIN_ATTRS, KIN_STYLE, KIN_TIMELINE, KIN_IMPLEMENTATION :: 100, 200, 300, 301, 302, 303, 304

@(private)
kin_place :: proc "contextless" (d: ^Dom, h: ^js.Host, which: u32) -> ^Kin {
	return &d.kin[(uintptr(h) >> 4 * 31 + uintptr(which) * 7) % KIN_MOST]
}

// The object that was made for this before, or nil. It may have been forgotten, which a script can only notice if there are
// very many.
@(private)
kin_find :: proc "contextless" (d: ^Dom, h: ^js.Host, which: u32) -> ^js.Host {
	k := kin_place(d, h, which)
	if k.of != h || k.which != which {
		return nil
	}
	js.keep(&d.vm, js.object_value(k.host))
	return k.host
}

@(private)
kin_note :: proc "contextless" (d: ^Dom, h: ^js.Host, which: u32, made: ^js.Host) {
	kin_place(d, h, which)^ = {h, made, which}
}

// -- What the collector keeps --

@(private)
bit :: #force_inline proc "contextless" (bits: []u64, id: Id) -> bool {
	return bits[id / 64] >> (id % 64) & 1 != 0
}

// Where a node is in, also out of a <template>
@(private)
above :: #force_inline proc "contextless" (doc: ^html.Document, id: Id) -> Id {
	n := &doc.nodes[id]
	return n.content if n.kind == .Fragment else n.parent
}

// The next node within `top`, also in what a <template> has, and in shadow trees. `past_inner`: not in those of this one
@(private)
following_deep :: proc "contextless" (doc: ^html.Document, id, top: Id, past_inner := false) -> Id {
	if inner := html.inner(doc, id); inner != id && !past_inner {
		return inner
	}
	if first := doc.nodes[id].first; first != 0 {
		return first
	}
	for at := id; at != top && at != 0; {
		if next := doc.nodes[at].next; next != 0 {
			return next
		}
		is_content := doc.nodes[at].kind == .Fragment
		at = above(doc, at)
		if first := doc.nodes[at].first; is_content && first != 0 { // a <template> can have children of its own as well, and a host mostly has
			return first
		}
	}
	return 0
}

// Keeps the tree that a node is in, and in it the wrappers that a script would miss.
@(private)
node_keep :: proc "contextless" (d: ^Dom, id: Id) {
	doc := doc(d)
	top := id
	for at := id; at != 0; at = above(doc, at) {
		if bit(d.kept[:], at) {
			return // and so is all that it is in
		}
		d.kept[at / 64] |= 1 << (at % 64)
		top = at
	}
	if owner := owner_noted(d, top) if d.has_documents else 0; owner != 0 { // which a script can still ask for
		node_keep(d, owner)
	}
	for one := top; one != 0; one = following_deep(doc, one, top) {
		if h := d.wrappers[one]; h != nil {
			if js.vm_would_miss(h, d.protos[interface_of(doc, one)]) || first_listener(h) != 0 {
				js.vm_mark(&d.vm, js.object_value(h))
			}
		}
	}
}

@(private)
node_trace :: proc "contextless" (vm: ^VM, h: ^js.Host) {
	d := of(vm)
	node_keep(d, html.find(doc(d), ref_unpack(h)))
	listeners_mark(d, h)
}

@(private)
record_trace :: proc "contextless" (vm: ^VM, h: ^js.Host) {
	js.vm_mark(vm, js.object_value((^js.Array)(h.user_data)))
	listeners_mark(of(vm), h)
}

@(private)
roots :: proc "contextless" (vm: ^VM, user_ptr: rawptr) {
	d := (^Dom)(user_ptr)
	intrinsics.mem_zero(&d.kept, size_of(d.kept))
	node_keep(d, html.ROOT)
	for one := d.held; one != nil; one = one.before {
		node_keep(d, one.id)
	}
	for i := 0; d.view != nil; i += 1 {
		id := html.held(&d.view.parser, i) or_break
		node_keep(d, id)
	}
	for h, i in d.wrappers[:doc(d).node_count] {
		if h != nil && picture_keeps(d, Id(i)) {
			node_keep(d, Id(i))
		}
	}
	if d.names != nil {
		js.vm_mark(vm, js.object_value(d.names))
	}
	for list in ([?]^js.Array{d.marks, d.watchers, d.blobs, d.tracks_loading, d.animations, d.transitions, d.moments}) {
		if list != nil {
			js.vm_mark(vm, js.object_value(list))
		}
	}
	if d.sights != nil {
		js.vm_mark(vm, js.object_value(d.sights))
	}
	js.vm_mark(vm, d.sights_run)
	if d.selection != nil {
		js.vm_mark(vm, js.object_value(d.selection))
	}
	editing_mark(d)
	for l in d.listeners[1:max(d.listener_count, 1)] { // nobody else may have the MediaQueryList that a script listens to
		if l.host != nil && what_of(l.host) == .Media {
			js.vm_mark(vm, js.object_value(l.host))
		}
	}
	js.vm_mark(vm, d.observers_due)
	frames_mark(d)
	modules_mark(d)
	customs_mark(d)
	sheets_mark(d)
	js.vm_mark(vm, d.fonts)
	shadows_mark(d)
	canvas_mark(d)
	js.vm_mark(vm, d.observers_run)
	js.vm_mark(vm, d.size_functions[0])
	js.vm_mark(vm, d.size_functions[1])
	for w in d.watches {
		if w.observer != nil && html.find(doc(d), w.node) != 0 {
			js.vm_mark(vm, js.object_value(w.observer))
			js.vm_mark(vm, w.filter)
		}
	}
	for s in d.states {
		if s.is_there {
			js.vm_mark(vm, s.value)
		}
	}
	asks_mark(d)
	players_mark(d)
	sockets_mark(d)
	base_mark(d)
	stores_mark(d)
	workers_mark(d)
	js.vm_mark(vm, d.event)
	js.vm_mark(vm, d.script)
	js.vm_mark(vm, d.runner)
	for &t in d.timers {
		if t.id != 0 {
			js.vm_mark(vm, t.callback)
			js.vm_mark(vm, t.args)
		}
	}
}

@(private)
sweep :: proc "contextless" (vm: ^VM, user_ptr: rawptr) {
	d := (^Dom)(user_ptr)
	doc := doc(d)
	is_gone :: proc "contextless" (vm: ^VM, h: ^js.Host) -> bool {
		return h != nil && !js.vm_is_marked(vm, js.object_value(h))
	}
	for &l, i in d.listeners[1:d.listener_count] {
		if is_gone(vm, l.host) {
			l = {next = d.listener_free} // and so are all others of that host
			d.listener_free = u16(i + 1)
		} else if is_gone(vm, l.signal) {
			l.signal = nil
		}
	}
	for &k in d.kin {
		if is_gone(vm, k.of) || is_gone(vm, k.host) {
			k = {}
		}
	}
	for &h in d.wrappers[:doc.node_count] {
		if is_gone(vm, h) {
			h = nil
		}
	}
	for &w in d.watches {
		if is_gone(vm, w.observer) {
			w = {}
		}
	}
	lives_sweep(d)
	for id in html.ROOT + 1 ..< Id(doc.node_count) {
		if d.is_changing {
			break
		}
		if n := &doc.nodes[id]; n.kind != .Free && above(doc, id) == 0 && !bit(d.kept[:], id) {
			html.tree_free(doc, id)
		}
	}
	players_sweep(d)
	for &word, i in d.fresh {
		for left := word; left != 0; left &= left - 1 {
			at := uint(intrinsics.count_trailing_zeros(left))
			if doc.nodes[i * 64 + int(at)].tag != .Script {
				word &~= 1 << at
				d.fresh_count -= 1
			}
		}
	}
	when js.COLLECT_EVERY == 0 { // as in lib:web/js, where a collection costs fuel too
		spend(d, doc.node_count / 2)
	}
}

// -- Room --

// Frees what no script has any more, when there is no room in the page.
@(private)
room_make :: proc "contextless" (d: ^Dom) {
	js.vm_gc(&d.vm)
	page.room_make(d.view)
	spend(d, doc(d).node_count + doc(d).attr_count + doc(d).used / 16)
}

@(private)
no_room :: proc "contextless" (d: ^Dom) -> bool {
	doc := doc(d)
	message := "The page has too much text"
	if len(doc.nodes) - doc.node_count < 8 {
		message = "The page has too many elements"
	} else if len(doc.attrs) - doc.attr_count < 8 {
		message = "The page has too many attributes"
	}
	return js.throw_range(&d.vm, message)
}

/*
The text of a string. If that is not ASCII, it is put at the end of the memory for the text of the page, where it is until
the native returns. `taken` is how much is in use there, so that there can be several. What copies them into the page writes
from the other side, and could reach the second one while it writes the first: so it wants to know `taken` as well.
*/
@(private)
text_take :: proc "contextless" (d: ^Dom, s: ^js.String, taken: ^int, halves := false) -> (text: string, ok: bool) {
	size := js.string_bytes(s)
	if size == 0 {
		return js.string_text(s, nil), true
	}
	spend(d, size / 64)
	return js.string_text(s, bytes_take(d, size, taken) or_return, halves), true
}

@(private)
bytes_take :: proc "contextless" (d: ^Dom, size: int, taken: ^int) -> (bytes: []u8, ok: bool) {
	doc := doc(d)
	for again in 0 ..< 2 {
		end := len(doc.bytes) - taken^
		if end - size >= doc.used {
			taken^ += size
			return doc.bytes[end - size:end], true
		}
		if again == 0 {
			room_make(d)
		}
	}
	return nil, no_room(d)
}

// Keeps what `text_take` has put at the end from being written over, until `tail_open`.
@(private)
tail_close :: proc "contextless" (d: ^Dom, taken: int) -> (all: []u8) {
	doc := doc(d)
	all = doc.bytes
	doc.bytes = all[:len(all) - taken]
	return
}

@(private)
tail_open :: proc "contextless" (d: ^Dom, all: []u8) {
	doc(d).bytes = all
}

// The argument as text. Only once all arguments were converted, as that can run a script.
@(private)
arg_string :: proc "contextless" (vm: ^VM, args: []Value, index: int) -> (s: ^js.String, ok: bool) {
	return js.to_string(vm, js.arg(args, index))
}

// A name for an element or attribute, in small letters if `folds`
@(private)
name_take :: proc "contextless" (s: ^js.String, buffer: ^[256]u8, folds: bool) -> (name: string, fits: bool) {
	if int(s.length) * 3 > len(buffer) {
		return
	}
	text := js.string_text(s, buffer[:])
	copy(buffer[:], text)
	if folds {
		for &c in buffer[:len(text)] {
			c = html.lower(c)
		}
	}
	return string(buffer[:len(text)]), true
}

@(private)
text_value :: proc "contextless" (vm: ^VM, text: string, halves := false) -> (v: Value, ok: bool) {
	spend(of(vm), len(text) / 64)
	s := js.string_new(vm, text, halves)
	return js.string_value(s), s != nil
}

@(private)
text_or_null :: proc "contextless" (vm: ^VM, text: string, has: bool) -> (v: Value, ok: bool) {
	if !has {
		return js.NULL, true
	}
	return text_value(vm, text)
}

// -- Errors --

// https://webidl.spec.whatwg.org/#dfn-error-names-table
@(private)
Error :: enum u8 {
	Hierarchy_Request,
	Not_Found,
	Not_Supported,
	In_Use_Attribute,
	Syntax,
	Invalid_State,
	Invalid_Character,
	Index_Size,
	Invalid_Node_Type,
	Wrong_Document,
	Namespace,
	Abort,
	No_Modification_Allowed,
	Invalid_Access,
	Security,
	Quota_Exceeded,
	Data_Clone,
	Network,
	Timeout,
	Not_Allowed,
	Constraint,
	Data,
	Transaction_Inactive,
	Operation,
	Type_Mismatch,
	Read_Only,
	Version,
	Unknown,
}

@(private, rodata)
ERROR_NAMES := [Error]string {
	.Hierarchy_Request = "HierarchyRequestError",
	.Not_Found = "NotFoundError",
	.Not_Supported = "NotSupportedError",
	.In_Use_Attribute = "InUseAttributeError",
	.Syntax = "SyntaxError",
	.Invalid_State = "InvalidStateError",
	.Invalid_Character = "InvalidCharacterError",
	.Index_Size = "IndexSizeError", .Invalid_Node_Type = "InvalidNodeTypeError", .Wrong_Document = "WrongDocumentError",
	.Namespace = "NamespaceError",
	.Abort = "AbortError",
	.No_Modification_Allowed = "NoModificationAllowedError",
	.Invalid_Access = "InvalidAccessError",
	.Security = "SecurityError",
	.Quota_Exceeded = "QuotaExceededError",
	.Data_Clone = "DataCloneError",
	.Network = "NetworkError",
	.Timeout = "TimeoutError",
	.Not_Allowed = "NotAllowedError",
	.Constraint = "ConstraintError",
	.Data = "DataError",
	.Transaction_Inactive = "TransactionInactiveError",
	.Operation = "OperationError",
	.Type_Mismatch = "TypeMismatchError",
	.Read_Only = "ReadOnlyError",
	.Version = "VersionError",
	.Unknown = "UnknownError",
}

@(private)
error_make :: proc "contextless" (d: ^Dom, error: Error, message: string) -> (v: Value, ok: bool) {
	vm := &d.vm
	text := text_value(vm, message) or_return
	name := text_value(vm, ERROR_NAMES[error]) or_return
	h := record_new(d, .Dom_Exception, .Error, &RECORD_CLASS, text, name) or_return
	return js.object_value(h), true
}

// For what the engine throws itself, as a value that cannot be cloned
@(private)
named_error_make :: proc "contextless" (vm: ^VM, user_ptr: rawptr, name, message: string) -> (v: Value, ok: bool) {
	for one, error in ERROR_NAMES {
		if one == name {
			return error_make((^Dom)(user_ptr), error, message)
		}
	}
	return js.UNDEFINED, false
}

// Always false, for `return`
@(private)
throw_dom :: proc "contextless" (d: ^Dom, error: Error, message: string) -> bool {
	v := error_make(d, error, message) or_return
	return js.throw(&d.vm, v)
}