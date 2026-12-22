/*
Threads, and what they wait for. Runs the most urgent ready threads on the cores
and takes turns among equals. Others call init once, after interrupt.init, then
start, and wait with an Event, a Mutex or sleep. Foundations 11
*/
package thread

import "base:intrinsics"
import "../arch"
import "../base"
import "../interrupt"
import "../memory"

@(private)
THREADS_MOST :: 32 // our choice: those of the kernel itself, besides one idle thread a core
@(private)
SLICE_US :: 10_000 // our choice: how long a thread runs while an equal one waits

Priority :: enum u8 {
	Normal,
	Urgent, // short work that a device waits for
}

State :: enum u8 {
	None,
	Ready,
	Running,
	Waiting,
	Ended,
}

// What the scheduler reads for every thread. Rows are numbered from 1; the first ones are the
// idle threads, each at its core's index plus 1.
@(private)
Thread :: struct #align (64) {
	next, previous: u32, // in the one queue it is in. Foundations 7.1
	stack:          u64, // where its registers are while it does not run
	deadline_us:    u64, // 0 is none
	waits_in:       ^Queue, // or nil
	space:          u64, // the page tables of its program, 0 for a thread of the kernel
	stack_top:      u64,
	core:           u32, // where it runs, or did last
	left_us:        u32, // of its slice
	state:          State,
	priority:       Priority,
	timed_out:      bool,
}
#assert(size_of(Thread) == 64)

@(private)
Detail :: struct {
	name:   string,
	entry:  proc "contextless" () -> !,
	argument: rawptr,
	ran_us: u64,
	waits:  int, // events it waits for now
	woken:  int, // which of them was raised
}

// What one core does.
@(private)
Run :: struct #align (64) {
	current:      u32, // its thread, 0 until the core has started
	space:        u64, // the page tables it has loaded, 0 for the kernel's
	sleeping:     u32,
	since_us:     u64, // when the thread got the core
	slice_end_us: u64,
	sleepers:     []u32, // the threads with a deadline that waited last on this core
}

@(private)
Queue :: struct {
	first, last: u32,
}

// One lock for everything here: simple, and short enough for a desktop's cores.
@(private)
g_lock := base.Lock{rank = .Threads}
@(private)
g_threads: []Thread
@(private)
g_details: []Detail
@(private)
g_count:   u32 // rows in use, without row 0
@(private)
g_runs:    []Run
@(private)
g_idle:    []u64 // a bit for each core that has nothing to do and is not yet sent anything
@(private)
g_ready:   [Priority]Queue
@(private)
g_reschedule_vector: u8

// Turns the code that calls it into the first thread, then starts the other cores.
init :: proc "contextless" () {
	cores := len(interrupt.g_cores)
	rows := 1 + cores + THREADS_MOST
	g_threads = memory.boot_push(Thread, rows)
	g_details = memory.boot_push(Detail, rows)
	g_waits = memory.boot_push(Wait, rows * WAITS_MOST)
	g_runs = memory.boot_push(Run, cores)
	g_idle = memory.boot_push(u64, (cores + 63) / 64)
	for &run in g_runs {
		run.sleepers = memory.boot_push(u32, rows)
		g_count += 1
		g_details[g_count] = {name = "idle", entry = idle}
	}
	g_reschedule_vector = interrupt.vector_claim("reschedule", proc "contextless" (_: rawptr) {
		interrupts := base.lock(&g_lock)
		schedule()
		base.unlock(&g_lock, interrupts)
	})
	_, idle_stack := stack_new()
	g_threads[1] = {state = .Ready, stack = idle_stack}

	g_count += 1
	g_threads[g_count] = {state = .Running}
	g_details[g_count] = {name = "main"}
	g_runs[0].current = g_count
	g_runs[0].since_us = arch.tsc_us()
	cores_start_all()
}

// Starts a thread and returns its number, 0 without room. Only the first thread may call it, during boot.
start :: proc "contextless" (name: string, entry: proc "contextless" () -> !, priority := Priority.Normal, space: u64 = 0, argument: rawptr = nil) -> u32 {
	if int(g_count) + 1 == len(g_threads) {
		base.log_line("WARN", "Threads: no room for another")
		return 0
	}
	top, stack := stack_new()
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	g_count += 1
	g_threads[g_count] = {stack = stack, stack_top = top, space = space, priority = priority}
	g_details[g_count] = {name = name, entry = entry, argument = argument}
	ready(g_count)
	return g_count
}

@(private)
stack_new :: proc "contextless" () -> (top, stack: u64) {
	top = memory.stack_push(STACK_PAGES)
	return top, arch.stack_prepare(top, thread_begin)
}

// What the calling thread was started with.
argument :: proc "contextless" () -> rawptr {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	return g_details[g_runs[arch.core().index].current].argument
}

has_ended :: proc "contextless" (number: u32) -> bool {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	return g_threads[number].state == .Ended
}

// Starts a thread that has ended once more, in the same row and on the same stack.
restart :: proc "contextless" (number: u32) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if t := &g_threads[number]; t.state == .Ended {
		t.stack = arch.stack_prepare(t.stack_top, thread_begin)
		ready(number)
	}
}

// Ends the calling thread, until a restart.
end :: proc "contextless" () -> ! {
	base.lock(&g_lock)
	g_threads[g_runs[arch.core().index].current].state = .Ended
	schedule()
	arch.trap()
}

