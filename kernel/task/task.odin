/*
Tasks: programs in Ring 3, each with a vspace, handles and a limit on its memory, and all of that gone
once its last thread has ended. main calls init; the exception handler calls fault. Kernel ABI
*/
package task

import "base:intrinsics"
import "kernel:arch"
import "kernel:klib"
import "kernel:interrupt"
import "kernel:memory"
import "kernel:thread"

TASKS_MOST :: 64 // our choice
THREADS_MOST :: 8 // our choice, for each task
MAPPINGS_MOST :: 64 // our choice, for each task

// Where a task finds its memory. What lies between is not mapped, so running over an end faults.
IMAGE_AT  :: u64(0x4000_0000_0000) // what every program is linked for
@(private)
STACK_AT  :: IMAGE_AT + 1 << 30
SHARED_AT :: IMAGE_AT + 2 << 30
@(private)
FREE_AT   :: IMAGE_AT + 4 << 30 // where region_map looks for room

@(private)
Mapping :: struct {
	region: ^memory.Region, // nil if it is free
	start:  u64,
	pages:  u64,
	rights: Rights,
}

Task :: struct {
	name:       string, // for people
	label:      [16]u8, // where it is if the program brought it
	// Guarded by g_lock
	refs:       u32,
	generation: u32,
	used:       bool,
	started:    bool,
	over:       bool, // it gets no more handles
	gone:       bool, // nothing of it is left but this row
	pages:      u64, // that count against its limit, without page tables
	pages_most: u64,
	threads:    [THREADS_MOST]u32, // 0 where there is none
	handles:    [HANDLES_MOST]Handle,

	stopping:   bool, // atomic
	ended:      thread.Event, // raised for good once it is gone
	// Guarded by mutex, which only its own threads take once it runs
	mutex:      thread.Mutex,
	vspace:     memory.Vspace,
	mappings:   [MAPPINGS_MOST]Mapping,
	begin:      [3]u64, // of its first thread
}

@(private)
g_tasks: []Task

init :: proc "contextless" () {
	g_tasks = memory.boot_push(Task, TASKS_MOST)
	g_events = memory.boot_push(thread.Event, TASKS_MOST * HANDLES_MOST)
	memory.regions_init(TASKS_MOST * (HANDLES_MOST + MAPPINGS_MOST))
	interrupt.g_program_interrupted = stopping_check
}

@(private)
current :: proc "contextless" () -> ^Task {
	return (^Task)(thread.argument())
}

// Makes a task of a PE image, with one reference, that does nothing until start. The image may change
// while this reads it, so every number is read once. Its headers are not mapped.
create :: proc "contextless" (name: string, file: []u8, pages_most: u64) -> (t: ^Task, error: Error) {
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		for &row in g_tasks {
			if !row.used {
				generation := row.generation + 1
				row = {name = name, refs = 1, generation = generation, used = true, pages_most = pages_most}
				row.ended.forever = true
				t = &row
				break
			}
		}
	}
	if t == nil {
		return nil, .No_Memory
	}
	ok: bool
	if t.vspace, ok = memory.vspace_create(pages_most); !ok {
		error = .No_Memory
	} else {
		error = image_load(t, file)
	}
	if error != .None {
		object_drop(t)
		return nil, error
	}
	return t, .None
}

@(private)
LABEL_AT :: 0x28 // in the DOS header, where PE reserves 20 bytes that nobody uses

