#+vet !unused-procedures
/*
The eleven system calls and their types. Everything else goes through shared memory, see lib:ipc. A negative result is an
Error. Kernel ABI 4
*/
// [doc:abi#4]
package sys

PAGE_BYTES :: 4096

Handle :: distinct u32 // 0 is none

Right :: enum u32 {
	Read, // map a region for reading; wait for an event or a task
	Write, // map a region for writing; raise an event; start, stop and grant to a task
	Execute, // no handle ever has it: only task_new maps code. Kernel ABI 3.3 [doc:abi#3]
	Write_Combining, // map a region for writing, only with that memory type
	Grant, // pass the handle on to another task
}
Rights :: bit_set[Right; u32]

// Kernel ABI 4.2 [doc:abi#4]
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
	Task_Exit,
	Handle_Close,
}

@(private)
call :: proc "contextless" (number: Call, a: u64 = 0, b: u64 = 0, c: u64 = 0) -> i64 {
	return syscall(u64(number), a, b, c)
}

@(private)
handle_or_error :: proc "contextless" (result: i64) -> (Handle, Error) {
	if result < 0 {
		return 0, Error(result)
	}
	return Handle(result), .None
}

event_new :: proc "contextless" () -> (Handle, Error) {
	return handle_or_error(call(.Event_New))
}

event_raise :: proc "contextless" (event: Handle) -> Error {
	return Error(call(.Event_Raise, u64(event)))
}

// Waits for one of up to 64 events or tasks. Returns the index of the event that was raised, which is reset, or of the
// task that has ended. The deadline is in microseconds of the kernel's clock, and 0 means none. With an error the index
// is -1.
event_wait_any :: proc "contextless" (list: []Handle, deadline_us: u64 = 0) -> (index: int, error: Error) {
	result := call(.Event_Wait, u64(uintptr(raw_data(list))), u64(len(list)), deadline_us)
	if result < 0 {
		return -1, Error(result)
	}
	return int(result), .None
}

event_wait :: proc "contextless" (event: Handle, deadline_us: u64 = 0) -> Error {
	list := [1]Handle{event}
	_, error := event_wait_any(list[:], deadline_us)
	return error
}

region_new :: proc "contextless" (pages: u64) -> (Handle, Error) {
	return handle_or_error(call(.Region_New, pages))
}

// Maps a whole region. With `address` 0 the kernel chooses where.
region_map :: proc "contextless" (region: Handle, rights: Rights, address: u64 = 0) -> (at: rawptr, error: Error) {
	result := call(.Region_Map, u64(region), address, u64(transmute(u32)rights))
	if result < 0 {
		return nil, Error(result)
	}
	return rawptr(uintptr(result)), .None
}

region_unmap :: proc "contextless" (at: rawptr, pages: u64) -> Error {
	return Error(call(.Region_Unmap, u64(uintptr(at)), pages))
}

// Creates a task that does not run yet. Only init may. `shared` is mapped into it, and program_main gets its address.
task_new :: proc "contextless" (image, shared: Handle, pages_most: u64) -> (Handle, Error) {
	return handle_or_error(call(.Task_New, u64(image), u64(shared), pages_most))
}

// Gives a task a handle to the same object. Returns its number in that task.
task_grant :: proc "contextless" (task, handle: Handle, rights: Rights) -> (Handle, Error) {
	return handle_or_error(call(.Task_Grant, u64(task), u64(handle), u64(transmute(u32)rights)))
}

task_start :: proc "contextless" (task: Handle) -> Error {
	return Error(call(.Task_Run, u64(task), 1))
}

// Ends a task, without waiting for it. Wait on the handle to know that it has ended.
task_stop :: proc "contextless" (task: Handle) -> Error {
	return Error(call(.Task_Run, u64(task), 0))
}

// Ends the calling task. The kernel frees everything it has.
task_exit :: proc "contextless" () -> ! {
	call(.Task_Exit)
	for {}
}

handle_close :: proc "contextless" (handle: Handle) -> Error {
	return Error(call(.Handle_Close, u64(handle)))
}
