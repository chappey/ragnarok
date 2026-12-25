package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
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
host_step_aside :: proc() -> string {
	own, _ := os.get_executable_path(context.allocator)
	return own
}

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

// Locks a file until this process ends. False if somebody has it.
host_hold :: proc(path: string) -> bool {
	file, err := linux.open(strings.clone_to_cstring(path), {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if err != .NONE {
		return false
	}
	if linux.flock(file, {.EX, .NB}) != .NONE {
		linux.close(file)
		return false
	}
	return true
}

// How much memory a program can still ask for. proc_meminfo(5)
host_memory_free :: proc() -> i64 {
	data, _ := os.read_entire_file("/proc/meminfo", context.allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if strings.has_prefix(line, "MemAvailable:") {
			kib, _ := strconv.parse_i64(strings.fields(line)[1], 10)
			return kib << 10
		}
	}
	return max(i64)
}

// A file takes no room for what nobody writes as it is.
host_file_thin :: proc(file: ^os.File, path: string, passing: bool) {}

// How long the processor worked for a process, all threads together. 0 if it is gone. proc_pid_stat(5), utime and stime
host_process_seconds :: proc(pid: int) -> f64 {
	data, _ := os.read_entire_file(fmt.tprintf("/proc/%d/stat", pid), context.allocator)
	text := string(data)
	words := strings.fields(text[strings.last_index_byte(text, ')') + 1:]) // the third one is the first behind the name
	if len(words) < 13 {
		return 0
	}
	user, _ := strconv.parse_i64(words[11], 10)
	kernel, _ := strconv.parse_i64(words[12], 10)
	return f64(user + kernel) / 100 // as USER_HZ is everywhere on x86-64
}

// Nothing that os offers there ties a process to this one, so a machine goes on if `meta` is killed.
host_tie :: proc(process: os.Process) {}

HOST_USB_WRITE :: `  sudo dd if=build/usb.img of=/dev/<device> bs=4M conv=fsync status=progress
  <device> is the whole disk, such as sdb and not sdb1, and none of its partitions may be mounted: umount them first`

// The disks that are on USB, or that say that they can be taken out. A stick may say that it cannot, and a disk for
// backups is on USB too. The files there: Linux, block/genhd.c, disk_attrs
host_usb_disks :: proc() -> []Usb_Disk {
	SYS :: "/sys/block"
	devices, err := os.read_all_directory_by_path(SYS, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", SYS, err)
	}
	mounts_data, _ := os.read_entire_file("/proc/self/mounts", context.allocator)
	mounts := string(mounts_data)
	disks: [dynamic]Usb_Disk
	next: for device in devices {
		for other in ([]string{"sr", "fd", "loop", "zram", "ram", "nbd"}) { // drives for discs and floppies, and what is no disk
			if strings.has_prefix(device.name, other) {
				continue next
			}
		}
		folder := fmt.tprintf("%s/%s", SYS, device.name)
		link, _ := os.read_link(folder, context.allocator) // the path of the device, through all that it hangs on
		if !strings.contains(link, "/usb") && sys_text(folder, "removable") != "1" {
			continue
		}
		disk := Usb_Disk{
			device = fmt.tprintf("/dev/%s", device.name),
			model = strings.trim_space(fmt.tprintf("%s %s", sys_text(folder, "device/vendor"), sys_text(folder, "device/model"))),
			size = sys_size(folder),
		}
		parts: [dynamic]string
		inside, _ := os.read_all_directory_by_path(folder, context.allocator)
		slice.sort_by(inside, proc(a, b: os.File_Info) -> bool {return len(a.name) < len(b.name) || len(a.name) == len(b.name) && a.name < b.name})
		for part in inside {
			path := fmt.tprintf("%s/%s", folder, part.name)
			if !os.exists(fmt.tprintf("%s/partition", path)) {
				continue
			}
			at := mounted_at(mounts, fmt.tprintf("/dev/%s", part.name))
			append(&parts, fmt.tprintf("%s %s%s", part.name, size_text(sys_size(path)), fmt.tprintf(" at %s", at) if at != "" else ""))
			if at == "/" || at == "/boot" || at == "/boot/efi" {
				disk.warning = "Linux runs from it"
			}
		}
		disk.parts = parts[:]
		append(&disks, disk)
	}
	slice.sort_by(disks[:], proc(a, b: Usb_Disk) -> bool {return a.device < b.device})
	return disks[:]
}

// What a file there says, or "".
sys_text :: proc(folder, name: string) -> string {
	data, err := os.read_entire_file(fmt.tprintf("%s/%s", folder, name), context.allocator)
	return strings.trim_space(string(data)) if err == nil else ""
}

// `size` counts 512 bytes, whatever the sectors of the disk have.
sys_size :: proc(folder: string) -> i64 {
	sectors, _ := strconv.parse_i64(sys_text(folder, "size"), 10)
	return sectors * 512
}

// Where a device is mounted first, or "".
mounted_at :: proc(mounts, device: string) -> string {
	mounts := mounts
	for line in strings.split_lines_iterator(&mounts) {
		words := strings.fields(line)
		if len(words) > 1 && words[0] == device {
			return words[1]
		}
	}
	return ""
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
