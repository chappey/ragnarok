package thread

import "kernel:arch"
import "kernel:interrupt"

// A binary signal that stays raised until a wait consumes it, so a raise before the wait is not lost.
// Check the state, wait, check again. [doc:foundations#11] (11.3)
Event :: struct {
	raised:       bool,
	stays_raised: bool, // no wait consumes it, and raise wakes every waiter
	refs:         u32, // handles and waits of programs. [doc:abi#2] (2.2)
	first, last:  u32, // its waits, as indices into g_waits; 0 is none
}

WAITS_MOST :: 64 // our choice: events that one thread can wait for at once

// One thread waiting for one event. Wait i of a thread is at Id * WAITS_MOST + i.
@(private)
Wait :: struct {
	event:          ^Event,
	next, previous: u32,
}

@(private)
g_waits: []Wait

// Wakes the first waiter, or lets the next wait return at once. Safe in interrupt handlers.
raise :: proc "contextless" (e: ^Event) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	e.raised = e.stays_raised || e.first == 0
	for e.first != 0 {
		id := Id(e.first / WAITS_MOST)
		g_threads_cold[id].woken = int(e.first % WAITS_MOST)
		wake(id)
		if !e.stays_raised {
			break
		}
	}
}

// False if the deadline, in tsc_us time, passed first. 0 is none.
wait :: proc "contextless" (e: ^Event, deadline_us: u64 = 0) -> bool {
	events := [1]^Event{e}
	return wait_any(events[:], deadline_us) == 0
}

// Waits for the first of at most WAITS_MOST events, consumes it and returns its index. If several are
// raised, the lowest index wins and the others stay raised. -1 if the deadline, in tsc_us time, passed first
// (0 is none), or if can_cancel is set and the thread was cancelled.
wait_any :: proc "contextless" (list: []^Event, deadline_us: u64 = 0, can_cancel := false) -> int {
	events := list[:min(len(list), WAITS_MOST)]
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	for e, i in events {
		if e.raised {
			e.raised = e.stays_raised
			return i
		}
	}
	id := g_core_states[arch.core().index].current
	d := &g_threads_cold[id]
	if can_cancel && d.cancelled {
		return -1
	}
	for e, i in events {
		number := u32(id) * WAITS_MOST + u32(i)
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
		waits_remove(id) // block returns without sleeping if the deadline has already passed
		return -1
	}
	return d.woken
}

// Unlinks all waits of a thread from their events.
@(private)
waits_remove :: proc "contextless" (id: Id) {
	for &w in g_waits[u32(id) * WAITS_MOST:][:g_threads_cold[id].waits] {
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
	g_threads_cold[id].waits = 0
}

// Allocates a vector whose interrupt raises the event. 0 if there is none.
vector_alloc :: proc "contextless" (name: string, e: ^Event) -> u8 {
	return interrupt.vector_alloc(name, proc "contextless" (e: rawptr) {
		raise((^Event)(e))
	}, e)
}

sleep_ms :: proc "contextless" (ms: u64) {
	end := arch.tsc_us() + ms * 1000
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	block(nil, end)
}

// A lock that may be held while its owner waits, unlike a spinlock. [doc:foundations#11] (11.4)
Mutex :: struct {
	taken:    bool,
	handoffs: u32, // waiters at the front that lost the race once; unlock hands them the mutex
	waiting:  Queue,
}

mutex_lock :: proc "contextless" (m: ^Mutex) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if m.taken {
		block(&m.waiting, 0)
		if m.taken { // lost the race to another thread; the next unlock hands it over
			m.handoffs += 1
			block(&m.waiting, 0, first = true)
		}
	}
	m.taken = true
}

// Locks the mutex if it is free, without waiting.
mutex_try :: proc "contextless" (m: ^Mutex) -> bool {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if m.taken {
		return false
	}
	m.taken = true
	return true
}

mutex_unlock :: proc "contextless" (m: ^Mutex) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	// Handing over on every unlock would force a thread switch for each lock (a lock convoy).
	if m.handoffs > 0 {
		m.handoffs -= 1
	} else {
		m.taken = false
	}
	if m.waiting.first != 0 {
		wake(m.waiting.first)
	}
}
