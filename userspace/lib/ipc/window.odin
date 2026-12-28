#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:strconv"
import "lib:strings"
import "lib:sys"

/*
Windows: a program shares one region with the window manager, a Window and behind it its picture. It
draws, and gets keys, the mouse and the size it should have. Services 5
*/

Event_Kind :: enum u8 {
	None,
	Key, // `code` is a HID usage
	Button, // `code` is its number, x and y where the pointer is
	Motion, // to where the pointer is now
	Motion_Relative, // by that much, while the window holds the mouse, see mouse_capture
	Wheel, // y lines up
	Focus, // the keys come here from now on. `code` has Caps Lock and Num Lock, see keys.locks
	Blur, // the keys go elsewhere now, so none is down any more
	Close, // the user asks for the end
	Paste, // the user gives the text in `clip`
	Pad, // a button of a game pad: `code` is a Pad_Button
	Stick, // of a game pad, 0 the left and 1 the right one. x and y tell where it is, right and down up to 32704
	Drop, // the user lets files go here, to which there are connections by now: x and y as with a Button
	Point, // from a Remote, to the window manager: the pointer goes to x, y on the screen
	Day, // to `calendar`: the user wants to see the day `y` % 100 of the month `y` / 100 of the year `x`
	Chosen, // the answer to the Choice with the number `x`: `code` files, to which there are connections by now. 0: none
}

// By where they are, as every maker prints something else on them. All pads together are one.
Pad_Button :: enum u8 {
	None,
	South, East, West, North, // of the four under the right thumb
	Shoulder_Left, Shoulder_Right,
	Trigger_Left, Trigger_Right,
	Select, Start,
	Stick_Left, Stick_Right, // pressed down
	Home,
	Pad_Up, Pad_Down, Pad_Left, Pad_Right,
}

STICKS :: 2

Event :: struct {
	kind: Event_Kind,
	code: u8,
	down: bool,
	x, y: i16,
}

EVENTS_MOST :: 256

Events :: struct {
	pushed: u64,
	popped: u64,
	items:  [EVENTS_MOST]Event,
}

CLIP_BYTES_MOST :: 64 * 1024 // our choice

Clip :: struct {
	count: u32,
	bytes: [CLIP_BYTES_MOST]u8,
}

SETTINGS_FILE :: "settings.ini" // on the first volume that can be written
ALARMS_FILE   :: "alarms.ini" // the same, of `clock`. Services 91
WELCOME_FILE  :: "samples/welcome.html" // on the system volume, for `browse`
SETTINGS_NETWORK :: "network" // an argument for `settings`: the section to begin with
SAMPLE_FILE   :: "samples/voluspa_edda.pdf" // there as well, for `read`
UPDATE_FOLDER :: ".ragnarok/update" // on the first volume that can be written: files of a new system, with '+' for '/' in their names. Services 73
MESH_FILE       :: ".ragnarok/mesh.ini" // there as well. With it the machine is part of a mesh. Services 76
NODE_KEY_FILE   :: ".ragnarok/node.key" // there as well: its key in that, 64 digits
PUPPET_KEY_FILE :: ".ragnarok/puppet.key" // there as well: 32 bytes. With it the machine can be driven over the network. Security 3.24

// What the user has chosen, as far as programs need it. See lib:system/settings, which keeps it
Preferences :: struct {
	theme:           u32, // a theme.Name
	repeat_first_ms: u32, // until a key that is held repeats, and between two of them. 0: as usual
	repeat_next_ms:  u32,
	utc_offset_min:  i32, // of the user now
	city:            u32, // whose clock that is, and 1 more than its place in time.CITIES. 0: none, the offset is always the same
	hour_24:         b32,
}

// Something for a user who may look elsewhere. The window manager shows it for a while. Services 5.17
NOTES      :: 4 // our choice: that can wait for it
NOTE_BYTES :: 160 // our choice

// Files that the user takes to another window. Services 5.21
DRAG_BYTES :: 2048 // our choice
DROPS_MOST :: 8 // our choice: files and folders at once

