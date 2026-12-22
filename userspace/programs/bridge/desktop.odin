package bridge

import "base:intrinsics"
import "lib:json"
import "lib:proto"
import "lib:tool"

// Windows, and the programs behind them. Services 24.6

WINDOW_US     :: u64(10_000_000) // our choice: for a new program to have a window, or a stopped one to lose it
SCREENSHOT_US :: u64(60_000_000) // our choice

// The windows as the window manager last told. It may be writing there.
desktop_read :: proc "contextless" () -> ^proto.Desktop_State {
	@(static) state: proto.Desktop_State
	state = {}
	for _ in 0 ..< 1000 {
		if g_desktop == nil {
			break
		}
		version := intrinsics.atomic_load(&g_desktop.version)
		state = g_desktop.now
		if version & 1 == 0 && intrinsics.atomic_load(&g_desktop.version) == version {
			break
		}
	}
	state.count = min(state.count, len(state.windows))
	return &state
}

window_find :: proc "contextless" (id: u32) -> ^proto.Desktop_Window {
	state := desktop_read()
	for &w in state.windows[:state.count] {
		if w.id == id {
			return &w
		}
	}
	return nil
}

windows :: proc "contextless" (params: json.Value) -> bool {
	members(params, {}, {}) or_return
	state := desktop_read()
	w := &g_out
	result_begin()
	number_put("width", u64(state.width))
	number_put("height", u64(state.height))
	json.name(w, "windows")
	json.array_begin(w)
	for &window in state.windows[:state.count] {
		json.object_begin(w)
		window_put(&window)
		json.object_end(w)
	}
	json.array_end(w)
	return true
}

window_put :: proc "contextless" (window: ^proto.Desktop_Window) {
	number: [20]u8
	place := proto.format_u64(&number, u64(window.workspace) + 1)
	#partial switch window.workspace {
	case .Scratchpad: place = "scratchpad"
	case .Minimized:  place = "minimized"
	case .Overlay:    place = "overlay"
	}
	number_put("id", u64(window.id))
	text_put("title", string(window.title[:min(window.title_count, len(window.title))]))
	text_put("workspace", place)
	bool_put("focused", bool(window.focused))
	number_put("x", u64(max(window.x, 0)))
	number_put("y", u64(max(window.y, 0)))
	number_put("width", u64(window.width))
	number_put("height", u64(window.height))
}

// Opens an app of the registry as the prompt does, or another program as `run` does.
open :: proc "contextless" (params: json.Value) -> bool {
	fields: [7]json.Value
	members(params, {"name", "args", "dir", "file", "net", "audio", "telemetry"}, fields[:]) or_return
	given := Given{fields[2], fields[3], fields[4], fields[5], fields[6]}
	args := fields[1]
	if args.kind != .None && args.kind != .Array {
		return refuse("args is a list")
	}
	buffer: [proto.PATH_BYTES_MOST]u8
	name, ok := json.text_read(fields[0], buffer[:])
	if !ok {
		return refuse("name is an app, or a path to a program")
	}
	flags := given_flags(given) or_return
	each := json.each(args)
	if app := tool.app_find(name); app != nil {
		if app.overlay || flags != {} || given.dir.kind != .None || given.file.kind != .None {
			return refuse("Only the window manager opens that" if app.overlay else "An app is given its args, and what it needs anyway")
		}
		proto.run_begin(app.grants)
		proto.run_add(name)
		for arg in app.args {
			folder := arg.type == .Folder
			if _, path, there := json.next(&each); there {
				path_give(path, folder) or_return
			} else if arg.count != .Optional || !volume_give() {
				return refuse(name, " needs a ", arg.name)
			}
		}
		if _, _, more := json.next(&each); more {
			return refuse("Those are too many args for ", name)
		}
	} else {
		proto.run_begin(flags)
		if proto.has(name, ':') {
			path_give(fields[0], folder = false) or_return
		} else if !proto.run_add(name) {
			return refuse("name is an app, or a path to a program")
		}
		given_add(given) or_return
		for _, arg in json.next(&each) {
			word_add("", arg) or_return
		}
	}

	error := run_begin()
	window: ^proto.Desktop_Window
	for end := proto.now_us() + WINDOW_US; error == .None && !g_run.ended && proto.now_us() < end; {
		if window = window_find(g_run.id); window != nil {
			break
		}
		wait(end)
	}
	result_begin()
	bool_put("ok", window != nil)
	if window != nil {
		window_put(window)
	} else if error != .None {
		text_put("stderr", proto.fs_error_text(error))
	} else {
		number_put("id", u64(g_run.id))
		text_put("stderr", string(g_run.text[:g_run.text_count]) if g_run.ended else "It has no window yet")
	}
	run_end()
	return true
}

// An app that wants a folder and was given none gets the first volume that is ours, as from the prompt.
volume_give :: proc "contextless" () -> bool {
	first: ^proto.Files
	for &f in g_files {
		if f.channel != nil && f.writable && (first == nil || f.volume < first.volume) {
			first = &f
		}
	}
	return first != nil && proto.run_give(first, "", folder = true)
}

stop :: proc "contextless" (params: json.Value) -> bool {
	fields: [1]json.Value
	members(params, {"id"}, fields[:]) or_return
	id, ok := json.number_read(fields[0])
	if !ok || id == 0 || id > u64(max(u32)) {
		return refuse("id is the number of a window")
	}
	proto.g_start.request.id = u32(id)
	error := proto.request(.Stop)
	for end := proto.now_us() + WINDOW_US; error == .None && window_find(u32(id)) != nil && proto.now_us() < end; {
		wait(end)
	}
	result_begin()
	bool_put("ok", error == .None)
	text_put("stderr", "" if error == .None else "There is no such window")
	return true
}

// The picture goes out while it is drawn, so it needs no room here, and what became of it follows.
screenshot :: proc "contextless" (params: json.Value) -> bool {
	members(params, {}, {}) or_return
	if g_desktop == nil {
		return refuse("There is no screen")
	}
	proto.run_begin({.Pipes, .Screen})
	proto.run_add("screenshot")
	if error := run_begin(); error != .None {
		return refuse("It cannot be started: ", proto.fs_error_text(error))
	}
	result_begin()
	json.name(&g_out, "png")
	json.base64_begin(&g_out)
	stopped := g_from.pipe == nil
	for end := proto.now_us() + SCREENSHOT_US; !stopped; {
		collect()
		ended := g_run.ended
		data, ok := output_look()
		if len(data) > 0 {
			json.base64_add(&g_out, data)
			proto.pipe_take(&g_from, len(data))
		} else if ended {
			break
		} else {
			wait(end)
		}
		stopped = !ok || g_lost || proto.now_us() >= end
	}
	json.base64_end(&g_out)
	if stopped {
		run_stop()
	}
	good := !stopped && !g_run.failed
	bool_put("ok", good)
	text_put("stderr", "" if good else string(g_run.text[:g_run.text_count]) if g_run.failed else "Stopped: it took too long")
	run_end()
	return true
}
