#+vet !unused-procedures
/*
What every program with a window and a keyboard does the same way: takes what it was given, reads keys
as text, and shows a grid of characters. It keeps the state of the one window. docs/program.md 4
*/
// [doc:program#4]
package app

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:sys"
import "lib:system/screen_text"
import "lib:system/settings"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

FOLDERS_MOST :: 9 // our choice: files and folders that a program was given

// A file or folder that this program was given, in the order of its arguments.
Folder :: struct {
	using files: ipc.Files,
	root:        [ipc.PATH_BYTES_MOST]u8, // where it is on its volume, without a slash in front
	root_count:  int,
}

g_folders: [FOLDERS_MOST]Folder
g_folder_count: int
g_dropped: [ipc.DROPS_MOST]Folder // what the user has let go over the window: a Drop event says when it is whole
g_dropped_count: int
g_sound: ^ipc.Audio_Stream // nil: this program has none, or the machine
g_sound_peer: sys.Handle
g_net: ^ipc.Net_Channel // the same
g_net_peer: sys.Handle
g_feed, g_drain: ipc.Pipe_End // of the last program that this one started with Pipes: its input and its output
g_awaited: u32 // the request that started a program, set by whoever wants to know its end: 0 once that has come
g_message: proc "contextless" (m: ^ipc.Message) // called for what is not handled here, if set before `open`
g_closes: enum {
	At_Once,
	Later, // the program ends itself, once it has seen that the user wants that
	Wished,
}
g_meanwhile: proc "contextless" () // called between the steps of a picture by frame_begin and frame_end, if set
g_grid: font.Grid
g_target: draw.Surface // the picture
g_trouble: [ipc.STATUS_BYTES_MOST]u8 // why the one of g_awaited has failed. Of all others the window manager tells the user
g_trouble_count: int
@(private)
g_typing: keys.State
@(private)
g_new: bool
@(private)
g_back: ipc.Buffer // a picture before it is shown
@(private)
g_began_us: u64 // the picture
@(private)
g_untaken_us: u64 // when the first of the rows was shown that the window manager may not have taken yet
@(private)
g_waits: bool // the program waits by `wait`, which brings back a picture that was left out
@(private)
g_left_out: bool // one was: the window is out of sight
@(private)
g_told: bool // `wait` has returned for the picture that is due, and no event has come since that could hide it

// The first thing in program_main. Without a window the program ends here.
open :: proc "contextless" (start: ^ipc.Start, title: string) {
	ipc.start_open(start)
	messages_read()
	if ipc.g_window == nil {
		ipc.exit("This program needs a window")
	}
	for ipc.g_window.text_size == 0 { // until it has a place on the screen
		ipc.wake_wait()
		messages_read() // the place may be told in larger memory
		e := &ipc.g_window.events
		for i := e.popped; i != intrinsics.atomic_load(&e.pushed); i += 1 {
			if e.items[i % ipc.EVENTS_MOST].kind == .Close { // it was not wanted any more, and never gets one
				ipc.exit()
			}
		}
	}
	settings.follow(&g_typing)
	g_grid.padding = theme.PADDING
	if !font.text_open(&g_grid.renderer, ipc.font_map(), ipc.window_text_size()) {
		ipc.exit("There is no font")
	}
	ipc.window_title(title)
}

// Takes in what init has to say. The rest of this library does so by itself.
messages_read :: proc "contextless" () {
	for m in ipc.message_pop() {
		if m.kind == .Ended {
			if m.id == g_awaited {
				g_awaited = 0
				if m.failed {
					g_trouble_count = copy(g_trouble[:], m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)])
				}
			}
		}
		if m.kind != .Connect {
			if g_message != nil {
				g_message(m)
			}
			continue
		}
		#partial switch m.service {
		case .Window:
			ipc.window_open(m)
			if g_choice_is_out { // the answer may be in the memory that the window had before, or the question
				ipc.choice_ask(.Asked, g_choice_number)
			}
		case .Audio:  g_sound, g_sound_peer = ipc.connect(ipc.Audio_Stream, m), m.peer
		case .Net:    g_net, g_net_peer = ipc.connect(ipc.Net_Channel, m), m.peer
		case .Gpu:    g_card, g_card_peer = m.region, m.peer // for card_link
		case .Image:  g_image = {ipc.connect(ipc.Picture, m), m.id, m.region, m.peer, m.pages}
		case .Output: ipc.pipe_open(&g_feed, m)
		case .Input:  ipc.pipe_open(&g_drain, m)
		case .Files:
			f: ^Folder
			switch {
			case m.given == .Dropped && g_dropped_count < len(g_dropped):
				f = &g_dropped[g_dropped_count]
				g_dropped_count += 1
			case m.given == .Chosen && g_chosen_count < len(g_chosen):
				f = &g_chosen[g_chosen_count]
				g_chosen_count += 1
			case m.given == .No && g_folder_count < len(g_folders):
				f = &g_folders[g_folder_count]
				g_folder_count += 1
			case:
				unwanted := ipc.files_open(m)
				ipc.files_leave(&unwanted)
				continue
			}
			f.files = ipc.files_open(m)
			f.root_count = copy(f.root[:], m.text[:min(m.text_count, ipc.PATH_BYTES_MOST)])
		case:
			if g_message != nil {
				g_message(m)
			}
		}
	}
}

