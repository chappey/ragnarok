/*
Nuggets: programs in Ring 3, each with page tables, memory and handles that are fixed at its start.
main calls start once the drivers run; the exception handler calls end. Foundations 13
*/
package nugget

import "base:intrinsics"
import "../arch"
import "../base"
import "../interrupt"
import "../memory"
import "../thread"

@(private)
HANDLES_MOST :: 8 // our choice
@(private)
TABLES_MOST :: 256 // our choice: enough to share 400 MiB

// Where a nugget finds its memory, from the address its image is linked for. What lies between is
// not mapped, so running over an end faults.
@(private)
STACK_AT  :: u64(1) << 30
@(private)
SHARED_AT :: u64(2) << 30

Nugget :: struct {
	name:     string,
	handles:  [HANDLES_MOST]^thread.Signal, // others may change while it is stopped
	ended:    bool,
	stopping: bool,
	thread:   u32, // 0 if it could never be started
	file:     []u8,
	image:    []u8, // where the kernel sees its memory
	stack:    []u8,
	entry:    u64, // addresses of its own
	top:      u64,
	shared:   u64,
}

@(private)
Call :: enum u64 {
	Wait,
	Raise,
}

// Whole pages that a nugget shares with whoever talks to it
Part :: struct {
	bytes:  []u8,
	access: memory.Access,
}

// Starts a PE image. It finds the parts one behind the other, and may wait for and raise the signals
// in `handles`, by their index. Only during boot, after all drivers.
start :: proc "contextless" (name: string, file: []u8, handles: []^thread.Signal, parts: ..Part) -> ^Nugget {
	n := &memory.boot_push(Nugget, 1)[0]
	n.name, n.file = name, file
	interrupt.g_program_interrupted = stopping_check
	copy(n.handles[:], handles)
	vspace, good := memory.vspace_create(TABLES_MOST)
	good = good && image_map(n, &vspace)
	at := n.shared
	for part in parts {
		size := u64(len(part.bytes))
		good = good && memory.vspace_map(&vspace, at, u64(uintptr(raw_data(part.bytes))), size, part.access)
		at += size
	}
	if !good {
		base.log_line("WARN", "Nugget: an image that cannot be loaded")
		n.ended = true
		return n
	}
	image_fill(n)
	n.thread = thread.start(name, enter, space = vspace.root, argument = n)
	return n
}

// Ends a nugget from outside and returns once it has: at its next interrupt if it is busy, and as
// its signals are raised if it waits.
stop :: proc "contextless" (n: ^Nugget) {
	if n.thread == 0 {
		return
	}
	intrinsics.atomic_store(&n.stopping, true)
	handles_raise(n)
	for !thread.has_ended(n.thread) {
		thread.sleep_ms(1)
	}
}

// Starts a stopped nugget from the beginning, in the memory it had. What it shares stays as it is.
restart :: proc "contextless" (n: ^Nugget) {
	if n.thread == 0 || !thread.has_ended(n.thread) {
		return
	}
	image_fill(n)
	n.stopping = false
	intrinsics.atomic_store(&n.ended, false)
	thread.restart(n.thread)
}

// Sections and nothing else: no imports and no relocations.
@(private)
image_map :: proc "contextless" (n: ^Nugget, vspace: ^memory.Vspace) -> bool {
	pe := base.pe_open(n.file) or_return
	if pe.size == 0 || u64(pe.size) > STACK_AT - memory.PAGE_SIZE || pe.stack == 0 || pe.stack > SHARED_AT - STACK_AT - memory.PAGE_SIZE {
		return false
	}
	n.image = pages_push(u64(pe.size))
	for s in base.pe_section_next(&pe) {
		if s.offset % memory.PAGE_SIZE != 0 || u64(s.offset) + u64(s.size) > u64(pe.size) ||
		   u64(s.file_offset) + u64(s.file_size) > u64(len(n.file)) || (s.executable && s.writable) {
			return false
		}
		physical := u64(uintptr(raw_data(n.image))) + u64(s.offset)
		access := memory.Access.Execute if s.executable else .Write if s.writable else .Read
		memory.vspace_map(vspace, pe.base + u64(s.offset), physical, u64(s.size), access) or_return
	}
	n.stack = pages_push(pe.stack)
	memory.vspace_map(vspace, pe.base + STACK_AT, u64(uintptr(raw_data(n.stack))), pe.stack, .Write) or_return
	n.entry = pe.base + u64(pe.entry)
	n.top = pe.base + STACK_AT + u64(len(n.stack))
	n.shared = pe.base + SHARED_AT
	return !pe.sections.failed
}

@(private)
pages_push :: proc "contextless" (bytes: u64) -> []u8 {
	pages := int((bytes + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)
	return ([^]u8)(uintptr(memory.boot_push_pages(pages)))[:pages * memory.PAGE_SIZE]
}

// Puts the image, which image_map has checked, and an empty stack into the memory.
@(private)
image_fill :: proc "contextless" (n: ^Nugget) {
	intrinsics.mem_zero(raw_data(n.image), len(n.image))
	intrinsics.mem_zero(raw_data(n.stack), len(n.stack))
	pe, _ := base.pe_open(n.file)
	for s in base.pe_section_next(&pe) {
		copy(n.image[s.offset:][:s.size], n.file[s.file_offset:][:s.file_size])
	}
}

@(private)
enter :: proc "contextless" () -> ! {
	n := (^Nugget)(thread.argument())
	// As after a call: an empty return address, and room for four arguments above it.
	arch.program_enter(n.entry, n.top - 40, n.shared)
}

// A system call. It comes from outside, so any number may be in it. Foundations 13.3
@(export, link_name="syscall_handler")
syscall_handler :: proc "c" (call: Call, handle, until: u64) {
	n := (^Nugget)(thread.argument())
	switch call {
	case .Wait, .Raise:
		if handle >= HANDLES_MOST || n.handles[handle] == nil {
			end("used a handle it does not have")
		}
		if call == .Wait {
			thread.wait(n.handles[handle], until)
		} else {
			thread.raise(n.handles[handle])
		}
	case:
		end("made a call that does not exist")
	}
	stopping_check()
}

@(private)
stopping_check :: proc "contextless" () {
	if n := (^Nugget)(thread.argument()); intrinsics.atomic_load(&n.stopping) {
		end("")
	}
}

has_ended :: proc "contextless" (n: ^Nugget) -> bool {
	return intrinsics.atomic_load(&n.ended)
}

// Ends the nugget whose thread this is, and wakes whoever waits for it. `why` is empty if we wanted it.
end :: proc "contextless" (why: string) -> ! {
	n := (^Nugget)(thread.argument())
	if why != "" {
		base.log_prefix("WARN")
		base.log_puts("Nugget ")
		base.log_puts(n.name)
		base.log_puts(": ")
		base.log_puts(why)
		base.log_putc('\n')
	}
	intrinsics.atomic_store(&n.ended, true)
	handles_raise(n)
	thread.end()
}

@(private)
handles_raise :: proc "contextless" (n: ^Nugget) {
	for signal in n.handles {
		if signal != nil {
			thread.raise(signal)
		}
	}
}
