package bridge

import "lib:encoding/json"
import "lib:ipc"

/*
Files of any size, in parts. A request holds 1 MiB and a line of utilities puts out as much, so for more than that each part
says where it belongs. It reaches what `call` with `dir` reaches, and no more. [doc:services/24-bridge#24] (24.14)
*/

READ_MOST  :: 4 << 20 // our choice: of one response
WRITE_US   :: u64(30_000_000) // our choice: for the next part, as nobody else can write to that file meanwhile

// The file that comes in parts. The old one stays until the last of them is there.
Upload :: struct {
	files:  ^ipc.Files, // nil: there is none
	path:   [ipc.PATH_BYTES_MOST]u8,
	count:  int, // of the path
	offset: u64, // where the next part belongs
	until:  u64,
}

g_upload: Upload

file_read :: proc "contextless" (params: []json.Value) -> bool {
	files, below := file_param(params[0]) or_return
	offset, count := u64(0), u64(READ_MOST)
	ok := true
	if params[1].kind != .None {
		offset, ok = json.number_read(params[1])
	}
	if ok && params[2].kind != .None {
		count, ok = json.number_read(params[2])
	}
	if !ok || count > READ_MOST {
		return refuse("offset and count are numbers, and count goes up to 4194304")
	}
	if error := ipc.fs_call(files, .Open, below); error != .None {
		return refuse(ipc.fs_error_text(error))
	}
	if files.channel.is_directory {
		return refuse("That is a folder")
	}
	size, contents := files.channel.size, files.channel.opened.contents
	result_begin()
	number_put("size", size)
	number_put("version", contents & (1 << 53 - 1)) // so that every reader of JSON can hold it
	json.name(&g_out, "data")
	json.base64_begin(&g_out)
	error: ipc.Fs_Error
	for end := min(offset + count, size); offset < end && !g_lost; {
		data: []u8
		if data, error = ipc.fs_read(files, offset, int(min(end - offset, ipc.FILE_BYTES))); error != .None || len(data) == 0 {
			break
		}
		json.base64_add(&g_out, data)
		offset += u64(len(data))
	}
	json.base64_end(&g_out)
	bool_put("ok", error == .None)
	text_put("stderr", ipc.fs_error_text(error) if error != .None else "")
	return true
}

// Adds a part, or begins at offset 0. With `last` the file is there.
file_write :: proc "contextless" (params: []json.Value) -> bool {
	u := &g_upload
	files, below := file_param(params[0]) or_return
	offset, offset_ok := json.number_read(params[1])
	data, data_ok := json.base64_read(params[2], g_part[:])
	last := params[3].kind == .True
	if !offset_ok || !data_ok || !last && len(data) % ipc.FILE_BYTES != 0 {
		return refuse("offset is a number, and data is base64: whole 64 KiB, but for the last part")
	}
	if offset == 0 {
		upload_forget()
		if error := ipc.fs_call(files, .Create, below); error != .None {
			return refuse("It cannot be written: ", ipc.fs_error_text(error))
		}
		u.files, u.offset = files, 0
		u.count = copy(u.path[:], below)
	} else if u.files != files || string(u.path[:u.count]) != below || u.offset != offset {
		return refuse("That is not the next part of what is being written. Begin again at offset 0")
	}
	for rest := data; len(rest) > 0; {
		n := copy(files.channel.data.bytes[:], rest)
		files.channel.count = u32(n)
		if error := ipc.fs_call(files, .Write); error != .None {
			upload_forget()
			return refuse("It cannot be written: ", ipc.fs_error_text(error))
		}
		rest = rest[n:]
	}
	u.offset += u64(len(data))
	u.until = ipc.now_us() + WRITE_US
	if last {
		u.files = nil
		if error := ipc.fs_call(files, .Keep); error != .None {
			return refuse("It cannot be written: ", ipc.fs_error_text(error))
		}
	}
	result_begin()
	bool_put("ok", true)
	number_put("size", u.offset)
	return true
}

upload_forget :: proc "contextless" () {
	if g_upload.files != nil {
		ipc.fs_call(g_upload.files, .Forget)
		g_upload.files = nil
	}
}

file_param :: proc "contextless" (path: json.Value) -> (files: ^ipc.Files, below: string, ok: bool) {
	text, is_text := json.text_read(path, g_word[:])
	if !is_text {
		return nil, "", refuse("A path is a string of at most 1 KiB")
	}
	why: string
	if files, below, why = path_split(text); why != "" {
		return nil, "", refuse(why, text)
	}
	if below == "" {
		return nil, "", refuse("That is a whole volume")
	}
	return files, below, true
}