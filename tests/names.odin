package tests

import "core:testing"
import "../userspace/lib/ipc"

// Here there is no kernel to give memory, so it is there from the start.
names_ready :: proc(n: ^ipc.Names) {
	for &part, i in n.parts {
		part = raw_data(make([]u8, ipc.NAMES_LEAST << uint(i)))
	}
}

names_gone :: proc(n: ^ipc.Names) {
	for part, i in n.parts {
		delete(part[:ipc.NAMES_LEAST << uint(i)])
	}
}

// Every name stays what it is while others come, up to the most and the longest that there can be.
@(test)
names_stay_where_they_are :: proc(t: ^testing.T) {
	n: ipc.Names
	names_ready(&n)
	defer names_gone(&n)
	dice: Dice
	text: [ipc.NAME_BYTES_MOST + 9]u8
	kept := make([]string, ipc.NAMES_MOST, context.temp_allocator)
	for round in 0 ..< 4 {
		ipc.names_clear(&n)
		counts := make([]int, len(kept), context.temp_allocator)
		for &name, i in kept {
			counts[i] = ipc.NAME_BYTES_MOST if round == 0 else 9 + roll(&dice, len(text) - 9 if round % 2 == 1 else 30)
			for &c, k in text {
				c = u8('a' + (i + k) % 26)
			}
			name = ipc.names_add(&n, string(text[:counts[i]]))
		}
		for name, i in kept {
			good := len(name) == min(counts[i], ipc.NAME_BYTES_MOST)
			for k in 0 ..< len(name) {
				good &&= name[k] == u8('a' + (i + k) % 26)
			}
			testing.expectf(t, good, "round %d: name %d is another one", round, i)
		}
	}
	free_all(context.temp_allocator)
}
