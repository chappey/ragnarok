package thread

import "base:intrinsics"
import "kernel:arch"
import "kernel:interrupt"
import "kernel:memory"

// What only threads of programs need: they come and go, can be told to stop waiting, and share page
// tables that change under them.

PROGRAM_THREADS_MOST :: 64 // one for each task; each has a stack in the kernel from the boot on

// Starts a thread in a row that is free, under the program's page tables. 0 without room.
program_start :: proc "contextless" (name: string, entry: proc "contextless" () -> !, vspace: memory.Phys_Addr, argument: rawptr, begin: [3]u64) -> Id {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	for id in g_programs_first ..< Id(len(g_threads)) {
		t := &g_threads[id]
		if t.state != .None {
			continue
		}
		t^ = {stack_top = t.stack_top, stack = arch.stack_prepare(t.stack_top, thread_begin), vspace = vspace}
		g_threads_cold[id] = {name = name, entry = entry, argument = argument, begin = begin}
		wake(id)
		return id
	}
	return 0
}

// Where the calling thread is to begin in its program.
begin :: proc "contextless" () -> [3]u64 {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	return g_threads_cold[g_core_states[arch.core().index].current].begin
}

// Ends the calling thread of a program. Its row is free once another thread has the core.
exit :: proc "contextless" () -> ! {
	arch.lock(&g_lock)
	g_threads[g_core_states[arch.core().index].current].state = .None
	schedule()
	arch.trap()
}

// Makes a thread enter the kernel soon if it runs, and return if it waits and may be cancelled, now and
// from here on.
cancel :: proc "contextless" (id: Id) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	t, d := &g_threads[id], &g_threads_cold[id]
	d.cancelled = true
	if t.state == .Waiting && d.can_cancel {
		t.timed_out = true
		wake(id)
	} else if t.state == .Running && t.core != arch.core().index {
		arch.ipi_send(interrupt.g_cores[t.core], g_reschedule_vector)
	}
}

// Returns once no core has anything in its TLB that these page tables no longer say. The caller holds no
// lock, and interrupts are on, as another core may want the same of this one. AMD64 APM vol. 2, 5.5.3
tlb_shootdown :: proc "contextless" (vspace: memory.Phys_Addr) {
	shootdown(vspace, .Flush)
}

// Moves every core off page tables that are about to go, and the calling thread for good if it used them.
vspace_leave :: proc "contextless" (vspace: memory.Phys_Addr) {
	shootdown(vspace, .Leave)
}

@(private)
Tlb_Request :: enum u32 {
	None,
	Flush, // load the same page tables again
	Leave, // load the kernel's
}

@(private)
shootdown :: proc "contextless" (vspace: memory.Phys_Addr, request: Tlb_Request) {
	others := false
	{
		// A core that loads these tables later does so under the lock, and sees what has changed.
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		self := arch.core().index
		if t := &g_threads[g_core_states[self].current]; request == .Leave && t.vspace == vspace {
			t.vspace = 0
		}
		for &run, i in g_core_states {
			if run.vspace != vspace {
				continue
			}
			run.request = max(run.request, request)
			if u32(i) == self {
				tlb_request_handle(&run)
			} else {
				others = true
				arch.ipi_send(interrupt.g_cores[i], g_reschedule_vector)
			}
		}
	}
	if !others { // mostly, as a program has one thread. What other programs are up to is no reason to wait
		return
	}
	for &run in g_core_states {
		for intrinsics.atomic_load_explicit(&run.request, .Acquire) != .None {
			arch.pause()
		}
	}
}

// Does what was asked of this core. Needs g_lock.
@(private)
tlb_request_handle :: proc "contextless" (run: ^Core_State) {
	switch run.request {
	case .None:  return
	case .Flush: arch.write_cr3(u64(run.vspace))
	case .Leave:
		arch.write_cr3(u64(memory.root()))
		run.vspace = 0
	}
	intrinsics.atomic_store_explicit(&run.request, .None, .Release)
}
