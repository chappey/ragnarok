#+vet !unused-procedures
/*
Data structures and algorithms that programs share. Nothing here allocates or has state of its own. The
kernel has others, in kernel/dsa, for what it needs. Services 30
*/
package dsa

/*
Things that come and go, at most N of them: the connections of a server, the monsters of a game. Its memory is
the pool itself, and all 0 is an empty one. An item stays where it is for as long as it lives.

Whoever wants to remember an item keeps its Handle and not a pointer. The slot counts how often it was taken and
left, so a handle to something that is gone finds nothing, even if something new is there. This is known as a slot
map, or as generational handles: https://floooh.github.io/2018/06/17/handles-vs-pointers.html. There the two
numbers share the bits of one. Here each has 32, so that the count does not come around.
*/
Pool :: struct($T: typeid, $N: int) {
	items:       [N]T,
	generations: [N]u32, // odd: there is something
	next:        [N]u32, // of a slot that was left: the one left before it, as in `free`
	free:        u32, // the slot that was left last, plus 1. 0: none
	touched:     u32, // slots that were ever used. Those behind them are free too
	count:       int,
}

Handle :: struct {
	index, generation: u32, // {} is none
}

// Not ok if it is full.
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

// nil if it is gone. The pointer is good until the item is removed.
pool_get :: proc "contextless" (pool: ^Pool($T, $N), handle: Handle) -> ^T {
	if handle.index >= u32(N) || handle.generation % 2 == 0 || pool.generations[handle.index] != handle.generation {
		return nil
	}
	return &pool.items[handle.index]
}

// False if it was gone already.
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

// All of them, in the order of their slots: `at := 0`, then `for item, handle in dsa.pool_each(&pool, &at)`.
// Meanwhile any can be removed. One that is added may be seen or not.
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
