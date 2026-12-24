#+vet !unused-procedures
/*
What every program with a window and a keyboard does the same way: takes what it was given, reads keys
as text, and shows a grid of characters. It keeps the state of the one window. docs/program.md 4
*/
package app

import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:ipc"
import "lib:keys"
import "lib:settings"
import "lib:sys"
import "lib:theme"
import "lib:ui"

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
g_trouble: [ipc.STATUS_BYTES_MOST]u8 // why the last program that this one started has failed
g_trouble_count: int
@(private)
g_typing: keys.State
@(private)
g_new: bool
@(private)
g_back: ipc.Buffer // a picture before it is shown
@(private)
g_began_us: u64 // the picture

// The first thing in program_main. Without a window the program ends here.
open :: proc "contextless" (start: ^ipc.Start, title: string) {
	ipc.start_open(start)
	messages_read()
	if ipc.g_window == nil {
		ipc.exit("It needs a window")
	}
	for ipc.g_window.text_size == 0 { // until it has a place on the screen
		ipc.wake_wait()
		messages_read() // the place may be told in larger memory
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
			}
			if m.failed {
				g_trouble_count = copy(g_trouble[:], m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)])
			}
		}
		if m.kind != .Connect {
			if g_message != nil {
				g_message(m)
			}
			continue
		}
		#partial switch m.service {
		case .Window: ipc.window_open(m)
		case .Audio:  g_sound, g_sound_peer = ipc.connect(ipc.Audio_Stream, m), m.peer
		case .Net:    g_net, g_net_peer = ipc.connect(ipc.Net_Channel, m), m.peer
		case .Image:  g_image = {ipc.connect(ipc.Picture, m), m.id, m.region, m.peer, m.pages}
		case .Output: ipc.pipe_open(&g_feed, m)
		case .Input:  ipc.pipe_open(&g_drain, m)
		case .Files:
			f: ^Folder
			if m.dropped && g_dropped_count < len(g_dropped) {
				f = &g_dropped[g_dropped_count]
				g_dropped_count += 1
			} else if !m.dropped && g_folder_count < len(g_folders) {
				f = &g_folders[g_folder_count]
				g_folder_count += 1
			} else {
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
// repeats comes as an event of the kind None. The program ends here if the user closes the window, unless g_closes
// says otherwise.
next :: proc "contextless" () -> (event: ipc.Event, key: keys.Key, ok: bool) {
	settings.follow(&g_typing)
	event, ok = ipc.event_pop(&ipc.g_window.events)
	if !ok {
		key = keys.take_repeat(&g_typing, ipc.now_us())
		return event, key, key != 0
	}
	#partial switch event.kind {
	case .Key:   key = keys.take(&g_typing, event.code, event.down, ipc.now_us())
	case .Blur:  keys.release(&g_typing)
	case .Close:
		if g_closes == .At_Once {
			ipc.exit()
		}
		g_closes = .Wished
	case .Drop: messages_read() // it is there by now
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

// Gives back what was dropped.
dropped_forget :: proc "contextless" () {
	for &f in g_dropped[:g_dropped_count] {
		ipc.files_leave(&f)
	}
	g_dropped_count = 0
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
	until := g_typing.repeat_us
	if deadline_us != 0 && (until == 0 || deadline_us < until) {
		until = deadline_us
	}
	ipc.wake_wait(until)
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
		font.grid_resize(&g_grid, g_target, ground)
		g_new = true
	}
	font.grid_clear(&g_grid, theme.FG, ground)
	return true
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
	return new, true
}

// Shows these rows of pixels of g_target.
picture_show :: proc "contextless" (top, end: int) {
	if end > 0 {
		ipc.window_drawn(g_began_us, end - top)
		ipc.window_show(top, end)
	}
}

// Begins a picture made of the parts in lib:ui, instead of a grid. False if there is nothing to draw on
// yet. The whole of it has to be drawn, but nobody sees it before frame_end.
frame_begin :: proc "contextless" (c: ^ui.Context) -> bool {
	g_began_us = ipc.now_us()
	messages_read()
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
	if g_new { // until here the old picture was there to see
		ipc.window_blank()
	}
	top, end := g_target.height, 0
	for y in 0 ..< g_target.height {
		drawn := g_back.pixels[y * g_target.width:][:g_target.width]
		shown := g_target.pixels[y * g_target.width:][:g_target.width]
		for pixel, x in drawn {
			if pixel != shown[x] || g_new {
				sys.pixels_copy(raw_data(shown), raw_data(drawn), len(drawn))
				top, end = min(top, y), y + 1
				break
			}
		}
	}
	if g_new {
		ipc.window_resized(g_target.width, g_target.height)
	}
	g_new = false
	picture_show(top, end)
	ui.end(c)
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
	digits := fmt.format_u64(&buffer, value)
	return font.grid_put(cells, column + max(width - len(digits), 0), digits, color)
}

// The cell of the grid at a place in the window, as an event has it.
cell_at :: proc "contextless" (event: ipc.Event) -> (column, row: int) {
	return (int(event.x) - g_grid.padding) / max(g_grid.width, 1), (int(event.y) - g_grid.padding) / max(g_grid.height, 1)
}
