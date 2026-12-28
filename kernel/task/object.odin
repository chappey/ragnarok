package task

import "kernel:arch"
import "kernel:memory"
import "kernel:thread"
import "lib:sys"

// What handles stand for, and who still holds it. Kernel ABI 2 and 3

// Our choices, for each task, with handle 0 that is none. The first one is init, which holds one for each connection
// between two others.
HANDLES_MOST      :: 256
HANDLES_MOST_INIT :: 1024

Rights :: sys.Rights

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

// Guards all handle tables, all counts of references, and which thread a task has.
@(private)
g_lock := arch.Lock{rank = .Objects}
@(private)
g_events: []thread.Event // enough for every handle there can be, so one is always free
@(private)
g_event_next: int

@(private)
event_new :: proc "contextless" () -> ^thread.Event {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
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
object_ref :: proc "contextless" (object: Object) { // needs g_lock
	switch o in object {
	case ^thread.Event:  o.refs += 1
	case ^memory.Region: o.refs += 1
	case ^Task:          o.refs += 1
	}
}

// One reference fewer. The last one frees what is behind it.
@(private)
object_unref :: proc "contextless" (object: Object) {
	pages: memory.Region
	unused: ^Task
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		switch o in object {
		case ^thread.Event:
			o.refs -= 1
		case ^memory.Region:
			if o.refs == 1 && o.owned {
				pages = o^
				if t := &g_tasks[o.owner]; t.generation == o.owner_generation {
					t.pages -= memory.region_cost(o.pages)
				}
			}
			o.refs -= 1
		case ^Task:
			o.refs -= 1
			if o.refs == 0 && !o.started {
				o.started, unused = true, o // so that nobody else finds it unused
			} else if o.refs == 0 && o.has_ended {
				o.used = false
			}
		}
	}
	if pages.owned {
		memory.region_empty(&pages)
	}
	if unused != nil {
		teardown(unused)
	}
}

// The same for many. Events have nothing to free, so all of them go under one lock.
@(private)
objects_unref :: proc "contextless" (objects: []Object) {
	{
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		for &object in objects {
			if e, ok := object.(^thread.Event); ok {
				e.refs -= 1
				object = nil
			}
		}
	}
	for object in objects {
		if object != nil {
			object_unref(object)
		}
	}
}

// The object behind a handle, if it is of that kind and has the rights, with one more reference.
@(private)
object_find :: proc "contextless" ($T: typeid, t: ^Task, handle: u64, rights: Rights) -> (object: ^T, error: Error) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	object, error = handle_lookup(T, t, handle, rights)
	if error == .None {
		object_ref(object)
	}
	return
}

// The same without a reference, so that it is only good for as long as the caller holds g_lock.
@(private)
handle_lookup :: proc "contextless" ($T: typeid, t: ^Task, handle: u64, rights: Rights) -> (object: ^T, error: Error) {
	if handle >= u64(len(t.handles)) {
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
	return found, .None
}

// Gives a task a handle, which takes over the caller's reference if there is room, or 0.
@(private)
handle_add :: proc "contextless" (t: ^Task, object: Object, rights: Rights) -> (handle: u64) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	if object == nil || t.is_closing {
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
		interrupts := arch.lock(&g_lock)
		defer arch.unlock(&g_lock, interrupts)
		if handle >= u64(len(t.handles)) || t.handles[handle].object == nil {
			return .Bad_Handle
		}
		object = t.handles[handle].object
		t.handles[handle] = {}
	}
	object_unref(object)
	return .None
}
