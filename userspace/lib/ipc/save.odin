#+vet !unused-procedures
package ipc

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