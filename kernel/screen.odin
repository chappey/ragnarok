package kernel

import "base:intrinsics"
import "kernel:display"
import "kernel:log"
import "kernel:memory"
import "kernel:task"
import "kernel:thread"
import "kernel:virtio_gpu"
import "lib:ipc"

// The screen as programs see it: pixels, and a page that says which parts changed. virtio-gpu is told of every
// frame; without it, the pixels are the firmware's framebuffer. [doc:abi#6] (6.3), [doc:drivers#4]

SCREEN_PIXELS_MOST :: 3840 * 2160 // our choice
GPU_DATA_MOST :: 40 << 20 // our choice: a frame of SCREEN_PIXELS_MOST and the commands sent with it

#assert(ipc.PARTS_MOST == virtio_gpu.PARTS_MOST && ipc.POINTER_SIZE == virtio_gpu.POINTER_SIZE)
#assert(size_of(ipc.Part) == size_of(virtio_gpu.Rect) && ipc.MONITORS_MOST == virtio_gpu.MONITORS_MOST)

g_display:         ^ipc.Display
g_display_wake:    thread.Event // raised by the card or the program
g_display_arrived: thread.Event // raised for the program
g_gpu:            ^ipc.Gpu_Card // nil if the card has no 3D
g_gpu_arrived:    thread.Event

screen_start :: proc "contextless" (init: ^task.Task, s: ^ipc.System) {
	d := shared_alloc(ipc.Display)
	g_display = d
	if virtio_gpu.is_present() {
		pages := min(memory.pages_of(SCREEN_PIXELS_MOST * size_of(u32)), memory.g_pages_free / 8) // our choice
		pixels := memory.boot_push_pages(int(pages))
		if virtio_gpu.open(pixels, pages * memory.PAGE_SIZE / size_of(u32), u64(uintptr(&d.pointer_image)), &g_display_wake) && screen_size_update(s) {
			bytes := int(pages * memory.PAGE_SIZE)
			s.pixels, s.pixels_pages = region_grant(init, rawptr(uintptr(pixels)), bytes, {.Read, .Write, .Grant}), pages
			s.display = interface_grant(init, d, size_of(ipc.Display), &g_display_arrived, &g_display_wake)
			if virtio_gpu.is_renderer() {
				card, card_pages := virtio_gpu.render_open(min(GPU_DATA_MOST, memory.g_pages_free / 16 * memory.PAGE_SIZE)) // our choice
				g_gpu = card
				s.gpu = interface_grant(init, card, int(card_pages * memory.PAGE_SIZE), &g_gpu_arrived, &g_display_wake)
			}
			thread.start("screen", screen_run)
			return
		}
		virtio_gpu.stop()
	}
	if fb := g_framebuffer; fb.pixels != nil && fb.pitch >= fb.width && u64(uintptr(fb.pixels)) % memory.PAGE_SIZE == 0 {
		bytes := int(fb.pitch) * int(fb.height) * size_of(u32)
		s.pixels, s.pixels_pages = region_grant(init, fb.pixels, bytes, {.Write_Combining, .Grant}), memory.pages_of(u64(bytes))
		s.display = interface_grant(init, d, size_of(ipc.Display), &g_display_arrived, &g_display_wake)
		s.screen = {width = fb.width, height = fb.height, pitch = fb.pitch, red_first = b32(fb.red_first), direct = true, monitor_count = 1}
		s.screen.monitors[0] = {0, 0, fb.width, fb.height}
	}
}

// Draws the log until a program shows its first frame.
screen_log :: proc "contextless" (c: u8) {
	if d := g_display; d == nil || intrinsics.atomic_load(&d.given.count) == 0 {
		display.draw(c)
	}
}

// Updates the screen size and monitor layout from the card. False if the card does not answer.
screen_size_update :: proc "contextless" (s: ^ipc.System) -> bool {
	monitors, width, height := virtio_gpu.monitors() or_return
	new := ipc.Screen{width = width, height = height, pitch = width, monitor_count = u32(monitors.count)}
	for m, i in monitors.list[:monitors.count] {
		new.monitors[i] = ipc.Part(m.r)
	}
	if s.screen != new {
		for m in new.monitors[:new.monitor_count] {
			log.line("INFO", "Screen: ", u64(m.width), "x", u64(m.height))
		}
		s.screen = new
	}
	return true
}

screen_run :: proc "contextless" () -> ! {
	d := g_display
	shown := u64(0)
	pointer, shapes := [2]u16{}, u32(0)
	warned := false
	for {
		busy := false // waiting for the card consumes g_display_wake, so check everything again after that
		if virtio_gpu.display_changed() {
			busy = true
			if screen_size_update(g_system) {
				thread.raise(&g_system_wake)
			}
		}
		at := transmute([2]u16)intrinsics.atomic_load((^u32)(&d.pointer))
		if new := intrinsics.atomic_load(&d.pointer_shapes); new != shapes {
			busy = true
			if virtio_gpu.pointer_change(u32(at.x), u32(at.y), bool(intrinsics.volatile_load(&d.pointer_hidden))) {
				pointer, shapes = at, new
			}
		} else if at != pointer && virtio_gpu.pointer_move(u32(at.x), u32(at.y)) {
			pointer = at
		}
		if given := intrinsics.atomic_load(&d.given.count); given != shown {
			busy = true
			parts: [ipc.PARTS_MOST]virtio_gpu.Rect // a private copy, as the program can still write to the original
			for &part, i in parts {
				part = virtio_gpu.Rect(intrinsics.volatile_load(&d.parts[i]))
			}
			count := min(intrinsics.volatile_load(&d.part_count), ipc.PARTS_MOST)
			ok := virtio_gpu.show(intrinsics.volatile_load(&d.width), intrinsics.volatile_load(&d.height), parts[:count])
			if !ok && !warned { // once, so that a program cannot flood the log
				log.line("WARN", "Screen: a frame could not be shown")
				warned = true
			}
			shown = given
			intrinsics.atomic_store(&d.shown.count, shown)
			thread.raise(&g_display_arrived)
		}
		if g_gpu != nil && intrinsics.atomic_load(&g_gpu.turn) == .Requested {
			busy = true
			g_gpu.ok = b32(virtio_gpu.render())
			intrinsics.atomic_store(&g_gpu.turn, .Responded)
			thread.raise(&g_gpu_arrived)
		}
		if !busy {
			thread.wait(&g_display_wake)
		}
	}
}

// Switches the screen back to the firmware's framebuffer, for a panic.
screen_panic :: proc "contextless" () {
	virtio_gpu.stop()
	display.reset()
}