// What the user did, until there is no more: an event, and the key if one was pressed. A key that
// repeats comes as an event of the kind None. Of steps of the mouse with nothing between them only the last one comes, as
// only that is where the pointer is. The program ends here if the user closes the window, unless g_closes says otherwise.
next :: proc "contextless" () -> (event: ipc.Event, key: keys.Key, ok: bool) {
	settings.follow(&g_typing)
	event, ok = ipc.event_pop(&ipc.g_window.events)
	if !ok {
		key = keys.take_repeat(&g_typing, ipc.now_us())
		return event, key, key != 0
	}
	g_told = false
	for e := &ipc.g_window.events; event.kind == .Motion && e.popped != intrinsics.atomic_load(&e.pushed); {
		if e.items[e.popped % ipc.EVENTS_MOST].kind != .Motion {
			break
		}
		event, _ = ipc.event_pop(e)
	}
	#partial switch event.kind {
	case .Key:   key = keys.take(&g_typing, event.code, event.down, ipc.now_us())
	case .Focus: keys.locks_set(&g_typing, event.code)
	case .Blur:  keys.release(&g_typing)
	case .Close:
		if g_closes == .At_Once {
			ipc.exit()
		}
		g_closes = .Wished
	case .Drop: messages_read() // it is there by now
	case .Chosen:
		if !chosen_counts(event) {
			event = {} // as if it had not come
		}
	}
	return
}

// Finds a file that this program may write by its name at the top of the volume, wherever it is among what was given.
file_find :: proc "contextless" (name: string) -> ^ipc.Files {
	for &f in g_folders[:g_folder_count] {
		if f.writable && string(f.root[:f.root_count]) == name {
			return &f.files
		}
	}
	return nil
}

// The first volume that was given as a whole and can be written, where programs keep what is theirs; or nil.
volume_first :: proc "contextless" () -> (first: ^Folder, at: int) {
	for &f, i in g_folders[:g_folder_count] {
		if f.writable && f.root_count == 0 && (first == nil || f.volume < first.volume) {
			first, at = &f, i
		}
	}
	return
}

// Puts what was dropped in the place of g_folders, all of them or all but the last, and gives those back.
dropped_take :: proc "contextless" (keep_last := false) {
	last: Folder
	if keep_last && g_folder_count > 0 {
		g_folder_count -= 1
		last = g_folders[g_folder_count]
	}
	for &f in g_folders[:g_folder_count] {
		ipc.files_leave(&f)
	}
	#assert(FOLDERS_MOST > ipc.DROPS_MOST)
	g_folder_count = copy(g_folders[:], g_dropped[:g_dropped_count])
	g_dropped_count = 0
	if last.channel != nil {
		g_folders[g_folder_count] = last
		g_folder_count += 1
	}
}

// Gives back what was dropped, or only as many of them as came first.
dropped_forget :: proc "contextless" (first := ipc.DROPS_MOST) {
	count := min(first, g_dropped_count)
	for &f in g_dropped[:count] {
		ipc.files_leave(&f)
	}
	copy(g_dropped[:], g_dropped[count:g_dropped_count])
	g_dropped_count -= count
}

// Where it is, as other programs name it, such as 1:/notes/a.txt.
folder_path :: proc "contextless" (f: ^Folder, into: []u8) -> string {
	return fmt.bprintf(into, "%i:/%s", f.volume, string(f.root[:f.root_count]))
}

