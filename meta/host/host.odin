package host

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"

// This computer: its files, programs and disks. What differs between Windows and Linux is in host_windows.odin and
// host_linux.odin.

BUILD_DIR :: "build"
CACHE_DIR :: BUILD_DIR + "/cache"

g_own_path: string // of this program, to start it once more
g_child: os.Process // what `fail` has to end, if anything

fail :: proc(format: string, args: ..any) -> ! {
	if g_child.pid != 0 { // nobody would ever end it
		_ = os.process_kill(g_child)
		_, _ = os.process_wait(g_child)
	}
	os.remove_all(fmt.tprintf("%s/vm-%d", CACHE_DIR, os.get_pid())) // if there is one
	fmt.eprint("Error: ")
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

finish :: proc(p: os.Process) -> bool {
	state, err := os.process_wait(p)
	return err == nil && state.exit_code == 0
}

concat :: proc(parts: ..[]string) -> []string {
	all: [dynamic]string
	for p in parts {
		append(&all, ..p)
	}
	return all[:]
}

// An image of a disk. What is zero is not written, as that is most of it: 100 of 128 MiB, for each machine that starts.
// `passing`: it is gone soon, so the system need not hurry to bring it to the disk.
image_write :: proc(path: string, image: []u8, passing := false) {
	CHUNK :: 64 << 10 // our choice, and what NTFS gives at once
	file, err := os.open(path, {.Write, .Create, .Trunc})
	if err == nil {
		file_thin(file, path, passing)
		err = os.truncate(file, i64(len(image)))
	}
	for at := 0; at < len(image) && err == nil; at += CHUNK {
		chunk := image[at:min(at + CHUNK, len(image))]
		if !mem.check_zero(chunk) {
			_, err = os.write_at(file, chunk, i64(at))
		}
	}
	os.close(file)
	if err != nil {
		fail("cannot write %s: %v", path, err)
	}
}

read_file :: proc(path: string) -> []u8 {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return data
}

write_file :: proc(path: string, data: []u8) {
	if err := os.write_entire_file(path, data); err != nil {
		fail("cannot write %s: %v", path, err)
	}
}

option_split :: proc(arg: string) -> (name, value: string) {
	at := strings.index_byte(arg, '=')
	return arg if at < 0 else arg[:at], "" if at < 0 else arg[at + 1:]
}

// A disk that could be a stick, as host_usb_disks finds it.
Usb_Disk :: struct {
	device, model: string,
	size:          i64, // 0: a reader without a card
	parts:         []string,
	warning:       string, // why it is none to write to, or ""
}

// As the makers of disks count, so that it is what is printed on the stick.
size_text :: proc(bytes: i64) -> string {
	if bytes < 1e9 {
		return fmt.tprintf("%.1f MB", f64(bytes) / 1e6)
	}
	return fmt.tprintf("%.1f GB", f64(bytes) / 1e9)
}
