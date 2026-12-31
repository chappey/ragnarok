#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:strconv"
import "lib:strings"
import "lib:sys"

/*
Windows: a program and the window manager share one region, which holds a Window and then its pixels. The program draws
there, and receives input events and the size that the window should have. Services 5
*/
// [doc:services/05#5]

Event_Kind :: enum u8 {
	None,
	Key, // `code` is a HID usage
	Button, // `code` is the mouse button, x and y the pointer's position
	Motion, // x and y are the pointer's new position
	Motion_Relative, // x and y are the distance moved, while the window holds the mouse, see mouse_capture
	Wheel, // by y lines, up if positive
	Focus, // the window has the keyboard focus. `code` holds Caps Lock and Num Lock, see keys.locks
	Blur, // the window has lost the focus: treat all keys as released
	Close, // the user wants to close the window
	Paste, // the text is in `pasted`
	Pad, // a gamepad button: `code` is a Pad_Button
	Stick, // a gamepad stick: `code` 0 is the left one, 1 the right. x and y are its position, positive to the right and down, up to 32704
	Drop, // the user dropped files at x, y. Their Files connections came before this event
	Point, // from a Remote to the window manager: moves the pointer to x, y on the screen
	Day, // to `calendar`: show day `y` % 100 of month `y` / 100 in year `x`
	Chosen, // the answer to the Choice with number `x`: `code` files, whose connections came before this event. 0: cancelled
}

// Named by position, as the labels differ between makers. All connected gamepads act as one.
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

// On the system volume
WELCOME_FILE  :: "samples/welcome.html" // for `browse`
SAMPLE_FILE   :: "samples/voluspa_edda.pdf" // for `read`
// On the first writable volume
SETTINGS_FILE   :: "settings.ini"
ALARMS_FILE     :: "alarms.ini" // written by `clock`. Services 91 [doc:services/91#91]
// the files of a new system, with '+' for '/' in their names. Services 73 [doc:services/73#73]
UPDATE_FOLDER   :: ".ragnarok/update"
MESH_FILE       :: ".ragnarok/mesh.ini" // makes this machine part of a mesh. Services 76 [doc:services/76#76]
NODE_KEY_FILE   :: ".ragnarok/node.key" // its key in the mesh, 64 hexadecimal digits
// 32 bytes. Allows control of this machine over the network. Security 3.24 [doc:security#3]
PUPPET_KEY_FILE :: ".ragnarok/puppet.key"

SETTINGS_NETWORK :: "network" // an argument for `settings`: the section to show first

// The settings that every program with a window needs. lib:system/settings reads and writes them.
Preferences :: struct {
	theme:           u32, // a theme.Name
	repeat_first_ms: u32, // from a key press to its first repeat. 0: the default, also for the next
	repeat_next_ms:  u32, // between two repeats
	utc_offset_min:  i32, // the present offset of local time
	city:            u32, // an index in time.CITIES plus 1, for the time zone. 0: none, so the offset never changes
	hour_24:         b32,
}

// Notifications, which the window manager shows for a while over all windows. Services 5.17 [doc:services/05#5]
NOTES      :: 4 // our choice: how many can wait to be shown
NOTE_BYTES :: 160 // our choice

// Files dragged to another window. Services 5.21 [doc:services/05#5]
DRAG_BYTES :: 2048 // our choice
DROPS_MOST :: 8 // our choice: files and folders in one drag

Drag :: struct {
	text_count:  u32,
	text:        [DRAG_BYTES]u8, // the files, each as in Request.text: a mark, a connection's id, a colon, a path, and a 0
	label_count: u32,
	label:       [48]u8, // ASCII, shown beside the pointer
}

// A request for the file chooser. Services 5.30 [doc:services/05#5]
Choice :: struct {
	kind:          Choice_Kind,
	writes:        b32, // Open, Open_Many and Folder: also ask for write access
	endings_count: u32,
	endings:       [ENDINGS_BYTES]u8, // the extensions to show, separated by spaces: ".png .jpg". Empty: all files
	name_count:    u32,
	name:          [NAME_BYTES_MOST]u8, // Save: the suggested name
}

Choice_Kind :: enum u32 {
	Open,
	Open_Many, // up to DROPS_MOST
	Save, // a new file, or one that the user agreed to replace
	Asked, // only repeats the last request, which was lost with the window's old memory. See choice_ask
	Folder, // with everything in it
}

ENDINGS_BYTES :: 128 // our choice

LEAD_BYTES :: 1024 // our choice: the card on the screen can show all of it

// A web address or file that a program asks the window manager to open in another program. Services 5.31
// [doc:services/05#5]
Lead :: struct {
	kind:  Lead_Kind,
	count: u32,
	text:  [LEAD_BYTES]u8,
}

