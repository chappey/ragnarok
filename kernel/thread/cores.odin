package thread

// Starting the other cores.

import "base:intrinsics"
import "kernel:arch"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"

@(private)
STACK_PAGES :: 8 // our choice; the page below catches an overflow
FAULT_STACK_PAGES :: 4 // our choice
@(private)
START_US :: u64(1_000_000) // our choice: a core takes well under a millisecond, but an emulator may not get to run it
@(private)
START_AGAIN_US :: u64(10_000) // our choice

g_running: u32 = 1 // cores that have started

@(private)
g_start_clock: u64 // the TSC of the core that started last, read as it started

@(private)
cores_start_all :: proc "contextless" () {
	if len(interrupt.g_cores) > 1 && memory.g_start_pages == 0 {
		log.line("WARN", "Cores: no room below 1 MiB to start the others")
		return
	}
	if len(interrupt.g_cores) > 1 {
		memory.start_pages_use(cores_start)
	}
}

// Starts the cores one by one, as they share the start pages. A core that starts after its timeout still finds its
// stack and startup data in place, and joins late.
@(private)
cores_start :: proc "contextless" (pages: u64) {
	cores := memory.boot_push(arch.Core, len(interrupt.g_cores) - 1)
	for &c, i in cores {
		c.index = u32(i + 1)
		stack := memory.stack_push(STACK_PAGES)
		for &top in c.tss.ist[:len(arch.IST_VECTORS)] {
			top = memory.stack_push(FAULT_STACK_PAGES)
		}
		before := arch.rdtsc()
		arch.start_core(pages, interrupt.g_cores[i + 1], &c, stack, core_main)
		began := arch.tsc_us()
		again := began + START_AGAIN_US
		for intrinsics.atomic_load_explicit(&g_running, .Acquire) != c.index + 1 {
			now := arch.tsc_us()
			if now >= again {
				arch.start_core_again(pages, interrupt.g_cores[i + 1])
				again = now + START_AGAIN_US
			}
			if now >= began + START_US {
				// It may still start and use the start pages, so no other core can have them.
				log.line("WARN", "Cores: one does not start, so the rest stay off")
				return
			}
			arch.pause()
		}
		// Cores compare each other's deadlines, so their TSCs must agree. [spec:amd64-apm#p887] (vol. 2, 13.2.4)
		if g_start_clock < before || g_start_clock > arch.rdtsc() {
			log.line("WARN", "Cores: the clocks of two cores differ")
		}
	}
}

@(private)
core_main :: proc "c" (c: ^arch.Core) -> ! {
	memory.core_enter()
	arch.core_load(c)
	arch.interrupt_stacks_set({c.tss.ist[0], c.tss.ist[1], c.tss.ist[2]})
	interrupt.core_enter()
	g_start_clock = arch.rdtsc()

	interrupts := arch.lock(&g_lock)
	g_core_states[c.index].current = Id(c.index + 1)
	g_core_states[c.index].since_us = arch.tsc_us()
	g_threads[c.index + 1] = {state = .Running, core = c.index}
	schedule() // marks it idle, or finds it something to do
	arch.unlock(&g_lock, interrupts)
	intrinsics.atomic_store_explicit(&g_running, c.index + 1, .Release)
	idle()
}