Drag :: struct {
	text_count:  u32,
	text:        [DRAG_BYTES]u8, // as in a Run: a mark, the number of our connection, a path below it, and a 0
	label_count: u32,
	label:       [48]u8, // ASCII, for beside the pointer
}

// A file or folder that a program asks the user for, by way of the window manager. Services 5.30
Choice :: struct {
	kind:          Choice_Kind,
	writes:        b32, // not Save: it wants to change them as well
	endings_count: u32,
	endings:       [ENDINGS_BYTES]u8, // of the files that fit, with a space between, such as ".png .jpg". None: all do
	name_count:    u32,
	name:          [NAME_BYTES_MOST]u8, // Save: one that the user may take
}

Choice_Kind :: enum u32 {
	Open,
	Open_Many, // up to DROPS_MOST
	Save, // it need not be there yet, and the user knows if it is
	Asked, // the one before, in memory that the window has no more. It only wants the answer to that
	Folder, // with all below it
}

ENDINGS_BYTES :: 128 // our choice

LEAD_BYTES :: 1024 // our choice: so that a card on the screen has room for all of it

// Something outside of a program that it leads the user to, by way of the window manager. Services 5.31
Lead :: struct {
	kind:  Lead_Kind,
	count: u32,
	text:  [LEAD_BYTES]u8,
}

Lead_Kind :: enum u32 {
	Address, // of the web. The user sees all of it before `browse` opens it
	Place, // a file or a folder, such as 1:/notes/a.md, which `files` shows
}

// Whether that is an address of the web that shows as what it is, and which part of it is the host. Only characters that
// one can see, and nothing in front of the host that could be taken for it. A browser reads \ as /, as this does not.
// https://url.spec.whatwg.org/#invalid-reverse-solidus
address_read :: proc "contextless" (text: string) -> (host: string, ok: bool) {
	rest := ""
	switch {
	case strings.starts_fold(text, "https://"): rest = text[len("https://"):]
	case strings.starts_fold(text, "http://"):  rest = text[len("http://"):]
	}
	if rest == "" || len(text) > LEAD_BYTES {
		return
	}
	end := len(rest)
	for i in 0 ..< len(rest) {
		c := rest[i]
		if c <= ' ' || c > '~' || c == '\\' {
			return
		}
		if end == len(rest) && (c == '/' || c == '?' || c == '#') {
			end = i
		}
	}
	host = rest[:end]
	return host, host != "" && host[0] != ':' && !has(host, '@') && !has(host, '%')
}

// What a window does with files that are let go over it
Accepts :: enum u32 {
	None,
	Reads,
	Writes, // it can change them as well, as far as whoever they come from can
}

Note :: struct {
	count:  u32,
	failed: b32,
	text:   [NOTE_BYTES]u8, // ASCII
}

// What a guide to the desktop can wait for, and do in place of the user. Services 75
Deed :: enum u32 {
	Bar, // another workspace, or a click on the bar
	Launcher,
	Float,
	Terminal,
	Browse,
	Read, // a document is on show
	Picture, // of the screen
	Settings, // only a wish: nothing waits for it
}

// Between the window manager and the one program in the corner of the screen
Corner :: struct {
	// By the window manager
	focus:  Name, // the program with the keys. Never its title
	deeds:  [Deed]u32, // how often each was done
	// By the program
	wish:   Deed, // to do it. Only the first one after each click in the corner counts
	wishes: u32, // rises with each
}

// Where a window is, for a window manager that has to start again. A program could change it, and only its own window
// would be elsewhere then.
Kept :: struct {
	known:     b32,
	workspace: u32,
	floats:    b32,
	focused:   b32, // the last on that workspace with the keys
	shown:     b32, // that workspace has them now
	place:     [4]i32, // if it floats or did: x, y, width and height, from the corner of its monitor
}

