package meta

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:time"

/*
How many machines run at once, on all of this computer: ten worktrees that each start four of them make all of
them so slow that good changes fail. A place is a file beside what the worktrees share (shared.odin), and whoever has it
open has the place. So it is free as soon as its process has ended, whatever ended it. A test waits for
one. `run` and `cycle` never wait, as somebody sits there, but they take one if they can, so they count too.

Builds do not count, though each takes up to 1 GiB: a test sees that by the memory that is left.
*/

PLACES_MOST  :: 16 // our choices
PLACES_TESTS :: 3 // that only tests take: a machine of `run` can stay for days
MEMORY_SPARE :: 1 << 30 // that nobody has asked for, besides what the machine needs
MEMORY_LIMIT :: 2 * time.Minute // then something else has it, which will not end for us

// One for each two threads of the processor. More are still faster for all together, but builds have to go on beside them
places_count :: proc() -> int {
	return clamp(os.get_processor_core_count() / 2, 2, PLACES_MOST)
}

// What vm_test_all looks for
PLACE_WAITS :: "Waits for a place"
PLACE_HAS   :: "QEMU is process"

// Takes one of the first places until this process ends, if one of them is free. Without git there is nobody to share with.
place_try :: proc(count: int) -> bool {
	folder := shared_path("places")
	if folder == "" || os.make_directory_all(folder) != nil && !os.is_dir(folder) {
		return true
	}
	first := rand.int_max(count) // so that they do not all go for the same
	for i in 0 ..< count {
		if host_hold(fmt.tprintf("%s/%d", folder, (first + i) % count)) {
			return true
		}
	}
	return false
}

// Takes a place until this process ends, and waits until there is one, and memory for it.
place_take :: proc(m: Machine_Options) {
	count := places_count()
	began := time.tick_now()
	told := false
	for {
		if place_try(count) {
			if told {
				fmt.printfln("  There is one after %.1f s", time.duration_seconds(time.tick_since(began)))
			}
			break
		}
		if !told {
			told = true
			fmt.printfln("%s: this computer has %d for machines, and all are taken", PLACE_WAITS, count)
		}
		time.sleep(time.Duration(100 + rand.int_max(200)) * time.Millisecond)
	}
	// Windows refuses memory that it could not keep somewhere, and then QEMU ends at once or later
	needed := i64(m.memory if m.memory != 0 else MEMORY) + QEMU_BYTES + MEMORY_SPARE
	began, told = time.tick_now(), false
	for host_memory_free() < needed && time.tick_since(began) < MEMORY_LIMIT {
		if !told {
			told = true
			fmt.printfln("%s: this computer has %s of memory left, and it needs %s", PLACE_WAITS, size_text(host_memory_free()), size_text(needed))
		}
		time.sleep(time.Duration(300 + rand.int_max(700)) * time.Millisecond)
	}
}