Lead_Kind :: enum u32 {
	Address, // an http or https URL. The user confirms it before `browse` opens it
	Place, // a file or folder for `files` to show, such as 1:/notes/a.md
}

// Returns the host of an http or https URL. Not ok unless a user can judge the URL by looking at it: only printable ASCII,
// no user name before the host, and no \, which browsers read as /.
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
	return host, host != "" && host[0] != ':' && !strings.contains_byte(host, '@') && !strings.contains_byte(host, '%')
}

// The access that a window wants to files dropped on it
Accepts :: enum u32 {
	None,
	Reads,
	Writes, // write access too, if the program they come from has it
}

Note :: struct {
	count:  u32,
	failed: b32,
	text:   [NOTE_BYTES]u8, // ASCII
}

// The actions that `guide` waits for the user to do, or does for them. Services 75 [doc:services/75#75]
Deed :: enum u32 {
	Bar, // switched the workspace or clicked the bar
	Launcher,
	Float,
	Terminal,
	Browse,
	Read, // opened a document
	Picture, // took a screenshot
	Settings, // only as a wish: it is never counted in `deeds`
}

// Shared by the window manager and the program in the corner of the screen, which is `guide`
Corner :: struct {
	// By the window manager
	focus:  Name, // the program with the keyboard focus. Never its title, which can be private
	deeds:  [Deed]u32, // how often each was done
	// By the program
	wish:   Deed, // the action to do for the user. Only the first after each click in the corner counts
	wishes: u32, // rises with each wish
}

// Where a window is, so that a restarted window manager can put it back. A program can change these, but only moves its
// own window by that.
Kept :: struct {
	known:     b32,
	workspace: u32,
	floats:    b32,
	focused:   b32, // it was the last on its workspace with the focus
	shown:     b32, // its workspace was the active one
	place:     [4]i32, // its last floating position: x, y, width and height, relative to its monitor
}

// Counts such as `copies` signal the window manager: they rise after the field they belong to was written.
Window :: struct #align (4096) {
	// By the window manager
	events:        Events,
	preferences:   Preferences, // set before the first size
	width, height: u32, // the size that the program should draw
	text_size:     u32, // pixels per em
	pasted:        Clip, // for the event Paste
	// By the program
	drawn_width:   u32, // the size of the picture. Its rows have no gaps
	drawn_height:  u32,
	changed:       u64, // the new rows, see window_change
	title_count:   u32,
	title:         [64]u8, // ASCII
	copies:        u32, // offers `copied` to the clipboard
	copied:        Clip,
	pastes:        u32, // asks for a Paste, see clip_request
	captures:      b32, // it wants to hold the mouse, see mouse_capture
	saves:         u32, // it has changed SETTINGS_FILE, which the window manager then reads again
	notes:         u32, // the notifications so far. The next goes to `note` at this count modulo NOTES
	note:          [NOTES]Note,
	drags:         u32, // the user begins to drag `drag`
	drag:          Drag,
	accepts:       Accepts,
	plays:         b32, // it plays sound, and its title says what
	corner:        Corner, // for a window in the corner. Its pixels are 0xAARRGGBB, and the program chooses its size
	using cost:    Cost, // see window_drawn
	// Append new fields here, so that older programs still match the layout
	kept:          Kept, // by the window manager
	shown:         Shown, // by both
	choices:       u32, // asks for `choice`
	choice:        Choice,
	picks:         u32, // by the file chooser: the user's choice is in `drag`
	leads:         u32, // asks to open `lead`
	lead:          Lead,
	begins:        u32, // by the launcher: it starts a program. Ignored from others, see begins_tell
	begun:         u32,
	choice_number: i16, // the number of `choice`, returned in Chosen
}

// What drawing costs a program, as measured by itself
Cost :: struct {
	draws:     u64, // pictures shown
	last_us:   u32, // the time to draw the last one
	max_us:    u32,
	rows_last: u32, // the changed rows of the last one
}

// A picture of the whole screen, followed by its pixels: the wallpaper, or a screenshot of all or a part. Services 17
// [doc:services/17#17]
Picture :: struct #align (4096) {
	// By the side that draws
	width, height: u32,
	ready:         b32,
	// By the side that wants a screenshot
	part:          [4]i32, // x, y, width and height. All 0: the whole screen
	wished:        b32, // `part` is set
}

picture_pixels :: proc "contextless" (p: ^Picture) -> [^]u32 {
	return ([^]u32)(uintptr(p) + size_of(Picture))
}

IMAGE_BYTES :: 8 << 20 // our choice: the largest picture on the clipboard, 1920 x 1080 and a little more

// Whether a Picture of that size fits into a region of `pages`. Ask this before using a size from the other side.
picture_fits :: proc "contextless" (width, height: int, pages: u32) -> bool {
	return width > 0 && height > 0 && width <= 1 << 15 && height <= 1 << 15 &&
	       width * height * size_of(u32) <= int(pages) * sys.PAGE_BYTES - size_of(Picture)
}