Window :: struct #align (4096) {
	// By the window manager
	events:        Events,
	preferences:   Preferences, // before the first size
	width, height: u32, // the size it should have
	text_size:     u32, // pixels for one em
	pasted:        Clip,
	// By the program
	drawn_width:   u32, // the size of the picture, whose rows follow each other without gaps
	drawn_height:  u32,
	changed:       u64, // rows, see window_change
	title_count:   u32,
	title:         [64]u8, // ASCII
	copies:        u32, // rises when `copied` has something new for the clipboard
	copied:        Clip,
	pastes:        u32, // rises to ask for a Paste, which only a program with the clipboard and the keys gets
	captures:      b32, // it would like to hold the mouse, see mouse_capture
	saves:         u32, // rises when it has changed the file with the settings. That is read again then, and no more
	notes:         u32, // rises with each in `note`, which go around
	note:          [NOTES]Note,
	drags:         u32, // rises when the user begins to drag what is in `drag`
	drag:          Drag,
	accepts:       Accepts,
	plays:         b32, // there is sound from it, and the title says what
	corner:        Corner, // if it is there: its pixels are 0xAARRGGBB then, and their number is up to the program
	using cost:    Cost, // see window_drawn
	// What came later is at the end, so that programs from before it still fit
	kept:          Kept, // by the window manager
	shown:         Shown, // by both
	choices:       u32, // rises when the program asks for what is in `choice`
	choice:        Choice,
	picks:         u32, // by the program that the window manager has the user choose with: rises when that is in `drag`
	leads:         u32, // rises when the program wants the user to see what is in `lead`
	lead:          Lead,
	begins:        u32, // by the launcher: rises when it starts what the user has chosen. For all others it does nothing
	begun:         u32, // the run, if it has asked init itself, or 0: what its status says when it ends
	choice_number: i16, // by the program: of `choice`, for the answer
}

// What the pictures of a program cost it, as it says itself.
Cost :: struct {
	draws:     u64, // pictures that had something new
	last_us:   u32, // the last one, from its beginning until it was shown
	max_us:    u32,
	rows_last: u32, // of pixels, that it said are new
}

// All of the screen as one picture: from a program that draws what is behind the windows, or for one that
// saves what is to be seen, or a part of it. Its pixels follow it, as with a Window. Services 17
Picture :: struct #align (4096) {
	// By whoever draws it
	width, height: u32,
	ready:         b32,
	// By whoever wants to have a picture of the screen
	part:          [4]i32, // x, y, width and height. Zeroes: all of it
	wished:        b32, // that is there
}

picture_pixels :: proc "contextless" (p: ^Picture) -> [^]u32 {
	return ([^]u32)(uintptr(p) + size_of(Picture))
}

IMAGE_BYTES :: 8 << 20 // our choice: the largest picture on the clipboard, 1920 x 1080 and a little more

// Whether a picture of that size, which the other side has told, is all in the memory that it has.
picture_fits :: proc "contextless" (width, height: int, pages: u32) -> bool {
	return width > 0 && height > 0 && width <= 1 << 15 && height <= 1 << 15 &&
	       width * height * size_of(u32) <= int(pages) * sys.PAGE_BYTES - size_of(Picture)
}

pixels :: proc "contextless" (w: ^Window) -> [^]u32 { // 0x00RRGGBB
	return ([^]u32)(uintptr(w) + size_of(Window))
}

// False if the other side is so far behind that no more than `keep` places are free.
event_push :: proc "contextless" (e: ^Events, event: Event, keep: u64 = 0) -> bool {
	at := e.pushed
	if at - intrinsics.atomic_load(&e.popped) >= EVENTS_MOST - keep {
		return false
	}
	e.items[at % EVENTS_MOST] = event
	intrinsics.atomic_store(&e.pushed, at + 1)
	return true
}

event_pop :: proc "contextless" (e: ^Events) -> (event: Event, ok: bool) {
	at := e.popped
	if at == intrinsics.atomic_load(&e.pushed) {
		return
	}
	event = e.items[at % EVENTS_MOST]
	intrinsics.atomic_store(&e.popped, at + 1)
	return event, true
}

