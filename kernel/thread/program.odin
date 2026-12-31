package thread

import "base:intrinsics"
import "kernel:arch"
import "kernel:interrupt"
import "kernel:memory"

// Program threads: unlike kernel threads they end, can be cancelled, and have page tables of their own.

PROGRAM_THREADS_MOST :: 64 // one for each task; their kernel stacks are allocated at boot

// Starts a thread with the program's page tables. 0 if the table is full.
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

// Returns the initial user state of the calling thread: entry, stack pointer, argument.
begin :: proc "contextless" () -> [3]u64 {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	return g_threads_cold[g_core_states[arch.core().index].current].begin
}

// Ends the calling program thread. g_lock keeps its row and stack from reuse until the switch is done.
exit :: proc "contextless" () -> ! {
	arch.lock(&g_lock)
	g_threads[g_core_states[arch.core().index].current].state = .None
	schedule()
	arch.trap()
}

// Interrupts a running thread so that it enters the kernel, and ends its cancellable wait. Later
// cancellable waits return at once too.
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

// Returns once no core has stale TLB entries for these page tables. The caller must hold no lock and have
// interrupts on, or two cores that wait for each other would deadlock. [spec:amd64-apm#p623] (vol. 2, 5.5.3)
tlb_shootdown :: proc "contextless" (vspace: memory.Phys_Addr) {
	shootdown(vspace, .Flush)
}

// Switches every core that has these page tables loaded to the kernel's, so that they can be freed. The
// calling thread becomes a kernel thread if it used them.
vspace_leave :: proc "contextless" (vspace: memory.Phys_Addr) {
	shootdown(vspace, .Leave)
}

@(private)
Tlb_Request :: enum u32 {
	None,
	Flush, // reload CR3
	Leave, // load the kernel's page tables
}

@(private)
shootdown :: proc "contextless" (vspace: memory.Phys_Addr, request: Tlb_Request) {
	others := false
	{
		// A core that loads these tables later does so under g_lock, so it sees the changes.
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
	if !others { // the usual case, as a program has one thread
		return
	}
	for &run in g_core_states {
		for intrinsics.atomic_load_explicit(&run.request, .Acquire) != .None {
			arch.pause()
		}
	}
}

// Carries out the request to the calling core. Needs g_lock.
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
