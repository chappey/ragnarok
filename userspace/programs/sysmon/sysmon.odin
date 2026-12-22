// A live monitor of the machine: processor load with a history, memory, time since the start,
// threads and interrupts. Run it with: run --telemetry sysmon
package sysmon

import "lib:app"
import "lib:proto"

SECOND          :: 1_000_000
HISTORY_SECONDS :: 300
PAGES_PER_MIB   :: 256
ENTRIES_MOST    :: max(proto.THREADS_MOST, proto.VECTORS_MOST)

Order :: enum {
	Load,
	Time,
	Name,
}

// A thread or an interrupt, copied so that keys can sort and draw between two readings.
Entry :: struct {
	name:       proto.Name,
	name_count: int,
	state:      proto.Thread_State,
	core:       u32,
	total:      u64, // microseconds of processor time, or interrupts
	rate:       u64, // how much that grew in the last second
}

// Indexed like the telemetry, to find the reading before.
g_thread_slots: [ENTRIES_MOST]Entry
g_vector_slots: [ENTRIES_MOST]Entry
g_threads: [ENTRIES_MOST]Entry
g_vectors: [ENTRIES_MOST]Entry
g_thread_count: int
g_vector_count: int
g_order: Order
g_now_us: u64
g_idle_us: u64
g_pages_used: u64
g_pages_all: u64
g_load := -1
g_history: [HISTORY_SECONDS]u8
g_history_next: int
g_history_count: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^proto.Start) -> ! {
	app.open(start, "sysmon")
	t := proto.telemetry_map()
	due: u64
	for {
		for event, key in app.next() {
			switch key {
			case 'q', 0x1B:
				proto.exit()
			case '\t':
				g_focus = 1 - g_focus
			case 's':
				g_order = Order((int(g_order) + 1) % len(Order))
				threads_sort()
			case 'j', 0x0E:
				list_scroll(1)
			case 'k', 0x10:
				list_scroll(-1)
			case 0x04:
				list_scroll(max(g_page / 2, 1))
			case 0x15:
				list_scroll(-max(g_page / 2, 1))
			case 'g':
				g_top[g_focus] = 0
			case 'G':
				g_top[g_focus] = max(int)
			}
			if event.kind == .Wheel {
				list_scroll(-int(event.y))
			}
		}
		if t != nil && proto.now_us() >= due {
			reading_take(t)
			// Counted from the last deadline so that the columns do not drift, unless it fell behind.
			now := proto.now_us()
			due = due + SECOND if due + SECOND > now else now + SECOND
		}
		view_draw(t != nil)
		app.wait(due)
	}
}

// Drawing clamps the offset, as only that knows how long the list and the window are.
list_scroll :: proc "contextless" (lines: int) {
	g_top[g_focus] = max(min(g_top[g_focus], g_top_most[g_focus]) + lines, 0)
}

reading_take :: proc "contextless" (t: ^proto.Telemetry) {
	proto.telemetry_refresh(t)
	span := t.now_us - g_now_us if g_now_us != 0 && t.now_us > g_now_us else 0
	if span > 0 {
		all := span * u64(max(t.cores, 1))
		idle := min(t.idle_us - min(g_idle_us, t.idle_us), all)
		g_load = int(((all - idle) * 100 + all / 2) / all)
		g_history[g_history_next] = u8(g_load)
		g_history_next = (g_history_next + 1) % HISTORY_SECONDS
		g_history_count = min(g_history_count + 1, HISTORY_SECONDS)
	}
	g_now_us = t.now_us
	g_idle_us = t.idle_us
	g_pages_all = t.pages_all
	g_pages_used = t.pages_all - min(t.pages_free, t.pages_all)

	g_thread_count = 0
	for &thread, i in t.threads {
		entry := Entry{state = thread.state, core = thread.core, total = thread.ran_us}
		entry.name_count = copy(entry.name[:], proto.name_text(&thread.name))
		// One that has ended keeps its name, and the idle ones only run when nobody else does.
		entry_keep(entry, &g_thread_slots[i], span, g_threads[:], &g_thread_count, thread.state != .None && entry_name(&entry) != "idle")
	}
	threads_sort()

	g_vector_count = 0
	for &vector, i in t.vectors {
		entry := Entry{total = vector.count}
		entry.name_count = copy(entry.name[:], proto.name_text(&vector.name))
		entry_keep(entry, &g_vector_slots[i], span, g_vectors[:], &g_vector_count, true)
	}
}

entry_keep :: proc "contextless" (entry: Entry, slot: ^Entry, span: u64, list: []Entry, count: ^int, there: bool) {
	entry := entry
	// The index can be another thread by now, which the name or a total that fell shows.
	if span > 0 && slot.name == entry.name && entry.total >= slot.total {
		entry.rate = ((entry.total - slot.total) * SECOND + span / 2) / span
	}
	slot^ = entry
	if there && entry.name_count > 0 {
		list[count^] = entry
		count^ += 1
	}
}

entry_name :: proc "contextless" (entry: ^Entry) -> string {
	return string(entry.name[:entry.name_count])
}

thread_comes_first :: proc "contextless" (a, b: ^Entry) -> bool {
	switch g_order {
	case .Load:
		return a.rate > b.rate || a.rate == b.rate && a.total > b.total
	case .Time:
		return a.total > b.total
	case .Name:
		return entry_name(a) < entry_name(b)
	}
	return false
}

// By insertion: there are few threads, and equal ones keep their places.
threads_sort :: proc "contextless" () {
	for i in 1 ..< g_thread_count {
		entry := g_threads[i]
		at := i
		for ; at > 0 && thread_comes_first(&entry, &g_threads[at - 1]); at -= 1 {
			g_threads[at] = g_threads[at - 1]
		}
		g_threads[at] = entry
	}
}