// Sections in rising order, at least a page apart, and nothing else: no imports and no relocations.
@(private)
image_load :: proc "contextless" (t: ^Task, file: []u8) -> Error {
	pe, good := klib.pe_open(file)
	if !good || pe.base != IMAGE_AT || pe.imports != 0 || pe.relocations != 0 ||
	   pe.size == 0 || u64(pe.size) > STACK_AT - IMAGE_AT - memory.PAGE_SIZE ||
	   pe.stack == 0 || pe.stack > SHARED_AT - STACK_AT - memory.PAGE_SIZE {
		return .Bad_Image
	}
	if t.name == "" { // Kernel ABI 5
		count := copy(t.label[:], file[LABEL_AT:])
		for c, i in t.label {
			if c <= ' ' || c > '~' {
				count = i
				break
			}
		}
		t.name = string(t.label[:count])
	}
	image := region_create(t, pages_of(u64(pe.size))) or_return
	defer object_drop(image)
	bytes := ([^]u8)(uintptr(image.start))[:image.pages * memory.PAGE_SIZE]
	entered := false
	end := u64(memory.PAGE_SIZE) // the headers
	for {
		s := klib.pe_section_next(&pe) or_break
		offset, size := u64(s.offset), u64(s.size)
		if offset % memory.PAGE_SIZE != 0 || offset < end || size == 0 || offset + size > u64(pe.size) ||
		   u64(s.file_offset) + u64(s.file_size) > u64(len(file)) || (s.executable && s.writable) {
			return .Bad_Image
		}
		end = offset + pages_of(size) * memory.PAGE_SIZE
		entered |= s.executable && u64(pe.entry) >= offset && u64(pe.entry) < offset + size
		copy(bytes[offset:][:size], file[s.file_offset:][:s.file_size])
		rights := Rights{.Read}
		if s.executable {
			rights += {.Execute}
		} else if s.writable {
			rights += {.Write}
		}
		map_part(t, image, offset / memory.PAGE_SIZE, pages_of(size), IMAGE_AT + offset, rights) or_return
	}
	if pe.sections.failed || !entered {
		return .Bad_Image
	}
	stack := region_create(t, pages_of(pe.stack)) or_return
	defer object_drop(stack)
	map_part(t, stack, 0, stack.pages, STACK_AT, {.Read, .Write}) or_return
	t.begin = {IMAGE_AT + u64(pe.entry), STACK_AT + stack.pages * memory.PAGE_SIZE, 0}
	return .None
}

@(private)
pages_of :: proc "contextless" (bytes: u64) -> u64 {
	return (bytes + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE
}

// New zeroed pages that count against the task's limit, with one reference.
@(private)
region_create :: proc "contextless" (t: ^Task, pages: u64) -> (r: ^memory.Region, error: Error) {
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		if pages == 0 {
			return nil, .Bad_Argument
		}
		if used := t.pages + t.vspace.tables; used > t.pages_most || pages > t.pages_most - used {
			return nil, .No_Memory
		}
		t.pages += pages
	}
	start := memory.pages_alloc(pages)
	if start == 0 {
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		t.pages -= pages
		return nil, .No_Memory
	}
	r = memory.region_open(start, pages, owned = true)
	r.owner = u32(intrinsics.ptr_sub(t, &g_tasks[0]))
	r.owner_generation = t.generation
	return r, .None
}

// Lets a task that does not run yet reach a region at SHARED_AT or behind what is there, and tells it
// where: that is the argument of its first thread.
share :: proc "contextless" (t: ^Task, r: ^memory.Region, rights: Rights) -> Error {
	at := SHARED_AT
	for m in t.mappings {
		if m.region != nil {
			at = max(at, m.start + m.pages * memory.PAGE_SIZE)
		}
	}
	t.begin[2] = SHARED_AT
	return map_part(t, r, 0, r.pages, at, rights)
}

// Maps part of a region, which gets a reference for it. Needs the task's mutex once it runs.
@(private)
map_part :: proc "contextless" (t: ^Task, r: ^memory.Region, first, pages, at: u64, rights: Rights) -> Error {
	mapping: ^Mapping
	for &m in t.mappings {
		if m.region == nil {
			mapping = &m
		} else if at < m.start + m.pages * memory.PAGE_SIZE && m.start < at + pages * memory.PAGE_SIZE {
			return .Bad_Argument // something is there
		}
	}
	if mapping == nil {
		return .Full
	}
	access := memory.Access.Read
	switch {
	case .Execute in rights:         access = .Execute
	case .Write_Combining in rights: access = .Write_Combining
	case .Write in rights:           access = .Write
	}
	writes := access == .Write || access == .Write_Combining
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		// The image is one region with parts of both kinds, that do not overlap.
		if part := pages != r.pages; !part && ((writes && r.executors != 0) || (access == .Execute && r.writers != 0)) {
			return .Denied
		}
		r.writers += 1 if writes else 0
		r.executors += 1 if access == .Execute else 0
		r.refs += 1
		t.vspace.tables_most = t.pages_most - min(t.pages, t.pages_most)
	}
	mapping^ = {r, at, pages, rights}
	if !memory.vspace_map(&t.vspace, at, r.start + first * memory.PAGE_SIZE, pages * memory.PAGE_SIZE, access) {
		unmap(t, mapping)
		return .No_Memory
	}
	return .None
}

