/*
The scheduler: preemptive, by priority, round robin among equals. Call init once,
after interrupt.init, then start. Threads wait with an Event, a Mutex or sleep_ms.
Foundations 11
*/
// [doc:foundations#11]
package thread

import "base:intrinsics"
import "kernel:arch"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"

@(private)
THREADS_MOST :: 48 // our choice: kernel threads, not counting the idle threads
@(private)
SLICE_US :: 10_000 // our choice: the time slice among threads of equal priority

Priority :: enum u8 {
	Normal,
	Urgent, // short work for a device
}

State :: enum u8 {
	None,
	Ready,
	Running,
	Waiting,
}

// Index into g_threads. 0 is none. The idle thread of core i has i + 1.
Id :: distinct u32

// The fields that scheduling needs. The others are in Thread_Cold. [doc:foundations#2] (2.3)
@(private)
Thread :: struct #align (64) {
	next, previous: Id, // links of the queue it is in. [doc:foundations#7] (7.1)
	stack:          u64, // the stack pointer while it does not run; its registers are saved there
	deadline_us:    u64, // 0 is none
	queue:          ^Queue, // the wait queue it is in, or nil
	vspace:         memory.Phys_Addr, // the page tables of its program, 0 for a kernel thread
	stack_top:      u64,
	core:           u32, // the core it runs on, or last ran on
	slice_left_us:  u32,
	state:          State,
	priority:       Priority,
	timed_out:      bool,
}
#assert(size_of(Thread) == 64)

@(private)
Thread_Cold :: struct {
	name:   string,
	entry:  proc "contextless" () -> !,
	argument: rawptr,
	begin:  [3]u64, // initial user state of a program thread: entry, stack pointer, argument
	ran_us: u64,
	waits:  int, // number of events it waits for
	woken:  int, // index of the event that woke it
	can_cancel, cancelled: bool,
}

// The scheduler's state for one core.
@(private)
Core_State :: struct #align (64) {
	current:      Id, // the running thread, 0 until the core has started
	vspace:       memory.Phys_Addr, // the page tables in CR3, 0 for the kernel's
	request:      Tlb_Request, // set by another core that changed them
	sleeping:     u32,
	since_us:     u64, // when `current` was switched in
	slice_end_us: u64,
	sleepers:     []Id, // threads with a deadline that blocked on this core, unsorted
}

@(private)
Queue :: struct {
	first, last: Id,
}

// Guards all scheduler state. One lock is enough for the core count of a desktop.
@(private)
g_lock := arch.Lock{rank = .Threads}
@(private)
g_threads: []Thread
@(private)
g_threads_cold: []Thread_Cold
@(private)
g_count:   Id // the last row in use by a kernel thread
@(private)
g_programs_first: Id // the first row for program threads
@(private)
g_core_states:    []Core_State
@(private)
g_idle:    []u64 // a bit for each core that is idle and has not been sent a reschedule IPI
@(private)
g_ready:   [Priority]Queue
@(private)
g_reschedule_vector: u8

// Makes the caller the first thread, then starts the other cores.
init :: proc "contextless" () {
	cores := len(interrupt.g_cores)
	g_programs_first = Id(1 + cores + THREADS_MOST)
	rows := int(g_programs_first) + PROGRAM_THREADS_MOST
	g_threads = memory.boot_push(Thread, rows)
	g_threads_cold = memory.boot_push(Thread_Cold, rows)
	g_waits = memory.boot_push(Wait, rows * WAITS_MOST)
	g_core_states = memory.boot_push(Core_State, cores)
	g_idle = memory.boot_push(u64, (cores + 63) / 64)
	for &run in g_core_states {
		run.sleepers = memory.boot_push(Id, rows)
		g_count += 1
		g_threads_cold[g_count] = {name = "idle", entry = idle}
	}
	g_reschedule_vector = interrupt.vector_alloc("reschedule", proc "contextless" (_: rawptr) {
		interrupts := arch.lock(&g_lock)
		tlb_request_handle(&g_core_states[arch.core().index])
		schedule()
		arch.unlock(&g_lock, interrupts)
	})
	for &t in g_threads[g_programs_first:] {
		t.stack_top = memory.stack_push(STACK_PAGES)
	}
	_, idle_stack := stack_new()
	g_threads[1] = {state = .Ready, stack = idle_stack}

	g_count += 1
	g_threads[g_count] = {state = .Running}
	g_threads_cold[g_count] = {name = "main"}
	g_core_states[0].current = g_count
	g_core_states[0].since_us = arch.tsc_us()
	cores_start_all()
}

