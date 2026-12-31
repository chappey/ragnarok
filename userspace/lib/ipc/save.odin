#+vet !unused-procedures
package ipc

import "lib:sys"

/*
Writes a new file in pieces of any size: save_begin, save_put, then save_keep, which puts it in place, or save_forget.
The first error stays in Save.error: later calls write nothing, and save_keep drops the file and returns it. Services 3.3
*/
// [doc:services/03#3]

Save :: struct {
	files: ^Files,
	error: Fs_Error,
	count: int, // bytes in `chunk`
	chunk: [FILE_BYTES]u8, // a buffer of its own, so that the channel is free for reading another file meanwhile
}

save_begin :: proc "contextless" (s: ^Save, f: ^Files, path: string) -> Fs_Error {
	s.files, s.count = f, 0
	s.error = fs_call(f, .Create, path)
	return s.error
}

save_put :: proc "contextless" (s: ^Save, data: []u8) -> bool {
	for done := 0; s.error == .None && done < len(data); {
		n := copy(s.chunk[s.count:], data[done:])
		done += n
		s.count += n
		if s.count == len(s.chunk) {
			save_flush(s)
		}
	}
	return s.error == .None
}

// Overwrites bytes that were put before, such as a size in the header. No save_put may follow: only the last chunk of a
// file can be shorter than FILE_BYTES.
save_patch :: proc "contextless" (s: ^Save, offset: u64, data: []u8) -> bool {
	save_flush(s)
	for done := 0; s.error == .None && done < len(data); {
		c := s.files.channel
		count := copy(c.data.bytes[:], data[done:])
		c.offset, c.count = offset + u64(done), u32(count)
		s.error = fs_call(s.files, .Patch)
		done += count
	}
	return s.error == .None
}

// `modified` is the date for a copied file, in Unix seconds. 0: the current time.
save_keep :: proc "contextless" (s: ^Save, modified: i64 = 0) -> Fs_Error {
	save_flush(s)
	if s.error == .None {
		s.error = fs_call(s.files, .Keep, modified = modified)
	} else {
		save_forget(s)
	}
	return s.error
}

save_forget :: proc "contextless" (s: ^Save) {
	fs_call(s.files, .Forget)
}

@(private)
save_flush :: proc "contextless" (s: ^Save) {
	if s.count > 0 && s.error == .None {
		c := s.files.channel
		c.count = u32(copy(c.data.bytes[:], s.chunk[:s.count]))
		s.error = fs_call(s.files, .Write)
	}
	s.count = 0
}

// -- Replacing a file whose new contents are all in memory --

REPLACE_WAIT_US :: u64(100_000) // our choice: another program writes a small file in a few milliseconds
REPLACE_STEP_US :: u64(5_000)

// Locks the file against other writers until replace_end or Forget, so that a program can read it, change it and write it
// back. Waits up to REPLACE_WAIT_US for another writer to finish.
replace_begin :: proc "contextless" (f: ^Files, path: string) -> (error: Fs_Error) {
	woken := false
	until := now_us() + REPLACE_WAIT_US
	for {
		error = fs_call(f, .Create, path)
		now := now_us()
		if error != .Busy || now >= until {
			break
		}
		for next := now + REPLACE_STEP_US; now_us() < next; {
			woken |= sys.event_wait(g_start.wake, next) == .None
		}
	}
	if woken { // the event was meant for the main loop
		sys.event_raise(g_start.wake)
	}
	return
}

// Replaces the file with `bytes`. After an error the old file is still there.
replace_end :: proc "contextless" (f: ^Files, bytes: []u8) -> (error: Fs_Error) {
	for at := 0; error == .None; {
		c := f.channel
		count := copy(c.data.bytes[:], bytes[at:])
		c.count = u32(count)
		error = fs_call(f, .Write)
		at += count
		if count < FILE_BYTES {
			break
		}
	}
	end := fs_call(f, .Keep if error == .None else .Forget)
	return end if error == .None else error
}

// Replaces or creates a file with one call.
replace :: proc "contextless" (f: ^Files, path: string, bytes: []u8) -> Fs_Error {
	replace_begin(f, path) or_return
	return replace_end(f, bytes)
}