// The first thing a new thread runs, with the lock that schedule was called under.
@(private)
thread_begin :: proc "c" () -> ! {
	entry := g_details[g_runs[arch.core().index].current].entry
	base.unlock(&g_lock, true)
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

// Describes the threads one by one, from 1, until it is not ok.
info :: proc "contextless" (number: int) -> (i: Info, ok: bool) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	if number < 1 || number > int(g_count) {
		return
	}
	t, d := g_threads[number], g_details[number]
	i = {d.name, t.state, t.core, d.ran_us}
	if run := g_runs[t.core]; t.state == .Running {
		i.ran_us += arch.tsc_us() - run.since_us
	}
	return i, true
}

// Everything below needs g_lock.

// Gives this core to the thread that should have it now, and returns when the caller's turn is
// back. The lock stays held across the switch: the next thread lets go of it.
@(private)
schedule :: proc "contextless" () {
	index := arch.core().index
	run := &g_runs[index]
	old := run.current
	is_idle := old == index + 1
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
		if !is_idle && now < run.slice_end_us { // it gave way to more urgent work, and is still next
			t.left_us = u32(run.slice_end_us - now)
			queue_push_first(&g_ready[t.priority], old)
		} else if !is_idle {
			t.left_us = SLICE_US
			queue_push(&g_ready[t.priority], old)
		}
	}

	next := found
	if next == 0 {
		next = index + 1
		g_idle[index / 64] |= 1 << (index % 64)
	} else {
		queue_remove(&g_ready[best], next)
		g_idle[index / 64] &~= 1 << (index % 64)
	}
	g_details[old].ran_us += now - run.since_us
	run.current, run.since_us, run.slice_end_us = next, now, now + u64(g_threads[next].left_us)
	g_threads[next].state = .Running
	g_threads[next].core = index
	timer_set(run, next == index + 1)
	// A thread of the kernel runs under any program's tables, as they all hold the kernel's half.
	if space := g_threads[next].space; space != 0 {
		arch.kernel_stack_set(g_threads[next].stack_top)
		if space != run.space {
			run.space = space
			arch.write_cr3(space)
		}
	}
	arch.stack_exchange(&g_threads[old].stack, g_threads[next].stack)
}

// Wakes this core for the first deadline, or at the end of the slice.
@(private)
timer_set :: proc "contextless" (run: ^Run, is_idle: bool) {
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

// For interrupt.init.
timer_fired :: proc "contextless" (_: rawptr) {
	interrupts := base.lock(&g_lock)
	defer base.unlock(&g_lock, interrupts)
	run := &g_runs[arch.core().index]
	now := arch.tsc_us()
	for i := u32(0); i < run.sleeping; {
		id := run.sleepers[i]
		if g_threads[id].deadline_us > now {
			i += 1
			continue
		}
		g_threads[id].timed_out = true
		ready(id) // takes it out of the sleepers, so another one is at i now
	}
	schedule()
}

// Lets a new or waiting thread run, and tells a core that should run it.
@(private)
ready :: proc "contextless" (id: u32) {
	t := &g_threads[id]
	if t.waits_in != nil {
		queue_remove(t.waits_in, id)
		t.waits_in = nil
	}
	waits_end(id)
	if t.deadline_us != 0 {
		run := &g_runs[t.core]
		for &sleeper in run.sleepers[:run.sleeping] {
			if sleeper == id {
				run.sleeping -= 1
				sleeper = run.sleepers[run.sleeping]
				break
			}
		}
		t.deadline_us = 0
	}
	t.state, t.left_us = .Ready, SLICE_US
	queue_push(&g_ready[t.priority], id)

	core, found := core_for(t)
	if found {
		g_idle[core / 64] &~= 1 << (core % 64)
		arch.apic_interrupt(interrupt.g_cores[core], g_reschedule_vector) // even if it is this one
	}
}

// The core where it ran last if that is idle, as its data may still be there; then any idle
// one; then one that does less urgent work.
@(private)
core_for :: proc "contextless" (t: ^Thread) -> (core: u32, ok: bool) {
	if g_idle[t.core / 64] & (1 << (t.core % 64)) != 0 {
		return t.core, true
	}
	for word, i in g_idle {
		if word != 0 {
			return u32(i) * 64 + u32(intrinsics.count_trailing_zeros(word)), true
		}
	}
	for run, i in g_runs {
		if int(run.current) > len(g_runs) && g_threads[run.current].priority < t.priority {
			return u32(i), true
		}
	}
	return
}

// Stops the calling thread until ready, or false at the deadline; 0 sets none.
@(private)
block :: proc "contextless" (queue: ^Queue, deadline_us: u64) -> bool {
	c := arch.core()
	if c.ranks != 1 << u32(base.Rank.Threads) {
		base.g_locks_on = false
		base.serial_puts("A thread waits while it holds a lock\n")
		arch.trap()
	}
	if deadline_us != 0 && arch.tsc_us() >= deadline_us {
		return false
	}
	run := &g_runs[c.index]
	id := run.current
	t := &g_threads[id]
	t.state, t.timed_out = .Waiting, false
	t.waits_in, t.deadline_us = queue, deadline_us
	if queue != nil {
		queue_push(queue, id)
	}
	if deadline_us != 0 {
		run.sleepers[run.sleeping] = id
		run.sleeping += 1
	}
	schedule()
	return !t.timed_out
}

@(private)
queue_push :: proc "contextless" (q: ^Queue, id: u32) {
	g_threads[id].next, g_threads[id].previous = 0, q.last
	if q.last != 0 {
		g_threads[q.last].next = id
	} else {
		q.first = id
	}
	q.last = id
}

@(private)
queue_push_first :: proc "contextless" (q: ^Queue, id: u32) {
	g_threads[id].next, g_threads[id].previous = q.first, 0
	if q.first != 0 {
		g_threads[q.first].previous = id
	} else {
		q.last = id
	}
	q.first = id
}

@(private)
queue_remove :: proc "contextless" (q: ^Queue, id: u32) {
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
