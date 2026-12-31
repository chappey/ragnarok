package arch

import "base:intrinsics"

// Ticket spinlocks that also turn off interrupts on this core. [doc:foundations#9]

// A core may only take a lock of a higher rank than all it holds.
Rank :: enum u32 {
	Log,
	Queue, // a driver's queue; it raises events while it holds it
	Objects, // handles and who holds what
	Memory,
	Threads,
	Serial,
}

Lock :: struct {
	next:    u32, // the ticket the next core gets
	serving: u32, // the ticket whose turn it is
	rank:    Rank,
}

// Why panic() was called, for the panic screen. "" if it was not.
g_stop_reason: string

// Panics from code too low-level to log: the trap leads to the exception handler.
panic :: proc "contextless" (why: string) -> ! {
	g_locks_on = false
	g_stop_reason = why
	trap()
}

// Off until core() works, and again in a panic, when a holder may never release.
g_locks_on: bool

// Returns whether interrupts were on, to pass to unlock.
lock :: proc "contextless" (l: ^Lock) -> (interrupts: bool) {
	interrupts = interrupts_off()
	if !g_locks_on {
		return
	}
	c := core()
	if c.ranks >> u32(l.rank) != 0 {
		panic("Locks are taken out of order")
	}
	c.ranks |= 1 << u32(l.rank)
	ticket := intrinsics.atomic_add_explicit(&l.next, 1, .Relaxed)
	for intrinsics.atomic_load_explicit(&l.serving, .Acquire) != ticket {
		pause()
	}
	return
}

unlock :: proc "contextless" (l: ^Lock, interrupts: bool) {
	if g_locks_on {
		intrinsics.atomic_store_explicit(&l.serving, l.serving + 1, .Release)
		core().ranks &~= 1 << u32(l.rank)
	}
	if interrupts {
		sti()
	}
}
