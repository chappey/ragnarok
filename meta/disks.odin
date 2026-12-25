package meta

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

/*
What a machine has beside what every one has: memory, cores, monitors, and more disks, for `run`, `test --vm` and the top of
a scenario. A disk by a name is made for that machine and is gone with it; one by a path is a file that stays.
*/

Machine_Options :: struct {
	memory:  int, // bytes, or 0 for MEMORY
	cores:   int, // or 0 for CORES
	screens: [][2]int, // sizes in pixels; none for one as QEMU has it
	no_net:  bool,
	gpu:     bool, // its graphics card draws in 3D, on that of this computer
	clock:   string, // UTC when it starts, or "": that of this computer
	disks:   [dynamic]Disk_Options,
	control: int, // the port at which QEMU takes orders, or 0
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
	written: int, // bytes, when a scenario last began something
	warns:   u64, // the bits of Critical Warning that one on NVMe tells of. NVMe Base 2.4, 5.2.13.1.3
}

MEMORY     :: 512 << 20 // of a machine for tests: what works there works on small ones
MEMORY_RUN :: 2 << 30 // our choice, for one that somebody works with: large sites need it (Services 65.4)
CORES      :: 4
DISKS_MOST :: 4 // our choice: there are ports for no more
GUID_DATA  :: [16]u8{0xA2, 0xA0, 0xD0, 0xEB, 0xE5, 0xB9, 0x33, 0x44, 0x87, 0xC0, 0x68, 0xB6, 0xB7, 0x26, 0x99, 0xC7} // what other systems give a volume with files

// Takes an option if it is one of these.
machine_option_read :: proc(m: ^Machine_Options, arg: string) -> bool {
	name, value := option_split(arg)
	ok: bool
	switch name {
	case "--memory":
		m.memory = size_read(value)
		if m.memory < 1 << 20 || m.memory % (1 << 20) != 0 {
			fail("--memory takes whole MiB, as in 256M or 2G")
		}
	case "--cores":
		if m.cores, ok = strconv.parse_int(value, 10); !ok || m.cores < 1 || m.cores > 64 {
			fail("--cores goes from 1 to 64")
		}
	case "--screens":
		m.screens = screens_read(value)
	case "--no-net":
		if value != "" {
			fail("nothing follows --no-net")
		}
		m.no_net = true
	case "--gpu":
		if value != "" {
			fail("nothing follows --gpu")
		}
		m.gpu = true
	case "--clock":
		if _, used := time.iso8601_to_time_utc(strings.concatenate({value, "Z"})); used != len("2026-03-29T00:59:30Z") {
			fail("--clock takes a time in UTC such as 2026-03-29T00:59:30, and not '%s'", value)
		}
		m.clock = value
	case "--disk":
		append(&m.disks, disk_read(value))
		for d in m.disks[:len(m.disks) - 1] {
			if d.name == m.disks[len(m.disks) - 1].name {
				fail("there are two disks with the name %s", d.name)
			}
		}
		if len(m.disks) > DISKS_MOST {
			fail("a machine takes %d more disks", DISKS_MOST)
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
				fail("invalid screen size '%s', expected e.g. 1920x1080", part)
			}
			append(&sizes, [2]int{width, height})
		}
	}
	if len(sizes) < 1 || len(sizes) > SCREENS_MOST {
		fail("--screens takes 1 to %d, or their sizes, such as 1920x1080+1024x768", SCREENS_MOST)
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
		fail("invalid size '%s', expected e.g. 64K, 256M or 2G", text)
	}
	return count << shift
}

