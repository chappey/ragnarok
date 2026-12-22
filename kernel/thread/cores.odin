package thread

// Starting the other cores.

import "base:intrinsics"
import "kernel:arch"
import "kernel:klib"
import "kernel:interrupt"
import "kernel:memory"

@(private)
STACK_PAGES :: 8 // our choice; the page below catches an overflow
FAULT_STACK_PAGES :: 4 // our choice
@(private)
START_US :: u64(100_000) // our choice: a core takes well under a millisecond

g_running: u32 = 1 // cores that have started

@(private)
g_start_clock: u64 // what a starting core read from its clock

@(private)
cores_start_all :: proc "contextless" () {
	if len(interrupt.g_cores) > 1 && memory.g_start_pages == 0 {
		klib.log_line("WARN", "Cores: no room below 1 MiB to start the others")
		return
	}
	if len(interrupt.g_cores) > 1 {
		memory.start_pages_use(cores_start)
	}
}

// One after the other, as they share the start pages.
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
		end := arch.tsc_us() + START_US
		for intrinsics.atomic_load_explicit(&g_running, .Acquire) != c.index + 1 {
			if arch.tsc_us() >= end {
				// It may still wake up in the start pages, so nobody else can use them.
				klib.log_line("WARN", "Cores: one does not start, so the rest stay off")
				return
			}
			arch.pause()
		}
		// Deadlines are shared, so every core must tell the same time. AMD64 APM vol. 2, 13.2.4
		if g_start_clock < before || g_start_clock > arch.rdtsc() {
			klib.log_line("WARN", "Cores: the clocks of two cores differ")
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

	interrupts := klib.lock(&g_lock)
	g_runs[c.index].current = c.index + 1
	g_runs[c.index].since_us = arch.tsc_us()
	g_threads[c.index + 1] = {state = .Running, core = c.index}
	schedule() // marks it idle, or finds it something to do
	klib.unlock(&g_lock, interrupts)
	intrinsics.atomic_store_explicit(&g_running, c.index + 1, .Release)
	idle()
}