// Says that rows of the picture are new, which adds to what was not taken yet.
window_change :: proc "contextless" (w: ^Window, top, end: int) {
	old := intrinsics.atomic_load(&w.changed)
	for {
		new := u64(top) << 32 | u64(end)
		if old != 0 {
			new = min(new >> 32, old >> 32) << 32 | max(new & 0xFFFF_FFFF, old & 0xFFFF_FFFF)
		}
		seen, ok := intrinsics.atomic_compare_exchange_strong(&w.changed, old, new)
		if ok {
			return
		}
		old = seen
	}
}

window_change_take :: proc "contextless" (w: ^Window) -> (top, end: int) {
	rows := intrinsics.atomic_exchange(&w.changed, 0)
	return int(rows >> 32), int(rows & 0xFFFF_FFFF)
}

// What windows there are, for whoever drives the desktop from outside, and what it costs to show them, for
// whoever has the telemetry. Only the window manager writes either. Services 5.14
DESKTOP_WINDOWS :: 44

Desktop :: struct #align (4096) {
	version: u64, // rises with every change, and is odd meanwhile
	using now: Desktop_State,
}

Desktop_State :: struct {
	width, height: u32, // of the screen
	count:         u32,
	windows:       [DESKTOP_WINDOWS]Desktop_Window,
	// These, and the cost of each window: only with the telemetry, which has no titles instead
	frames:             u64,
	pixels_flushed:     u64, // of all frames together
	compose_last_us:    u32,
	compose_max_us:     u32,
	flush_wait_last_us: u32, // until the card was done with the last one that it is done with
}

Desktop_Window :: struct {
	id:            u32,
	workspace:     Workspace,
	focused:       b32, // it has the keys
	x, y:          i32, // of its picture
	width, height: u32, // 0 if it is not to be seen
	title_count:   u32,
	title:         [64]u8, // ASCII
	using cost:    Cost,
}

// What whoever drives the machine from outside shares with the window manager. Services 24.6
Remote :: struct #align (4096) {
	desktop: Desktop, // by the window manager
	events:  Events, // to it, as if they came from a keyboard and a mouse
	room:    u64, // by the window manager: how many keys the window that gets them has room for, and above ROOM_BITS how many of `events` it had taken by then
	shown:   Remote_Shown,
}

ROOM_BITS  :: 16
ROOM_NEVER :: 1 << ROOM_BITS - 1 // in place of the room: what was typed was dropped, and so is what follows it

Workspace :: enum u32 { // below these: its number, from 0
	Scratchpad = 10,
	Minimized,
	Overlay, // above all of them
}

DESKTOP_TRIES :: 1000 // our choice: many times as long as one desktop_write

// What the window manager last told, never half of it: if it is stopped in the middle of writing, this is what was read
// the time before. All 0 if there is none.
desktop_read :: proc "contextless" (d: ^Desktop) -> ^Desktop_State {
	@(static) state, copied: Desktop_State
	if d == nil {
		state = {}
		return &state
	}
	for _ in 0 ..< DESKTOP_TRIES {
		version := intrinsics.atomic_load_explicit(&d.version, .Acquire)
		if version & 1 == 0 {
			copied = d.now
			intrinsics.atomic_thread_fence(.Acquire) // the copy is made before the version is read again
			if intrinsics.atomic_load_explicit(&d.version, .Relaxed) == version {
				state = copied
				state.count = min(state.count, len(state.windows))
				break
			}
		}
		intrinsics.cpu_relax()
	}
	return &state
}

desktop_write :: proc "contextless" (d: ^Desktop, state: ^Desktop_State) {
	version := intrinsics.atomic_load_explicit(&d.version, .Relaxed) | 1
	intrinsics.atomic_store_explicit(&d.version, version, .Relaxed)
	intrinsics.atomic_thread_fence(.Release) // it is odd before anything changes
	d.now = state^
	intrinsics.atomic_store_explicit(&d.version, version + 1, .Release)
}

// -- The program's side --

