package meta

import "core:encoding/json"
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
// number in its name is that of the process. Returns where this program is from now on.
host_step_aside :: proc() -> string {
	own, err := os.get_executable_path(context.allocator)
	if here, _ := os.get_absolute_path("meta.exe", context.allocator); err == nil && strings.equal_fold(own, here) {
		aside := fmt.tprintf("%s/meta-%d.exe", CACHE_DIR, os.get_pid())
		if os.rename("meta.exe", aside) == nil {
			own = aside
		}
	}
	files, _ := os.read_all_directory_by_path(CACHE_DIR, context.allocator)
	for file in files {
		number := strings.trim_prefix(strings.trim_prefix(strings.trim_suffix(file.name, ".exe"), "meta-"), "vm-")
		pid, is_number := strconv.parse_uint(number, 10)
		if is_number && len(number) < len(file.name) && !process_runs(u32(pid)) {
			os.remove_all(file.fullpath) // which cannot be if QEMU goes on without us
		}
	}
	return own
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

// Windows itself has nothing that writes an image to a disk.
HOST_USB_WRITE :: `  With Rufus (https://rufus.ie): choose the disk by its letter and size, SELECT the image, START, and then
  "Write in DD Image mode"`

// The disks on USB, by the cmdlets of Windows, which need no administrator to look.
// https://learn.microsoft.com/en-us/powershell/module/storage/get-disk
host_usb_disks :: proc() -> []Usb_Disk {
	SCRIPT :: `$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$disks = @(Get-Disk | Where-Object BusType -eq 'USB' | Sort-Object Number | ForEach-Object {
	$parts = @(Get-Partition -DiskNumber $_.Number -ErrorAction SilentlyContinue | ForEach-Object {
		$volume = $_ | Get-Volume -ErrorAction SilentlyContinue
		[pscustomobject]@{ letter = "$($_.DriveLetter)".Trim([char]0); label = "$($volume.FileSystemLabel)"; system = "$($volume.FileSystem)"; size = [int64]$_.Size }
	})
	[pscustomobject]@{ number = [int]$_.Number; model = "$($_.FriendlyName)".Trim(); size = [int64]$_.Size; runs = [bool]($_.IsBoot -or $_.IsSystem); parts = $parts }
})
ConvertTo-Json -InputObject $disks -Depth 4 -Compress`
	Found :: struct {
		number: int,
		model:  string,
		size:   i64,
		runs:   bool, // Windows starts from it
		parts:  []struct {
			letter, label, system: string,
			size:                  i64,
		},
	}
	// By its whole path, as a folder on PATH may have another of that name
	shell := fmt.tprintf("%s/System32/WindowsPowerShell/v1.0/powershell.exe", os.get_env("SystemRoot", context.allocator))
	state, out, said, err := os.process_exec({command = {shell, "-NoProfile", "-NonInteractive", "-Command", SCRIPT}}, context.allocator)
	if err != nil || state.exit_code != 0 {
		fail("Windows does not say which disks there are: %v %s", err, string(said))
	}
	found: []Found
	if json_err := json.unmarshal(out, &found); json_err != nil {
		fail("Windows does not say which disks there are: %s", string(out))
	}
	disks := make([]Usb_Disk, len(found))
	for f, i in found {
		parts := make([]string, len(f.parts))
		for part, n in f.parts {
			words: [dynamic]string
			if part.letter != "" {
				append(&words, fmt.tprintf("%s:", part.letter))
			}
			if part.label != "" {
				append(&words, fmt.tprintf("\"%s\"", part.label))
			}
			append(&words, part.system if part.system != "" else "unknown", size_text(part.size))
			parts[n] = strings.join(words[:], " ")
		}
		disks[i] = {
			device = fmt.tprintf("Disk %d", f.number), model = f.model, size = f.size, parts = parts,
			warning = "Windows runs from it" if f.runs else "",
		}
	}
	return disks
}

// Opens a file that nobody else can open until this process ends. False if somebody has it.
host_hold :: proc(path: string) -> bool {
	return windows.CreateFileW(windows.utf8_to_wstring(path), windows.GENERIC_READ, 0, nil, windows.OPEN_ALWAYS, 0, nil) != windows.INVALID_HANDLE_VALUE
}

// How much memory a program can still ask for.
host_memory_free :: proc() -> i64 {
	status := windows.MEMORYSTATUSEX{dwLength = size_of(windows.MEMORYSTATUSEX)}
	return i64(status.ullAvailPageFile) if windows.GlobalMemoryStatusEx(&status) else max(i64)
}

// Has a file, which is empty yet, take no room for what nobody writes. Neither has to work.
host_file_thin :: proc(file: ^os.File, path: string, passing: bool) {
	FSCTL_SET_SPARSE :: 0x900C4
	count: u32
	windows.DeviceIoControl(windows.HANDLE(os.fd(file)), FSCTL_SET_SPARSE, nil, 0, nil, 0, &count, nil)
	if passing {
		windows.SetFileAttributesW(windows.utf8_to_wstring(path), windows.FILE_ATTRIBUTE_TEMPORARY)
	}
}

// How long the processor worked for a process, all threads together. 0 if it is gone.
host_process_seconds :: proc(pid: int) -> f64 {
	process := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, u32(pid))
	if process == nil {
		return 0
	}
	defer windows.CloseHandle(process)
	created, ended, kernel, user: windows.FILETIME
	if !windows.GetProcessTimes(process, &created, &ended, &kernel, &user) {
		return 0
	}
	return f64(transmute(u64)kernel + transmute(u64)user) / 1e7 // of 100 ns
}

foreign import kernel32 "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32 {
	CreateJobObjectW :: proc(attributes: rawptr, name: windows.LPCWSTR) -> windows.HANDLE ---
	SetInformationJobObject :: proc(job: windows.HANDLE, class: i32, information: rawptr, bytes: u32) -> windows.BOOL ---
	AssignProcessToJobObject :: proc(job, process: windows.HANDLE) -> windows.BOOL ---
}

// https://learn.microsoft.com/en-us/windows/win32/api/winnt/ns-winnt-jobobject_extended_limit_information
Job_Limits :: struct {
	process_time, job_time: i64,
	flags:                  u32,
	least, most:            uintptr, // of the working set
	processes:              u32,
	affinity:               uintptr,
	priority, scheduling:   u32,
	io:                     [6]u64,
	memory:                 [4]uintptr,
}
#assert(size_of(Job_Limits) == 144)

// Has a process end when this one does, also if this one is killed. If that cannot be, all goes on without it.
host_tie :: proc(process: os.Process) {
	EXTENDED_LIMITS :: 9
	KILL_ON_JOB_CLOSE :: 0x2000
	@(static) job: windows.HANDLE // open until this process ends
	if job == nil {
		job = CreateJobObjectW(nil, nil)
		limits := Job_Limits{flags = KILL_ON_JOB_CLOSE}
		SetInformationJobObject(job, EXTENDED_LIMITS, &limits, size_of(limits))
	}
	AssignProcessToJobObject(job, windows.HANDLE(process.handle))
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