disk_read :: proc(text: string) -> Disk_Options {
	words := strings.split(text, ",")
	d := Disk_Options{name = words[0], size = 64 << 20, free = -1}
	if strings.contains_any(d.name, "/\\.") {
		d.path = d.name
		if !os.is_file(d.path) {
			fail("there is no disk %s; a name without a point or a / has one made", d.path)
		}
		d.name = file_stem(d.path)
	}
	for c in transmute([]u8)d.name {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			fail("the name of a disk has letters, digits, - and _, unlike '%s'", d.name)
		}
	}
	if d.name == "" || d.name[0] < 'A' {
		fail("the name of a disk begins with a letter, unlike '%s'", d.name)
	}
	for word in words[1:] {
		name, value := option_split(word)
		if d.path != "" && (name == "size" || name == "volumes" || name == "free" || name == "table") {
			fail("%s is as it is, so it takes no %s", d.path, name)
		}
		switch name {
		case "nvme": d.nvme = true
		case "warns":
			bits, ok := strconv.parse_u64(value)
			if !ok || bits > 0x1F {
				fail("warns= takes a number up to 31, and not '%s'", value)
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
			case:        fail("a table is gpt, mbr or none, and not '%s'", value)
			}
		case "volumes":
			for kind in strings.split(value, "+") {
				switch kind {
				case "ours":  append(&d.volumes, Volume_Kind.Ours)
				case "exfat": append(&d.volumes, Volume_Kind.Exfat)
				case "fat":   append(&d.volumes, Volume_Kind.Fat)
				case:         fail("a volume is ours, exfat or fat, and not '%s'", kind)
				}
			}
		case:
			fail("a disk takes size=, volumes=, table=, free=, rate=, warns= and nvme, and not '%s'", word)
		}
	}
	if len(d.volumes) == 0 {
		append(&d.volumes, Volume_Kind.Ours)
	}
	if d.table != .Gpt && slice.contains(d.volumes[:], Volume_Kind.Ours) {
		fail("a volume that is ours needs a GPT, as only that can say so")
	}
	if d.table == .None && len(d.volumes) > 1 {
		fail("a disk without a table has one volume")
	}
	if d.path == "" && (d.size < 4 << 20 || d.size > 2 << 30 || d.size % (1 << 20) != 0) {
		fail("a disk has 4M to 2G, in whole MiB")
	}
	return d
}

file_stem :: proc(path: string) -> string {
	name := path[strings.last_index_any(path, "/\\") + 1:]
	stem, _, _ := strings.partition(name, ".")
	return stem
}

// Makes the disk of a name, with `nodes` on its first volume. The same names give the same GUIDs, as on a stick that was
// changed by another computer.
disk_make :: proc(d: Disk_Options, path: string, nodes: []Node) {
	img := make([]u8, d.size)
	defer delete(img)
	room := (d.size >> 20) - 2 // without the tables
	parts := make([]Partition, len(d.volumes))
	pointers := make([]^Partition, len(d.volumes))
	name := digest_of(transmute([]u8)d.name)
	for kind, i in d.volumes {
		guid: [16]u8
		copy(guid[:], name[:])
		guid[0] += u8(i) + 1
		parts[i] = {type = GUID_OURS if kind == .Ours else GUID_DATA, label = fmt.tprintf("%s%d", d.name, i + 1), guid = guid, size = room / len(d.volumes) << 20}
		pointers[i] = &parts[i]
	}
	disk: [16]u8
	copy(disk[:], name[:])
	switch d.table {
	case .Gpt:  write_gpt(img, pointers, disk)
	case .Mbr:  write_mbr(img, pointers)
	case .None: parts[0].bytes, parts[0].size = img, len(img)
	}
	for kind, i in d.volumes {
		files := nodes if i == 0 else {}
		if kind == .Fat {
			if parts[i].size < FAT_LEAST {
				fail("a volume with FAT32 has at least 36M, and there are %s for each here", size_text(i64(parts[i].size)))
			}
			fat_volume_make(parts[i], files)
		} else {
			exfat_volume_make(parts[i], files, d.free if kind == .Ours else -1)
		}
	}
	image_write(path, img, passing = true)
}

FAT_LEAST :: 36 << 20 // room for the 65,525 clusters that it needs, of one sector each

// Where the disk of a machine is. One by a path that is not to change is copied.
disk_path :: proc(d: Disk_Options, ephemeral: bool) -> string {
	return d.path if d.path != "" && !ephemeral else fmt.tprintf("%s/%s.img", vm_folder(), d.name)
}

