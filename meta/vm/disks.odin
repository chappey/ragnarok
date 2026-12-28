package vm

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "../build"
import "../disk"
import "../host"

/*
What a machine has beside what every one has: memory, cores, monitors, and more disks, for `run` and `debug`. A disk by
a name is made for that machine and is gone with it; one by a path is a file that stays.
*/

Machine_Options :: struct {
	memory:  int, // bytes, or 0 for MEMORY_RUN
	cores:   int, // or 0 for CORES
	screens: [][2]int, // sizes in pixels; none for one as QEMU has it
	no_net:  bool,
	gpu:     bool, // its graphics card draws in 3D, on that of this computer
	clock:   string, // UTC when it starts, or "": that of this computer
	disks:   [dynamic]Disk_Options,
}

Volume_Kind :: enum {
	Ours, // exFAT, which Ragnarok may write to
	Exfat, // the same as another computer makes it, so it is only read. Drivers 13.1
	Fat,
}

Table_Kind :: enum {
	Gpt,
	Mbr, // as most sticks and cards have. Drivers 5.7
	None, // one volume is the whole disk
}

Disk_Options :: struct {
	name:    string,
	path:    string, // "" if it is made
	size:    int, // of all of it, in bytes
	volumes: [dynamic]Volume_Kind,
	table:   Table_Kind,
	free:    int, // bytes that are left on each of ours, or -1: nothing is on it
	rate:    int, // bytes in a second, or 0 for as many as go
	nvme:    bool, // or USB, which can be pulled out
	warns:   u64, // the bits of Critical Warning that one on NVMe tells of. NVMe Base 2.4, 5.2.13.1.3
}

MEMORY_RUN :: 2 << 30 // our choice, for one that somebody works with: large sites need it (Services 65.4)
CORES      :: 4
DISKS_MOST :: 4 // our choice: there are ports for no more
GUID_DATA  :: [16]u8{0xA2, 0xA0, 0xD0, 0xEB, 0xE5, 0xB9, 0x33, 0x44, 0x87, 0xC0, 0x68, 0xB6, 0xB7, 0x26, 0x99, 0xC7} // what other systems give a volume with files

// Takes an option if it is one of these.
machine_option_read :: proc(m: ^Machine_Options, arg: string) -> bool {
	name, value := host.option_split(arg)
	ok: bool
	switch name {
	case "--memory":
		m.memory = size_read(value)
		if m.memory < 1 << 20 || m.memory % (1 << 20) != 0 {
			host.fail("--memory takes whole MiB, as in 256M or 2G")
		}
	case "--cores":
		if m.cores, ok = strconv.parse_int(value, 10); !ok || m.cores < 1 || m.cores > 64 {
			host.fail("--cores goes from 1 to 64")
		}
	case "--screens":
		m.screens = screens_read(value)
	case "--no-net":
		if value != "" {
			host.fail("nothing follows --no-net")
		}
		m.no_net = true
	case "--gpu":
		if value != "" {
			host.fail("nothing follows --gpu")
		}
		m.gpu = true
	case "--clock":
		if _, used := time.iso8601_to_time_utc(strings.concatenate({value, "Z"})); used != len("2026-03-29T00:59:30Z") {
			host.fail("--clock takes a time in UTC such as 2026-03-29T00:59:30, and not '%s'", value)
		}
		m.clock = value
	case "--disk":
		append(&m.disks, disk_read(value))
		for d in m.disks[:len(m.disks) - 1] {
			if d.name == m.disks[len(m.disks) - 1].name {
				host.fail("there are two disks with the name %s", d.name)
			}
		}
		if len(m.disks) > DISKS_MOST {
			host.fail("a machine takes %d more disks", DISKS_MOST)
		}
	case:
		return false
	}
	return true
}

// 2, for two of the usual size, or 1920x1080+1024x768.
screens_read :: proc(text: string) -> [][2]int {
	SCREENS_MOST :: 4 // our choice. The system shows two. Drivers 4.9
	sizes: [dynamic][2]int
	if count, ok := strconv.parse_int(text, 10); ok {
		for _ in 0 ..< clamp(count, 0, SCREENS_MOST + 1) {
			append(&sizes, [2]int{1280, 800})
		}
	} else {
		for part in strings.split(text, "+") {
			x, _, y := strings.partition(part, "x")
			width, x_good := strconv.parse_int(x, 10)
			height, y_good := strconv.parse_int(y, 10)
			if !x_good || !y_good || width < 320 || height < 200 || width > 16384 || height > 16384 {
				host.fail("invalid screen size '%s', expected e.g. 1920x1080", part)
			}
			append(&sizes, [2]int{width, height})
		}
	}
	if len(sizes) < 1 || len(sizes) > SCREENS_MOST {
		host.fail("--screens takes 1 to %d, or their sizes, such as 1920x1080+1024x768", SCREENS_MOST)
	}
	return sizes[:]
}

