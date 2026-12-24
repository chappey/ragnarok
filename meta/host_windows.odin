package meta

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/windows"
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

// Where a tool is, or "". The installer of LLVM does not add itself to PATH unless asked to.
host_find_tool :: proc(name: string) -> string {
	if os.is_file(name) {
		return name
	}
	dirs := fmt.tprintf("%s;%s/LLVM/bin", os.get_env("PATH", context.allocator), os.get_env("ProgramFiles", context.allocator))
	for dir in strings.split_iterator(&dirs, ";") {
		if path := fmt.tprintf("%s/%s.exe", dir, name); os.is_file(path) {
			return path
		}
	}
	return ""
}

// Whether somebody has a file open to write to it. QEMU only looks after that itself on Linux.
host_is_written :: proc(path: string) -> bool {
	file := windows.CreateFileW(windows.utf8_to_wstring(path), windows.GENERIC_READ, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, 0, nil)
	if file == windows.INVALID_HANDLE_VALUE {
		return windows.GetLastError() == windows.ERROR_SHARING_VIOLATION
	}
	windows.CloseHandle(file)
	return false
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
