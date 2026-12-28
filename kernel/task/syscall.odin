package task

import "kernel:arch"
import "kernel:memory"
import "kernel:thread"
import "lib:sys"

// The calls of a program, all there will ever be. Each argument comes from outside, so any number may be
// in it: a wrong one gives an error and changes nothing. Kernel ABI 4

Error :: sys.Error

g_init: ^Task // the only one that may make tasks

@(export, link_name="syscall_handler")
syscall_handler :: proc "c" (call: sys.Call, a, b, c: u64) -> i64 {
	arch.sti() // a call can take long, and other cores may want this one to flush its TLB
	t := current()
	result: i64
	switch call {
	case .Event_New:    result = event_create(t)
	case .Event_Raise:  result = i64(event_raise(t, a))
	case .Event_Wait:   result = event_wait(t, a, b, c)
	case .Region_New:   result = region_new(t, a)
	case .Region_Map:   result = region_map(t, a, b, c)
	case .Region_Unmap: result = i64(region_unmap(t, a, b))
	case .Task_New:     result = task_new(t, a, b, c)
	case .Task_Grant:   result = task_grant(t, a, b, c)
	case .Task_Run:     result = i64(task_run(t, a, b))
	case .Task_Exit:    exit()
	case .Handle_Close: result = i64(handle_close(t, a))
	case:               result = i64(Error.Bad_Argument)
	}
	stopping_check()
	arch.cli() // until the program is back on its own stack
	return result
}

// Gives the caller a handle to something new, or takes that back if there is no room.
@(private)
handle_install :: proc "contextless" (t: ^Task, object: Object, rights: Rights) -> i64 {
	if handle := handle_add(t, object, rights); handle != 0 {
		return i64(handle)
	}
	object_unref(object)
	return i64(Error.Full)
}

@(private)
event_create :: proc "contextless" (t: ^Task) -> i64 {
	e := event_new()
	return handle_install(t, e, {.Read, .Write, .Grant}) if e != nil else i64(Error.Full)
}

@(private)
event_raise :: proc "contextless" (t: ^Task, handle: u64) -> Error {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	thread.raise(handle_lookup(thread.Event, t, handle, {.Write}) or_return)
	return .None
}

// The list may hold tasks too: those count as raised once they have ended. Kernel ABI 3.4
@(private)
event_wait :: proc "contextless" (t: ^Task, list, count, deadline_us: u64) -> i64 {
	if count > thread.WAITS_MOST || (count == 0 && deadline_us == 0) || list % size_of(u32) != 0 {
		return i64(Error.Bad_Argument)
	}
	handles: [thread.WAITS_MOST]u32 = ---
	for i in 0 ..< count {
		at, ok := memory.vspace_find(&t.vspace, memory.Virt_Addr(list + i * size_of(u32)))
		if !ok {
			return i64(Error.Bad_Argument)
		}
		handles[i] = (^u32)(uintptr(at))^
	}
	events: [thread.WAITS_MOST]^thread.Event = --- // only as far as the list goes
	objects: [thread.WAITS_MOST]Object = ---
	kept, wrong := wait_handles_lookup(t, handles[:count], events[:], objects[:])
	defer objects_unref(objects[:kept])
	if wrong != .None {
		return i64(wrong)
	}
	index := thread.wait_any(events[:count], deadline_us, can_cancel = true)
	return i64(index) if index >= 0 else i64(Error.Timeout)
}

// What the handles stand for, up to the first that is wrong, each with one more reference.
@(private)
wait_handles_lookup :: proc "contextless" (t: ^Task, handles: []u32, events: []^thread.Event, objects: []Object) -> (kept: int, error: Error) {
	interrupts := arch.lock(&g_lock)
	defer arch.unlock(&g_lock, interrupts)
	for handle, i in handles {
		if e, wrong := handle_lookup(thread.Event, t, u64(handle), {.Read}); wrong == .None {
			events[i], objects[i] = e, e
		} else if o, also := handle_lookup(Task, t, u64(handle), {.Read}); also == .None {
			events[i], objects[i] = &o.ended, o
		} else {
			return i, wrong
		}
		object_ref(objects[i])
	}
	return len(handles), .None
}