pixels :: proc "contextless" (w: ^Window) -> [^]u32 { // 0x00RRGGBB
	return ([^]u32)(uintptr(w) + size_of(Window))
}

// Adds an event. False if the ring has only `keep` free places left, which are reserved for more important events.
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

// Marks the rows from `top` up to `end` as new. Joins them with rows that the window manager has not taken yet: `changed`
// holds one range, with `top` in the upper half.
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

// The list of windows for the bridge, or the cost of drawing for programs with the telemetry. Only the window manager
// writes it. Services 5.14 [doc:services/05#5]
DESKTOP_WINDOWS :: 44

Desktop :: struct #align (4096) {
	version: u64, // a sequence lock: odd while `now` is being written
	using now: Desktop_State,
}

Desktop_State :: struct {
	width, height: u32, // of the screen
	count:         u32,
	windows:       [DESKTOP_WINDOWS]Desktop_Window,
	// These and the cost of each window are only set for the telemetry, which gets no titles
	frames:             u64,
	pixels_flushed:     u64, // in all frames together
	compose_last_us:    u32,
	compose_max_us:     u32,
	flush_wait_last_us: u32, // how long the graphics card took for the last frame it finished
}

Desktop_Window :: struct {
	id:            u32,
	workspace:     Workspace,
	focused:       b32,
	x, y:          i32, // of its picture
	width, height: u32, // 0 if it is not visible
	title_count:   u32,
	title:         [64]u8, // ASCII
	using cost:    Cost,
}

// Shared by the bridge and the window manager, to control the desktop from outside. Services 24.6 [doc:services/24#24]
Remote :: struct #align (4096) {
	desktop: Desktop, // by the window manager
	events:  Events, // by the bridge: handled like those of a keyboard and a mouse
	room:    u64, // by the window manager. The low ROOM_BITS: how many key events the focused window has room for. Above them: `events.popped` at that time
	shown:   Remote_Shown,
}

ROOM_BITS  :: 16
ROOM_NEVER :: 1 << ROOM_BITS - 1 // instead of the room: the keys were dropped, and those that follow will be too

Workspace :: enum u32 { // 0 to 9 are the numbered workspaces
	Scratchpad = 10,
	Minimized,
	Overlay, // above all workspaces
}

DESKTOP_TRIES :: 1000 // our choice: many times as long as one desktop_write

// Returns a consistent copy of the state, valid until the next call. If the window manager crashed while writing, that is
// the copy of the last call. All 0 if `d` is nil.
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
g_window_pixels: int // how many the region has room for
g_window_id: u32 // the window manager's number for it
g_window_corner: bool // it is in the corner of the screen
g_window_clipboard: bool // it may use the clipboard by itself. A Paste that the user picks from the history always comes
@(private)
g_window_stale: bool // see window_repaint

// Takes the window from its Connect message. A second one brings larger memory for the same window: that keeps only what
// is copied here, such as the title, so the program has to draw everything again.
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

// Adopts the size that the window manager wants. `new`: draw everything again. Not ok while there is no usable size. With
// `later` the program draws into another buffer first, and calls window_blank and window_resized itself.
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

// Stops the window manager from reading pixels, which would have the wrong width during a resize. window_resized ends that.
window_blank :: proc "contextless" () {
	intrinsics.atomic_store_explicit(&g_window.drawn_width, 0, .Relaxed)
	intrinsics.atomic_thread_fence(.Release) // before any new pixel
}

// Publishes the new size. The width goes last: a reader that loads it with .Acquire also sees the height and the pixels.
window_resized :: proc "contextless" (width, height: int) {
	g_window.drawn_height = u32(height)
	intrinsics.atomic_store_explicit(&g_window.drawn_width, u32(width), .Release)
}

// The most pixels that the window's present memory can hold.
window_pixels_most :: proc "contextless" () -> int {
	return g_window_pixels
}

// Pixels per em. It can change together with the window's size.
window_text_size :: proc "contextless" () -> int {
	return int(clamp(intrinsics.volatile_load(&g_window.text_size), 8, 48))
}

window_preferences :: proc "contextless" () -> Preferences {
	return intrinsics.volatile_load(&g_window.preferences)
}

// Makes the next window_resize return `new`, so that everything is drawn again.
window_repaint :: proc "contextless" () {
	g_window_stale = true
}

// Tells the window manager to read SETTINGS_FILE again.
settings_saved :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.saves, 1)
	sys.event_raise(g_window_peer)
}

// Shows the rows from `top` up to `end`, which were just drawn.
window_show :: proc "contextless" (top, end: int) {
	window_change(g_window, top, end)
	sys.event_raise(g_window_peer)
}