g_window: ^Window
g_window_peer: sys.Handle
@(private)
g_window_region: sys.Handle
@(private)
g_window_pages: u64
@(private)
g_window_pixels: int // that fit
g_window_id: u32 // as the window manager knows it
g_window_corner: bool // it is in the corner of the screen
g_window_clipboard: bool // it can use the clipboard. What the user picks from its history comes without that as well
@(private)
g_window_stale: bool // see window_repaint

// Takes the window, or more memory for the same one: then only its title and its wish for the mouse stay, and all is
// drawn anew.
window_open :: proc "contextless" (m: ^Message) {
	new := connect(Window, m)
	if old := g_window; old != nil {
		if new == nil {
			connection_drop(m)
			return
		}
		new.title, new.title_count, new.captures, new.accepts = old.title, old.title_count, old.captures, old.accepts
		new.plays = old.plays
		connection_close(old, g_window_pages, g_window_region, g_window_peer)
	}
	g_window, g_window_peer, g_window_region, g_window_pages = new, m.peer, m.region, u64(m.pages)
	g_window_id, g_window_corner, g_window_clipboard = m.id, bool(m.corner), bool(m.clipboard)
	g_window_pixels = (int(m.pages) * sys.PAGE_BYTES - size_of(Window)) / size_of(u32)
}

// Takes on the size that the window manager wants. `new`: the picture is another one, all of it to draw.
// Not ok while there is no size. If it is drawn elsewhere first, `later`, then window_resized has to follow.
window_resize :: proc "contextless" (later := false) -> (width, height: int, new, ok: bool) {
	w := g_window
	width, height = int(intrinsics.volatile_load(&w.width)), int(intrinsics.volatile_load(&w.height))
	if width <= 0 || height <= 0 || width > 1 << 15 || height > 1 << 15 || width * height > g_window_pixels {
		return
	}
	new = width != int(w.drawn_width) || height != int(w.drawn_height) || g_window_stale
	g_window_stale = false
	if new && !later {
		window_blank()
		window_resized(width, height)
	}
	return width, height, new, true
}

// No row is read from here on, so that none is at the wrong width.
window_blank :: proc "contextless" () {
	intrinsics.atomic_store_explicit(&g_window.drawn_width, 0, .Relaxed)
	intrinsics.atomic_thread_fence(.Release) // before any new pixel
}

// Whoever reads the new width, with .Acquire, also sees the height and the pixels.
window_resized :: proc "contextless" (width, height: int) {
	g_window.drawn_height = u32(height)
	intrinsics.atomic_store_explicit(&g_window.drawn_width, u32(width), .Release)
}

// How many pixels the window can ever have: those of the screen.
window_pixels_most :: proc "contextless" () -> int {
	return g_window_pixels
}

// Pixels for one em. It can change with the size.
window_text_size :: proc "contextless" () -> int {
	return int(clamp(intrinsics.volatile_load(&g_window.text_size), 8, 48))
}

window_preferences :: proc "contextless" () -> Preferences {
	return intrinsics.volatile_load(&g_window.preferences)
}

// The next picture is a new one, as if it had another size.
window_repaint :: proc "contextless" () {
	g_window_stale = true
}

// Tells the window manager that the file with the settings is another one.
settings_saved :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.saves, 1)
	sys.event_raise(g_window_peer)
}

// Shows what was drawn since the last time.
window_show :: proc "contextless" (top, end: int) {
	window_change(g_window, top, end)
	sys.event_raise(g_window_peer)
}

// Counts a picture that was begun then. Before window_show, so that the window manager sees it with that.
window_drawn :: proc "contextless" (began_us: u64, rows: int) {
	w := g_window
	w.last_us = u32(now_us() - began_us)
	w.max_us = max(w.max_us, w.last_us)
	w.rows_last = u32(rows)
	w.draws += 1
}

