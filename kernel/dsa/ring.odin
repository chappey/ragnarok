package dsa

import "base:intrinsics"

// A lock-free queue for one producer and one consumer, which may be on different cores. [doc:foundations#5]

Ring :: struct($T: typeid) {
	items: []T, // the length is a power of two
	write: Ring_Side,
	read:  Ring_Side,
}

// The fields that one side writes, on a cache line of its own so that the two do not contend.
@(private)
Ring_Side :: struct #align (64) {
	count: u64, // items pushed or popped since the start, never wrapped
	seen:  u64, // cached count of the other side, to touch its cache line less often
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