// Whether Control or Shift is down, for a click that comes with it.
control_held :: proc "contextless" () -> bool {
	return g_typing.modifiers & keys.CONTROL_BITS != 0
}

shift_held :: proc "contextless" () -> bool {
	return g_typing.modifiers & keys.SHIFT_BITS != 0
}

// Returns when there may be something new, or at the deadline.
wait :: proc "contextless" (deadline_us: u64 = 0) {
	g_waits = true
	until := g_typing.repeat_us
	if deadline_us != 0 && (until == 0 || deadline_us < until) {
		until = deadline_us
	}
	for g_left_out && is_out_of_sight() {
		g_told = false
		look_us := ipc.now_us() + LOOK_US
		if until != 0 && until <= look_us {
			break
		}
		ipc.wake_wait(look_us)
		if ipc.now_us() < look_us { // something else woke it
			return
		}
	}
	told := g_told
	g_told = is_picture_due()
	if g_told && !told {
		return
	}
	ipc.wake_wait(until)
}

/*
Whether the window has another size than its picture, can be seen again after a picture was left out, or is asked what it
shows. Programs draw when they are woken for nothing, but what wakes them for this can come together with an event that
changes nothing, such as a key that goes up. So `wait` returns at once if this is so. It does that once until the next
event, and not until they have drawn: the picture of `guide` always has another size than its corner, and it would never
sleep.

Only a program that waits by other means has to ask.
*/
is_picture_due :: proc "contextless" () -> bool {
	w := ipc.g_window
	width, height := intrinsics.volatile_load(&w.width), intrinsics.volatile_load(&w.height)
	if width == 0 || height == 0 || int(width) * int(height) > ipc.window_pixels_most() { // there is more memory to come
		return false
	}
	return width != w.drawn_width || height != w.drawn_height || g_left_out && !is_out_of_sight() || ipc.shown_is_asked()
}

OUT_OF_SIGHT_US :: u64(500_000) // our choice: longer than the window manager takes for its slowest picture
LOOK_US         :: u64(50_000) // our choice

/*
Whether the window is minimized or on a workspace that is not on show. Nobody tells a program, but the window manager only
takes the rows that are new from a window that can be seen, and then at once. So rows that stay mean that nobody looks, and
once they are gone somebody does again.
*/
@(private)
is_out_of_sight :: proc "contextless" () -> bool {
	return intrinsics.atomic_load(&ipc.g_window.changed) != 0 && ipc.now_us() - g_untaken_us > OUT_OF_SIGHT_US
}

// Begins a picture with an empty grid. False if there is nothing to draw on yet: wait.
begin :: proc "contextless" (ground := theme.BG) -> bool {
	g_began_us = ipc.now_us()
	messages_read()
	width, height, new := ipc.window_resize() or_return
	g_target = draw.surface(ipc.pixels(ipc.g_window), width, width, height)
	size := g_grid.renderer.size
	font.text_resize(&g_grid.renderer, ipc.window_text_size()) or_return
	if new || g_grid.columns == 0 || g_grid.renderer.size != size {
		cells_fit(width, height)
		font.grid_resize(&g_grid, g_target, ground)
		g_new = true
	}
	font.grid_clear(&g_grid, theme.FG, ground)
	screen_text.begin(g_target.pixels)
	return true
}

// Only programs that show a grid pay for its cells. Without memory for more it has only as many rows as fit.
@(private)
cells_fit :: proc "contextless" (width, height: int) {
	count, had := 2 * font.grid_cells(&g_grid, width, height), 2 * len(g_grid.wanted)
	if count <= had {
		return
	}
	at, error := ipc.memory_try(count * size_of(font.Cell))
	if error != .None {
		if had == 0 {
			ipc.exit("Not enough memory")
		}
		return
	}
	if had > 0 {
		ipc.memory_free(([^]u8)(raw_data(g_grid.wanted)), had * size_of(font.Cell))
	}
	font.grid_open(&g_grid, ([^]font.Cell)(at)[:count])
}

// Shows what is new in the grid.
end :: proc "contextless" () {
	top, end := font.grid_show(&g_grid, g_target)
	if g_new {
		top, end, g_new = 0, g_target.height, false
	}
	picture_show(top, end)
}

