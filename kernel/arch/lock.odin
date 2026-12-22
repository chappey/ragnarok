package arch

import "base:intrinsics"

// Keeps other cores, and interrupts on this one, out of a few instructions. Foundations 9

// In the order a core may take them.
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

// Why this core stopped itself by a trap, for whoever shows that. "" if it did not.
g_stop_reason: string

// Ends all work after an error of the kernel in the lowest parts, where nothing can be logged.
stop :: proc "contextless" (why: string) -> ! {
	g_locks_on = false
	g_stop_reason = why
	trap()
}

// Off until each core knows itself, and again in a panic, when the holder may never let go.
g_locks_on: bool

// Returns whether interrupts were on, for unlock.
lock :: proc "contextless" (l: ^Lock) -> (interrupts: bool) {
	interrupts = interrupts_off()
	if !g_locks_on {
		return
	}
	c := core()
	if c.ranks >> u32(l.rank) != 0 {
		stop("Locks are taken out of order")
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
