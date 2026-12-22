package kernel

import "kernel:arch"
import "kernel:block"
import "kernel:memory"
import "kernel:thread"
import edit_shared "../nuggets/edit/shared"
import files "../nuggets/fat/shared"
import "../nuggets/window"

// Programs with a window. The memory of each is set aside at boot, where it waits for something to
// do; closing one puts it back to its start. One thread saves their files and closes them. Nuggets 11

Program :: struct {
	nugget:    ^Nugget,
	document:  ^edit_shared.Document,
	partition: block.Partition,
	path:      Path, // ours, as the program could change its own
}

g_programs: [window.WINDOWS - 1]Program // each with the window after its number
g_programs_asked: thread.Event

programs_start :: proc "contextless" (font: []u8, window_bytes: int) {
	@(static, rodata) image := #load("../build/edit.exe")
	size := size_of(edit_shared.Document)
	for &p, i in g_programs {
		bytes := ([^]u8)(uintptr(memory.boot_push_pages(size / memory.PAGE_SIZE)))[:size]
		d := (^edit_shared.Document)(raw_data(bytes))
		d.font_at, d.font_bytes = u64(size), u64(len(font))
		d.window_at, d.window_bytes = u64(size + len(font)), u64(window_bytes)
		d.clock_start, d.clock_khz = arch.g_tsc_boot, arch.g_tsc_khz
		p.document = d
		handles := [4]^thread.Event {
			window.ASKED       = &g_asked[1 + i],
			window.CHANGED     = &g_desktop_wake,
			edit_shared.KERNEL = &g_programs_asked,
		}
		p.nugget = nugget_start("edit", image, handles[:], {bytes, {.Read, .Write}}, {font, {.Read}}, {([^]u8)(g_windows[1 + i])[:window_bytes], {.Read, .Write}})
	}
	thread.start("programs", programs_run)
}

programs_run :: proc "contextless" () -> ! {
	for {
		thread.wait(&g_programs_asked)
		for &p, i in g_programs {
			d := p.document
			switch {
			case !g_desktop.open[1 + i]:
				if nugget_has_ended(p.nugget) { // while it waited for work
					program_reset(&p, 1 + i)
				}
			case nugget_has_ended(p.nugget) || g_desktop.end[1 + i] || d.step == .Close:
				g_desktop.open[1 + i] = false
				thread.raise(&g_desktop_wake)
				program_reset(&p, 1 + i)
			case d.step == .Save:
				d.error = program_save(&p)
				d.step = .Edit
				thread.raise(&g_asked[1 + i])
			}
		}
	}
}

program_reset :: proc "contextless" (p: ^Program, number: int) {
	nugget_stop(p.nugget)
	w := g_windows[number]
	w.events.pushed, w.events.popped = 0, 0
	w.drawn_width, w.drawn_height, w.width, w.height = 0, 0, 0, 0
	w.text_size, w.title_count = 0, 0
	g_desktop.end[number] = false
	p.document.step = .Closed
	nugget_restart(p.nugget)
}

program_save :: proc "contextless" (p: ^Program) -> files.Error {
	thread.mutex_lock(&g_files_mutex)
	defer thread.mutex_unlock(&g_files_mutex)
	if now, there := block.partition_at(p.path.number); !there || now != p.partition {
		return .Refused
	}
	error := save_begin(&p.path)
	if error != .None {
		return error
	}
	text := p.document.text.bytes[:min(p.document.size, edit_shared.TEXT_BYTES_MOST)]
	return save_end(save_add(text))
}

monitor_edit :: proc "contextless" (args: []string) {
	if g_desktop == nil {
		complain("There is no desktop\n")
		return
	}
	for &p, i in g_programs {
		if !g_desktop.open[1 + i] && p.document.step == .Closed && !nugget_has_ended(p.nugget) {
			if program_open(&p, args[0]) {
				g_desktop.open[1 + i] = true
				thread.raise(&g_asked[1 + i])
				thread.raise(&g_desktop_wake)
			}
			return
		}
	}
	complain("Four are open already\n")
}

// Gives the program the file, or an empty text if there is no such file yet.
program_open :: proc "contextless" (p: ^Program, text: string) -> bool {
	d := p.document
	d.size = 0
	path_find(&p.path, text) or_return
	path_open(&p.path, missing_is_good = true) or_return
	s := g_reader.shared
	if s.error == .None {
		size := s.size
		if s.is_directory || size > edit_shared.TEXT_BYTES_MOST {
			return complain("That is a folder, or larger than 4 MiB\n")
		}
		for u64(d.size) < size {
			data := file_piece(u64(d.size), size) or_return
			d.size += u32(copy(d.text.bytes[d.size:], data))
		}
	}
	p.partition = g_reader.partition
	d.path_count = u32(copy(d.path[:], path_text(&p.path)))
	d.step = .Edit
	return true
}