// Takes a mapping away, on all cores, and then its reference.
@(private)
unmap :: proc "contextless" (t: ^Task, m: ^Mapping) {
	memory.vspace_unmap(&t.vspace, m.start, m.pages * memory.PAGE_SIZE)
	thread.tlb_shootdown(t.vspace.root)
	mapping_drop(m)
}

@(private)
mapping_drop :: proc "contextless" (m: ^Mapping) {
	r := m.region
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		r.executors -= 1 if .Execute in m.rights else 0
		r.writers -= 1 if .Execute not_in m.rights && m.rights & {.Write, .Write_Combining} != {} else 0
	}
	m^ = {}
	object_drop(r)
}

// Gives a task something of the kernel's own. Returns its handle there, or 0.
grant :: proc "contextless" (t: ^Task, object: Object, rights: Rights) -> u64 {
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		object_keep(object)
	}
	handle := handle_add(t, object, rights)
	if handle == 0 {
		object_drop(object)
	}
	return handle
}

start :: proc "contextless" (t: ^Task) -> Error {
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		if t.started {
			return .Denied
		}
		t.started = true
	}
	if thread_add(t, t.begin) {
		return .None
	}
	teardown(t) // nobody could ever start it again
	return .No_Memory
}

@(private)
thread_add :: proc "contextless" (t: ^Task, begin: [3]u64) -> bool {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	for &id in t.threads {
		if id == 0 && !intrinsics.atomic_load(&t.stopping) {
			id = thread.program_start(t.name, enter, t.vspace.root, t, begin)
			return id != 0
		}
	}
	return false
}

@(private)
enter :: proc "contextless" () -> ! {
	b := thread.begin()
	// As after a call: an empty return address, and room for four arguments above it.
	arch.program_enter(b[0], b[1] - 40, b[2])
}

// Tells all threads of a task to end, and returns at once. `ended` is raised when they have.
stop :: proc "contextless" (t: ^Task) {
	unused := false
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		intrinsics.atomic_store(&t.stopping, true)
		for id in t.threads {
			if id != 0 {
				thread.cancel(id)
			}
		}
		if !t.started {
			t.started, unused = true, true
		}
	}
	if unused {
		teardown(t)
	}
}

// Ends the calling thread if its task is to stop.
@(private)
stopping_check :: proc "contextless" () {
	if intrinsics.atomic_load(&current().stopping) {
		thread_end()
	}
}

// Ends the calling thread, and with the last one its task.
@(private)
thread_end :: proc "contextless" () -> ! {
	arch.sti() // other cores may want something of this one
	t, self, last := current(), thread.current(), true
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		for &id in t.threads {
			if id == self {
				id = 0
			}
			last &= id == 0
		}
	}
	if last {
		teardown(t)
	}
	thread.end()
}

// Ends the task whose thread this is, for something that it may not do.
fault :: proc "contextless" (why: string) -> ! {
	t := current()
	klib.log_prefix("WARN")
	klib.log_puts("Task ")
	klib.log_puts(t.name)
	klib.log_puts(": ")
	klib.log_puts(why)
	klib.log_putc('\n')
	stop(t)
	thread_end()
}

// Gives back all that a task without threads has, and says that it is over.
@(private)
teardown :: proc "contextless" (t: ^Task) {
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		t.over = true // no handle comes in any more
	}
	if t.vspace.root != 0 {
		thread.vspace_leave(t.vspace.root)
		memory.vspace_destroy(&t.vspace)
	}
	for &m in t.mappings {
		if m.region != nil {
			mapping_drop(&m)
		}
	}
	for handle in u64(1) ..< HANDLES_MOST {
		handle_close(t, handle)
	}
	// Under one lock, as the row can be used again right after it.
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	intrinsics.atomic_store(&t.gone, true)
	thread.raise(&t.ended)
	t.used = t.refs != 0
}
