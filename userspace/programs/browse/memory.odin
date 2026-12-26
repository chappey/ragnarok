package browse

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:page"
import "lib:sys"
import "lib:theme"
import "lib:ui"

/*
Memory that the machine may not have, as all programs together can want more than there is. ipc.memory_new ends the
program then, and nobody would see why the window is gone. Services 65.4
*/

// Our choices: what this program takes for itself and its lists
OWN_BYTES    :: 20 << 20
UNPACK_LEAST :: 10 << 20
@(private = "file")
LISTS_BYTES  :: 8 << 20 // our choice: of OWN_BYTES, what is taken right at the start

g_blocks_most, g_pixels_most: int
g_pixels_plan: int // what g_pixels_most is without scripts
g_unpack_most: int // bytes that a picture can take while it is unpacked

// Shares out what is left beside the page and a window as large as the screen, so that no size of it and no
// picture can end the program.
memory_plan :: proc "contextless" () {
	window := ipc.window_pixels_most() * size_of(u32)
	left := ipc.memory_most() - OWN_BYTES - size_of(page.Page) - FLAT_BYTES - window
	kept := clamp((left - UNPACK_LEAST) / 2, 2 << 20, BLOCKS_MOST * BLOCK_BYTES)
	g_blocks_most, g_pixels_most = kept / BLOCK_BYTES, min(kept / size_of(u32), PIXELS_MOST)
	g_unpack_most = max(left - 2 * kept - 1 << 20, 0) // less its decoder
	for !memory_is_there(size_of(page.Page) + FLAT_BYTES + window + 2 * kept + LISTS_BYTES) {
		memory_missing()
	}
}

// As ipc.memory_try, but only nil says that there is not enough.
memory_try :: proc "contextless" (bytes: int) -> [^]u8 {
	at, _ := ipc.memory_try(bytes)
	return at
}

// Whether something else can take that much now.
memory_is_there :: proc "contextless" (bytes: int) -> bool {
	at := memory_try(bytes)
	if at != nil {
		ipc.memory_free(at, bytes)
	}
	return at != nil
}

/*
The memory of the scripts of a page. It begins small and grows where it is, as most pages need little and some more than 100
MiB. Each part is a mapping of its own, and nothing else is ever mapped behind the first one.
*/
@(private = "file")
HEAP_AT :: uintptr(0x4100_0000_0000) // our choice, 1 TiB behind this program. Memory without an address is given from 4 GiB on
@(private = "file")
HEAP_FIRST_BYTES :: 16 << 20 // our choice
@(private = "file")
HEAP_PART_BYTES :: 8 << 20 // our choice, the least that comes at a time
@(private = "file")
g_heap_parts: [32]int // bytes of each, one behind the other
@(private = "file")
g_heap_part_count, g_heap_bytes: int

@(private = "file")
heap_add :: proc "contextless" (bytes: int) -> bool {
	(g_heap_part_count < len(g_heap_parts)) or_return
	region, none := sys.region_new(u64(bytes / sys.PAGE_BYTES))
	(none == .None) or_return
	_, error := sys.region_map(region, {.Read, .Write}, u64(HEAP_AT) + u64(g_heap_bytes))
	sys.handle_close(region) // the mapping keeps it
	(error == .None) or_return
	g_heap_parts[g_heap_part_count] = bytes
	g_heap_part_count += 1
	g_heap_bytes += bytes
	return true
}

// nil if there is no room at all
heap_open :: proc "contextless" () -> []u8 {
	LEAST :: 4 << 20 // our choice
	for bytes := HEAP_FIRST_BYTES; bytes >= LEAST; bytes /= 2 {
		if heap_add(bytes) {
			if bytes == LEAST || memory_is_there(UNPACK_LEAST) { // the rest is for pictures
				break
			}
			heap_close()
		}
	}
	at := ([^]u8)(HEAP_AT)
	return at[:g_heap_bytes] if g_heap_bytes > 0 else nil
}

heap_size :: proc "contextless" () -> int {
	return g_heap_bytes
}

// At least so many bytes behind what is there, and how many it is. 0 if too little would be left for pictures.
heap_more :: proc "contextless" (bytes: int) -> int {
	if bytes > ipc.memory_most() {
		return 0
	}
	part := max((bytes + 1 << 20 - 1) &~ (1 << 20 - 1), HEAP_PART_BYTES)
	if !memory_is_there(part + max(UNPACK_LEAST, g_heap_bytes / 8)) || !heap_add(part) {
		return 0
	}
	return part
}

heap_close :: proc "contextless" () {
	at := HEAP_AT
	for bytes in g_heap_parts[:g_heap_part_count] {
		sys.region_unmap(rawptr(at), u64(bytes / sys.PAGE_BYTES))
		at += uintptr(bytes)
	}
	g_heap_part_count, g_heap_bytes = 0, 0
}
// Something of the page stays away.
memory_note :: proc "contextless" () {
	note_set("Not enough memory for all of this page. Close other windows and reload")
}

// Says so in the window until the user wants to try again, or closes it.
@(private = "file")
memory_missing :: proc "contextless" () {
	for {
		if _, ok := app.picture_begin(); ok {
			c := &g_ui
			ui.begin(c, app.g_target, &app.g_grid.renderer)
			draw.fill(c.surface, c.surface.clip, theme.BG)
			area := draw.inset(c.surface.clip, theme.PADDING)
			line := ui.line_height(c)
			ui.label(c, draw.split_top(&area, line), "Not enough memory for this window", theme.ERR)
			ui.label(c, draw.split_top(&area, line), "Close other windows,")
			ui.label(c, draw.split_top(&area, line), "then press Enter")
			app.picture_show(0, c.surface.clip.h)
			ui.end(c)
		}
		app.wait()
		for _, key in app.next() {
			if app.g_closes == .Wished {
				ipc.exit()
			}
			if key == keys.ENTER {
				return
			}
		}
	}
}