// Bytes, or K, M and G for 1024 of what is below.
size_read :: proc(text: string) -> int {
	digits, shift := text, uint(0)
	if text != "" {
		switch text[len(text) - 1] {
		case 'K': shift = 10
		case 'M': shift = 20
		case 'G': shift = 30
		}
		if shift != 0 {
			digits = text[:len(text) - 1]
		}
	}
	count, ok := strconv.parse_int(digits, 10)
	if !ok || count < 0 || count > 1 << 40 >> shift {
		host.fail("invalid size '%s', expected e.g. 64K, 256M or 2G", text)
	}
	return count << shift
}

disk_read :: proc(text: string) -> Disk_Options {
	words := strings.split(text, ",")
	d := Disk_Options{name = words[0], size = 64 << 20, free = -1}
	if strings.contains_any(d.name, "/\\.") {
		d.path = d.name
		if !os.is_file(d.path) {
			host.fail("there is no disk %s; a name without a point or a / has one made", d.path)
		}
		d.name = file_stem(d.path)
	}
	for c in transmute([]u8)d.name {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			host.fail("the name of a disk has letters, digits, - and _, unlike '%s'", d.name)
		}
	}
	if d.name == "" || d.name[0] < 'A' {
		host.fail("the name of a disk begins with a letter, unlike '%s'", d.name)
	}
	for word in words[1:] {
		name, value := host.option_split(word)
		if d.path != "" && (name == "size" || name == "volumes" || name == "free" || name == "table") {
			host.fail("%s is as it is, so it takes no %s", d.path, name)
		}
		switch name {
		case "nvme": d.nvme = true
		case "warns":
			bits, ok := strconv.parse_u64(value)
			if !ok || bits > 0x1F {
				host.fail("warns= takes a number up to 31, and not '%s'", value)
			}
			d.nvme, d.warns = true, bits
		case "size": d.size = size_read(value)
		case "free": d.free = size_read(value)
		case "rate": d.rate = size_read(value)
		case "table":
			switch value {
			case "gpt":  d.table = .Gpt
			case "mbr":  d.table = .Mbr
			case "none": d.table = .None
			case:        host.fail("a table is gpt, mbr or none, and not '%s'", value)
			}
		case "volumes":
			for kind in strings.split(value, "+") {
				switch kind {
				case "ours":  append(&d.volumes, Volume_Kind.Ours)
				case "exfat": append(&d.volumes, Volume_Kind.Exfat)
				case "fat":   append(&d.volumes, Volume_Kind.Fat)
				case:         host.fail("a volume is ours, exfat or fat, and not '%s'", kind)
				}
			}
		case:
			host.fail("a disk takes size=, volumes=, table=, free=, rate=, warns= and nvme, and not '%s'", word)
		}
	}
	if len(d.volumes) == 0 {
		append(&d.volumes, Volume_Kind.Ours)
	}
	if d.table != .Gpt && slice.contains(d.volumes[:], Volume_Kind.Ours) {
		host.fail("a volume that is ours needs a GPT, as only that can say so")
	}
	if d.table == .None && len(d.volumes) > 1 {
		host.fail("a disk without a table has one volume")
	}
	if d.path == "" && (d.size < 4 << 20 || d.size > 2 << 30 || d.size % (1 << 20) != 0) {
		host.fail("a disk has 4M to 2G, in whole MiB")
	}
	return d
}

file_stem :: proc(path: string) -> string {
	name := path[strings.last_index_any(path, "/\\") + 1:]
	stem, _, _ := strings.partition(name, ".")
	return stem
}

// Makes the disk of a name, with empty volumes. The same names give the same GUIDs, as on a stick that was changed by
// another computer.
disk_make :: proc(d: Disk_Options, path: string) {
	img := make([]u8, d.size)
	defer delete(img)
	room := (d.size >> 20) - 2 // without the tables
	parts := make([]disk.Partition, len(d.volumes))
	pointers := make([]^disk.Partition, len(d.volumes))
	name := build.digest_of(transmute([]u8)d.name)
	for kind, i in d.volumes {
		guid: [16]u8
		copy(guid[:], name[:])
		guid[0] += u8(i) + 1
		parts[i] = {type = disk.GUID_OURS if kind == .Ours else GUID_DATA, label = fmt.tprintf("%s%d", d.name, i + 1), guid = guid, size = room / len(d.volumes) << 20}
		pointers[i] = &parts[i]
	}
	guid: [16]u8
	copy(guid[:], name[:])
	switch d.table {
	case .Gpt:  disk.write_gpt(img, pointers, guid)
	case .Mbr:  disk.write_mbr(img, pointers)
	case .None: parts[0].bytes, parts[0].size = img, len(img)
	}
	for kind, i in d.volumes {
		if kind == .Fat {
			if parts[i].size < FAT_LEAST {
				host.fail("a volume with FAT32 has at least 36M, and there are %s for each here", host.size_text(i64(parts[i].size)))
			}
			disk.fat_volume_make(parts[i], nil)
		} else {
			disk.exfat_volume_make(parts[i], nil, d.free if kind == .Ours else -1)
		}
	}
	host.image_write(path, img, passing = true)
}

