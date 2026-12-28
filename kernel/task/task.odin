/*
Tasks: programs in Ring 3, each with a vspace, handles and a limit on its memory, and all of that gone
once its thread has ended. main calls init; the exception handler calls fault. Kernel ABI
*/
package task

import "base:intrinsics"
import "kernel:arch"
import "kernel:interrupt"
import "kernel:log"
import "kernel:memory"
import "kernel:thread"
import "lib:ipc"

TASKS_MOST :: 64 // our choice
MAPPINGS_MOST :: 128 // our choice, for each task
#assert(thread.PROGRAM_THREADS_MOST == TASKS_MOST)

// Where a task finds its memory. What lies between is not mapped, so running over an end faults.
IMAGE_AT  :: memory.Virt_Addr(0x4000_0000_0000) // what every program is linked for
@(private)
STACK_AT  :: IMAGE_AT + 1 << 30
SHARED_AT :: IMAGE_AT + 2 << 30
@(private)
FREE_AT   :: IMAGE_AT + 4 << 30 // where region_map looks for room

@(private)
Mapping :: struct {
	region: ^memory.Region, // nil if it is free
	start:  memory.Virt_Addr,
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
	is_closing: bool, // it gets no more handles
	has_ended:  bool, // nothing of it is left but this row
	pages:      u64, // that count against its limit, without page tables
	pages_most: u64,
	thread_id:  thread.Id, // 0 before it starts and once it ends
	handles:    []Handle, // the same for whoever has this row next

	stopping:   bool, // atomic
	ended:      thread.Event, // raised for good once it is gone
	// Only its own thread touches these once it runs
	vspace:     memory.Vspace,
	mappings:   [MAPPINGS_MOST]Mapping,
	begin:      [3]u64, // the entry, the stack and the argument
	code:       memory.Code,
}

@(private)
g_tasks: []Task

init :: proc "contextless" () {
	g_tasks = memory.boot_push(Task, TASKS_MOST)
	handles := memory.boot_push(Handle, HANDLES_MOST_INIT + (TASKS_MOST - 1) * HANDLES_MOST)
	g_events = memory.boot_push(thread.Event, len(handles))
	memory.regions_init(len(handles) + TASKS_MOST * MAPPINGS_MOST)
	for &row, i in g_tasks {
		count := HANDLES_MOST_INIT if i == 0 else HANDLES_MOST
		row.handles, handles = handles[:count], handles[count:]
	}
	interrupt.g_program_interrupted = stopping_check
}

// How many there are that have not ended.
count :: proc "contextless" () -> (tasks: u32) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	for &row in g_tasks {
		tasks += 1 if row.used && !row.has_ended else 0
	}
	return
}

// What the program of a thread has. Zero for a thread without one.
memory_of :: proc "contextless" (id: thread.Id) -> (m: ipc.Task_Memory) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	for &t, i in g_tasks {
		if t.thread_id != id || id == 0 {
			continue
		}
		m.own, m.most = t.pages + t.vspace.tables, t.pages_most
		for mapping in t.mappings { // it may change them meanwhile, but the rows of regions stay
			if r := mapping.region; r != nil && r.owned && (r.owner != u32(i) || r.owner_generation != t.generation) {
				m.shared += mapping.pages
			}
		}
	}
	return
}

@(private)
current :: proc "contextless" () -> ^Task {
	return (^Task)(thread.argument())
}

