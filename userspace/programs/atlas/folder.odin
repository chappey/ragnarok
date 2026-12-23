package atlas

import "lib:app"
import "lib:fmt"
import "lib:image"
import "lib:ipc"
import "lib:theme"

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
}

pins_error_text :: proc "contextless" (error: Pins_Error) -> string {
	switch error {
	case .None:
	case .Files:     return ipc.fs_error_text(g_files_error)
	case .No_Folder: return "There is no folder for pins"
	case .Read_Only: return "This folder cannot be written"
	case .Too_Large: return PINS_FILE + " is over 256 KiB: not read, not changed"
	case .Full:      return PINS_FILE + " is full: 256 KiB at most"
	}
	return ""
}

// The connection, or nil.
folder :: proc "contextless" () -> ^ipc.Files {
	return &app.g_folders[0].files if app.g_folder_count > 0 else nil
}

folder_load :: proc "contextless" () {
	g_levels, g_attribution_count = {}, 0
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
	if ipc.fs_call(f, .Open, ATTRIBUTION_FILE) == .None && !f.channel.is_directory {
		if data, error := ipc.fs_read(f, 0, LINE_BYTES_MOST); error == .None {
			line, _ := line_at(string(data), 0)
			g_attribution_count = copy(g_attribution[:], text_cut(trim(line), LINE_SHOWN_BYTES))
		}
	}
}

has_levels :: proc "contextless" () -> bool {
	for there in g_levels {
		if there {
			return true
		}
	}
	return false
}

// The nearest level that is there, up or down from `z` but not `z` itself. -1 if there is none.
level_next :: proc "contextless" (z, by: int) -> int {
	for next := z + by; next >= 0 && next <= LEVEL_MOST; next += by {
		if g_levels[next] {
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
		value, digits := fmt.read_u64(name)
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
	in_sight := (size.x / TILE_SIDE + 2) * (size.y / TILE_SIDE + 2)
	count := clamp(in_sight * 4 / 3, SLOTS_LEAST, SLOTS_MOST) // some more, for the way back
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

// Loads a few of those in sight, first the ones near the middle. False if there was nothing to do.
tiles_step :: proc "contextless" (v: View) -> bool {
	began := ipc.now_us()
	g_cache.round += 1
	loaded := 0
	for ; loaded < STEP_TILES && (loaded == 0 || ipc.now_us() - began < STEP_US); loaded += 1 {
		wanted: Tile
		nearest := max(int)
		tiles := tiles_in(v)
		for tile, r in tiles_next(&tiles) {
			if cache_use(&g_cache, tile) >= 0 {
				continue
			}
			if parent, _ := parent_find(tile); parent >= 0 {
				g_cache.slots[parent].used = g_cache.round // it is on show meanwhile
			}
			away := [2]int{r.x + r.w / 2, r.y + r.h / 2} - v.size / 2
			if distance := away.x * away.x + away.y * away.y; distance < nearest {
				wanted, nearest = tile, distance
			}
		}
		if nearest == max(int) {
			break
		}
		slot := cache_take(&g_cache, wanted)
		if slot < 0 {
			break // more are in sight than there is memory for
		}
		g_cache.slots[slot].state = tile_load(wanted, tile_pixels(slot))
	}
	return loaded > 0
}

@(private)
tile_load :: proc "contextless" (tile: Tile, pixels: []u32) -> State {
	f := folder()
	if f == nil {
		return .Missing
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
		return .Missing
	}
	if error != .None || size > TILE_FILE_BYTES {
		return .Unreadable
	}
	count: int
	if count, error = ipc.fs_load(f, g_file[:size]); error != .None {
		return .Unreadable
	}
	return tile_decode(g_file[:count], pixels)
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

// Reads the file again first, so what somebody else has written there meanwhile stays.
pin_add :: proc "contextless" (place: Place, name: string) -> Pins_Error {
	if f := folder(); f != nil && !f.writable {
		return .Read_Only
	}
	pins_load() or_return
	line: [LINE_BYTES_MOST]u8
	count, ok := text_add(string(g_text[:g_text_count]), pin_write(&line, place, name), g_next[:])
	if !ok {
		return .Full
	}
	return pins_save(count)
}

// Puts the first bytes of g_next in place of the file, all of them or nothing.
@(private)
pins_save :: proc "contextless" (count: int) -> Pins_Error {
	f := folder()
	error := ipc.fs_call(f, .Create, PINS_FILE)
	if error == .None {
		for at := 0; error == .None; {
			c := f.channel
			chunk := copy(c.data.bytes[:], g_next[at:count])
			c.count = u32(chunk)
			error = ipc.fs_call(f, .Write)
			at += chunk
			if chunk < ipc.FILE_BYTES {
				break
			}
		}
		if end := ipc.fs_call(f, .Keep if error == .None else .Forget); error == .None {
			error = end
		}
	}
	if g_files_error = error; error != .None {
		return .Files
	}
	g_text_count = copy(g_text[:], g_next[:count])
	g_pin_count = pins_read(string(g_text[:g_text_count]), g_pins[:])
	return .None
}
