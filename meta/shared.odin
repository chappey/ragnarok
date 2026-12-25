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
		state, out, _, err := os.process_exec({command = {"git", "rev-parse", "--git-common-dir"}}, context.allocator)
		if err == nil && state.exit_code == 0 {
			folder = fmt.tprintf("%s/ragnarok-built", strings.trim_space(string(out)))
			if os.make_directory_all(folder) != nil && !os.is_dir(folder) {
				folder = ""
			}
		}
	}
	return folder
}

shared_path :: proc(name: string) -> string {
	folder := shared_folder()
	return fmt.tprintf("%s/%s", folder, name) if folder != "" else ""
}

// Only what is one file, as nearly all programs are. The kernel has more, and init in it, which differs with the key.
shared_name :: proc(j: Job) -> string {
	inputs := j.inputs
	return shared_path(string(hex.encode(inputs[:]))) if j.program && len(j.outputs) == 1 else ""
}

// Puts the program where it belongs, if somebody has built it. In front of it is its hash, so half of one does not count.
shared_take :: proc(j: Job) -> bool {
	path := shared_name(j)
	if path == "" {
		return false
	}
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil || len(data) < size_of(Digest) {
		return false
	}
	image := data[size_of(Digest):]
	if digest := digest_of(image); !slice.equal(digest[:], data[:size_of(Digest)]) {
		return false
	}
	write_file(j.outputs[0], image)
	os.change_times(path, time.now(), time.now()) // the oldest go first
	return true
}

shared_give :: proc(j: Job) {
	if path := shared_name(j); path != "" {
		image := read_file(j.outputs[0])
		digest := digest_of(image)
		shared_write(path, slice.concatenate([][]u8{digest[:], image}))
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
	return fmt.tprintf("build/%s.passed", name)
}

passed_shared :: proc(name, digest: string) -> string {
	return shared_path(fmt.tprintf("%s-%s.passed", name, digest))
}