// Begins a picture of any pixels, drawn in g_target. The old ones are still there, unless it is `new`: then it has
// another size. Not ok if there is nothing to draw on yet.
picture_begin :: proc "contextless" () -> (new, ok: bool) {
	g_began_us = ipc.now_us()
	messages_read()
	width, height: int
	width, height, new = ipc.window_resize() or_return
	g_target = draw.surface(ipc.pixels(ipc.g_window), width, width, height)
	screen_text.begin(g_target.pixels)
	return new, true
}

// Shows these rows of pixels of g_target.
picture_show :: proc "contextless" (top, end: int) {
	screen_text.end()
	if end > 0 {
		if intrinsics.atomic_load(&ipc.g_window.changed) == 0 {
			g_untaken_us = ipc.now_us()
		}
		ipc.window_drawn(g_began_us, end - top)
		ipc.window_show(top, end)
	}
}

// Begins a picture made of the parts in lib:ui, instead of a grid. False if there is nothing to draw on
// yet, or while nobody could see it: `wait` returns once somebody can. The whole of it has to be drawn, but nobody sees it
// before frame_end.
frame_begin :: proc "contextless" (c: ^ui.Context) -> bool {
	g_began_us = ipc.now_us()
	messages_read()
	g_left_out = g_waits && is_out_of_sight()
	if g_left_out {
		return false
	}
	width, height, new := ipc.window_resize(later = true) or_return
	font.text_resize(&g_grid.renderer, ipc.window_text_size()) or_return
	g_new |= new
	g_target = draw.surface(ipc.pixels(ipc.g_window), width, width, height)
	meanwhile()
	ipc.buffer_fit(&g_back, width * height)
	meanwhile()
	back := draw.surface(g_back.pixels, width, width, height)
	draw.fill(back, back.clip, theme.BG)
	meanwhile()
	ui.begin(c, back, &g_grid.renderer)
	screen_text.begin(back.pixels)
	return true
}

@(private)
meanwhile :: proc "contextless" () {
	if g_meanwhile != nil {
		g_meanwhile()
	}
}

// Shows the rows that are different now.
frame_end :: proc "contextless" (c: ^ui.Context) {
	meanwhile()
	screen_text.end()
	width, height := g_target.width, g_target.height
	top, end := height, 0
	if g_new { // until here the old picture was there to see, so all of the new one comes in one go
		ipc.window_blank()
		sys.pixels_copy(g_target.pixels, g_back.pixels, width * height)
		ipc.window_resized(width, height)
		top, end = 0, height
	} else {
		for y in 0 ..< height {
			drawn, shown := g_back.pixels[y * width:], g_target.pixels[y * width:]
			if !is_same(drawn, shown, width) {
				sys.pixels_copy(shown, drawn, width)
				top, end = min(top, y), y + 1
			}
		}
	}
	g_new = false
	picture_show(top, end)
	ui.end(c)
}

// Whether two rows of pixels are, 16 at a time.
@(private)
is_same :: proc "contextless" (a, b: [^]u32, count: int) -> bool {
	Four :: #simd[4]u32
	i := 0
	for ; i + 16 <= count; i += 16 {
		differ: Four
		for at := i; at < i + 16; at += 4 {
			differ |= intrinsics.unaligned_load((^Four)(a[at:])) ~ intrinsics.unaligned_load((^Four)(b[at:]))
		}
		if intrinsics.simd_reduce_or(differ) != 0 {
			return false
		}
	}
	for ; i < count; i += 1 {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// A row of the grid, with a ground of its own if one is given. It is empty below the last row.
row :: proc "contextless" (number: int, ground := theme.BG) -> []font.Cell {
	cells := font.grid_row(&g_grid, number)
	if ground != theme.BG {
		for &cell in cells {
			cell.ground = ground
		}
	}
	return cells
}

put :: proc "contextless" (cells: []font.Cell, column: int, text: string, color := theme.FG) -> int {
	return font.grid_put(cells, column, text, color)
}

put_number :: proc "contextless" (cells: []font.Cell, column: int, value: u64, width := 0, color := theme.FG) -> int {
	buffer: [20]u8
	digits := strconv.format_u64(&buffer, value)
	return font.grid_put(cells, column + max(width - len(digits), 0), digits, color)
}

// The cell of the grid at a place in the window, as an event has it.
cell_at :: proc "contextless" (event: ipc.Event) -> (column, row: int) {
	return (int(event.x) - g_grid.padding) / max(g_grid.width, 1), (int(event.y) - g_grid.padding) / max(g_grid.height, 1)
}
