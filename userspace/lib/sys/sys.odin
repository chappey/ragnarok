#+vet !unused-procedures
/*
The eleven calls of the kernel, with the types that the kernel takes them by. Everything else goes
through memory that programs share. What is negative is an Error. Kernel ABI 4
*/
package sys

PAGE_BYTES :: 4096

Handle :: distinct u32 // 0 is none

Right :: enum u32 {
	Read, // map to read; wait for
	Write, // map to write; raise; start, stop and grant to
	Execute, // map to execute. No handle has it: only task_new maps code. Kernel ABI 3.3
	Write_Combining, // map to write so, and in no other way
	Grant, // pass on
}
Rights :: bit_set[Right; u32]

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

@(private)
call :: proc "contextless" (number: Call, a: u64 = 0, b: u64 = 0, c: u64 = 0) -> i64 {
	return syscall(u64(number), a, b, c)
}

@(link_prefix="sys_")
foreign {
	// Copies a row of pixels to where it does not overlap. Many times faster than what `copy` becomes here.
	pixels_copy :: proc "c" (to, from: [^]u32, count: int) ---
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

// Returns which of up to 64 events was raised, or tasks has ended, and takes an event back. The deadline
// is in microseconds of the kernel's clock; 0 is never. The index is -1 with an error.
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

// The kernel chooses an address if none is given.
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

// Only init may. The shared region, if any, is mapped where the argument of program_main points.
task_new :: proc "contextless" (image, shared: Handle, pages_most: u64) -> (Handle, Error) {
	return handle_or_error(call(.Task_New, u64(image), u64(shared), pages_most))
}

// Returns the handle that the task has now.
task_grant :: proc "contextless" (task, handle: Handle, rights: Rights) -> (Handle, Error) {
	return handle_or_error(call(.Task_Grant, u64(task), u64(handle), u64(transmute(u32)rights)))
}

task_start :: proc "contextless" (task: Handle) -> Error {
	return Error(call(.Task_Run, u64(task), 1))
}

// Returns at once; wait for the task to know that it has ended.
task_stop :: proc "contextless" (task: Handle) -> Error {
	return Error(call(.Task_Run, u64(task), 0))
}

thread_new :: proc "contextless" (entry: proc "c" (argument: u64) -> !, stack_top: u64, argument: u64 = 0) -> Error {
	return Error(call(.Thread_New, u64(uintptr(rawptr(entry))), stack_top, argument))
}

// The task ends with its last thread.
thread_exit :: proc "contextless" () -> ! {
	call(.Thread_New)
	for {}
}

handle_close :: proc "contextless" (handle: Handle) -> Error {
	return Error(call(.Handle_Close, u64(handle)))
}
