package kernel

import "kernel:arch"
import "kernel:klib"
import "kernel:input"
import "kernel:memory"
import "kernel:display"
import "kernel:thread"
import "lib:proto/window"

// The kernel's side of the desktop: it hands out the screen and the input, and starts what ended.
// The monitor is a program like any other to it, with window 0. Nuggets 10

HANG_US :: u64(2_000_000) // our choice

g_desktop: ^window.Desktop // nil without a screen
g_desktop_nugget: ^Nugget
g_desktop_wake: thread.Event
g_windows: [window.WINDOWS]^window.Window
g_asked: [window.WINDOWS]thread.Event

desktop_start :: proc "contextless" () {
	@(static, rodata) image := #load("../build/wm.exe")
	@(static, rodata) font := #load("../userspace/lib/font/CascadiaMono-Regular.ttf")
	fb := g_framebuffer
	if fb.pixels == nil || fb.pitch < fb.width || u64(uintptr(fb.pixels)) % memory.PAGE_SIZE != 0 {
		return
	}
	PAGE :: memory.PAGE_SIZE
	window_bytes := (size_of(window.Window) + int(fb.width) * int(fb.height) * size_of(u32) + PAGE - 1) / PAGE * PAGE
	windows_at := size_of(window.Desktop)
	font_at := windows_at + window.WINDOWS * window_bytes
	screen_at := font_at + (len(font) + PAGE - 1) / PAGE * PAGE
	if screen_at > len(memory.g_boot_arena.memory) / 2 {
		klib.log_line("WARN", "Desktop: not enough memory for a screen of this size")
		return
	}
	bytes := ([^]u8)(uintptr(memory.boot_push_pages(screen_at / PAGE)))[:screen_at]
	copy(bytes[font_at:], font)
	d := (^window.Desktop)(raw_data(bytes))
	d.windows_at, d.window_bytes = u64(windows_at), u64(window_bytes)
	d.font_at, d.font_bytes, d.screen_at = u64(font_at), u64(len(font)), u64(screen_at)
	d.width, d.height, d.pitch, d.red_first = fb.width, fb.height, fb.pitch, b32(fb.red_first)
	d.clock_start, d.clock_khz, d.unix_start = arch.g_tsc_boot, arch.g_tsc_khz, display.clock_unix_start()

	handles: [window.ASK + window.WINDOWS]^thread.Event
	handles[window.WAKE], handles[window.KERNEL] = &g_desktop_wake, &input.g_arrived
	for &w, i in g_windows {
		w = (^window.Window)(raw_data(bytes[windows_at + i * window_bytes:]))
		handles[window.ASK + i] = &g_asked[i]
	}
	monitor := g_windows[0]
	monitor.title_count = u32(copy(monitor.title[:], "monitor"))
	d.open[0] = true
	g_desktop = d
	display.g_drawn = monitor_drawn
	fb_bytes := int(fb.pitch) * int(fb.height) * size_of(u32)
	g_desktop_nugget = nugget_start("desktop", image, handles[:], {bytes, {.Read, .Write}}, {([^]u8)(fb.pixels)[:fb_bytes], {.Write_Combining}})
	programs_start(bytes[font_at:screen_at], window_bytes)
	thread.start("desktop input", desktop_run)
}

monitor_drawn :: proc "contextless" (top, end: int) {
	window.change(g_windows[0], top, end)
	thread.raise(&g_desktop_wake)
}

// The one reader of the input. The desktop also wakes it.
desktop_run :: proc "contextless" () -> ! {
	d, n := g_desktop, g_desktop_nugget
	taken, patience := u64(0), u64(0)
	for {
		thread.wait(&input.g_arrived, patience)
		for event in input.pop() {
			window.push(&d.events, window_event(event))
		}
		// It takes events at once, or it hangs. A new one finds all that it needs in the windows.
		pushed, popped := d.events.pushed, d.events.popped
		if popped == pushed || popped != taken {
			taken, patience = popped, 0 if popped == pushed else arch.tsc_us() + HANG_US
		}
		if nugget_has_ended(n) || (patience != 0 && arch.tsc_us() >= patience) {
			thread.sleep_ms(100)
			nugget_stop(n)
			d.events.pushed, d.events.popped = 0, 0
			nugget_restart(n)
			taken, patience = 0, 0
		}
		thread.raise(&g_desktop_wake)
		thread.raise(&g_programs_asked)

		w := g_windows[0]
		if width, height := w.width, w.height; width != w.drawn_width || height != w.drawn_height {
			if width <= d.width && height <= d.height && display.con_resize(window.pixels(w), width, height) {
				w.drawn_width, w.drawn_height = width, height
				display.con_flush()
			}
		}
		thread.raise(&g_asked[0]) // for the monitor, which also reads COM1
	}
}

window_event :: proc "contextless" (event: input.Event, ok := true) -> (window.Event, bool) #optional_ok {
	switch e in event {
	case input.Key:    return {kind = .Key, code = e.usage, down = e.down}, ok
	case input.Button: return {kind = .Button, code = e.number, down = e.down}, ok
	case input.Motion: return {kind = .Motion, x = e.x, y = e.y}, ok
	case input.Wheel:  return {kind = .Wheel, y = e.lines}, ok
	}
	return {}, ok
}

// What the monitor's thread waits for, and the next event for it.
monitor_signal :: proc "contextless" () -> ^thread.Event {
	return &g_asked[0] if g_desktop != nil else &input.g_arrived
}

monitor_event :: proc "contextless" () -> (event: window.Event, ok: bool) {
	if g_desktop != nil {
		return window.pop(&g_windows[0].events)
	}
	return window_event(input.pop())
}
