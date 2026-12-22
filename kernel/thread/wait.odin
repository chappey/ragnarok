package thread

import "../arch"
import "../base"
import "../interrupt"

// Says that something may have happened. It is remembered until somebody waits, so the order of
// looking and waiting does not matter: look, wait, look again. Foundations 11.3
Signal :: struct {
	raised:  bool,
	waiting: Queue,
}

// Wakes one waiting thread, or the next that comes. Interrupts may call it.
raise :: proc "contextless" (s: ^Signal) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if s.waiting.first != 0 {
		ready(s.waiting.first)
	} else {
		s.raised = true
	}
}

// False when tsc_us reached the deadline first; 0 sets none.
wait :: proc "contextless" (s: ^Signal, deadline_us: u64 = 0) -> bool {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if s.raised {
		s.raised = false
		return true
	}
	return block(&s.waiting, deadline_us)
}

// Returns a vector that raises the signal, or 0 when they have run out.
vector_claim :: proc "contextless" (name: string, s: ^Signal) -> u8 {
	return interrupt.vector_claim(name, proc "contextless" (s: rawptr) {
		raise((^Signal)(s))
	}, s)
}

sleep_until :: proc "contextless" (us: u64) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	block(nil, us)
}

sleep_ms :: proc "contextless" (ms: u64) {
	sleep_until(arch.tsc_us() + ms * 1000)
}

// Keeps other threads out for longer than a spinlock may, also across a wait. Foundations 11.4
Mutex :: struct {
	taken:   bool,
	waiting: Queue,
}

mutex_lock :: proc "contextless" (m: ^Mutex) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if m.taken {
		block(&m.waiting, 0) // whoever unlocks hands it over
	}
	m.taken = true
}

mutex_unlock :: proc "contextless" (m: ^Mutex) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if m.waiting.first != 0 {
		ready(m.waiting.first)
	} else {
		m.taken = false
	}
}
