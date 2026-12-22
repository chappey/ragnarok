package task

import "kernel:klib"
import "kernel:memory"
import "kernel:thread"

// What handles stand for, and who still holds it. Kernel ABI 2 and 3

HANDLES_MOST :: 256 // our choice, for each task, with handle 0 that is none

Right :: enum u32 {
	Read, // map to read; wait for
	Write, // map to write; raise; start, stop and grant to
	Execute, // map to execute. No handle has it: only create maps code. Kernel ABI 3.3
	Write_Combining, // map to write so, and in no other way
	Grant, // pass on
}
Rights :: bit_set[Right; u32]

Object :: union {
	^thread.Event,
	^memory.Region,
	^Task,
}

@(private)
Handle :: struct {
	object: Object, // nil if it is free
	rights: Rights,
}

// Guards all handle tables, all counts of references, and which threads a task has.
@(private)
g_lock := klib.Lock{rank = .Objects}
@(private)
g_events: []thread.Event // enough for every handle there can be, so one is always free
@(private)
g_event_next: int

@(private)
event_new :: proc "contextless" () -> ^thread.Event {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	for _ in 0 ..< len(g_events) {
		e := &g_events[g_event_next]
		g_event_next = (g_event_next + 1) % len(g_events)
		if e.refs == 0 {
			e^ = {refs = 1}
			return e
		}
	}
	return nil
}

@(private)
object_keep :: proc "contextless" (object: Object) { // needs g_lock
	switch o in object {
	case ^thread.Event:  o.refs += 1
	case ^memory.Region: o.refs += 1
	case ^Task:          o.refs += 1
	}
}

// One reference fewer. The last one frees what is behind it.
@(private)
object_drop :: proc "contextless" (object: Object) {
	pages: memory.Region
	unused: ^Task
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		switch o in object {
		case ^thread.Event:
			o.refs -= 1
		case ^memory.Region:
			if o.refs == 1 && o.owned {
				pages = o^
				if t := &g_tasks[o.owner]; t.generation == o.owner_generation {
					t.pages -= o.pages
				}
			}
			o.refs -= 1
		case ^Task:
			o.refs -= 1
			if o.refs == 0 && !o.started {
				o.started, unused = true, o // so that nobody else finds it unused
			} else if o.refs == 0 && o.gone {
				o.used = false
			}
		}
	}
	if pages.pages != 0 {
		memory.pages_free(pages.start, pages.pages)
	}
	if unused != nil {
		teardown(unused)
	}
}

// The object behind a handle, if it is of that kind and has the rights, with one more reference.
@(private)
object_find :: proc "contextless" ($T: typeid, t: ^Task, handle: u64, rights: Rights) -> (object: ^T, error: Error) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	if handle >= HANDLES_MOST {
		return nil, .Bad_Handle
	}
	h := t.handles[handle]
	found, ok := h.object.(^T)
	if !ok {
		return nil, .Bad_Handle
	}
	if rights - h.rights != {} {
		return nil, .Denied
	}
	object_keep(h.object)
	return found, .None
}

// Gives a task a handle, which takes over the caller's reference if there is room, or 0.
@(private)
handle_add :: proc "contextless" (t: ^Task, object: Object, rights: Rights) -> (handle: u64) {
	interrupts := klib.lock(&g_lock)
	defer klib.unlock(&g_lock, interrupts)
	if object == nil || t.over {
		return 0
	}
	for &h, i in t.handles[1:] {
		if h.object == nil {
			h = {object, rights}
			return u64(i + 1)
		}
	}
	return 0
}

@(private)
handle_close :: proc "contextless" (t: ^Task, handle: u64) -> Error {
	object: Object
	{
		interrupts := klib.lock(&g_lock)
		defer klib.unlock(&g_lock, interrupts)
		if handle >= HANDLES_MOST || t.handles[handle].object == nil {
			return .Bad_Handle
		}
		object = t.handles[handle].object
		t.handles[handle] = {}
	}
	object_drop(object)
	return .None
}
