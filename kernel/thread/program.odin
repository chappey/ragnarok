package thread

import "base:intrinsics"
import "kernel:arch"
import "kernel:klib"
import "kernel:interrupt"
import "kernel:memory"

// What only threads of programs need: they come and go, can be told to stop waiting, and share page
// tables that change under them.

@(private)
PROGRAM_THREADS_MOST :: 192 // our choice; each has a stack in the kernel from the boot on

// Starts a thread in a row that is free, under the program's page tables. 0 without room.
program_start :: proc "contextless" (name: string, entry: proc "contextless" () -> !, vspace: u64, argument: rawptr, begin: [3]u64) -> u32 {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	for id in g_programs_first ..< u32(len(g_threads)) {
		t := &g_threads[id]
		if t.state != .None {
			continue
		}
		t^ = {stack_top = t.stack_top, stack = arch.stack_prepare(t.stack_top, thread_begin), vspace = vspace}
		g_details[id] = {name = name, entry = entry, argument = argument, begin = begin}
		ready(id)
		return id
	}
	return 0
}

// Where the calling thread is to begin in its program.
begin :: proc "contextless" () -> [3]u64 {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	return g_details[g_runs[arch.core().index].current].begin
}

current :: proc "contextless" () -> u32 {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	return g_runs[arch.core().index].current
}

// Ends the calling thread of a program. Its row is free once another thread has the core.
end :: proc "contextless" () -> ! {
	klib.lock(&g_lock)
	g_threads[g_runs[arch.core().index].current].state = .None
	schedule()
	arch.trap()
}

// Makes a thread enter the kernel soon if it runs, and return if it waits and may be cancelled, now and
// from here on.
cancel :: proc "contextless" (id: u32) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	t, d := &g_threads[id], &g_details[id]
	d.cancelled = true
	if t.state == .Waiting && d.can_cancel {
		t.timed_out = true
		ready(id)
	} else if t.state == .Running && t.core != arch.core().index {
		arch.apic_interrupt(interrupt.g_cores[t.core], g_reschedule_vector)
	}
}

// Returns once no core has anything in its TLB that these page tables no longer say. The caller holds no
// lock, and interrupts are on, as another core may want the same of this one. AMD64 APM vol. 2, 5.5.3
tlb_shootdown :: proc "contextless" (vspace: u64) {
	shootdown(vspace, .Flush)
}

// Moves every core off page tables that are about to go, and the calling thread for good if it used them.
vspace_leave :: proc "contextless" (vspace: u64) {
	shootdown(vspace, .Leave)
}

@(private)
Tlb_Request :: enum u32 {
	None,
	Flush, // load the same page tables again
	Leave, // load the kernel's
}

@(private)
shootdown :: proc "contextless" (vspace: u64, request: Tlb_Request) {
	{
		// A core that loads these tables later does so under the lock, and sees what has changed.
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		self := arch.core().index
		if t := &g_threads[g_runs[self].current]; request == .Leave && t.vspace == vspace {
			t.vspace = 0
		}
		for &run, i in g_runs {
			if run.vspace != vspace {
				continue
			}
			run.request = max(run.request, request)
			if u32(i) == self {
				tlb_answer(&run)
			} else {
				arch.apic_interrupt(interrupt.g_cores[i], g_reschedule_vector)
			}
		}
	}
	for &run in g_runs {
		for intrinsics.atomic_load_explicit(&run.request, .Acquire) != .None {
			arch.pause()
		}
	}
}

// Does what was asked of this core. Needs g_lock.
@(private)
tlb_answer :: proc "contextless" (run: ^Run) {
	switch run.request {
	case .None:  return
	case .Flush: arch.write_cr3(run.vspace)
	case .Leave:
		arch.write_cr3(memory.root())
		run.vspace = 0
	}
	intrinsics.atomic_store_explicit(&run.request, .None, .Release)
}