// Makes a task of a PE image, with one reference, that does nothing until start. The image may change
// while this reads it, so every number is read once. Its headers are not mapped.
create :: proc "contextless" (name: string, file: ^memory.Region, pages_most: u64) -> (t: ^Task, error: Error) {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		for &row in g_tasks {
			if !row.used {
				generation := row.generation + 1
				row = {name = name, refs = 1, generation = generation, used = true, pages_most = pages_most, handles = row.handles}
				row.ended.stays_raised = true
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
		object_unref(t)
		return nil, error
	}
	return t, .None
}

@(private)
LABEL_AT :: 0x28 // in the DOS header, where PE reserves 20 bytes that nobody uses

// Sections in rising order, at least a page apart, and nothing else: no imports and no relocations. All
// headers are in the first page. Kernel ABI 5.1
@(private)
image_load :: proc "contextless" (t: ^Task, file: ^memory.Region) -> Error {
	first, _ := memory.region_run(file, 0, 1)
	headers := ([^]u8)(uintptr(first))[:memory.PAGE_SIZE]
	pe, good := memory.pe_open(headers)
	if !good || pe.base != u64(IMAGE_AT) || pe.imports != 0 || pe.relocations != 0 ||
	   pe.size == 0 || u64(pe.size) > u64(STACK_AT - IMAGE_AT - memory.PAGE_SIZE) ||
	   pe.stack == 0 || pe.stack > u64(SHARED_AT - STACK_AT - memory.PAGE_SIZE) {
		return .Bad_Image
	}
	if t.name == "" { // Kernel ABI 5
		count := copy(t.label[:], headers[LABEL_AT:])
		for c, i in t.label {
			if c <= ' ' || c > '~' {
				count = i
				break
			}
		}
		t.name = string(t.label[:count])
	}
	image := region_create(t, memory.pages_of(u64(pe.size))) or_return
	defer object_unref(image)
	entered := false
	end := u64(memory.PAGE_SIZE) // the headers
	for {
		s := memory.pe_section_next(&pe) or_break
		offset, size := u64(s.offset), u64(s.size)
		if offset % memory.PAGE_SIZE != 0 || offset < end || size == 0 || offset + size > u64(pe.size) ||
		   u64(s.file_offset) + u64(s.file_size) > file.pages * memory.PAGE_SIZE || (s.executable && s.writable) {
			return .Bad_Image
		}
		end = offset + memory.pages_of(size) * memory.PAGE_SIZE
		entered |= s.executable && u64(pe.entry) >= offset && u64(pe.entry) < offset + size
		memory.region_copy(image, offset, file, u64(s.file_offset), min(size, u64(s.file_size)))
		rights := Rights{.Read}
		if s.executable {
			rights += {.Execute}
		} else if s.writable {
			rights += {.Write}
		}
		map_part(t, image, offset / memory.PAGE_SIZE, memory.pages_of(size), IMAGE_AT + memory.Virt_Addr(offset), rights) or_return
	}
	if pe.sections.failed || !entered {
		return .Bad_Image
	}
	stack := region_create(t, memory.pages_of(pe.stack)) or_return
	defer object_unref(stack)
	map_part(t, stack, 0, stack.pages, STACK_AT, {.Read, .Write}) or_return
	t.code = {u64(IMAGE_AT), u64(pe.size), pe.functions, pe.functions_bytes, &t.vspace}
	t.begin = {u64(IMAGE_AT) + u64(pe.entry), u64(STACK_AT) + stack.pages * memory.PAGE_SIZE, 0}
	return .None
}

// New zeroed pages that count against the task's limit, as does their index, with one reference.
@(private)
region_create :: proc "contextless" (t: ^Task, pages: u64) -> (r: ^memory.Region, error: Error) {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		if pages == 0 {
			return nil, .Bad_Argument
		}
		// First without the index, whose sum could wrap.
		if used := t.pages + t.vspace.tables; used > t.pages_most || pages > t.pages_most - used || memory.region_cost(pages) > t.pages_most - used {
			return nil, .No_Memory
		}
		t.pages += memory.region_cost(pages)
	}
	if r = memory.region_open(0, 0); r == nil {
		error = .Full
	} else if !memory.region_fill(r, pages) {
		error = .No_Memory
	}
	if error == .None {
		r.owner = u32(intrinsics.ptr_sub(t, &g_tasks[0]))
		r.owner_generation = t.generation
		return r, .None
	}
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	t.pages -= memory.region_cost(pages)
	if r != nil {
		r.refs = 0
	}
	return nil, error
}

