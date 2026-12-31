#+vet !unused-procedures
/*
Data structures and algorithms that programs share. Nothing here allocates or has global state. The kernel has
its own in kernel/dsa, as the two never import each other. Services 30
*/
// [doc:services/30#30]
package dsa

/*
A slot map: at most N items that come and go, such as the connections of a server. The zero value is an empty pool.
An item does not move while it exists.

Keep a Handle to an item, not a pointer. Each slot counts how often it was filled and emptied, so the handle of a
removed item finds nothing, even if the slot is in use again. Known as generational handles:
https://floooh.github.io/2018/06/17/handles-vs-pointers.html. Index and generation have 32 bits each here, instead of
sharing them, so that the generation does not wrap around in practice.
*/
Pool :: struct($T: typeid, $N: int) {
	items:       [N]T,
	generations: [N]u32, // odd: the slot is in use
	next:        [N]u32, // the free list: the next free slot plus 1, or 0
	free:        u32, // head of the free list: a slot plus 1, or 0
	touched:     u32, // slots that were ever used. All after these are free too, and not in the list
	count:       int,
}

Handle :: struct {
	index, generation: u32, // {} refers to nothing
}

// Not ok if the pool is full.
pool_add :: proc "contextless" (pool: ^Pool($T, $N), item: T) -> (handle: Handle, ok: bool) {
	index: u32
	switch {
	case pool.free != 0:
		index = pool.free - 1
		pool.free = pool.next[index]
	case pool.touched < u32(N):
		index = pool.touched
		pool.touched += 1
	case:
		return
	}
	pool.items[index] = item
	pool.generations[index] += 1
	pool.count += 1
	return {index, pool.generations[index]}, true
}

// Returns nil if the item was removed. The pointer is valid until then.
pool_get :: proc "contextless" (pool: ^Pool($T, $N), handle: Handle) -> ^T {
	if handle.index >= u32(N) || handle.generation % 2 == 0 || pool.generations[handle.index] != handle.generation {
		return nil
	}
	return &pool.items[handle.index]
}

// False if the item was removed before.
pool_remove :: proc "contextless" (pool: ^Pool($T, $N), handle: Handle) -> bool {
	if pool_get(pool, handle) == nil {
		return false
	}
	pool.generations[handle.index] += 1
	pool.next[handle.index] = pool.free
	pool.free = handle.index + 1
	pool.count -= 1
	return true
}

// Iterates in the order of slots: `at := 0`, then `for item, handle in dsa.pool_each(&pool, &at)`.
// Items can be removed meanwhile. One that is added may or may not be visited.
pool_each :: proc "contextless" (pool: ^Pool($T, $N), at: ^int) -> (item: ^T, handle: Handle, ok: bool) {
	for at^ < int(pool.touched) {
		index := u32(at^)
		at^ += 1
		if generation := pool.generations[index]; generation % 2 != 0 {
			return &pool.items[index], {index, generation}, true
		}
	}
	return
}
