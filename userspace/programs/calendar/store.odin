package calendar

import "lib:app"
import "lib:ipc"

// The one file. Each change reads it again first, so what somebody else has written there meanwhile stays.

FILE   :: "events.txt"
HEADER :: "# YYYY-MM-DD HH:MM <minutes> <title>, all day without a time, *-MM-DD for every year, YYYY-MM-DD/week for every week. Services 41.3\n"

Store_Error :: enum u8 {
	None,
	Files, // g_files_error says what
	No_Folder,
	Too_Large, // so nothing of it is shown, and nothing is written
	Full,
	Gone,
}

g_files_error: ipc.Fs_Error
g_text: [TEXT_BYTES_MOST]u8 // the file
g_text_count: int
g_next: [TEXT_BYTES_MOST]u8 // what is to come in its place
g_events: [EVENTS_MOST]Event
g_event_count: int
g_placed: int // where the line begins that was written last
g_strange, g_strange_first: int // lines that we do not understand, and the number of the first

text_now :: proc "contextless" () -> string {
	return string(g_text[:g_text_count])
}

events_now :: proc "contextless" () -> []Event {
	return g_events[:g_event_count]
}

store_error_text :: proc "contextless" (error: Store_Error) -> string {
	switch error {
	case .None:
	case .Files:     return ipc.fs_error_text(g_files_error)
	case .No_Folder: return "No folder for events: open it from the launcher"
	case .Too_Large: return FILE + " is over 256 KiB: not read, not changed"
	case .Full:      return FILE + " is full: 256 KiB at most"
	case .Gone:      return "That event is not in the file any more"
	}
	return ""
}

store_load :: proc "contextless" () -> Store_Error {
	g_text_count, g_event_count, g_strange, g_category_count = 0, 0, 0, 0
	if app.g_folder_count == 0 {
		return .No_Folder
	}
	f := &app.g_folders[0].files
	g_files_error = ipc.fs_call(f, .Open, FILE)
	if g_files_error == .Not_Found {
		g_text_count = copy(g_text[:], HEADER) // written with the first event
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
	text_take(count)
	return .None
}

@(private)
text_take :: proc "contextless" (count: int) {
	g_text_count, g_category_count = count, 0
	g_event_count, g_strange, g_strange_first = text_read(text_now(), g_events[:])
}

store_add :: proc "contextless" (line: string) -> Store_Error {
	store_load() or_return
	count, ok := text_add(text_now(), line, g_next[:])
	if !ok {
		return .Full
	}
	store_save(count) or_return
	g_placed = int(g_events[g_event_count - 1].line)
	return .None
}

// Writes another line in place of one that was `at` there when the user saw it.
store_change :: proc "contextless" (old: string, at: int, line: string) -> Store_Error {
	store_load() or_return
	place := line_find(text_now(), old, at)
	if place < 0 {
		return .Gone
	}
	count, ok := text_replace(text_now(), place, line, g_next[:])
	if !ok {
		return .Full
	}
	store_save(count) or_return
	g_placed = place
	return .None
}

// `at` is where the line was when the user saw it.
store_remove :: proc "contextless" (line: string, at: int) -> Store_Error {
	store_load() or_return
	place := line_find(text_now(), line, at)
	if place < 0 {
		return .Gone
	}
	return store_save(text_remove(text_now(), place, g_next[:]))
}

// Puts the first bytes of g_next in place of the file, all of them or nothing.
@(private)
store_save :: proc "contextless" (count: int) -> Store_Error {
	f := &app.g_folders[0].files
	error := ipc.fs_call(f, .Create, FILE)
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
	copy(g_text[:], g_next[:count])
	text_take(count)
	return .None
}
