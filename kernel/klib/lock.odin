package klib

import "base:intrinsics"
import "kernel:arch"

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

// Off until each core knows itself, and again in a panic, when the holder may never let go.
g_locks_on: bool

// Returns whether interrupts were on, for unlock.
lock :: proc "contextless" (l: ^Lock) -> (interrupts: bool) {
	interrupts = arch.interrupts_off()
	if !g_locks_on {
		return
	}
	c := arch.core()
	if c.ranks >> u32(l.rank) != 0 {
		g_locks_on = false
		serial_puts("Locks taken out of order\n")
		arch.trap()
	}
	c.ranks |= 1 << u32(l.rank)
	ticket := intrinsics.atomic_add_explicit(&l.next, 1, .Relaxed)
	for intrinsics.atomic_load_explicit(&l.serving, .Acquire) != ticket {
		arch.pause()
	}
	return
}

unlock :: proc "contextless" (l: ^Lock, interrupts: bool) {
	if g_locks_on {
		intrinsics.atomic_store_explicit(&l.serving, l.serving + 1, .Release)
		arch.core().ranks &~= 1 << u32(l.rank)
	}
	if interrupts {
		arch.sti()
	}
}
