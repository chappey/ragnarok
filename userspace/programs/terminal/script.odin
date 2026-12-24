package terminal

import "lib:fmt"
import "lib:ipc"
import "lib:shell"

/*
What was typed goes to lib:shell, which takes it apart and says what to run. A script does what a person at this
prompt could do, and no more. Services 9.3, 70
*/

PENDING_BYTES :: 8 * 1024 // our choice
DRAW_US       :: u64(33_000) // our choice: how often a loop that never waits shows what it prints

g_shell: shell.Machine
g_pending: [PENDING_BYTES]u8 // lines that need more behind them
g_pending_count: int

scripts_open :: proc "contextless" () {
	g_shell.host = {
		run     = host_run,
		output  = host_output,
		read    = host_read,
		look    = host_look,
		stopped = host_stopped,
		fail    = host_fail,
	}
}

typed_run :: proc "contextless" (typed: string) {
	g_failed, g_cancelled = false, false
	if g_pending_count + len(typed) + 1 > len(g_pending) {
		g_pending_count = 0
		error_write("That is too long: a script has more room\n")
		return
	}
	scripts_open()
	g_pending_count += copy(g_pending[g_pending_count:], typed)
	if shell.do_text(&g_shell, string(g_pending[:g_pending_count])) == .Incomplete && !g_cancelled {
		g_pending[g_pending_count] = '\n'
		g_pending_count += 1
	} else {
		g_pending_count = 0
	}
}

host_run :: proc "contextless" (_: rawptr, l: ^shell.Line) -> (status: u32) {
	if g_headless && !line_allowed(l.stages) {
		return 1
	}
	line_run(l)
	return max(g_code, 1) if g_failed else g_code
}

host_output :: proc "contextless" (_: rawptr, on: bool) {
	was :: proc "contextless" (data: []u8) {
		if !shell.output_add(&g_shell, data) && !g_failed {
			error_write("That is more output than there is room for\n")
		}
	}
	g_result_put = was if on else result_put if g_headless else nil
	g_out = g_result_put
}

host_read :: proc "contextless" (_: rawptr, path: string, into: []u8) -> (count: int, ok: bool) {
	@(static) w: Walk
	g_failed = false
	path_find(&w.path, path) or_return
	c := path_open(&w.path) or_return
	if c.is_directory {
		return 0, error_write("A folder: ", path, "\n")
	}
	w.size = c.size
	if w.size > u64(len(into)) {
		return 0, error_write("Too long for a script: ", path, "\n")
	}
	for u64(count) < w.size {
		data := file_chunk(&w, u64(count)) or_return
		count += copy(into[count:], data)
	}
	return count, true
}

host_look :: proc "contextless" (_: rawptr, path: string) -> shell.Look {
	@(static) p: Path
	if !path_read(&p, path) {
		return .None
	}
	for &r in g_files {
		if r.channel == nil || r.volume != p.volume {
			continue
		}
		if below, ok := path_below(&r, path_text(&p)); ok && ipc.fs_call(&r.files, .Open, below) == .None {
			return .Folder if r.channel.is_directory else .File
		}
	}
	return .None
}

host_stopped :: proc "contextless" (_: rawptr) -> bool {
	@(static) drawn_us: u64
	collect()
	if now := ipc.now_us(); g_changed && now - drawn_us > DRAW_US {
		drawn_us = now
		screen_draw()
	}
	return g_cancelled || g_result_full
}

host_fail :: proc "contextless" (_: rawptr, name: string, line: int, error: shell.Error, word: string) {
	text: [32]u8
	at := fmt.bprintf(text[:], ":%i: ", line) if line > 0 else ""
	error_write(name, at, shell.error_texts[error], " " if word != "" else "", word, "\n")
}
