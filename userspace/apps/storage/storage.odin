/*
What takes the space on a disk: every folder with all that is in it, the largest first. [doc:services/45-storage#45]

  tree.odin   the table of folders and their sums    scan.odin  fills it from the disk
  kind.odin   what files are for, and the largest    tiles.odin  a map of all that as rectangles
  draw.odin   the window                             map.odin    the map in it
  trash.odin  deleting                               check.odin   looking for damage
  backup.odin  copies on another disk                backup_draw.odin  the pages of that
*/
package storage

import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

WORK_US :: 15_000 // our choice: between two looks at what the user does
SHOW_US :: 250_000 // our choice: between two pictures while it reads

g_ui: ui.Context
Asks :: enum { // if the picked row may be deleted
	None,
	Trash,
	Delete, // for good
	Repair, // or the volume put right
}

g_asks: Asks
g_as_map: bool // or else as a list
g_message: [160]u8
g_message_count: int
g_message_is_good: bool // or else something went wrong

// Says in the status line what went wrong, until the next key or click.
message_set :: proc "contextless" (parts: ..string) {
	g_message_count, g_message_is_good = 0, false
	for part in parts {
		g_message_count += copy(g_message[g_message_count:], part)
	}
}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "storage")
	scan_begin()
	switch app.g_folder_count {
	case 0: message_set("Nothing to look at: start it with a folder")
	case 1: folder_show(0)
	}
	show_us: u64 // when the next picture is due while it reads
	for {
		due, idle := false, true
		for event, key in app.next() {
			idle = false
			due |= ui.event(&g_ui, event)
			due |= event.kind == .Motion && map_touched()
			if event.kind == .Chosen {
				place_take()
				due = true
			}
			if key != 0 {
				due = true
				key_take(key, repeats = event.kind != .Key)
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		due |= backup_follow()
		if g_look.on {
			idle = false
			if now := ipc.now_us(); look_step(now + WORK_US) || now >= show_us {
				due, show_us = true, now + SHOW_US
			}
		}
		if work_is_left() && g_backup == nil {
			idle = false
			shown := work(ipc.now_us() + WORK_US)
			if now := ipc.now_us(); shown || now >= show_us || !work_is_left() {
				if g_asks == .None {
					rows_build()
				}
				due, show_us = true, now + SHOW_US
			}
		}
		if due || idle { // waking for nothing may mean a new size
			view_draw()
		}
		if (!work_is_left() || g_backup != nil) && !g_look.on {
			app.wait()
		}
	}
}

key_take :: proc "contextless" (key: keys.Key, repeats: bool) {
	if g_backup != nil {
		backup_key(key, repeats)
		return
	}
	if g_asks != .None {
		if !repeats {
			answer_take(ui.dialog_key(key))
		}
		return
	}
	if g_look.on {
		if key == keys.ESCAPE {
			look_stop()
		}
		return
	}
	if ui.list_key(&g_list, key) {
		row_follow()
		g_message_count = 0
		return
	}
	if repeats { // only moving does
		return
	}
	g_message_count = 0
	switch key {
	case 'l', keys.RIGHT, keys.ENTER:    row_open()
	case 'h', keys.LEFT, keys.BACKSPACE: folder_leave()
	case 'R':                            scan_begin()
	case 'c':                            look_begin()
	case 'b':                            backup_open()
	case 't', keys.TAB:                  g_as_map = !g_as_map
	case 'o':                            folder_start()
	case 'd', keys.DELETE:               g_asks = row_removable()
	case 'D', keys.SHIFT | keys.DELETE:  g_asks = row_removable(for_good = true)
	case 'q', keys.ESCAPE:               ipc.exit()
	}
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	how := g_asks
	if answer != .None {
		g_asks = .None
	}
	if answer != .Yes {
		return
	}
	if how == .Repair {
		look_begin(repairs = true)
	} else {
		row_remove(how)
	}
}
