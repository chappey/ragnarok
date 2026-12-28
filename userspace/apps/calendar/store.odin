package calendar

import "lib:ipc"
import "lib:strings"
import "lib:system/calendar"
import "lib:ui/app"

// The one file. Each change reads it again first, so what somebody else has written there meanwhile stays.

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
g_text: [calendar.TEXT_BYTES_MOST]u8 // the file
g_text_count: int
g_next: [calendar.TEXT_BYTES_MOST]u8 // what is to come in its place
g_events: [calendar.EVENTS_MOST]calendar.Event
g_event_count: int
g_categories: calendar.Categories // in them
g_placed: int // where the line begins that was written last
g_strange, g_strange_first: int // lines that we do not understand, and the number of the first

text_now :: proc "contextless" () -> string {
	return string(g_text[:g_text_count])
}

events_now :: proc "contextless" () -> []calendar.Event {
	return g_events[:g_event_count]
}

store_error_text :: proc "contextless" (error: Store_Error) -> string {
	switch error {
	case .None:
	case .Files:     return ipc.fs_error_text(g_files_error)
	case .No_Folder: return "No folder for events: open it from the launcher"
	case .Too_Large: return calendar.FILE + " is over 256 KiB: not read, not changed"
	case .Full:      return calendar.FILE + " is full: 256 KiB at most"
	case .Gone:      return "That event is not in the file any more"
	}
	return ""
}

store_load :: proc "contextless" () -> Store_Error {
	g_text_count, g_event_count, g_strange, g_categories.count = 0, 0, 0, 0
	if app.g_folder_count == 0 {
		return .No_Folder
	}
	f := &app.g_folders[0].files
	g_files_error = ipc.fs_call(f, .Open, calendar.FILE)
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
	if size > calendar.TEXT_BYTES_MOST {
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
	g_text_count = count
	g_event_count, g_strange, g_strange_first = calendar.text_read(text_now(), g_events[:], &g_categories)
}

// Reads the file while nobody else can write it, which lasts until store_save or store_leave.
@(private)
store_take :: proc "contextless" () -> Store_Error {
	if app.g_folder_count == 0 {
		return store_load()
	}
	if g_files_error = ipc.replace_begin(&app.g_folders[0].files, calendar.FILE); g_files_error != .None {
		return .Files
	}
	error := store_load()
	if error != .None {
		store_leave()
	}
	return error
}

@(private)
store_leave :: proc "contextless" () {
	ipc.fs_call(&app.g_folders[0].files, .Forget)
}

store_add :: proc "contextless" (line: string) -> Store_Error {
	store_take() or_return
	count, ok := strings.line_add(text_now(), line, g_next[:])
	if !ok {
		store_leave()
		return .Full
	}
	store_save(count) or_return
	g_placed = int(g_events[g_event_count - 1].line)
	return .None
}

// Writes another line in place of one that was `at` there when the user saw it.
store_change :: proc "contextless" (old: string, at: int, line: string) -> Store_Error {
	store_take() or_return
	place := strings.line_find(text_now(), old, at)
	if place < 0 {
		store_leave()
		return .Gone
	}
	count, ok := calendar.text_replace(text_now(), place, line, g_next[:])
	if !ok {
		store_leave()
		return .Full
	}
	store_save(count) or_return
	g_placed = place
	return .None
}

// `at` is where the line was when the user saw it.
store_remove :: proc "contextless" (line: string, at: int) -> Store_Error {
	store_take() or_return
	place := strings.line_find(text_now(), line, at)
	if place < 0 {
		store_leave()
		return .Gone
	}
	return store_save(strings.line_remove(text_now(), place, g_next[:]))
}

// Puts the first bytes of g_next in place of the file, all of them or nothing.
@(private)
store_save :: proc "contextless" (count: int) -> Store_Error {
	error := ipc.replace_end(&app.g_folders[0].files, g_next[:count])
	if g_files_error = error; error != .None {
		return .Files
	}
	copy(g_text[:], g_next[:count])
	text_take(count)
	return .None
}
