package tools

import "lib:proto"

// Writes one file to a folder that we were given, or that one file. It takes its place once it is complete.
// Services 3.3

g_save: struct {
	files: ^proto.Files,
	name:  string, // for what goes wrong
	count: int, // bytes in g_save_chunk
}
g_save_chunk: [proto.FILE_BYTES]u8 // ours, as the file that is read can be in the same channel

save_begin :: proc "contextless" (f: ^proto.Files, path, name: string) {
	g_save = {files = f, name = name}
	if error := proto.fs_call(f, .Create, path); error != .None {
		fail(name, ": ", proto.fs_error_text(error))
	}
}

save_put :: proc "contextless" (data: []u8) {
	for done := 0; done < len(data); {
		n := copy(g_save_chunk[g_save.count:], data[done:])
		done += n
		g_save.count += n
		if g_save.count == len(g_save_chunk) {
			save_flush()
		}
	}
}

save_flush :: proc "contextless" () {
	c := g_save.files.channel
	c.count = u32(copy(c.data.bytes[:], g_save_chunk[:g_save.count]))
	g_save.count = 0
	save_check(proto.fs_call(g_save.files, .Write))
}

save_keep :: proc "contextless" () {
	save_flush()
	save_check(proto.fs_call(g_save.files, .Keep))
}

save_forget :: proc "contextless" () {
	proto.fs_call(g_save.files, .Forget)
}

@(private="file")
save_check :: proc "contextless" (error: proto.Fs_Error) {
	if error != .None {
		save_forget()
		fail(g_save.name, ": ", proto.fs_error_text(error))
	}
}