// Lets a task that does not run yet reach a region at SHARED_AT or behind what is there, and tells it
// where: that is the argument of its entry.
share :: proc "contextless" (t: ^Task, r: ^memory.Region, rights: Rights) -> Error {
	at := SHARED_AT
	for m in t.mappings {
		if m.region != nil {
			at = max(at, mapping_end(m))
		}
	}
	t.begin[2] = u64(SHARED_AT)
	return map_part(t, r, 0, r.pages, at, rights)
}

// Maps part of a region, which gets a reference for it.
@(private)
map_part :: proc "contextless" (t: ^Task, r: ^memory.Region, first, pages: u64, at: memory.Virt_Addr, rights: Rights) -> Error {
	mapping: ^Mapping
	for &m in t.mappings {
		if m.region == nil {
			mapping = &m
		} else if at < mapping_end(m) && m.start < at + memory.Virt_Addr(pages * memory.PAGE_SIZE) {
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
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		r.refs += 1
		t.vspace.tables_most = t.pages_most - min(t.pages, t.pages_most)
	}
	mapping^ = {r, at, pages, rights}
	for done := u64(0); done < pages; {
		start, count := memory.region_run(r, first + done, pages - done)
		if !memory.vspace_map(&t.vspace, at + memory.Virt_Addr(done * memory.PAGE_SIZE), start, count * memory.PAGE_SIZE, access) {
			unmap(t, mapping)
			return .No_Memory
		}
		done += count
	}
	return .None
}

@(private)
mapping_end :: proc "contextless" (m: Mapping) -> memory.Virt_Addr {
	return m.start + memory.Virt_Addr(m.pages * memory.PAGE_SIZE)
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
	m^ = {}
	object_unref(r)
}

// Gives a task something of the kernel's own. Returns its handle there, or 0.
grant :: proc "contextless" (t: ^Task, object: Object, rights: Rights) -> u64 {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		object_ref(object)
	}
	handle := handle_add(t, object, rights)
	if handle == 0 {
		object_unref(object)
	}
	return handle
}

start :: proc "contextless" (t: ^Task) -> Error {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		if t.started {
			return .Denied
		}
		t.started = true
		t.thread_id = thread.program_start(t.name, enter, t.vspace.root, t, t.begin)
		if t.thread_id != 0 {
			return .None
		}
	}
	teardown(t) // nobody could ever start it again
	return .No_Memory
}

@(private)
enter :: proc "contextless" () -> ! {
	b := thread.begin()
	// As after a call: an empty return address, and room for four arguments above it.
	arch.program_enter(b[0], b[1] - 40, b[2])
}

// Tells a task to end, and returns at once. `ended` is raised when it has.
stop :: proc "contextless" (t: ^Task) {
	unused := false
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		intrinsics.atomic_store(&t.stopping, true)
		if t.thread_id != 0 {
			thread.cancel(t.thread_id)
		}
		if !t.started {
			t.started, unused = true, true
		}
	}
	if unused {
		teardown(t)
	}
}

// Ends the calling task if it is to stop.
@(private)
stopping_check :: proc "contextless" () {
	if intrinsics.atomic_load(&current().stopping) {
		exit()
	}
}

// Ends the calling task, and its thread with it.
@(private)
exit :: proc "contextless" () -> ! {
	arch.sti() // other cores may want something of this one
	t := current()
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		t.thread_id = 0 // its row can be another task's soon, which stop must not cancel
	}
	teardown(t)
	thread.exit()
}

// What the task whose thread this is runs.
code :: proc "contextless" () -> memory.Code {
	return current().code
}

// Ends the task whose thread this is, for something that it may not do.
fault :: proc "contextless" (why: string) -> ! {
	t := current()
	log.line("WARN", "Task ", t.name, ": ", why)
	exit()
}

// Gives back all that a task without a thread has, and says that it is over.
@(private)
teardown :: proc "contextless" (t: ^Task) {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		t.is_closing = true // no handle comes in any more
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
	for handle in 1 ..< u64(len(t.handles)) {
		handle_close(t, handle)
	}
	// Under one lock, as the row can be used again right after it.
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	intrinsics.atomic_store(&t.has_ended, true)
	thread.raise(&t.ended)
	t.used = t.refs != 0
}