// Starts a kernel thread, or logs a warning if the table is full. Only the first thread may call it, during boot.
start :: proc "contextless" (name: string, entry: proc "contextless" () -> !, priority := Priority.Normal) {
	if g_count + 1 == g_programs_first {
		log.line("WARN", "Threads: no room for another")
		return
	}
	top, stack := stack_new()
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	g_count += 1
	g_threads[g_count] = {stack = stack, stack_top = top, priority = priority}
	g_threads_cold[g_count] = {name = name, entry = entry}
	wake(g_count)
}

@(private)
stack_new :: proc "contextless" () -> (top, stack: u64) {
	top = memory.stack_push(STACK_PAGES)
	return top, arch.stack_prepare(top, thread_begin)
}

// Returns the `argument` that the calling program thread was started with.
argument :: proc "contextless" () -> rawptr {
	// No lock: only this core changes its `current`, and `argument` never changes while the thread lives.
	interrupts := arch.interrupts_off()
	defer if interrupts {
		arch.sti()
	}
	return g_threads_cold[g_core_states[arch.core().index].current].argument
}

// The first code of a new thread. Releases the g_lock that schedule still holds.
@(private)
thread_begin :: proc "c" () -> ! {
	entry := g_threads_cold[g_core_states[arch.core().index].current].entry
	arch.unlock(&g_lock, true)
	entry()
}

@(private)
idle :: proc "contextless" () -> ! {
	for {
		arch.sti_hlt()
	}
}

Info :: struct {
	name:   string,
	state:  State,
	core:   u32,
	ran_us: u64,
}

// Describes the thread in a row, counted from 1. Zero if there is no such row.
info :: proc "contextless" (number: int) -> (i: Info) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if number < 1 || number >= len(g_threads) {
		return
	}
	t, d := g_threads[number], g_threads_cold[number]
	i = {d.name, t.state, t.core, d.ran_us}
	if run := g_core_states[t.core]; t.state == .Running {
		i.ran_us += arch.tsc_us() - run.since_us
	}
	return
}

// Everything below needs g_lock.

// Switches to the most urgent ready thread, and returns when the caller runs again. g_lock stays held
// across the switch, and the next thread releases it.
@(private)
schedule :: proc "contextless" () {
	index := arch.core().index
	run := &g_core_states[index]
	old := run.current
	own_idle := Id(index + 1)
	is_idle := old == own_idle
	now := arch.tsc_us()

	best := Priority.Urgent if g_ready[.Urgent].first != 0 else .Normal
	found := g_ready[best].first
	if g_threads[old].state == .Running {
		t := &g_threads[old]
		if found == 0 || (!is_idle && (best < t.priority || (best == t.priority && now < run.slice_end_us))) {
			if is_idle {
				g_idle[index / 64] |= 1 << (index % 64)
			} else if now >= run.slice_end_us {
				run.slice_end_us = now + SLICE_US
			}
			timer_set(run, is_idle)
			return
		}
		t.state = .Ready
		if !is_idle && now < run.slice_end_us { // preempted: it keeps its turn and the rest of its slice
			t.slice_left_us = u32(run.slice_end_us - now)
			queue_push_first(&g_ready[t.priority], old)
		} else if !is_idle {
			t.slice_left_us = SLICE_US
			queue_push(&g_ready[t.priority], old)
		}
	}

	next := found
	if next == 0 {
		next = own_idle
		g_idle[index / 64] |= 1 << (index % 64)
	} else {
		queue_remove(&g_ready[best], next)
		g_idle[index / 64] &~= 1 << (index % 64)
	}
	g_threads_cold[old].ran_us += now - run.since_us
	run.current, run.since_us, run.slice_end_us = next, now, now + u64(g_threads[next].slice_left_us)
	g_threads[next].state = .Running
	g_threads[next].core = index
	timer_set(run, next == own_idle)
	// A kernel thread keeps the loaded page tables: every vspace maps the kernel.
	if vspace := g_threads[next].vspace; vspace != 0 {
		arch.kernel_stack_set(g_threads[next].stack_top)
		if vspace != run.vspace {
			run.vspace = vspace
			arch.write_cr3(u64(vspace))
			intrinsics.atomic_store_explicit(&run.request, .None, .Release) // loading CR3 flushed the TLB
		}
	}
	arch.stack_exchange(&g_threads[old].stack, g_threads[next].stack)
}