// Says something that the user should see, wherever they are. Not for what the window shows anyway.
window_note :: proc "contextless" (parts: ..string, failed := false) {
	w := g_window
	if w == nil {
		return
	}
	note := &w.note[w.notes % NOTES]
	count := 0
	for part in parts {
		count += ascii_put(note.text[count:], part)
	}
	note.count, note.failed = u32(count), b32(failed)
	intrinsics.atomic_store(&w.notes, w.notes + 1)
	sys.event_raise(g_window_peer)
}

window_title :: proc "contextless" (text: string) {
	w := g_window
	w.title_count = u32(ascii_put(w.title[:], text))
}

// Writes text as the window manager shows it, which is in ASCII only: other characters as what is nearest to them. Ends
// at a whole one if there is no room for more.
@(private)
ascii_put :: proc "contextless" (into: []u8, text: string) -> (count: int) {
	for character in text {
		one := [1]u8{ascii_fold(character)}
		letters := string(one[:])
		switch character { // those that are written as several
		case 'Þ':      letters = "Th"
		case 'þ':      letters = "th"
		case 'Æ', 'Ǽ': letters = "Ae"
		case 'æ', 'ǽ': letters = "ae"
		case 'Œ':      letters = "Oe"
		case 'œ':      letters = "oe"
		case 'ß':      letters = "ss"
		case '…':      letters = "..."
		case '→':      letters = "->"
		}
		if len(letters) > len(into) - count {
			break
		}
		count += copy(into[count:], letters)
	}
	return
}

@(private)
ascii_fold :: proc "contextless" (r: rune) -> u8 {
	if r >= ' ' && r <= '~' {
		return u8(r)
	}
	switch r {
	case '\u00A0':                         return ' '
	case '\u2010' ..= '\u2015', '\u2212': return '-' // dashes and minus
	case '\u2018' ..= '\u201B':            return '\''
	case '\u201C' ..= '\u201F', '«', '»': return '"'
	case '·', '•': return '*'
	case '×':      return 'x'
	case 'Ð', 'Đ': return 'D'
	case 'ð', 'đ': return 'd'
	case 'Ø', 'Ǫ', 'Ō', 'Ő': return 'O'
	case 'ø', 'ǫ', 'ō', 'ő': return 'o'
	case 'Ł':           return 'L'
	case 'ł':           return 'l'
	case 'Ć', 'Č':      return 'C'
	case 'ć', 'č':      return 'c'
	case 'Ś', 'Š':      return 'S'
	case 'ś', 'š':      return 's'
	case 'Ź', 'Ż', 'Ž': return 'Z'
	case 'ź', 'ż', 'ž': return 'z'
	case 'À' ..= 'Å': return 'A'
	case 'à' ..= 'å': return 'a'
	case 'Ç':         return 'C'
	case 'ç':         return 'c'
	case 'È' ..= 'Ë': return 'E'
	case 'è' ..= 'ë': return 'e'
	case 'Ì' ..= 'Ï': return 'I'
	case 'ì' ..= 'ï': return 'i'
	case 'Ñ':         return 'N'
	case 'ñ':         return 'n'
	case 'Ò' ..= 'Ö': return 'O'
	case 'ò' ..= 'ö': return 'o'
	case 'Ù' ..= 'Ü': return 'U'
	case 'ù' ..= 'ü': return 'u'
	case 'Ý':         return 'Y'
	case 'ý', 'ÿ':    return 'y'
	}
	return '?'
}

// Asks to hold the mouse, or lets go of it: no pointer is seen then, and the mouse tells by how much it moved instead
// of where it is. That is a wish, which stays. It holds from a key or a click in the window until the user presses
// Super or the keys go elsewhere, and there is nothing to be told: a Motion_Relative only comes while it holds.
mouse_capture :: proc "contextless" (wish: bool) {
	if bool(g_window.captures) != wish {
		intrinsics.volatile_store(&g_window.captures, b32(wish))
		sys.event_raise(g_window_peer)
	}
}

// Says whether it plays what the title says.
window_playing :: proc "contextless" (plays: bool) {
	if bool(g_window.plays) != plays {
		intrinsics.volatile_store(&g_window.plays, b32(plays))
		sys.event_raise(g_window_peer)
	}
}

