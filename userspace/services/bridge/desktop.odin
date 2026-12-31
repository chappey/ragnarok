package bridge

import "lib:encoding/json"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/registry"

// Windows, and the programs behind them. [doc:services/24-bridge#24] (24.6)

WINDOW_US     :: u64(10_000_000) // our choice: for a new program to have a window, or a stopped one to lose it
SCREENSHOT_US :: u64(60_000_000) // our choice

window_find :: proc "contextless" (id: u32) -> ^ipc.Desktop_Window {
	state := ipc.desktop_read(g_desktop)
	for &w in state.windows[:state.count] {
		if w.id == id {
			return &w
		}
	}
	return nil
}

windows :: proc "contextless" (_: []json.Value) -> bool {
	state := ipc.desktop_read(g_desktop)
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

window_put :: proc "contextless" (window: ^ipc.Desktop_Window) {
	number: [20]u8
	place := strconv.format_u64(&number, u64(window.workspace) + 1)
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
open :: proc "contextless" (params: []json.Value) -> bool {
	if line_is_there() {
		return false
	}
	title, args := params[0], params[1]
	given := Given{params[2], params[3], params[4], params[5], params[6], params[7]}
	if args.kind != .None && args.kind != .Array {
		return refuse("args is a list")
	}
	buffer: [ipc.PATH_BYTES_MOST]u8
	name, ok := json.text_read(title, buffer[:])
	if !ok {
		return refuse("name is an app, or a path to a program")
	}
	flags := given_flags(given) or_return
	each := json.iterator(args)
	if app := registry.app_find(name); app != nil {
		if app.overlay || flags != {} || given.dir.kind != .None || given.file.kind != .None {
			return refuse("Only the window manager opens that" if app.overlay else "An app is given its args, and what it needs anyway")
		}
		grants := app.grants - {.Clipboard} // which we do not have. [doc:security#3] (3.11)
		if !g_audio {
			grants -= {.Audio}
		}
		if !g_net {
			grants -= {.Net}
		}
		ipc.run_begin(grants)
		ipc.run_add(name)
		for i := 0; ; i += 1 {
			if i >= len(app.args) && (len(app.args) == 0 || app.args[len(app.args) - 1].count < .Some) {
				break
			}
			arg := app.args[min(i, len(app.args) - 1)] // the last one may come more than once
			_, path, there := json.next(&each)
			if !there && i >= len(app.args) {
				break
			}
			if arg.type == .Page { // an address is only a word
				word: [ipc.PATH_BYTES_MOST]u8
				text, is_text := json.text_read(path, word[:])
				if !there || is_text && registry.is_address(text) {
					if there {
						word_add("", path) or_return
					}
					continue
				}
			}
			if arg.type == .Text {
				if there {
					word_add("", path) or_return
				}
				continue
			}
			if there {
				path_give(path, arg.type, app.reads) or_return
			} else if arg.count != .Optional || !volume_give() {
				return refuse(name, " needs a ", arg.name)
			}
		}
		if _, _, more := json.next(&each); more {
			return refuse("Those are too many args for ", name)
		}
		if app.makes != "" && volume_first() != nil && !ipc.run_give_made(volume_first(), app.makes) {
			return refuse(TOO_LONG)
		}
	} else {
		ipc.run_begin(flags)
		if strings.contains_byte(name, ':') {
			path_give(title, .Path) or_return
		} else if !ipc.run_add(name) {
			return refuse("name is an app, or a path to a program")
		}
		given_add(given) or_return
		for _, arg in json.next(&each) {
			word_add("", arg) or_return
		}
	}

	error := run_begin()
	window: ^ipc.Desktop_Window
	for end := ipc.now_us() + WINDOW_US; error == .None && !g_run.ended && ipc.now_us() < end; {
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
		text_put("stderr", ipc.start_error_text(error))
	} else {
		number_put("id", u64(g_run.id))
		text_put("stderr", string(g_run.text[:g_run.text_count]) if g_run.ended else "It has no window yet")
	}
	run_end()
	return true
}

// An app that wants a folder and was given none gets the first volume that is ours, as from the prompt.
volume_give :: proc "contextless" () -> bool {
	first := volume_first()
	return first != nil && ipc.run_give(first, "", folder = true)
}

// The first one that can be written.
volume_first :: proc "contextless" () -> (first: ^ipc.Files) {
	for &f in g_files {
		if f.channel != nil && f.writable && (first == nil || f.volume < first.volume) {
			first = &f
		}
	}
	return
}

stop :: proc "contextless" (params: []json.Value) -> bool {
	id, ok := json.number_read(params[0])
	if !ok || id == 0 || id > u64(max(u32)) {
		return refuse("id is the number of a window")
	}
	ipc.g_start.request.id = u32(id)
	error := ipc.request(.Stop)
	for end := ipc.now_us() + WINDOW_US; error == .None && window_find(u32(id)) != nil && ipc.now_us() < end; {
		wait(end)
	}
	result_begin()
	bool_put("ok", error == .None)
	text_put("stderr", "" if error == .None else "There is no such window")
	return true
}

// The picture goes out while it is drawn, so it needs no room here, and what became of it follows.
screenshot :: proc "contextless" (params: []json.Value) -> bool {
	if g_desktop == nil {
		return refuse("There is no screen")
	}
	if line_is_there() {
		return false
	}
	ipc.run_begin({.Pipes, .Screen})
	ipc.run_add("screenshot")
	if rect := params[0]; rect.kind != .None {
		RECT :: "rect is [x, y, width, height]"
		if rect.kind != .Array {
			return refuse(RECT)
		}
		each, count := json.iterator(rect), 0
		for _, side in json.next(&each) {
			value, ok := json.number_read(side)
			if !ok || count == 4 {
				return refuse(RECT)
			}
			number: [20]u8
			ipc.run_add(strconv.format_u64(&number, value))
			count += 1
		}
		if count != 4 {
			return refuse(RECT)
		}
	}
	if error := run_begin(); error != .None {
		return refuse("It could not start: ", ipc.start_error_text(error))
	}
	result_begin()
	json.name(&g_out, "png")
	json.base64_begin(&g_out)
	stopped := g_from.pipe == nil
	for end := ipc.now_us() + SCREENSHOT_US; !stopped; {
		collect()
		ended := g_run.ended
		data, ok := output_look()
		if len(data) > 0 {
			json.base64_add(&g_out, data)
			ipc.pipe_take(&g_from, len(data))
		} else if ended {
			break
		} else {
			wait(end)
		}
		stopped = !ok || g_lost || ipc.now_us() >= end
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
