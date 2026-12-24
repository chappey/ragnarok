package meta

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/windows"

// Both ship with the compiler
NASM     :: ODIN_ROOT + "bin/nasm/windows/nasm.exe"
LLD_LINK :: ODIN_ROOT + "bin/lld-link.exe"

host_check_build :: proc() {}

// Nobody can write to a program that runs, so while a machine runs, the next `odin run meta` could not put
// its own one there. A program can be renamed, though. What those that have ended left is deleted: the
// number in its name is that of the process.
host_step_aside :: proc() {
	own, err := os.get_executable_path(context.allocator)
	if here, _ := os.get_absolute_path("meta.exe", context.allocator); err == nil && strings.equal_fold(own, here) {
		os.rename("meta.exe", fmt.tprintf("build/meta-%d.exe", os.get_pid()))
	}
	files, _ := os.read_all_directory_by_path("build", context.allocator)
	for file in files {
		number := strings.trim_prefix(strings.trim_prefix(strings.trim_suffix(file.name, ".exe"), "meta-"), "vm-")
		pid, is_number := strconv.parse_uint(number, 10)
		if is_number && len(number) < len(file.name) && !process_runs(u32(pid)) {
			os.remove_all(file.fullpath) // which cannot be if QEMU goes on without us
		}
	}
}

process_runs :: proc(pid: u32) -> bool {
	STILL_ACTIVE :: 259 // https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-getexitcodeprocess
	process := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if process == nil {
		return windows.GetLastError() == windows.ERROR_ACCESS_DENIED // another user's
	}
	defer windows.CloseHandle(process)
	code: u32
	return !windows.GetExitCodeProcess(process, &code) || code == STILL_ACTIVE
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
// Each is "" if it is not there.
host_locate_qemu :: proc() -> (qemu, firmware: string) {
	dir := qemu_folder()
	if path := fmt.tprintf("%s/qemu-system-x86_64.exe", dir); os.exists(path) {
		qemu = path
	}
	if path := fmt.tprintf("%s/share/edk2-x86_64-code.fd", dir); os.exists(path) {
		firmware = path
	}
	return
}

host_find_qemu :: proc() -> (qemu, firmware: string) {
	qemu, firmware = host_locate_qemu()
	if qemu == "" || firmware == "" {
		fail("QEMU or its UEFI firmware is missing from %s (see README.md)", qemu_folder())
	}
	return
}

qemu_folder :: proc() -> string {
	return fmt.tprintf("%s/qemu", os.get_env("ProgramFiles", context.allocator))
}
