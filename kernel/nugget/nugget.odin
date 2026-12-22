/*
Nuggets: programs in Ring 3, each with page tables, memory and handles that are fixed at its start.
main calls start once the drivers run; the exception handler calls end. Foundations 13
*/
package nugget

import "base:intrinsics"
import "../arch"
import "../base"
import "../memory"
import "../thread"

@(private)
HANDLES_MOST :: 4 // our choice

// Where a nugget finds its memory, from the address its image is linked for. What lies between is
// not mapped, so running over an end faults.
@(private)
STACK_AT  :: u64(1) << 30
@(private)
SHARED_AT :: u64(2) << 30

Nugget :: struct {
	name:    string,
	handles: [HANDLES_MOST]^thread.Signal,
	ended:   bool,
	entry:   u64, // addresses of its own
	stack:   u64,
	shared:  u64,
}

@(private)
Call :: enum u64 {
	Wait,
	Raise,
}

// Starts a PE image. It gets `shared`, whole pages that whoever talks to it also uses, and may wait
// for and raise the signals in `handles`, by their index. Only during boot, after all drivers.
start :: proc "contextless" (name: string, file: []u8, shared: []u8, handles: []^thread.Signal) -> ^Nugget {
	n := &memory.boot_push(Nugget, 1)[0]
	n.name = name
	copy(n.handles[:], handles)
	space := memory.space_create()
	if !image_load(n, space, file) ||
	   !memory.space_map(space, n.shared, u64(uintptr(raw_data(shared))), u64(len(shared)), .Write) {
		base.log_line("WARN", "Nugget: an image that cannot be loaded")
		n.ended = true
		return n
	}
	thread.start(name, enter, space = space, argument = n)
	return n
}

// Sections and nothing else: no imports and no relocations.
@(private)
image_load :: proc "contextless" (n: ^Nugget, space: u64, file: []u8) -> bool {
	pe := base.pe_open(file) or_return
	if pe.size == 0 || u64(pe.size) > STACK_AT - memory.PAGE_SIZE || pe.stack == 0 || pe.stack > SHARED_AT - STACK_AT - memory.PAGE_SIZE {
		return false
	}
	image := memory.boot_push_pages(pages(u64(pe.size)))
	for s in base.pe_section_next(&pe) {
		if s.offset % memory.PAGE_SIZE != 0 || u64(s.offset) + u64(s.size) > u64(pe.size) ||
		   u64(s.file_offset) + u64(s.file_size) > u64(len(file)) || (s.executable && s.writable) {
			return false
		}
		physical := image + u64(s.offset)
		copy(([^]u8)(uintptr(physical))[:s.size], file[s.file_offset:][:s.file_size])
		access := memory.Access.Execute if s.executable else .Write if s.writable else .Read
		memory.space_map(space, pe.base + u64(s.offset), physical, u64(s.size), access) or_return
	}
	stack_pages := pages(pe.stack)
	memory.space_map(space, pe.base + STACK_AT, memory.boot_push_pages(stack_pages), pe.stack, .Write) or_return
	n.entry = pe.base + u64(pe.entry)
	n.stack = pe.base + STACK_AT + u64(stack_pages) * memory.PAGE_SIZE
	n.shared = pe.base + SHARED_AT
	return !pe.sections.failed
}

@(private)
pages :: proc "contextless" (bytes: u64) -> int {
	return int((bytes + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)
}

@(private)
enter :: proc "contextless" () -> ! {
	n := (^Nugget)(thread.argument())
	// As after a call: an empty return address, and room for four arguments above it.
	arch.program_enter(n.entry, n.stack - 40, n.shared)
}

// A system call. It comes from outside, so any number may be in it. Foundations 13.3
@(export, link_name="syscall_handler")
syscall_handler :: proc "c" (call: Call, handle: u64) {
	n := (^Nugget)(thread.argument())
	switch call {
	case .Wait, .Raise:
		if handle >= HANDLES_MOST || n.handles[handle] == nil {
			end("used a handle it does not have")
		}
		if call == .Wait {
			thread.wait(n.handles[handle])
		} else {
			thread.raise(n.handles[handle])
		}
	case:
		end("made a call that does not exist")
	}
}

has_ended :: proc "contextless" (n: ^Nugget) -> bool {
	return intrinsics.atomic_load(&n.ended)
}

// Ends the nugget whose thread this is, and wakes whoever waits for it.
end :: proc "contextless" (why: string) -> ! {
	n := (^Nugget)(thread.argument())
	base.log_prefix("WARN")
	base.log_puts("Nugget ")
	base.log_puts(n.name)
	base.log_puts(": ")
	base.log_puts(why)
	base.log_putc('\n')
	intrinsics.atomic_store(&n.ended, true)
	for signal in n.handles {
		if signal != nil {
			thread.raise(signal)
		}
	}
	thread.end()
}
