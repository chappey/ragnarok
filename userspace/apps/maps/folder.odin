package maps

import "lib:draw/image"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:ui/app"
import "lib:ui/theme"

// The folder: which levels it has, its tiles, the pins, and to whom the map is owed.

PINS_FILE        :: "pins.txt"
PINS_HEADER      :: "# A pin on each line: latitude, longitude, name. Services 51.7\n"
ATTRIBUTION_FILE :: "attribution.txt"
LINE_SHOWN_BYTES :: 120 // our choice: of the attribution
ENTRIES_MOST     :: 4096 // our choice: looked at in a folder, as a damaged one may have no end
TILE_FILE_BYTES  :: 1 << 20 // our choice: twice what a tile takes without any compression, at 16 bits
SLOTS_LEAST      :: 32
SLOTS_MOST       :: 200 // 50 MiB, enough for 3840x2160
TILE_PIXELS      :: TILE_SIDE * TILE_SIDE
PARENTS_MOST     :: 6 // our choice: levels up, where a tile still has 4x4 pixels for this one
STEP_TILES       :: 4 // our choice, as is the time: loaded between two pictures
STEP_US          :: u64(15_000)

g_slots: [SLOTS_MOST]Slot
g_cache := Cache{round = 1}
g_pixels: [^]u32 // TILE_PIXELS for each slot, in one block
g_file: [TILE_FILE_BYTES]u8
g_colors: [TILE_PIXELS * 3]u8 // a tile as the PNG decoder leaves it
g_png: image.Decoder
g_jpeg: image.Jpeg_Decoder
g_kind: int // of the last file that was there, in `kinds`: tried first

g_levels: [LEVEL_MOST + 1]bool // that are on the disk
g_text, g_next: [TEXT_BYTES_MOST]u8 // the file with the pins, and what is to come in its place
g_text_count: int
g_pins: [PINS_MOST]Pin
g_pin_count: int
g_pins_error: Pins_Error
g_files_error: ipc.Fs_Error // if that is .Files
g_attribution: [LINE_SHOWN_BYTES]u8
g_attribution_count: int

@(rodata)
kinds := [3]string{"png", "jpg", "jpeg"}

Pins_Error :: enum u8 {
	None,
	Files, // g_files_error says what
	No_Folder,
	Read_Only,
	Too_Large, // so nothing of it is shown, and nothing is written
	Full,
	Gone,
}

pins_error_text :: proc "contextless" (error: Pins_Error) -> string {
	switch error {
	case .None:
	case .Files:     return ipc.fs_error_text(g_files_error)
	case .No_Folder: return "There is no folder for pins"
	case .Read_Only: return "This folder cannot be written"
	case .Too_Large: return PINS_FILE + " is over 256 KiB: not read, not changed"
	case .Full:      return PINS_FILE + " is full: 256 KiB at most"
	case .Gone:      return "That pin is not in the file any more"
	}
	return ""
}

// The connection, or nil.
folder :: proc "contextless" () -> ^ipc.Files {
	return &app.g_folders[0].files if app.g_folder_count > 0 else nil
}

folder_load :: proc "contextless" () {
	g_levels, g_attribution_count = {}, 0
	g_streams = g_fetch_count > 0
	g_pins_error = pins_load()
	f := folder()
	if f == nil || ipc.fs_call(f, .Open) != .None {
		return
	}
	for number in number_next(f, true) {
		if number <= LEVEL_MOST {
			g_levels[number] = true
		}
	}
	defer g_streams = g_fetch_count > 0 && (g_attribution_count == 0 || strings.find_fold(string(g_attribution[:g_attribution_count]), "openstreetmap") >= 0)
	if ipc.fs_call(f, .Open, ATTRIBUTION_FILE) == .None && !f.channel.is_directory {
		if data, error := ipc.fs_read(f, 0, LINE_BYTES_MOST); error == .None {
			line, _ := strings.line_at(string(data), 0)
			g_attribution_count = copy(g_attribution[:], text_cut(strings.trim(line), LINE_SHOWN_BYTES))
		}
	}
}

has_levels :: proc "contextless" () -> bool {
	for z in 0 ..= LEVEL_MOST {
		if level_there(z) {
			return true
		}
	}
	return false
}

