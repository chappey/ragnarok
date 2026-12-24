package meta

import "core:fmt"
import "core:os"
import "core:strings"

// Looks whether this computer has what the commands need, and says what is missing and what for.

doctor :: proc() {
	is_good := true
	line :: proc(good: bool, name, about: string) {
		fmt.printfln("%s %-16s %s", "  ok     " if good else "  MISSING", name, about)
	}
	extra :: proc(good: bool, name, about, purpose: string) {
		fmt.printfln("%s %-16s %s", "  ok     " if good else "  -      ", name, about if good else purpose)
	}

	fmt.println("To build:")
	version := first_line({"odin", "version"})
	line(version != "", "Odin", version)
	is_good &&= version != ""
	for tool in ([]string{NASM, LLD_LINK}) {
		path := host_find_tool(tool)
		about := fmt.tprintf("%s, %s", first_line({path, "--version"}), path) if path != "" else tool
		line(path != "", "NASM" if tool == NASM else "lld-link", about)
		is_good &&= path != ""
	}
	count := os.get_processor_core_count()
	o, _ := build_options_take(nil)
	fmt.printfln("           %-16s %d, for %d jobs at once", "Processors", count, o.jobs)

	fmt.println("To run it:")
	qemu, firmware := host_locate_qemu()
	line(qemu != "", "QEMU", fmt.tprintf("%s, %s", first_line({qemu, "--version"}), qemu) if qemu != "" else "see README.md")
	line(firmware != "", "UEFI firmware", firmware if firmware != "" else "see README.md")
	is_good &&= qemu != "" && firmware != ""

	fmt.println("To look into it:")
	for tool in ([]string{"llvm-objdump", "llvm-symbolizer"}) {
		path := host_find_tool(tool)
		extra(path != "", tool, path, "not there; 'asm' needs it" if tool == "llvm-objdump" else "not there; 'addr' only knows procedures then")
	}

	fmt.println("For a real machine:")
	extra(os.exists(FIRMWARE_FILE), "Wireless card", FIRMWARE_FILE, fmt.tprintf("no %s, so no wireless there (docs/drivers.md, 18)", FIRMWARE_FILE))
	extra(os.exists(PUPPET_FILE), "Its key", PUPPET_FILE, fmt.tprintf("no %s; 'usb' and 'pair' make it", PUPPET_FILE))
	if os.exists(KEY_FILE) {
		key := key_read(KEY_FILE)
		extra(!key_is_used_up(&key), "Signing key", fmt.tprintf("%s, %d signatures used", KEY_FILE, u32(key.leaf)), "all signatures are used up")
	} else {
		extra(false, "Signing key", "", fmt.tprintf("no %s; 'usb' and 'keygen' make it", KEY_FILE))
	}

	fmt.println("Here:")
	files, bytes := folder_measure("build")
	fmt.printfln("           %-16s %d files, %.1f MiB", "build/", files, f64(bytes) / (1 << 20))
	state, _, stderr, err := os.process_exec({command = concat({"odin", "check", "meta", "-target:linux_amd64"}, META_FLAGS)}, context.allocator)
	compiles := err == nil && state.exit_code == 0
	line(compiles, "meta on Linux", "compiles" if compiles else string(stderr))
	is_good &&= compiles
	if !is_good {
		fail("something is missing")
	}
}

// The first line that a command says, or "".
first_line :: proc(command: []string) -> string {
	state, out, _, err := os.process_exec({command = command}, context.allocator)
	if err != nil || state.exit_code != 0 {
		return ""
	}
	text := string(out)
	line, _ := strings.split_lines_iterator(&text)
	return line
}

folder_measure :: proc(folder: string) -> (count: int, bytes: i64) {
	files, _ := os.read_all_directory_by_path(folder, context.allocator)
	for file in files {
		if file.type == .Directory {
			more, more_bytes := folder_measure(file.fullpath)
			count += more
			bytes += more_bytes
		} else {
			count += 1
			bytes += file.size
		}
	}
	return
}
