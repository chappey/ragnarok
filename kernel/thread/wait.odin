package thread

import "kernel:arch"
import "kernel:klib"
import "kernel:interrupt"

// Says that something may have happened. It is remembered until somebody waits, so the order of
// looking and waiting does not matter: look, wait, look again. Foundations 11.3
Event :: struct {
	raised:      bool,
	forever:     bool, // once raised it stays so, for everybody
	refs:        u32, // handles and waits of programs. Kernel ABI 3
	first, last: u32, // the waits for it, in g_waits; 0 is none
}

WAITS_MOST :: 64 // our choice: events that one thread can wait for at once

// One thread waiting for one event. Each thread has WAITS_MOST in a row, from its number times that on.
@(private)
Wait :: struct {
	event:          ^Event,
	next, previous: u32,
}

@(private)
g_waits: []Wait

// Wakes one waiting thread, or the next that comes. Interrupts may call it.
raise :: proc "contextless" (e: ^Event) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	e.raised = e.forever || e.first == 0
	for e.first != 0 {
		id := e.first / WAITS_MOST
		g_details[id].woken = int(e.first % WAITS_MOST)
		ready(id)
		if !e.forever {
			break
		}
	}
}

// False when tsc_us reached the deadline first; 0 sets none.
wait :: proc "contextless" (e: ^Event, deadline_us: u64 = 0) -> bool {
	events := [1]^Event{e}
	return wait_any(events[:], deadline_us) == 0
}

// Returns which of the events was raised, the first of several, and takes that one back. The others stay
// as they are. At most WAITS_MOST. -1 when tsc_us reached the deadline first; 0 sets none.
// -1 also after a cancel, for those who allow that.
wait_any :: proc "contextless" (list: []^Event, deadline_us: u64 = 0, can_cancel := false) -> int {
	events := list[:min(len(list), WAITS_MOST)]
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	for e, i in events {
		if e.raised {
			e.raised = e.forever
			return i
		}
	}
	id := g_runs[arch.core().index].current
	d := &g_details[id]
	if can_cancel && d.cancelled {
		return -1
	}
	for e, i in events {
		number := id * WAITS_MOST + u32(i)
		g_waits[number] = {event = e, previous = e.last}
		if e.last != 0 {
			g_waits[e.last].next = number
		} else {
			e.first = number
		}
		e.last = number
	}
	d.waits, d.can_cancel = len(events), can_cancel
	defer d.can_cancel = false
	if !block(nil, deadline_us) {
		waits_end(id) // the deadline may have passed before it slept
		return -1
	}
	return d.woken
}

// Takes a thread away from every event that it waits for.
@(private)
waits_end :: proc "contextless" (id: u32) {
	for &w in g_waits[id * WAITS_MOST:][:g_details[id].waits] {
		if w.previous != 0 {
			g_waits[w.previous].next = w.next
		} else {
			w.event.first = w.next
		}
		if w.next != 0 {
			g_waits[w.next].previous = w.previous
		} else {
			w.event.last = w.previous
		}
	}
	g_details[id].waits = 0
}

// Returns a vector that raises the event, or 0 when they have run out.
vector_claim :: proc "contextless" (name: string, e: ^Event) -> u8 {
	return interrupt.vector_claim(name, proc "contextless" (e: rawptr) {
		raise((^Event)(e))
	}, e)
}

sleep_until :: proc "contextless" (us: u64) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	block(nil, us)
}

sleep_ms :: proc "contextless" (ms: u64) {
	sleep_until(arch.tsc_us() + ms * 1000)
}

// Keeps other threads out for longer than a spinlock may, also across a wait. Foundations 11.4
Mutex :: struct {
	taken:       bool,
	passed_over: u32, // threads at the front of the queue that were woken once and came too late
	waiting:     Queue,
}

mutex_lock :: proc "contextless" (m: ^Mutex) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	if m.taken {
		block(&m.waiting, 0)
		if m.taken { // another was quicker, but not a second time
			m.passed_over += 1
			block(&m.waiting, 0, first = true)
		}
	}
	m.taken = true
}

mutex_unlock :: proc "contextless" (m: ^Mutex) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	// Handing it over every time would make all wait for the turn of each, and never end.
	if m.passed_over > 0 {
		m.passed_over -= 1
	} else {
		m.taken = false
	}
	if m.waiting.first != 0 {
		ready(m.waiting.first)
	}
}