// The part of the command line for all of this.
machine_arguments :: proc(m: Machine_Options, ephemeral: bool) -> []string {
	all: [dynamic]string
	append(&all, "-m", fmt.tprintf("%dM", (m.memory if m.memory != 0 else MEMORY) >> 20), "-smp", fmt.tprint(m.cores if m.cores != 0 else CORES))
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
	if m.control != 0 {
		append(&all, "-qmp", fmt.tprintf("tcp:127.0.0.1:%d,server=on,wait=off", m.control))
	}
	for d in m.disks {
		path := disk_path(d, ephemeral)
		if d.path == "" {
			disk_make(d, path, nil)
		} else if ephemeral {
			if err := os.copy_file(path, d.path); err != nil {
				fail("cannot copy %s: %v", d.path, err)
			}
		} else if host_is_written(path) {
			fail("another machine writes to %s; add --ephemeral", path)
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
	thrown_away := strings.has_prefix(path, vm_folder()) // so nobody has to wait until the disk of this computer has it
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

// -- Orders to QEMU while the machine runs --

CONTROL_LIMIT :: 10 * time.Second // our choice

// Gives one order, whose arguments are JSON, and returns why it did not work, or "".
// https://www.qemu.org/docs/master/interop/qmp-spec.html
control :: proc(port: int, orders: ..[2]string) -> string {
	_, why := control_ask(port, ..orders)
	return why
}

// QEMU has one who gives it orders at a time, and that is us as long as the machine runs.
@(private = "file")
g_control: struct {
	port:   int, // 0: there is no connection
	socket: net.TCP_Socket,
	bytes:  [16 << 10]u8, // what came, and was not looked at yet
	rest:   []u8,
}

// The same, with what QEMU answers to the last one.
control_ask :: proc(port: int, orders: ..[2]string) -> (answer: json.Value, why: string) {
	c := &g_control
	if c.port != port {
		control_end()
		socket, err := net.dial_tcp(net.IP4_Loopback, port)
		if err != nil {
			return nil, "QEMU takes no orders"
		}
		c.port, c.socket = port, socket
		if net.set_option(socket, .Receive_Timeout, CONTROL_LIMIT) != nil {
			control_end()
			return nil, "cannot limit how long to wait"
		}
		control_line() // its greeting
		if _, why = control_give({"qmp_capabilities", "{}"}); why != "" {
			return
		}
	}
	for order in orders {
		if answer, why = control_give(order); why != "" {
			return nil, why
		}
	}
	return
}

@(private = "file")
control_end :: proc() {
	if g_control.port != 0 {
		net.close(g_control.socket)
	}
	g_control.port, g_control.rest = 0, nil
}

@(private = "file")
control_line :: proc() -> (object: json.Object, ok: bool) {
	c := &g_control
	line: [dynamic]u8
	defer delete(line)
	for {
		if len(c.rest) == 0 {
			count, err := net.recv_tcp(c.socket, c.bytes[:])
			if err != nil || count == 0 {
				return
			}
			c.rest = c.bytes[:count]
		}
		end, found := slice.linear_search(c.rest, '\n')
		append(&line, ..c.rest[:end if found else len(c.rest)])
		c.rest = c.rest[end + 1:] if found else nil
		if found {
			value, _ := json.parse(line[:], .JSON, true)
			return value.(json.Object)
		}
	}
}

@(private = "file")
control_give :: proc(order: [2]string) -> (answer: json.Value, why: string) {
	text := fmt.tprintf("{{\"execute\":\"%s\",\"arguments\":%s}}\n", order[0], order[1])
	if _, err := net.send_tcp(g_control.socket, transmute([]u8)text); err != nil {
		control_end()
		return nil, "QEMU takes no orders any more" // machine_fail finds out whether it ended
	}
	for {
		said, ok := control_line()
		if !ok { // what comes later would be taken for the answer to something else
			control_end()
			return nil, "QEMU does not answer"
		}
		if error, bad := said["error"].(json.Object); bad {
			return nil, fmt.tprintf("%s: %v", order[0], error["desc"])
		}
		if value, is_answer := said["return"]; is_answer { // and anything else is only news
			return value, ""
		}
	}
}

// How many bytes the machine has written to a disk that --disk has made, since it is there.
// https://www.qemu.org/docs/master/interop/qemu-qmp-ref.html#command-QMP-block-core.query-blockstats
disk_written :: proc(port: int, d: Disk_Options) -> (bytes: int, why: string) {
	answer: json.Value
	if answer, why = control_ask(port, {"query-blockstats", "{}"}); why != "" {
		return
	}
	for value in answer.(json.Array) or_else nil {
		device := value.(json.Object) or_else nil
		path, _ := device["qdev"].(json.String)
		if path == d.name || strings.contains(path, fmt.tprintf("/%s/", d.name)) {
			stats := device["stats"].(json.Object) or_else nil
			return json_int(stats["wr_bytes"]), ""
		}
	}
	return 0, "there is no such disk now"
}

disk_unplug :: proc(port: int, d: Disk_Options) -> string {
	if why := control(port, {"device_del", fmt.tprintf(`{{"id":"%s"}}`, d.name)}); why != "" {
		return why
	}
	nodes := []string{"slow", "file"}
	for node in nodes[0 if d.rate != 0 else 1:] {
		why := "?"
		for began := time.tick_now(); why != "" && time.tick_since(began) < CONTROL_LIMIT; { // until the device has let go of it
			if why = control(port, {"blockdev-del", fmt.tprintf(`{{"node-name":"%s-%s"}}`, d.name, node)}); why != "" {
				time.sleep(20 * time.Millisecond)
			}
		}
		if why != "" {
			return why
		}
	}
	return ""
}

disk_plug :: proc(port: int, d: Disk_Options, path: string) -> string {
	orders: [dynamic][2]string
	for node in disk_nodes(d, path) {
		append(&orders, [2]string{"blockdev-add", node})
	}
	append(&orders, [2]string{"device_add", disk_device(d)})
	return control(port, ..orders[:])
}