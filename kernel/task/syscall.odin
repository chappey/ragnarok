package task

import "kernel:arch"
import "kernel:memory"
import "kernel:thread"

// The calls of a program, all there will ever be. Each argument comes from outside, so any number may be
// in it: a wrong one gives an error and changes nothing. Kernel ABI 4

@(private)
Call :: enum u32 {
	Event_New,
	Event_Raise,
	Event_Wait,
	Region_New,
	Region_Map,
	Region_Unmap,
	Task_New,
	Task_Grant,
	Task_Run,
	Thread_New,
	Handle_Close,
}

// What a call gives back that did not work. Everything else is 0 or above. Kernel ABI 4.2
Error :: enum i64 {
	None         = 0,
	Bad_Handle   = -1,
	Denied       = -2,
	Bad_Argument = -3,
	No_Memory    = -4,
	Full         = -5,
	Timeout      = -6,
	Bad_Image    = -7,
}

g_init: ^Task // the only one that may make tasks

@(export, link_name="syscall_handler")
syscall_handler :: proc "c" (call: Call, a, b, c: u64) -> i64 {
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
	case .Thread_New:   result = i64(thread_new(t, a, b, c))
	case .Handle_Close: result = i64(handle_close(t, a))
	case:               result = i64(Error.Bad_Argument)
	}
	stopping_check()
	arch.cli() // until the program is back on its own stack
	return result
}

// Gives the caller a handle to something new, or takes that back if there is no room.
@(private)
handle_give :: proc "contextless" (t: ^Task, object: Object, rights: Rights) -> i64 {
	if handle := handle_add(t, object, rights); handle != 0 {
		return i64(handle)
	}
	object_drop(object)
	return i64(Error.Full)
}

@(private)
event_create :: proc "contextless" (t: ^Task) -> i64 {
	e := event_new()
	return handle_give(t, e, {.Read, .Write, .Grant}) if e != nil else i64(Error.Full)
}

@(private)
event_raise :: proc "contextless" (t: ^Task, handle: u64) -> Error {
	e := object_find(thread.Event, t, handle, {.Write}) or_return
	thread.raise(e)
	object_drop(e)
	return .None
}

// The list may hold tasks too: those count as raised once they have ended. Kernel ABI 4.5
@(private)
event_wait :: proc "contextless" (t: ^Task, list, count, deadline_us: u64) -> i64 {
	if count > thread.WAITS_MOST || (count == 0 && deadline_us == 0) || list % size_of(u32) != 0 {
		return i64(Error.Bad_Argument)
	}
	events: [thread.WAITS_MOST]^thread.Event
	objects: [thread.WAITS_MOST]Object
	kept := 0
	defer for object in objects[:kept] {
		object_drop(object)
	}
	for i in 0 ..< count {
		handle: u64
		{ // so that no other thread of the task takes the page away meanwhile
			thread.mutex_lock(&t.mutex)
			defer thread.mutex_unlock(&t.mutex)
			at, ok := memory.vspace_find(&t.vspace, list + i * size_of(u32))
			if !ok {
				return i64(Error.Bad_Argument)
			}
			handle = u64((^u32)(uintptr(at))^)
		}
		if e, wrong := object_find(thread.Event, t, handle, {.Read}); wrong == .None {
			events[i], objects[i] = e, e
		} else if o, also := object_find(Task, t, handle, {.Read}); also == .None {
			events[i], objects[i] = &o.ended, o
		} else {
			return i64(wrong)
		}
		kept += 1
	}
	index := thread.wait_any(events[:count], deadline_us, can_cancel = true)
	return i64(index) if index >= 0 else i64(Error.Timeout)
}

// What a program has written can never run: only create maps code, from an image it has checked.
// Kernel ABI 3.3, Security 4.1
@(private)
region_new :: proc "contextless" (t: ^Task, pages: u64) -> i64 {
	r, error := region_create(t, pages)
	return handle_give(t, r, {.Read, .Write, .Grant}) if error == .None else i64(error)
}