// In the folder, or at the server.
level_there :: proc "contextless" (z: int) -> bool {
	return g_levels[z] || g_streams && z <= STREAM_LEVEL_MOST
}

// The nearest level that is there, up or down from `z` but not `z` itself. -1 if there is none.
level_next :: proc "contextless" (z, by: int) -> int {
	for next := z + by; next >= 0 && next <= LEVEL_MOST; next += by {
		if level_there(next) {
			return next
		}
	}
	return -1
}

g_entries: int // looked at in the open folder

// The next entry of the open folder whose name is a number: a folder, or a file with a tile.
number_next :: proc "contextless" (f: ^ipc.Files, folders: bool) -> (number: int, ok: bool) {
	for g_entries < ENTRIES_MOST && ipc.fs_call(f, .Next) == .None {
		g_entries += 1
		c := f.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		value, digits := strconv.read_u64(name)
		if bool(c.is_directory) != folders || digits == 0 || digits > 7 || digits > 1 && name[0] == '0' {
			continue
		}
		if folders && digits == len(name) || !folders && name[digits] == '.' {
			return int(value), true
		}
	}
	g_entries = 0
	return
}

// About the middle of what a level has, so that a map of one town does not begin in the ocean.
level_middle :: proc "contextless" (z: int) -> Point {
	f := folder()
	if f == nil {
		return 0.5
	}
	middle: [2]int
	path: [32]u8
	count := len(fmt.bprintf(path[:], "%i", z))
	for axis in 0 ..< 2 {
		low, high := max(int), -1
		if ipc.fs_call(f, .Open, string(path[:count])) == .None {
			for number in number_next(f, axis == 0) {
				if number < 1 << uint(z) {
					low, high = min(low, number), max(high, number)
				}
			}
		}
		if high < 0 {
			return 0.5
		}
		middle[axis] = low + high + 1 // twice the middle
		count += len(fmt.bprintf(path[count:], "/%i", (low + high) / 2))
	}
	return {f64(middle.x), f64(middle.y)} / f64(int(2) << uint(z))
}

// -- Tiles --

tile_pixels :: proc "contextless" (slot: int) -> []u32 {
	return g_pixels[slot * TILE_PIXELS:][:TILE_PIXELS]
}

// Makes the one block of memory for the tiles, or a larger one if the window needs that. Only then is anything
// loaded again that is still in it.
tiles_fit :: proc "contextless" (size: [2]int) {
	// Those in sight, one more on each side, and a few of the levels around it
	count := clamp((size.x / TILE_SIDE + 4) * (size.y / TILE_SIDE + 4) * 9 / 8, SLOTS_LEAST, SLOTS_MOST)
	if have := len(g_cache.slots); count > have {
		if have > 0 {
			ipc.memory_free(([^]u8)(g_pixels), have * TILE_PIXELS * size_of(u32))
		}
		g_pixels = ([^]u32)(ipc.memory_new(count * TILE_PIXELS * size_of(u32)))
		g_cache.slots = g_slots[:count]
		tiles_forget()
	}
}

tiles_forget :: proc "contextless" () {
	for &slot in g_cache.slots {
		slot = {}
	}
}

// The nearest tile above that is there, and which part of it to show.
parent_find :: proc "contextless" (tile: Tile) -> (slot: int, up: int) {
	for levels in 1 ..= min(int(tile.z), PARENTS_MOST) {
		parent, _ := tile_parent(tile, levels)
		if i := cache_find(&g_cache, parent); i >= 0 && g_cache.slots[i].state == .Ready {
			return i, levels
		}
	}
	return -1, 0
}

// Loads a few, and then the caller can draw. First what stands in for many, then those in sight from the middle on, and
// last what may come into sight next. `more` is false if there was nothing to do, `seen` if none of it is in sight.
tiles_step :: proc "contextless" (v: View) -> (more, seen: bool) {
	began := ipc.now_us()
	g_cache.round += 1
	for loaded := 0; loaded < STEP_TILES && (loaded == 0 || ipc.now_us() - began < STEP_US); loaded += 1 {
		wanted, found := tile_wanted(v)
		in_sight := found
		if !found {
			if seen {
				break // show that first
			}
			wanted, found = tile_ahead(v)
		}
		if !found {
			break
		}
		slot := cache_take(&g_cache, wanted)
		if slot < 0 {
			break // more are in sight than there is memory for
		}
		g_cache.slots[slot].state, g_cache.slots[slot].is_old = tile_load(wanted, tile_pixels(slot))
		more = true
		seen |= in_sight
	}
	return
}

