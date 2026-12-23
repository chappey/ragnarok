// DOOM, from its data alone: a WAD, which is not a part of the system. Services 32
// Try: doom 1:/doom1.wad
package doom

import "lib:app"
import "lib:fmt"
import "lib:game"
import "lib:ipc"

RATE      :: 35 // ticks in a second
WAD_BYTES :: 32 * 1024 * 1024 // our choice

g_wad: Wad
g_palettes: []Palette
g_title: Picture
g_screen: Screen

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	game.open(start, "doom", {width = WIDTH, height = HEIGHT, rate = RATE, aspect = 4.0 / 3})
	wad_load()
	for game.next() {
		for game.tick() {
			if game.was_pressed(.Escape) {
				game.quit()
			}
		}
		if canvas, ok := game.draw_begin(); ok {
			picture_draw(&g_screen, 0, 0, &g_title)
			screen_show(&g_screen, &g_palettes[0], canvas)
		}
	}
	ipc.exit()
}

// Without a good one the program ends here and says why.
wad_load :: proc "contextless" () {
	if app.g_folder_count == 0 {
		ipc.exit("It needs a WAD, such as doom1.wad")
	}
	files := &app.g_folders[0].files
	if error := ipc.fs_call(files, .Open); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	if files.channel.is_directory {
		ipc.exit("This is a folder, not a WAD")
	}
	size := files.channel.size
	if size > WAD_BYTES {
		ipc.exit("The WAD is larger than 32 MiB")
	}
	bytes := ipc.memory_new(max(int(size), 1))[:size]
	if _, error := ipc.fs_load(files, bytes); error != .None {
		ipc.exit(ipc.fs_error_text(error))
	}
	if wrong := wad_open(&g_wad, bytes); wrong != "" {
		ipc.exit(wrong)
	}
	g_palettes = lump_table(lump_need("PLAYPAL"), Palette)
	if len(g_palettes) == 0 {
		lump_refuse("PLAYPAL")
	}
	ok: bool
	if g_title, ok = picture_open(lump_need("TITLEPIC")); !ok {
		lump_refuse("TITLEPIC")
	}
}

lump_need :: proc "contextless" (name: string) -> ^Lump {
	lump, ok := lump_find(&g_wad, name)
	if !ok {
		text: [64]u8
		ipc.exit(fmt.bprintf(text[:], "The WAD has no %s", name))
	}
	return lump
}

lump_refuse :: proc "contextless" (name: string) -> ! {
	text: [64]u8
	ipc.exit(fmt.bprintf(text[:], "The WAD is damaged: its %s makes no sense", name))
}