@(private)
region_map :: proc "contextless" (t: ^Task, handle, address, rights: u64) -> i64 {
	wanted := transmute(Rights)u32(rights)
	if rights >= 1 << u64(Right.Grant) || wanted == {} || wanted >= {.Write, .Execute} || wanted >= {.Execute, .Write_Combining} ||
	   address % memory.PAGE_SIZE != 0 {
		return i64(Error.Bad_Argument)
	}
	r, error := object_find(memory.Region, t, handle, wanted)
	if error != .None {
		return i64(error)
	}
	defer object_drop(r)
	thread.mutex_lock(&t.mutex)
	defer thread.mutex_unlock(&t.mutex)
	at := address
	if at == 0 {
		at = room_find(t, r.pages)
	}
	// Before any sum, so that none can wrap.
	if at < memory.VSPACE_START || at > memory.VSPACE_END || r.pages > (memory.VSPACE_END - at) / memory.PAGE_SIZE {
		return i64(Error.Bad_Argument)
	}
	error = map_part(t, r, 0, r.pages, at, wanted)
	return i64(at) if error == .None else i64(error)
}

// The first room for that many pages from FREE_AT on, with a page free on both sides.
@(private)
room_find :: proc "contextless" (t: ^Task, pages: u64) -> u64 {
	at := FREE_AT
	for moved := true; moved; {
		moved = false
		for m in t.mappings {
			if end := m.start + m.pages * memory.PAGE_SIZE; m.region != nil && at <= end && m.start <= at + pages * memory.PAGE_SIZE {
				at, moved = end + memory.PAGE_SIZE, true
			}
		}
	}
	return at
}

// Only all that one region_map made, so that a region is mapped whole or not at all.
@(private)
region_unmap :: proc "contextless" (t: ^Task, address, pages: u64) -> Error {
	thread.mutex_lock(&t.mutex)
	defer thread.mutex_unlock(&t.mutex)
	for &m in t.mappings {
		if m.region != nil && m.start == address && m.pages == pages {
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
	defer object_drop(pe)
	child: ^Task
	child, error = create("", ([^]u8)(uintptr(pe.start))[:pe.pages * memory.PAGE_SIZE], pages_most)
	if error != .None {
		return i64(error)
	}
	if shared != 0 {
		r: ^memory.Region
		r, error = object_find(memory.Region, t, shared, {.Read, .Write, .Grant})
		if error == .None {
			error = share(child, r, {.Read, .Write})
			object_drop(r)
		}
		if error != .None {
			object_drop(child)
			return i64(error)
		}
	}
	return handle_give(t, child, {.Read, .Write})
}

@(private)
task_grant :: proc "contextless" (t: ^Task, to, handle, rights: u64) -> i64 {
	wanted := transmute(Rights)u32(rights)
	if rights >= 1 << len(Right) || wanted == {} {
		return i64(Error.Bad_Argument)
	}
	child, error := object_find(Task, t, to, {.Write})
	if error != .None {
		return i64(error)
	}
	defer object_drop(child)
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
	object_drop(object)
	return i64(Error.Full)
}

@(private)
task_run :: proc "contextless" (t: ^Task, handle, run: u64) -> Error {
	child := object_find(Task, t, handle, {.Write}) or_return
	defer object_drop(child)
	switch run {
	case 0: stop(child)
	case 1: return start(child)
	case:   return .Bad_Argument
	}
	return .None
}

// Without an entry it ends the calling thread. The stack is the caller's to choose, and 16 bytes aligned.
@(private)
thread_new :: proc "contextless" (t: ^Task, entry, stack, argument: u64) -> Error {
	if entry == 0 {
		thread_end()
	}
	// The processor would fault in the kernel for an address that no program can have.
	if entry < memory.VSPACE_START || entry >= memory.VSPACE_END || stack % 16 != 0 ||
	   stack <= memory.VSPACE_START + memory.PAGE_SIZE || stack >= memory.VSPACE_END {
		return .Bad_Argument
	}
	return .None if thread_add(t, {entry, stack, argument}) else .Full
}