@(private = "file")
tile_wanted :: proc "contextless" (v: View) -> (wanted: Tile, found: bool) {
	nearest := max(int)
	coarse := level_coarse(v.z)
	stands_in := false
	tiles := tiles_in(v)
	for tile, r in tiles_next(&tiles) {
		if cache_use(&g_cache, tile) >= 0 {
			continue
		}
		this, is_coarse := tile, false
		if parent, _ := parent_find(tile); parent >= 0 {
			g_cache.slots[parent].used = g_cache.round // it is on show meanwhile
		} else if coarse >= 0 {
			if above, _ := tile_parent(tile, v.z - coarse); cache_use(&g_cache, above) < 0 {
				this, is_coarse = above, true
			}
		}
		away := [2]int{r.x + r.w / 2, r.y + r.h / 2} - v.size / 2
		if distance := away.x * away.x + away.y * away.y; is_coarse && !stands_in || is_coarse == stands_in && distance < nearest {
			wanted, nearest, stands_in, found = this, distance, is_coarse, true
		}
	}
	return
}

// The level from which one tile covers a good part of the window until the sharp ones are there: two above if there is
// one, or else the next that can stand in. -1 if there is none.
@(private = "file")
level_coarse :: proc "contextless" (z: int) -> int {
	for up in ([?]int{2, 3, 1, 4, 5, 6}) {
		#assert(PARENTS_MOST == 6)
		if z - up >= 0 && level_there(z - up) {
			return z - up
		}
	}
	return -1
}

// One tile around those in sight, and what zooming out would show. All of them count as in use, so that they do not
// push each other out if there is not enough room.
@(private = "file")
tile_ahead :: proc "contextless" (v: View) -> (wanted: Tile, found: bool) {
	around, above := v, v
	around.size += 2 * TILE_SIDE
	above.z = level_next(v.z, -1)
	for view in ([2]View{around, above}) {
		if view.z < 0 {
			continue
		}
		tiles := tiles_in(view)
		for tile in tiles_next(&tiles) {
			if cache_use(&g_cache, tile) < 0 && !found {
				wanted, found = tile, true
			}
		}
	}
	return
}

@(private)
tile_load :: proc "contextless" (tile: Tile, pixels: []u32) -> (state: State, is_old: bool) {
	can_come := g_streams && tile.z <= STREAM_LEVEL_MOST
	f := folder()
	if f == nil {
		return .Awaited if can_come else .Missing, false
	}
	error := ipc.Fs_Error.Not_Found
	for i in 0 ..< len(kinds) {
		kind := (g_kind + i) % len(kinds)
		path: [48]u8
		error = ipc.fs_call(f, .Open, fmt.bprintf(path[:], "%i/%i/%i.%s", tile.z, tile.x, tile.y, kinds[kind]))
		if error == .None && f.channel.is_directory {
			error = .Not_Found
		}
		if error != .Not_Found {
			g_kind = kind
			break
		}
	}
	size := f.channel.size
	if error == .Not_Found {
		return .Awaited if can_come else .Missing, false
	}
	if error != .None || size > TILE_FILE_BYTES {
		return .Unreadable, false
	}
	count: int
	if count, error = ipc.fs_load(f, g_file[:size]); error != .None {
		return .Unreadable, false
	}
	state = tile_decode(g_file[:count], pixels)
	i := store_find(tile)
	if can_come && i >= 0 { // what the user put there is never old, and never written over
		if state != .Ready {
			return .Awaited, false
		}
		is_old = g_records[i].fresh_until < ipc.now_unix()
	}
	return
}

