package kernel

import "kernel:klib"
import "kernel:memory"
import "kernel:task"
import "kernel:thread"

// The programs that are built into the kernel, as tasks that can start again. Gone once a program
// does this for the others.

NUGGET_PAGES_MOST :: 4096 // our choice: 16 MiB for an image, a stack and page tables

Nugget :: struct {
	name:    string,
	file:    []u8,
	handles: [8]^thread.Event, // from 1 on; others may change while it is stopped
	parts:   [4]Part,
	task:    ^task.Task, // nil while it is stopped
}

// Whole pages that a program shares with whoever talks to it
Part :: struct {
	bytes:  []u8,
	rights: task.Rights,
}

nugget_start :: proc "contextless" (name: string, file: []u8, handles: []^thread.Event, parts: ..Part) -> ^Nugget {
	n := &memory.boot_push(Nugget, 1)[0]
	n.name, n.file = name, file
	copy(n.handles[:], handles)
	copy(n.parts[:], parts)
	nugget_restart(n)
	return n
}

nugget_restart :: proc "contextless" (n: ^Nugget) {
	if n.task != nil {
		return
	}
	t, error := task.create(n.name, n.file, NUGGET_PAGES_MOST)
	for part in n.parts {
		if part.bytes != nil && error == .None {
			r := memory.region_open(u64(uintptr(raw_data(part.bytes))), u64(len(part.bytes) + memory.PAGE_SIZE - 1) / memory.PAGE_SIZE)
			error = task.share(t, r, part.rights)
			task.region_release(r)
		}
	}
	for event in n.handles[1:] {
		if event != nil && error == .None {
			task.grant(t, event)
		}
	}
	if error == .None {
		error = task.start(t)
	}
	if error != .None {
		klib.log_line("WARN", "Nugget: one cannot be loaded")
		if t != nil {
			task.release(t)
		}
		return
	}
	n.task = t
}

// Ends it and returns once it has.
nugget_stop :: proc "contextless" (n: ^Nugget) {
	if n.task == nil {
		return
	}
	task.stop(n.task)
	thread.wait(&n.task.ended)
	task.release(n.task)
	n.task = nil
}

nugget_has_ended :: proc "contextless" (n: ^Nugget) -> bool {
	return n.task == nil || task.has_ended(n.task)
}
