/*
A live monitor of the machine: processor load of all cores and of each, memory, threads, interrupts and what hardware
there is. Run it with: run --telemetry monitor

  monitor.odin   the keys, and what is read once a second
  view.odin      the window and its lists
  graph.odin     what happened in the last minutes
  hardware.odin  the machine
*/
package monitor

import "lib:app"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:ui"

SECOND        :: 1_000_000
PAGES_PER_MIB :: 256
ENTRIES_MOST  :: max(ipc.THREADS_MOST, ipc.VECTORS_MOST)
CORES_MOST    :: 64 // our choice: the others count only in the sum

Order :: enum {
	Load,
	Time,
	Name,
	Core,
	State,
	Memory,
}

// A thread or an interrupt, copied so that keys can sort and draw between two readings.
Entry :: struct {
	name:  ipc.Name,
	state: ipc.Thread_State,
	core:  u32,
	slot:  int, // its index in the telemetry
	total: u64, // microseconds of processor time, or interrupts
	rate:  u64, // how much that grew in the last second
	memory: ipc.Task_Memory,
}

// Indexed like the telemetry, to find the reading before.
g_thread_slots: [ENTRIES_MOST]Entry
g_vector_slots: [ENTRIES_MOST]Entry
g_threads: [ENTRIES_MOST]Entry
g_vectors: [ENTRIES_MOST]Entry
g_thread_count: int // of those that the filter leaves
g_thread_all: int
g_vector_count: int
g_order: Order
g_backward: bool
g_filter: ui.Field
g_typing: bool // keys go to the filter
g_paused: bool
g_now_us: u64
g_idle_us: u64
g_pages_used: u64
g_pages_all: u64
g_cores: int
g_load := -1 // these two in percent
g_core_loads: [CORES_MOST]int
g_core_idle_us: [CORES_MOST]u64
g_desktop: struct { // what the window manager counts. All 0 without a screen
	frames, pixels:          u64, // so far
	frames_rate, bytes_rate: u64, // in the last second
	last_us, max_us:         u32,
	is_there:                bool,
}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "monitor")
	t, d := ipc.telemetry_map(), ipc.desktop_map()
	due: u64
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			stale |= event.kind == .Motion && graph_touched()
			if key != 0 {
				key_take(key)
				stale = true
			}
			if event.kind == .Button {
				view_draw(t)
			}
			if event.kind == .Paste && g_typing {
				ui.field_paste(&g_filter, ipc.clip_pasted())
				threads_list()
				stale = true
			}
		}
		if t != nil && !g_paused && ipc.now_us() >= due {
			reading_take(t, d)
			stale = true
			// Counted from the last deadline so that the columns do not drift, unless it fell behind.
			now := ipc.now_us()
			due = due + SECOND if due + SECOND > now else now + SECOND
		}
		if stale || idle { // waking for nothing may mean a new size
			view_draw(t)
		}
		app.wait(due if t != nil && !g_paused else 0)
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	if g_typing {
		switch key {
		case keys.ENTER: g_typing = false
		case keys.ESCAPE:
			g_typing, g_filter.count = false, 0
			threads_list()
		case:
			if ui.field_key(&g_filter, key) {
				threads_list()
			} else {
				ui.list_key(&g_lists[g_page], key, letters = false)
			}
		}
		return
	}
	switch key {
	case 'q': ipc.exit()
	case keys.ESCAPE:
		if g_filter.count == 0 {
			ipc.exit()
		}
		g_filter.count = 0
		threads_list()
	case keys.TAB: g_page = Page((int(g_page) + 1) % len(Page))
	case '1' ..= '3': g_page = Page(int(key) - '1')
	case 'c': g_by_core = !g_by_core
	case 'p': g_paused = !g_paused
	case '/': g_page, g_typing = .Overview, true
	case 's': order_set(Order((int(g_order) + 1) % len(Order)))
	case 'r':
		g_backward = !g_backward
		threads_sort()
	case: ui.list_key(&g_lists[g_page], key)
	}
}

// The same one again turns it around.
order_set :: proc "contextless" (order: Order) {
	g_backward = !g_backward if order == g_order else false
	g_order = order
	threads_sort()
}