// What a program has written can never run: only create maps code, from an image it has checked.
// Kernel ABI 3.3, Security 4.1
@(private)
region_new :: proc "contextless" (t: ^Task, pages: u64) -> i64 {
	r, error := region_create(t, pages)
	return handle_install(t, r, {.Read, .Write, .Grant}) if error == .None else i64(error)
}

@(private)
region_map :: proc "contextless" (t: ^Task, handle, address, rights: u64) -> i64 {
	wanted := transmute(Rights)u32(rights)
	if rights >= 1 << u64(sys.Right.Grant) || wanted == {} || wanted >= {.Write, .Execute} || wanted >= {.Execute, .Write_Combining} ||
	   address % memory.PAGE_SIZE != 0 {
		return i64(Error.Bad_Argument)
	}
	r, error := object_find(memory.Region, t, handle, wanted)
	if error != .None {
		return i64(error)
	}
	defer object_unref(r)
	at := memory.Virt_Addr(address)
	if at == 0 {
		at = space_find(t, r.pages)
	}
	// Before any sum, so that none can wrap.
	if at < memory.VSPACE_START || at > memory.VSPACE_END || r.pages > u64(memory.VSPACE_END - at) / memory.PAGE_SIZE {
		return i64(Error.Bad_Argument)
	}
	error = map_part(t, r, 0, r.pages, at, wanted)
	return i64(at) if error == .None else i64(error)
}

// The first room for that many pages from FREE_AT on, with a page free on both sides.
@(private)
space_find :: proc "contextless" (t: ^Task, pages: u64) -> memory.Virt_Addr {
	at := FREE_AT
	for moved := true; moved; {
		moved = false
		for m in t.mappings {
			if end := mapping_end(m); m.region != nil && at <= end && m.start <= at + memory.Virt_Addr(pages * memory.PAGE_SIZE) {
				at, moved = end + memory.PAGE_SIZE, true
			}
		}
	}
	return at
}

// Only all that one region_map made, so that a region is mapped whole or not at all.
@(private)
region_unmap :: proc "contextless" (t: ^Task, address, pages: u64) -> Error {
	for &m in t.mappings {
		if m.region != nil && m.start == memory.Virt_Addr(address) && m.pages == pages {
			unmap(t, &m)
			return .None
		}
	}
	return .Bad_Argument
}

@(private)
task_new :: proc "contextless" (t: ^Task, image, shared, pages_most: u64) -> i64 {
	if t != g_init {
		return i64(Error.Denied)
	}
	pe, error := object_find(memory.Region, t, image, {.Read})
	if error != .None {
		return i64(error)
	}
	defer object_unref(pe)
	child: ^Task
	child, error = create("", pe, pages_most)
	if error != .None {
		return i64(error)
	}
	if shared != 0 {
		r: ^memory.Region
		r, error = object_find(memory.Region, t, shared, {.Read, .Write, .Grant})
		if error == .None {
			error = share(child, r, {.Read, .Write})
			object_unref(r)
		}
		if error != .None {
			object_unref(child)
			return i64(error)
		}
	}
	return handle_install(t, child, {.Read, .Write})
}

@(private)
task_grant :: proc "contextless" (t: ^Task, to, handle, rights: u64) -> i64 {
	wanted := transmute(Rights)u32(rights)
	if rights >= 1 << len(sys.Right) || wanted == {} {
		return i64(Error.Bad_Argument)
	}
	child, error := object_find(Task, t, to, {.Write})
	if error != .None {
		return i64(error)
	}
	defer object_unref(child)
	object: Object
	if e, no_event := object_find(thread.Event, t, handle, wanted + {.Grant}); no_event == .None {
		object = e
	} else if r, no_region := object_find(memory.Region, t, handle, wanted + {.Grant}); no_region == .None {
		object = r
	} else { // of a kind that can be granted, but not like this, or not at all
		return i64(Error.Denied if no_event == .Denied || no_region == .Denied else Error.Bad_Handle)
	}
	if slot := handle_add(child, object, wanted); slot != 0 {
		return i64(slot)
	}
	object_unref(object)
	return i64(Error.Full)
}

@(private)
task_run :: proc "contextless" (t: ^Task, handle, run: u64) -> Error {
	child := object_find(Task, t, handle, {.Write}) or_return
	defer object_unref(child)
	switch run {
	case 0: stop(child)
	case 1: return start(child)
	case:   return .Bad_Argument
	}
	return .None
}

