package meta

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

// Both ship with the compiler
NASM     :: ODIN_ROOT + "bin/nasm/windows/nasm.exe"
LLD_LINK :: ODIN_ROOT + "bin/lld-link.exe"

host_check_build :: proc() {}

// Nobody can write to a program that runs, so while a machine runs, the next `odin run meta` could not put
// its own one there. A program can be renamed, though. What those that have ended left is deleted.
// What is still in use cannot be, once a minute has gone by in which it was opened.
host_step_aside :: proc() {
	own, err := os.get_executable_path(context.allocator)
	if here, _ := os.get_absolute_path("meta.exe", context.allocator); err == nil && strings.equal_fold(own, here) {
		os.rename("meta.exe", fmt.tprintf("build/meta-%d.exe", os.get_pid()))
	}
	files, _ := os.read_all_directory_by_path("build", context.allocator)
	for file in files {
		ours := strings.has_prefix(file.name, "meta-") || strings.has_prefix(file.name, "vm-")
		if ours && time.since(file.modification_time) > time.Minute {
			os.remove_all(file.fullpath)
		}
	}
}

// The QEMU installer does not add itself to PATH.
host_find_qemu :: proc() -> (qemu, firmware: string) {
	dir := fmt.tprintf("%s/qemu", os.get_env("ProgramFiles", context.allocator))
	qemu = fmt.tprintf("%s/qemu-system-x86_64.exe", dir)
	firmware = fmt.tprintf("%s/share/edk2-x86_64-code.fd", dir)
	if !os.exists(qemu) || !os.exists(firmware) {
		fail("QEMU or its UEFI firmware is missing from %s (see README.md)", dir)
	}
	return
}