// Records the cost of a picture whose drawing began at `began_us`. Call it before window_show, which wakes the window
// manager.
window_drawn :: proc "contextless" (began_us: u64, rows: int) {
	w := g_window
	w.last_us = u32(now_us() - began_us)
	w.max_us = max(w.max_us, w.last_us)
	w.rows_last = u32(rows)
	w.draws += 1
}

// Shows a notification, whatever window the user is in. Not for what the program's own window shows anyway.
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

// Converts text to ASCII, which is all that the window manager shows: other characters become the closest letters, or '?'.
// Stops at the first character that does not fit.
@(private)
ascii_put :: proc "contextless" (into: []u8, text: string) -> (count: int) {
	for character in text {
		one := [1]u8{ascii_fold(character)}
		letters := string(one[:])
		switch character { // those that become more than one letter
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

// Asks to capture the mouse, or releases it. While it is captured, the pointer is hidden and movement comes as
// Motion_Relative. The wish stays set, but the capture only begins with a key or click in the window, and pauses when the
// user presses Super or the window loses the focus. The program is not told of either.
mouse_capture :: proc "contextless" (wish: bool) {
	if bool(g_window.captures) != wish {
		intrinsics.volatile_store(&g_window.captures, b32(wish))
		sys.event_raise(g_window_peer)
	}
}

// Says whether the program is playing what its title names.
window_playing :: proc "contextless" (plays: bool) {
	if bool(g_window.plays) != plays {
		intrinsics.volatile_store(&g_window.plays, b32(plays))
		sys.event_raise(g_window_peer)
	}
}

// Sets what access the window wants to files dropped on it.
drop_accept :: proc "contextless" (accepts: Accepts) {
	intrinsics.volatile_store(&g_window.accepts, accepts)
}

// Starts a drag out of the window: call drag_begin, drag_give for each file, then drag_show, all while the button is down.
// init then connects the program that they are dropped on to these files only.
drag_begin :: proc "contextless" (label: string) {
	d := &g_window.drag
	d.text_count, d.label_count = 0, u32(ascii_put(d.label[:], label))
}

// Adds a file or folder. False if there is no room.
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

// Returns the user's choice from the file chooser, as put together with drag_begin and drag_give. The window manager
// ignores this from any other program.
picks_show :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.picks, 1)
	sys.event_raise(g_window_peer)
}

/*
Opens the file chooser. The answer is always a Chosen event with the same number, and the next request has to wait for it.
The answer has no file unless the window has the focus and the user has just pressed a key or clicked there.

The answer can come twice, after a restart of the window manager or when the window gets larger memory, so use another
number for each request. After larger memory, ask again with .Asked and the same number. Security 3.32
*/
// [doc:security#3]
choice_ask :: proc "contextless" (kind: Choice_Kind, number: i16, endings := "", name := "", writes := false) {
	c := &g_window.choice
	g_window.choice_number = number
	c.kind, c.writes = kind, b32(writes)
	c.endings_count, c.name_count = u32(copy(c.endings[:], endings)), u32(copy(c.name[:], name))
	intrinsics.atomic_add(&g_window.choices, 1)
	sys.event_raise(g_window_peer)
}

// Asks the window manager to open a web address, which the user has to confirm, or to show a file or folder in `files`. The
// program does not learn the outcome. False if the text is too long or no valid address. As with choice_ask, it needs the
// focus and a recent key press or click. Security 3.35 [doc:security#3]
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

// For the launcher: sends the keys typed from now on to the window of the program it started. `run` is the id from init, or 0
// if the launcher names the program in its exit status instead. It must take no more events after this. Services 5.32
// [doc:services/05#5]
begins_tell :: proc "contextless" (run: u32 = 0) {
	g_window.begun = run
	intrinsics.atomic_add(&g_window.begins, 1)
	sys.event_raise(g_window_peer)
}

// Offers text to the clipboard.
clip_copy :: proc "contextless" (text: []u8) {
	w := g_window
	w.shown.told = 0 // this overwrites the answer to `shown`, see shown.odin
	w.copied.count = u32(copy(w.copied.bytes[:], text))
	intrinsics.atomic_add(&w.copies, 1)
	sys.event_raise(g_window_peer)
}

// Asks for the clipboard's text, which arrives with a Paste event. As with choice_ask, it needs the focus and a recent key
// press or click. Security 3.9 [doc:security#3]
clip_request :: proc "contextless" () {
	intrinsics.atomic_add(&g_window.pastes, 1)
	sys.event_raise(g_window_peer)
}

// The text of the last Paste event.
clip_pasted :: proc "contextless" () -> []u8 {
	return g_window.pasted.bytes[:min(g_window.pasted.count, CLIP_BYTES_MOST)]
}
