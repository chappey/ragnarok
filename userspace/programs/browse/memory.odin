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

// Our choices: what a program may have (PAGES_MOST of init), and what this one takes for itself and its lists
MEMORY_BYTES :: 128 << 20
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
	left := MEMORY_BYTES - OWN_BYTES - size_of(page.Page) - FLAT_BYTES - window
	kept := clamp((left - UNPACK_LEAST) / 2, 2 << 20, BLOCKS_MOST * BLOCK_BYTES)
	g_blocks_most, g_pixels_most = kept / BLOCK_BYTES, min(kept / size_of(u32), PIXELS_MOST)
	g_unpack_most = max(left - 2 * kept - 1 << 20, 0) // less its decoder
	for !memory_is_there(size_of(page.Page) + FLAT_BYTES + window + 2 * kept + LISTS_BYTES) {
		memory_missing()
	}
}

// As ipc.memory_new, but nil if there is not enough.
memory_try :: proc "contextless" (bytes: int) -> [^]u8 {
	r, error := sys.region_new(u64(bytes + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES)
	if error != .None {
		return nil
	}
	defer sys.handle_close(r) // the mapping keeps it
	at: rawptr
	at, error = sys.region_map(r, {.Read, .Write})
	return ([^]u8)(at) if error == .None else nil
}

// Whether something else can take that much now.
memory_is_there :: proc "contextless" (bytes: int) -> bool {
	at := memory_try(bytes)
	if at != nil {
		ipc.memory_free(at, bytes)
	}
	return at != nil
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