// By what is in the file, whatever its name says.
@(private)
tile_decode :: proc "contextless" (data: []u8, pixels: []u32) -> State {
	@(static) picture: image.Picture // as the decoder keeps where it is
	error: image.Error
	png := image.is_png(data)
	if png {
		picture, error = image.png_header(data)
	} else {
		picture, error = image.jpeg_header(data)
	}
	if error != .None && error != .Too_Large {
		return .Damaged
	}
	if picture.width != TILE_SIDE || picture.height != TILE_SIDE {
		return .Wrong_Size
	}
	if !png {
		_, _, error = image.jpeg_decode_bgra(&g_jpeg, data, pixels, TILE_SIDE)
		return .Ready if error == .None else .Damaged
	}
	picture.pixels = raw_data(g_colors[:])
	// White is the same in every theme, so a tile with holes stays good when another one is chosen.
	error = image.png_decode(&g_png, &picture, data, theme.WHITE)
	if error != .None && error != .Too_Much_Data {
		return .Damaged
	}
	for &pixel, i in pixels {
		pixel = u32(g_colors[i * 3]) << 16 | u32(g_colors[i * 3 + 1]) << 8 | u32(g_colors[i * 3 + 2])
	}
	return .Ready
}

// -- Pins --

pin_name :: proc "contextless" (pin: Pin) -> string {
	return string(g_text[pin.name:][:pin.name_count])
}

@(private)
pins_load :: proc "contextless" () -> Pins_Error {
	g_text_count, g_pin_count = 0, 0
	f := folder()
	if f == nil {
		return .No_Folder
	}
	g_files_error = ipc.fs_call(f, .Open, PINS_FILE)
	if g_files_error == .Not_Found {
		g_text_count = copy(g_text[:], PINS_HEADER) // written with the first pin
		return .None
	}
	if g_files_error == .None && f.channel.is_directory {
		g_files_error = .Exists
	}
	if g_files_error != .None {
		return .Files
	}
	size := f.channel.size
	if size > TEXT_BYTES_MOST {
		return .Too_Large
	}
	count: int
	count, g_files_error = ipc.fs_load(f, g_text[:size])
	if g_files_error == .None && count != int(size) {
		g_files_error = .Broken
	}
	if g_files_error != .None {
		return .Files
	}
	g_text_count = count
	g_pin_count = pins_read(string(g_text[:g_text_count]), g_pins[:])
	return .None
}

// Reads the file while nobody else can write it, which lasts until pins_save or pins_leave.
@(private)
pins_take :: proc "contextless" () -> Pins_Error {
	f := folder()
	if f == nil {
		return .No_Folder
	}
	if g_files_error = ipc.replace_begin(f, PINS_FILE); g_files_error != .None {
		return .Files
	}
	error := pins_load()
	if error != .None {
		pins_leave()
	}
	return error
}

@(private)
pins_leave :: proc "contextless" () {
	ipc.fs_call(folder(), .Forget)
}

pin_add :: proc "contextless" (place: Place, name: string) -> Pins_Error {
	if f := folder(); f != nil && !f.writable {
		return .Read_Only
	}
	pins_take() or_return
	line: [LINE_BYTES_MOST]u8
	count, ok := strings.line_add(string(g_text[:g_text_count]), pin_write(&line, place, name), g_next[:])
	if !ok {
		pins_leave()
		return .Full
	}
	return pins_save(count)
}

// Takes out the line of a pin, wherever it is by now.
pin_remove :: proc "contextless" (pin: Pin) -> Pins_Error {
	if f := folder(); f != nil && !f.writable {
		return .Read_Only
	}
	buffer: [LINE_BYTES_MOST]u8 // the text is read again
	line := string(buffer[:copy(buffer[:], g_text[pin.line:][:pin.line_count])])
	pins_take() or_return
	at := strings.line_find(string(g_text[:g_text_count]), line, int(pin.line))
	if at < 0 {
		pins_leave()
		return .Gone
	}
	return pins_save(strings.line_remove(string(g_text[:g_text_count]), at, g_next[:]))
}

// Puts the first bytes of g_next in place of the file, all of them or nothing.
@(private)
pins_save :: proc "contextless" (count: int) -> Pins_Error {
	error := ipc.replace_end(folder(), g_next[:count])
	if g_files_error = error; error != .None {
		return .Files
	}
	g_text_count = copy(g_text[:], g_next[:count])
	g_pin_count = pins_read(string(g_text[:g_text_count]), g_pins[:])
	return .None
}
