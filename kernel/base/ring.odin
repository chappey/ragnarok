package base

import "base:intrinsics"

// Items handed from one producer to one consumer, which may be on different cores. Foundations 5

Ring :: struct($T: typeid) {
	items: []T, // a power of two of them
	write: Ring_Side,
	read:  Ring_Side,
}

// What one side writes, on a cache line of its own.
@(private)
Ring_Side :: struct #align (64) {
	count: u64, // items it has passed since the start
	seen:  u64, // the other side's count when last looked at
}
#assert(size_of(Ring_Side) == 64)

// False when the ring is full.
ring_push :: proc "contextless" (r: ^Ring($T), item: T) -> bool {
	at := r.write.count
	if at - r.write.seen == u64(len(r.items)) {
		r.write.seen = intrinsics.atomic_load_explicit(&r.read.count, .Acquire)
		if at - r.write.seen == u64(len(r.items)) {
			return false
		}
	}
	r.items[at & u64(len(r.items) - 1)] = item
	intrinsics.atomic_store_explicit(&r.write.count, at + 1, .Release)
	return true
}

// False when the ring is empty.
ring_pop :: proc "contextless" (r: ^Ring($T)) -> (item: T, ok: bool) {
	at := r.read.count
	if at == r.read.seen {
		r.read.seen = intrinsics.atomic_load_explicit(&r.write.count, .Acquire)
		if at == r.read.seen {
			return
		}
	}
	item = r.items[at & u64(len(r.items) - 1)]
	intrinsics.atomic_store_explicit(&r.read.count, at + 1, .Release)
	return item, true
}
