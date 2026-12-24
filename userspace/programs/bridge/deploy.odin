package bridge

import "lib:ipc"
import "lib:json"
import "lib:manifest"

// Brings the files of another system, and has init put it in place of this one. What is not signed gets no further
// than the folder that it is brought to. Services 73

g_part: [FRAME_BYTES_MOST * 3 / 4]u8

deploy :: proc "contextless" (params: []json.Value) -> bool {
	begin, finish, restart, path, offset, data := params[0], params[1], params[2], params[3], params[4], params[5]
	files := volume_first()
	if files == nil {
		return refuse("There is no volume that it could be brought to")
	}
	if begin.kind == .True {
		stage_clear(files)
		ipc.fs_call(files, .Make_Directory, ".ragnarok")
		if error := ipc.fs_call(files, .Make_Directory, ipc.UPDATE_FOLDER); error != .None && error != .Exists {
			return refuse("There is no room for it: ", ipc.fs_error_text(error))
		}
	}
	if path.kind != .None {
		part_write(files, path, offset, data) or_return
	}
	if finish.kind == .True || restart.kind == .True {
		if error := update(1 if restart.kind == .True else 0); error != .None {
			#partial switch error {
			case .Refused:   return refuse("It is not signed with the key of this system, or not as it was signed")
			case .Exists:    return refuse("Another system starts from there too")
			case .Not_Found: return refuse("A part of it was not brought, and is not here either as it was signed. deploy --full brings all of it")
			case .Full:      return refuse("There is no room for it beside the one that is there")
			}
			return refuse(ipc.fs_error_text(error))
		}
	}
	result_begin()
	bool_put("ok", true)
	if begin.kind == .True {
		manifest_put()
	}
	if restart.kind == .True {
		stage_clear(files)
		response_end()
		end := ipc.now_us() + 500_000 // our choice: until the response is there
		for ipc.now_us() < end {
			wait(end)
		}
		update(2)
		ipc.exit("The machine did not start again")
	}
	return true
}

// Tells which files are here already, by the signed list of the system, so that they need not be brought. It is only a
// hint: `update` looks at the files themselves. Nothing is told if there is no list.
manifest_put :: proc "contextless" () {
	for &f in g_files {
		if f.channel == nil || f.writable || ipc.fs_call(&f, .Open, manifest.PATH) != .None {
			continue
		}
		size := f.channel.size
		if f.channel.is_directory || size > manifest.FILE_BYTES_MOST {
			continue
		}
		if count, error := ipc.fs_load(&f, g_part[:size]); error == .None && count == int(size) {
			json.name(&g_out, "manifest")
			json.base64_begin(&g_out)
			json.base64_add(&g_out, g_part[:count])
			json.base64_end(&g_out)
			return
		}
	}
}

update :: proc "contextless" (what: u32) -> ipc.Fs_Error {
	ipc.g_start.request.id = what
	return ipc.request(.Update)
}

// Adds to a file, or begins it at 0.
part_write :: proc "contextless" (files: ^ipc.Files, path, offset, data: json.Value) -> bool {
	name: [len(ipc.UPDATE_FOLDER) + 1 + 64]u8
	count := copy(name[:], ipc.UPDATE_FOLDER + "/")
	text, ok := json.text_read(path, name[count:])
	if !ok || text == "" || text[0] == '.' {
		return refuse("path is one of the new system, such as PROGRAMS/WM.EXE")
	}
	for &c in name[count:][:len(text)] {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '.', '-', '_':
		case '/': c = '+'
		case:     return refuse("path is one of the new system, such as PROGRAMS/WM.EXE")
		}
	}
	at, at_ok := json.number_read(offset)
	bytes, bytes_ok := json.base64_read(data, g_part[:])
	if !at_ok || !bytes_ok {
		return refuse("offset is a number, and data is base64")
	}
	to := string(name[:count + len(text)])
	error: ipc.Fs_Error
	if at == 0 {
		if error = ipc.fs_call(files, .Create, to); error == .None {
			error = ipc.fs_call(files, .Keep)
		}
	}
	if error == .None {
		error = ipc.fs_write_at(files, to, at, bytes)
	}
	return error == .None || refuse("It cannot be written: ", ipc.fs_error_text(error))
}

// Removes what is left of the last time.
stage_clear :: proc "contextless" (files: ^ipc.Files) {
	name: [len(ipc.UPDATE_FOLDER) + 1 + ipc.NAME_BYTES_MOST]u8
	count := copy(name[:], ipc.UPDATE_FOLDER + "/")
	for ipc.fs_call(files, .Open, ipc.UPDATE_FOLDER) == .None {
		files.channel.offset = 0
		if ipc.fs_call(files, .Next) != .None {
			break
		}
		length := copy(name[count:], files.channel.name[:min(files.channel.name_count, ipc.NAME_BYTES_MOST)])
		if ipc.fs_call(files, .Remove, string(name[:count + length])) != .None {
			break
		}
	}
	ipc.fs_call(files, .Remove, ipc.UPDATE_FOLDER)
}