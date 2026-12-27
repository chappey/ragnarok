package meta

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

/*
What the worktrees of a repository have from each other. A program goes by the hash that its stamp has (deps.odin), so
whoever has the same sources, commands and tools takes it instead of building it again, and what has passed with the same
files is not run again. It lies in the folder of git that all of them share. Nothing is lost if somebody deletes it.
*/

SHARED_BYTES_MOST :: 512 << 20 // our choice: all programs some 30 times

// "" without git.
shared_folder :: proc() -> string {
	@(static) folder: string
	@(static) asked: bool
	if !asked {
		asked = true
		if common, ok := git("rev-parse", "--git-common-dir"); ok {
			folder = fmt.tprintf("%s/ragnarok-built", common)
			if os.make_directory_all(folder) != nil && !os.is_dir(folder) {
				folder = ""
			}
		}
	}
	return folder
}

// Runs the git of this computer. By its name alone, Windows would first look beside this program, and in `build/` is a
// git.exe that is ours. https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-createprocessw
git :: proc(command: ..string) -> (out: string, ok: bool) {
	state, stdout, _, err := os.process_exec({command = concat({host_find_tool("git")}, command)}, context.allocator)
	return strings.trim_space(string(stdout)), err == nil && state.exit_code == 0
}

shared_path :: proc(name: string) -> string {
	folder := shared_folder()
	return fmt.tprintf("%s/%s", folder, name) if folder != "" else ""
}

// Not the kernel, as it has init in it, which differs with the key, nor what is made for a debugger.
shared_name :: proc(j: Job) -> string {
	inputs := j.inputs
	return shared_path(string(hex.encode(inputs[:]))) if j.program && len(j.outputs) == 2 else ""
}

// Puts a program and its names where they belong, if somebody has built it. In front is the hash of all that follows, so
// half of one does not count, and in front of each file its length.
shared_take :: proc(j: Job) -> bool {
	path := shared_name(j)
	if path == "" {
		return false
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil || len(data) < size_of(Digest) {
		return false
	}
	rest := data[size_of(Digest):]
	if digest := digest_of(rest); !slice.equal(digest[:], data[:size_of(Digest)]) {
		return false
	}
	for output in j.outputs {
		if len(rest) < size_of(u64le) || u64((^u64le)(raw_data(rest))^) > u64(len(rest) - size_of(u64le)) {
			return false
		}
		length := int((^u64le)(raw_data(rest))^)
		rest = rest[size_of(u64le):]
		write_file(output, rest[:length])
		rest = rest[length:]
	}
	os.change_times(path, time.now(), time.now()) // the oldest go first
	return true
}

shared_give :: proc(j: Job) {
	if path := shared_name(j); path != "" {
		body: [dynamic]u8
		for output in j.outputs {
			data := read_file(output)
			length := transmute([size_of(u64le)]u8)u64le(len(data))
			append(&body, ..length[:])
			append(&body, ..data)
		}
		digest := digest_of(body[:])
		shared_write(path, slice.concatenate([][]u8{digest[:], body[:]}))
	}
}

// All at once, as others may look for it now. If it cannot be written, they build it themselves.
shared_write :: proc(path: string, data: []u8) {
	new := fmt.tprintf("%s.%d.new", path, os.get_pid())
	if os.write_entire_file(new, data) != nil || os.rename(new, path) != nil {
		os.remove(new)
	}
}

// Deletes what nobody has used for the longest time, once there is too much.
shared_trim :: proc() {
	if shared_folder() == "" {
		return
	}
	files, err := os.read_all_directory_by_path(shared_folder(), context.allocator)
	if err != nil {
		return
	}
	slice.sort_by(files, proc(a, b: os.File_Info) -> bool {
		return a.modification_time._nsec > b.modification_time._nsec
	})
	bytes: i64
	for file in files {
		bytes += file.size
		if bytes > SHARED_BYTES_MOST {
			os.remove(file.fullpath)
		}
	}
}

// -- What has passed --

// Whether that has passed with these files, here or in another worktree.
passed_before :: proc(name, digest: string) -> bool {
	there, err := os.read_entire_file(passed_path(name), context.allocator)
	return err == nil && string(there) == digest || shared_folder() != "" && os.exists(passed_shared(name, digest))
}

passed_write :: proc(name, digest: string) {
	write_file(passed_path(name), transmute([]u8)digest)
	if shared_folder() != "" {
		shared_write(passed_shared(name, digest), transmute([]u8)digest)
	}
}

passed_path :: proc(name: string) -> string {
	return fmt.tprintf("%s/%s.passed", CACHE_DIR, name)
}

passed_shared :: proc(name, digest: string) -> string {
	return shared_path(fmt.tprintf("%s-%s.passed", name, digest))
}