FAT_LEAST :: 36 << 20 // room for the 65,525 clusters that it needs, of one sector each

// Where the disk of a machine is. One by a path that is not to change is copied.
disk_path :: proc(d: Disk_Options, ephemeral: bool) -> string {
	return d.path if d.path != "" && !ephemeral else fmt.tprintf("%s/%s.img", folder(), d.name)
}

// The part of the command line for all of this.
machine_arguments :: proc(m: Machine_Options, ephemeral: bool) -> []string {
	all: [dynamic]string
	append(&all, "-m", fmt.tprintf("%dM", (m.memory if m.memory != 0 else MEMORY_RUN) >> 20), "-smp", fmt.tprint(m.cores if m.cores != 0 else CORES))
	if m.clock != "" {
		append(&all, "-rtc", fmt.tprintf("base=%s", m.clock))
	}
	card := "virtio-vga-gl" if m.gpu else "virtio-vga"
	if len(m.screens) == 0 {
		append(&all, "-device", fmt.tprintf("%s,disable-legacy=on,iommu_platform=on", card))
	} else {
		outputs: [dynamic]string
		for size, i in m.screens {
			append(&outputs, fmt.tprintf(`{{"name":"screen%d","xres":%d,"yres":%d}}`, i + 1, size.x, size.y))
		}
		append(&all, "-device", fmt.tprintf(`{{"driver":"%s","disable-legacy":"on","iommu_platform":true,"max_outputs":%d,"outputs":[%s]}}`, card, len(outputs), strings.join(outputs[:], ",")))
	}
	for d in m.disks {
		path := disk_path(d, ephemeral)
		if d.path == "" {
			disk_make(d, path)
		} else if ephemeral {
			if err := os.copy_file(path, d.path); err != nil {
				host.fail("cannot copy %s: %v", d.path, err)
			}
		} else if host.is_written(path) {
			host.fail("another machine writes to %s; add --ephemeral", path)
		}
		if d.rate != 0 {
			append(&all, "-object", fmt.tprintf(`{{"qom-type":"throttle-group","id":"%s-rate","limits":{{"bps-total":%d}}}}`, d.name, d.rate))
		}
		for node in disk_nodes(d, path) {
			append(&all, "-blockdev", node)
		}
		append(&all, "-device", disk_device(d))
	}
	return all[:]
}

// The parts that QEMU puts together, the last one for the device. They have the same form on its command line and as an order.
// https://www.qemu.org/docs/master/interop/qemu-qmp-ref.html#block-devices
disk_nodes :: proc(d: Disk_Options, path: string) -> []string {
	nodes: [dynamic]string
	thrown_away := strings.has_prefix(path, folder()) // so nobody has to wait until the disk of this computer has it
	append(&nodes, fmt.tprintf(`{{"driver":"raw","node-name":"%s-file","cache":{{"no-flush":%v}},"file":{{"driver":"file","filename":%s}}}}`, d.name, thrown_away, json_text(path)))
	if d.rate != 0 {
		append(&nodes, fmt.tprintf(`{{"driver":"throttle","node-name":"%s-slow","throttle-group":"%s-rate","file":"%s-file"}}`, d.name, d.name, d.name))
	}
	return nodes[:]
}

disk_device :: proc(d: Disk_Options) -> string {
	drive := fmt.tprintf("%s-%s", d.name, "slow" if d.rate != 0 else "file")
	if d.nvme {
		return fmt.tprintf(`{{"driver":"nvme","id":"%s","serial":"%s","drive":"%s","smart_critical_warning":%d}}`, d.name, d.name, drive, d.warns)
	}
	return fmt.tprintf(`{{"driver":"usb-storage","bus":"xhci.0","id":"%s","serial":"%s","drive":"%s"}}`, d.name, d.name, drive)
}

json_text :: proc(text: string) -> string {
	data, err := json.marshal(text)
	if err != nil {
		host.fail("cannot write '%s' as JSON", text)
	}
	return string(data)
}