// Says which files can be let go here.
drop_accept :: proc "contextless" (accepts: Accepts) {
	intrinsics.volatile_store(&g_window.accepts, accepts)
}

// Puts together what the user drags out of the window: drag_begin, drag_give for each, and drag_show, all while the
// button is down. Whoever gets it in the end gets connections to just these, by way of init.
drag_begin :: proc "contextless" (label: string) {
	d := &g_window.drag
	d.text_count, d.label_count = 0, u32(ascii_put(d.label[:], label))
}

// False if there is no room for it.
drag_give :: proc "contextless" (f: ^Files, path: string, folder: bool) -> bool {
	d := &g_window.drag
	number: [20]u8
	digits := strconv.format_u64(&number, u64(f.id))
	if int(d.text_count) + len(digits) + len(path) + 3 > len(d.text) {
		return false
	}
	for part in ([5]string{"\x02" if folder else "\x01", digits, ":", path, "\x00"}) {
		d.text_count += u32(copy(d.text[d.text_count:], part))
	}
	return true
}

drag_show :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.drags, 1)
	sys.event_raise(g_window_peer)
}

// Says that the files put together by drag_begin and drag_give are what the user has chosen. Only the window manager's
// own chooser is heard.
picks_show :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.picks, 1)
	sys.event_raise(g_window_peer)
}

// Asks the user for a file or folder. The answer is always a Chosen with that number, and nothing more can be asked before it. It
// counts as one without a file unless the window has the keys and the user has just pressed one or clicked there. It can
// come twice if the window manager starts again or the window gets larger memory, so each wish needs another number, and
// after larger memory the program asks for the answer with .Asked and the same one. Security 3.32
choice_ask :: proc "contextless" (kind: Choice_Kind, number: i16, endings := "", name := "", writes := false) {
	c := &g_window.choice
	g_window.choice_number = number
	c.kind, c.writes = kind, b32(writes)
	c.endings_count, c.name_count = u32(copy(c.endings[:], endings)), u32(copy(c.name[:], name))
	intrinsics.atomic_add(&g_window.choices, 1)
	sys.event_raise(g_window_peer)
}

// Leads the user to an address of the web, which they see and have to agree to, or to a file or folder in `files`. The
// program does not learn what comes of it. False if it cannot be shown. As with a choice, it counts only if the window
// has the keys and the user has just pressed one or clicked there. Security 3.35
lead :: proc "contextless" (kind: Lead_Kind, text: string) -> bool {
	l := &g_window.lead
	if _, ok := address_read(text); len(text) > len(l.text) || kind == .Address && !ok {
		return false
	}
	l.kind, l.count = kind, u32(copy(l.text[:], text))
	intrinsics.atomic_add(&g_window.leads, 1)
	sys.event_raise(g_window_peer)
	return true
}

// From the launcher: what the user types from here on is for the window of that run, or of what our status names if it is 0.
// Take no more events after that. Services 5.32
begins_tell :: proc "contextless" (run: u32 = 0) {
	g_window.begun = run
	intrinsics.atomic_add(&g_window.begins, 1)
	sys.event_raise(g_window_peer)
}

// Offers text to the clipboard.
clip_copy :: proc "contextless" (text: []u8) {
	w := g_window
	w.shown.told = 0 // what was there is no answer any more
	w.copied.count = u32(copy(w.copied.bytes[:], text))
	intrinsics.atomic_add(&w.copies, 1)
	sys.event_raise(g_window_peer)
}

// Asks for what is on the clipboard, which comes as a Paste. It counts only if the window has the keys and the user has
// just pressed one or clicked there. Security 3.9
clip_request :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.pastes, 1)
	sys.event_raise(g_window_peer)
}

// What came with a Paste.
clip_pasted :: proc "contextless" () -> []u8 {
	return g_window.pasted.bytes[:min(g_window.pasted.count, CLIP_BYTES_MOST)]
}
