#+vet !unused-procedures
package ipc

import "lib:sys"

/*
A new file that comes in pieces of any size: save_begin, save_put, then save_keep, which gives it its name, or
save_forget. After an error all calls do nothing, and save_keep returns the first one. Services 3.3
*/

Save :: struct {
	files: ^Files,
	error: Fs_Error,
	count: int, // bytes in `chunk`
	chunk: [FILE_BYTES]u8, // not the memory of the channel, as a file can be read from there meanwhile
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

// Writes over what was put before. Nothing can be put behind that.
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

// With modified it has that date, as the copy of a file should, and not that of now.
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

// -- A file whose new text is all there --

REPLACE_WAIT_US :: u64(100_000) // our choice: another program writes a small file in a few milliseconds
REPLACE_STEP_US :: u64(5_000)

// From here on nobody else can write that file, until replace_end or Forget. So what it has now can be read, and stays so.
// Waits a little for whoever is writing it.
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
	if woken { // for something else, which has to find it raised
		sys.event_raise(g_start.wake)
	}
	return
}

// Puts these bytes in place of the file, all of them or nothing.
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

replace :: proc "contextless" (f: ^Files, path: string, bytes: []u8) -> Fs_Error {
	replace_begin(f, path) or_return
	return replace_end(f, bytes)
}