// Sets the timer for the earliest deadline on this core or the end of the slice.
@(private)
timer_set :: proc "contextless" (run: ^Core_State, is_idle: bool) {
	wake := max(u64) if is_idle else run.slice_end_us
	for sleeper in run.sleepers[:run.sleeping] {
		wake = min(wake, g_threads[sleeper].deadline_us)
	}
	if wake == max(u64) {
		arch.apic_timer_start(0)
		return
	}
	now := arch.tsc_us()
	arch.apic_timer_start(wake - now if wake > now else 1)
}

// The timer's interrupt handler, for interrupt.init.
timer_fired :: proc "contextless" (_: rawptr) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	run := &g_core_states[arch.core().index]
	now := arch.tsc_us()
	for i := u32(0); i < run.sleeping; {
		id := run.sleepers[i]
		if g_threads[id].deadline_us > now {
			i += 1
			continue
		}
		g_threads[id].timed_out = true
		wake(id) // moves the last sleeper to i
	}
	schedule()
}

// Makes a new or waiting thread ready, and sends a reschedule IPI to a core that should run it.
@(private)
wake :: proc "contextless" (id: Id) {
	t := &g_threads[id]
	if t.queue != nil {
		queue_remove(t.queue, id)
		t.queue = nil
	}
	waits_remove(id)
	if t.deadline_us != 0 {
		run := &g_core_states[t.core]
		for &sleeper in run.sleepers[:run.sleeping] {
			if sleeper == id {
				run.sleeping -= 1
				sleeper = run.sleepers[run.sleeping]
				break
			}
		}
		t.deadline_us = 0
	}
	t.state, t.slice_left_us = .Ready, SLICE_US
	queue_push(&g_ready[t.priority], id)

	core, found := core_pick(t)
	if found {
		g_idle[core / 64] &~= 1 << (core % 64)
		arch.ipi_send(interrupt.g_cores[core], g_reschedule_vector) // may be this core
	}
}

// Picks the core that the thread last ran on if it is idle, as its caches may still be warm, then any idle
// core, then one that runs a less urgent thread.
@(private)
core_pick :: proc "contextless" (t: ^Thread) -> (core: u32, ok: bool) {
	if g_idle[t.core / 64] & (1 << (t.core % 64)) != 0 {
		return t.core, true
	}
	for word, i in g_idle {
		if word != 0 {
			return u32(i) * 64 + u32(intrinsics.count_trailing_zeros(word)), true
		}
	}
	for run, i in g_core_states {
		if int(run.current) > len(g_core_states) && g_threads[run.current].priority < t.priority {
			return u32(i), true
		}
	}
	return
}

// Blocks the calling thread until wake. False if the deadline passed or it was cancelled. A deadline of 0 is none.
@(private)
block :: proc "contextless" (queue: ^Queue, deadline_us: u64, first := false) -> bool {
	c := arch.core()
	if c.ranks != 1 << u32(arch.Rank.Threads) {
		arch.panic("A thread waits while it holds a lock")
	}
	if deadline_us != 0 && arch.tsc_us() >= deadline_us {
		return false
	}
	run := &g_core_states[c.index]
	id := run.current
	t := &g_threads[id]
	t.state, t.timed_out = .Waiting, false
	t.queue, t.deadline_us = queue, deadline_us
	if queue != nil {
		if first {
			queue_push_first(queue, id)
		} else {
			queue_push(queue, id)
		}
	}
	if deadline_us != 0 {
		run.sleepers[run.sleeping] = id
		run.sleeping += 1
	}
	schedule()
	return !t.timed_out
}

@(private)
queue_push :: proc "contextless" (q: ^Queue, id: Id) {
	g_threads[id].next, g_threads[id].previous = 0, q.last
	if q.last != 0 {
		g_threads[q.last].next = id
	} else {
		q.first = id
	}
	q.last = id
}

@(private)
queue_push_first :: proc "contextless" (q: ^Queue, id: Id) {
	g_threads[id].next, g_threads[id].previous = q.first, 0
	if q.first != 0 {
		g_threads[q.first].previous = id
	} else {
		q.last = id
	}
	q.first = id
}

@(private)
queue_remove :: proc "contextless" (q: ^Queue, id: Id) {
	next, previous := g_threads[id].next, g_threads[id].previous
	if previous != 0 {
		g_threads[previous].next = next
	} else {
		q.first = next
	}
	if next != 0 {
		g_threads[next].previous = previous
	} else {
		q.last = previous
	}
}
