package tests

import "core:slice"
import "core:testing"
import "../userspace/lib/fat"

CHAIN_SECTOR  :: 512
CHAIN_CLUSTER :: 2 * CHAIN_SECTOR
CHAIN_REQUEST :: 64 * 1024 // and behind it is room for one sector

g_chain: struct {
	heap:     fat.Heap,
	table:    []u32, // 0: the end
	disk:     []u8,
	memory:   [CHAIN_REQUEST + CHAIN_SECTOR]u8,
	requests: int,
	steps:    int,
}

chain_next :: proc "contextless" (cluster: u32) -> (next: u32, ok: bool) {
	g_chain.steps += 1
	return g_chain.table[cluster], true
}

chain_disk :: proc() -> fat.Chain_Disk {
	read :: proc "contextless" (first: u64, count: u32, into: int) -> bool {
		g_chain.requests += 1
		if into % 512 != 0 || int(first + u64(count)) * CHAIN_SECTOR > len(g_chain.disk) {
			return false
		}
		copy(g_chain.memory[into:][:count * CHAIN_SECTOR], g_chain.disk[first * CHAIN_SECTOR:])
		return true
	}
	return {&g_chain.heap, chain_next, read, g_chain.memory[:], CHAIN_REQUEST}
}

// Clusters that follow each other come with one request, and a chain that jumps about is not walked twice.
@(test)
fat_chains_are_read_in_runs :: proc(t: ^testing.T) {
	CLUSTERS :: 1000
	SIZE     :: CLUSTERS * CHAIN_CLUSTER - 300
	g_chain.heap = {sector_size = CHAIN_SECTOR, cluster_bytes = CHAIN_CLUSTER, heap_start = 7, clusters = CLUSTERS}
	g_chain.table = make([]u32, CLUSTERS + 2, context.temp_allocator)
	g_chain.disk = make([]u8, 7 * CHAIN_SECTOR + CLUSTERS * CHAIN_CLUSTER, context.temp_allocator)
	defer g_chain = {}
	order := make([]u32, CLUSTERS, context.temp_allocator)
	want := make([]u8, CLUSTERS * CHAIN_CLUSTER, context.temp_allocator)
	dice: Dice
	for &b in want {
		b = u8(roll(&dice, 256))
	}
	for one_in in ([]int{0, 100, 10, 1}) { // one cluster in so many lies elsewhere; 0: none, and no table
		for &cluster, i in order {
			cluster = u32(i) + 2
		}
		if one_in > 0 {
			for i in 1 ..< CLUSTERS {
				if roll(&dice, one_in) == 0 {
					slice.swap(order, i, 1 + roll(&dice, CLUSTERS - 1))
				}
			}
		}
		slice.zero(g_chain.table)
		for cluster, i in order {
			copy(g_chain.disk[7 * CHAIN_SECTOR + int(cluster - 2) * CHAIN_CLUSTER:], want[i * CHAIN_CLUSTER:][:CHAIN_CLUSTER])
			if one_in > 0 {
				g_chain.table[cluster] = order[i + 1] if i + 1 < CLUSTERS else 0
			}
		}
		c := fat.Chain{first = 2, contiguous = one_in == 0}
		g_chain.steps = 0
		for step in ([]int{CHAIN_REQUEST, 5000, 700}) { // from the start on, as whoever copies a file
			for offset := 0; offset < SIZE; offset += step {
				length := min(step, SIZE - offset)
				first, last := offset / CHAIN_CLUSTER, (offset + length - 1) / CHAIN_CLUSTER
				runs := 1
				for i in first ..< last {
					runs += 1 if order[i + 1] != order[i] + 1 else 0
				}
				g_chain.requests = 0
				count, ok := fat.chain_read(chain_disk(), &c, u64(offset), 0, length)
				testing.expectf(t, ok && count == length && slice.equal(g_chain.memory[:count], want[offset:][:count]), "one in %d: other bytes from %d on", one_in, offset)
				ends := 0 if offset % CHAIN_SECTOR == 0 && length % CHAIN_SECTOR == 0 else 3 // each a sector alone, and where the rest moves up
				testing.expectf(t, g_chain.requests <= runs + ends, "one in %d: %d requests for %d runs", one_in, g_chain.requests, runs)
			}
		}
		testing.expectf(t, g_chain.steps <= 3 * CLUSTERS, "one in %d: %d steps along the chain", one_in, g_chain.steps)
		count, ok := fat.chain_read(chain_disk(), &c, CLUSTERS * CHAIN_CLUSTER - 100, 0, 200)
		testing.expect_value(t, ok, one_in > 0) // where the chain ends, and one without a table never says so
		testing.expect(t, !ok || count == 100)
	}

	// A loop of any length is found, and never what only looks like one.
	for length in 1 ..= 70 {
		for start in 0 ..< 20 {
			for i in 0 ..< start + length {
				g_chain.table[i + 2] = u32(i + 3)
			}
			g_chain.table[start + length + 1] = u32(start + 2)
			c := fat.Chain{first = 2}
			ok, reads := true, 0
			for ok && reads < 10 {
				_, ok = fat.chain_read(chain_disk(), &c, u64(reads) * CHAIN_REQUEST, 0, CHAIN_REQUEST)
				reads += 1
			}
			testing.expectf(t, !ok, "a loop of %d after %d", length, start)
		}
	}
}