reading_take :: proc "contextless" (t: ^ipc.Telemetry, d: ^ipc.Desktop) {
	ipc.telemetry_refresh(t)
	span := t.now_us - g_now_us if g_now_us != 0 && t.now_us > g_now_us else 0
	g_pages_all = t.pages_all
	g_pages_used = t.pages_all - min(t.pages_free, t.pages_all)
	g_cores = int(clamp(t.cores, 1, ipc.THREADS_MOST))
	if span > 0 {
		all := span * u64(g_cores)
		idle := min(t.idle_us - min(g_idle_us, t.idle_us), all)
		g_load = int(((all - idle) * 100 + all / 2) / all)
		history_put(&g_load_history, all - idle, all)
		history_put(&g_memory_history, g_pages_used, g_pages_all)
	}
	// The first threads are the idle ones, one for each core and in their order. What those did not get was used.
	for i in 0 ..< min(g_cores, CORES_MOST) {
		ran := t.threads[i].ran_us
		if span > 0 {
			idle := min(ran - min(g_core_idle_us[i], ran), span)
			g_core_loads[i] = int(((span - idle) * 100 + span / 2) / span)
			history_put(&g_core_histories[i], span - idle, span)
		}
		g_core_idle_us[i] = ran
	}
	for &thread, i in t.threads {
		if span > 0 {
			entry := &g_thread_slots[i]
			is_same := entry.name == thread.name && thread.ran_us >= entry.total
			if !is_same {
				g_thread_histories[i] = {} // that was another one
			}
			grown := thread.ran_us - entry.total if is_same else 0
			history_put(&g_thread_histories[i], min(grown, span), span)
		}
	}
	if span > 0 {
		history_step()
	}
	g_now_us = t.now_us
	g_idle_us = t.idle_us
	desktop_take(d, span)

	for &thread, i in t.threads {
		entry := Entry{name = thread.name, state = thread.state, core = thread.core, slot = i, total = thread.ran_us, memory = thread.memory}
		entry_rate(&entry, &g_thread_slots[i], span)
	}
	threads_list()

	g_vector_count = 0
	for &vector, i in t.vectors {
		entry := Entry{name = vector.name, slot = i, total = vector.count}
		entry_rate(&entry, &g_vector_slots[i], span)
		if entry.name[0] != 0 {
			g_vectors[g_vector_count] = entry
			g_vector_count += 1
		}
	}
}

desktop_take :: proc "contextless" (d: ^ipc.Desktop, span: u64) {
	g_desktop.is_there = d != nil
	if d == nil {
		return
	}
	now, before := ipc.desktop_read(d), g_desktop
	rate :: proc "contextless" (now, before, span: u64) -> u64 {
		return ((now - before) * SECOND + span / 2) / span if span > 0 && now >= before else 0
	}
	g_desktop = {
		frames      = now.frames,
		pixels      = now.pixels_flushed,
		frames_rate = rate(now.frames, before.frames, span),
		bytes_rate  = rate(now.pixels_flushed, before.pixels, span) * size_of(u32),
		last_us     = now.compose_last_us,
		max_us      = now.compose_max_us,
		is_there    = true,
	}
}

// Works out the rate from the reading before, and takes its place.
entry_rate :: proc "contextless" (entry, slot: ^Entry, span: u64) {
	// The index can be another thread by now, which the name or a total that fell shows.
	if span > 0 && slot.name == entry.name && entry.total >= slot.total {
		entry.rate = ((entry.total - slot.total) * SECOND + span / 2) / span
	}
	slot^ = entry^
}

// Those to show, by the last reading and the filter.
threads_list :: proc "contextless" () {
	g_thread_count, g_thread_all = 0, 0
	filter := ui.field_text(&g_filter)
	for &entry in g_thread_slots {
		name := ipc.name_text(&entry.name)
		// One that has ended keeps its name, and the idle ones only run when nobody else does.
		if entry.state == .None || name == "" || name == "idle" {
			continue
		}
		g_thread_all += 1
		if filter == "" || fmt.find_fold(name, filter) >= 0 {
			g_threads[g_thread_count] = entry
			g_thread_count += 1
		}
	}
	threads_sort()
}

thread_comes_first :: proc "contextless" (a, b: ^Entry) -> bool {
	a, b := a, b
	if g_backward {
		a, b = b, a
	}
	switch g_order {
	case .Load:  return a.rate > b.rate || a.rate == b.rate && a.total > b.total
	case .Time:  return a.total > b.total
	case .Name:  return ipc.name_text(&a.name) < ipc.name_text(&b.name)
	case .Core:  return a.core < b.core
	case .Memory: return a.memory.own > b.memory.own
	case .State: return a.state == .Running && b.state != .Running || a.state == .Ready && b.state == .Waiting
	}
	return false
}

// Equal ones keep their places.
threads_sort :: proc "contextless" () {
	dsa.sort_few(g_threads[:g_thread_count], thread_comes_first)
}