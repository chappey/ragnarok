package meta

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/linux"

// Not tried on a Linux machine yet: it compiles, and says what is missing.

// The compiler does not ship these here; the distribution does
NASM     :: "nasm"
LLD_LINK :: "lld-link"

FIRMWARE :: []string{
	"/usr/share/edk2/ovmf/OVMF_CODE.fd",     // Fedora
	"/usr/share/OVMF/OVMF_CODE_4M.fd",       // Debian and Ubuntu
	"/usr/share/edk2/x64/OVMF_CODE.4m.fd",   // Arch
}

// There a program that runs can be replaced.
host_step_aside :: proc() {}

// QEMU has locks on the disks that it writes to.
host_is_written :: proc(path: string) -> bool {
	file, err := linux.open(strings.clone_to_cstring(path), {.RDWR})
	if err != .NONE {
		return false
	}
	defer linux.close(file)
	lock := linux.FLock{type = .WRLCK} // on all of it
	return linux.fcntl_getlk(file, linux.F_GETLK, &lock) == .NONE && lock.type != .UNLCK
}

host_check_build :: proc() {
	for tool in ([]string{"odin", NASM, LLD_LINK}) {
		if find_on_path(tool) == "" {
			fail("'%s' is not on PATH", tool)
		}
	}
}

// Each is "" if it is not there.
host_locate_qemu :: proc() -> (qemu, firmware: string) {
	qemu = find_on_path("qemu-system-x86_64")
	for path in FIRMWARE {
		if os.exists(path) {
			return qemu, path
		}
	}
	return
}

host_find_qemu :: proc() -> (qemu, firmware: string) {
	qemu, firmware = host_locate_qemu()
	if qemu == "" {
		fail("qemu-system-x86_64 is not on PATH")
	}
	if firmware == "" {
		fail("no UEFI firmware found; install your distribution's OVMF package")
	}
	return
}

// Where a tool is, or "".
host_find_tool :: proc(name: string) -> string {
	return find_on_path(name)
}

find_on_path :: proc(name: string) -> string {
	dirs := os.get_env("PATH", context.allocator)
	for dir in strings.split_iterator(&dirs, ":") {
		if path := fmt.tprintf("%s/%s", dir, name); os.is_file(path) {
			return path
		}
	}
	return ""
}
