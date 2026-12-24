package meta

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"

// An image for a USB stick, with both volumes on one disk. What is secret goes to the volume for files: the key that
// lets this computer drive the machine over the network, and how to get into a wireless network.
// Services 71

USB_IMAGE   :: "build/usb.img"
PUPPET_NAME :: "puppet.key" // kept by `meta -- clean`
PUPPET_FILE :: "build/" + PUPPET_NAME
PUPPET_BYTES :: 32
FIRMWARE_FOLDER :: "build/firmware"
FIRMWARE_FILE :: FIRMWARE_FOLDER + "/iwlwifi-8265-36.ucode"

usb_image_make :: proc(args: []string) {
	ssid, pass, pass_file, firmware: string
	bare := false
	build, rest := build_options_take(args)
	if len(rest) > 0 && rest[0] == "--list" {
		if len(args) > 1 {
			fail("--list goes alone")
		}
		usb_list()
		return
	}
	for arg in rest {
		name, value := option_split(arg)
		switch name {
		case "--wifi-ssid": ssid = value
		case "--wifi-pass":
			pass = value
			fmt.eprintln("Warning: a passphrase in a command stays in the history of the shell. --wifi-pass-file=<path> takes it from a file, or with - from the input")
		case "--wifi-pass-file": pass_file = value
		case "--no-puppet-key":  bare = true
		case "--firmware":  firmware = value
		case:               fail("unknown option '%s'\n%s", name, USAGE)
		}
	}
	if pass != "" && pass_file != "" {
		fail("--wifi-pass and --wifi-pass-file do not go together")
	}
	if pass_file == "-" {
		pass = line_ask("Passphrase: ")
	} else if pass_file != "" {
		pass = strings.trim_right(string(read_file(pass_file)), "\r\n")
	}
	if (pass != "" || pass_file != "") && ssid == "" {
		fail("a passphrase needs --wifi-ssid")
	}
	if pass_file != "" && pass == "" {
		fail("there is no passphrase in %s", pass_file)
	}

	drivers := firmware_tree(firmware)

	hidden: [dynamic]Node
	files: [dynamic]Node
	append(&files, ..samples_tree())
	if !bare {
		append(&hidden, Node{name = PUPPET_NAME, data = puppet_key(make = true)})
		append(&files, Node{name = ".ragnarok", children = hidden[:]})
	}
	if ssid != "" {
		append(&files, Node{name = "wifi.ini", data = wifi_settings(ssid, pass)})
	}

	if !os.exists(KEY_FILE) { // or `deploy` could never replace what is on the stick
		key_make()
	}
	key := key_open(KEY_FILE)
	build_targets(build)
	img := make([]u8, USB_SIZE)
	system: Partition = {type = GUID_ESP, label = LABEL, guid = guid_random(), size = IMAGE_SIZE}
	own: Partition = {type = GUID_OURS, label = "FILES", guid = guid_random()}
	write_gpt(img, {&system, &own}, guid_random())
	fat_volume_make(system, system_sign(system_files(drivers, build), &key, KEY_FILE))
	exfat_volume_make(own, files[:])
	write_file(USB_IMAGE + ".new", img) // as with SYSTEM_IMAGE
	if err := os.rename(USB_IMAGE + ".new", USB_IMAGE); err != nil {
		fail("cannot replace %s, perhaps because something has it open: %v", USB_IMAGE, err)
	}

	fmt.printfln("Made %s. Write it to a stick as it is, which deletes ALL that is on the stick. 'usb --list' shows which there are", USB_IMAGE)
	if drivers == nil {
		fmt.println("There is no firmware for a wireless card in it")
	}
	if bare {
		fmt.println("It has no key, so no other computer can drive it until its user turns that on in the settings")
	} else {
		fmt.println("The key that lets this computer drive it is in it, readable for whoever has the stick")
	}
	if ssid != "" {
		fmt.println("The passphrase of the network is in it, readable for whoever has the stick")
	}
}

// A disk that could be a stick, as host_usb_disks finds it.
Usb_Disk :: struct {
	device, model: string,
	size:          i64, // 0: a reader without a card
	parts:         []string,
	warning:       string, // why it is none to write to, or ""
}

// Shows the disks on USB, and how one is written. It only looks: which disk is to lose all that it has is for a person
// to say, so nothing here writes to any. Services 71.7
usb_list :: proc() {
	disks := host_usb_disks()
	if len(disks) == 0 {
		fmt.println("There is no disk on USB. Plug the stick in, and wait a moment")
		return
	}
	device_width, model_width := len("Device"), len("Model")
	for d in disks {
		device_width = max(device_width, strings.rune_count(d.device))
		model_width = max(model_width, strings.rune_count(d.model))
	}
	row :: proc(device, model, size, parts: string, device_width, model_width: int) {
		pad :: proc(text: string, width: int) -> string {
			return strings.concatenate({text, strings.repeat(" ", max(width - strings.rune_count(text), 0))})
		}
		fmt.printfln("%s  %s  %s%s  %s", pad(device, device_width), pad(model, model_width), strings.repeat(" ", max(10 - len(size), 0)), size, parts)
	}
	row("Device", "Model", "Size", "Partitions", device_width, model_width)
	for d in disks {
		parts := strings.join(d.parts, ", ") if len(d.parts) > 0 else "none"
		if d.warning != "" {
			parts = fmt.tprintf("%s. DO NOT WRITE TO IT: %s", parts, d.warning)
		}
		row(d.device, d.model, size_text(d.size) if d.size > 0 else "no medium", parts, device_width, model_width)
	}
	fmt.println("\nNothing was changed. A disk for backups can be on USB too, so compare the model and the size with the stick in your hand")
	fmt.printfln("Writing %s deletes ALL that is on the disk:", USB_IMAGE)
	fmt.println(HOST_USB_WRITE)
}

// As the makers of disks count, so that it is what is printed on the stick.
size_text :: proc(bytes: i64) -> string {
	if bytes < 1e9 {
		return fmt.tprintf("%.1f MB", f64(bytes) / 1e6)
	}
	return fmt.tprintf("%.1f GB", f64(bytes) / 1e9)
}

// What a wireless card needs, from a file that never is a part of this repository. Nil if there is none.
firmware_tree :: proc(path := "") -> []Node {
	from := path if path != "" else FIRMWARE_FILE
	if path == "" && !os.exists(from) {
		return nil
	}
	return slice.clone([]Node{{name = "IWL8265.UCODE", data = read_file(from)}})
}

// The secret that a machine and this computer share.
puppet_key :: proc(make := false, path := PUPPET_FILE) -> []u8 {
	if make && !os.exists(path) {
		key: [PUPPET_BYTES]u8
		crypto.rand_bytes(key[:])
		f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
		if err != nil {
			fail("cannot make %s: %v", path, err)
		}
		n, write_err := os.write(f, key[:])
		os.close(f)
		if write_err != nil || n != len(key) {
			fail("cannot write %s: %v", path, write_err)
		}
	}
	if !os.exists(path) {
		fail("there is no %s, which has the key of the machine. 'pair' makes it from the one that the settings there show", path)
	}
	key := read_file(path)
	if len(key) != PUPPET_BYTES {
		fail("%s is not a key", path)
	}
	return key
}

// Takes the key that a machine shows, or shows ours for typing it there. Services 71.6
pair :: proc(args: []string) {
	path, shows := PUPPET_FILE, false
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--key" && value != "": path = value
		case arg == "--show":                shows = true
		case:                                fail("unknown option '%s'\n%s", arg, USAGE)
		}
	}
	if shows {
		key := puppet_key(make = true, path = path)
		for b, i in key {
			fmt.printf("%s%02x", " " if i > 0 && i % 4 == 0 else "", b)
		}
		fmt.println()
		return
	}
	if os.exists(path) {
		fail("%s is there already, for the machines that have it. --key=<path> puts another key elsewhere, and 'pair --show' shows this one, to be typed into the settings of the machine", path)
	}
	key: [PUPPET_BYTES]u8
	count := 0
	for c in transmute([]u8)line_ask("The key that the machine shows: ") {
		digit := strings.index_byte("0123456789abcdef", c | 0x20)
		switch {
		case c == ' ': continue
		case digit < 0, count == 2 * PUPPET_BYTES:
			fail("a key has %d digits, of 0 to 9 and a to f", 2 * PUPPET_BYTES)
		}
		key[count / 2] = key[count / 2] << 4 | u8(digit)
		count += 1
	}
	if count != 2 * PUPPET_BYTES {
		fail("a key has %d digits, and those were %d", 2 * PUPPET_BYTES, count)
	}
	f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
	if err != nil {
		fail("cannot make %s: %v", path, err)
	}
	n, write_err := os.write(f, key[:])
	os.close(f)
	if write_err != nil || n != len(key) {
		os.remove(path)
		fail("cannot write %s: %v", path, write_err)
	}
	fmt.printfln("Wrote %s. 'rpc --host=<ip> windows' tries it, with the address that the machine shows", path)
}

// A line from the input, where no history keeps it.
line_ask :: proc(question: string) -> string {
	fmt.eprint(question)
	line: [dynamic]u8
	for {
		c: [1]u8
		n, err := os.read(os.stdin, c[:])
		if err != nil || n == 0 || c[0] == '\n' {
			break
		}
		append(&line, c[0])
	}
	return strings.trim_right(string(line[:]), "\r")
}

// As lib:ini reads it: one line each, and spaces around a value do not count.
@(private = "file")
wifi_settings :: proc(ssid, pass: string) -> []u8 {
	for value in ([]string{ssid, pass}) {
		if strings.trim_space(value) != value || strings.contains_any(value, "\r\n") {
			fail("a name or a passphrase with spaces around it, or line breaks, cannot be used")
		}
	}
	if len(ssid) > 32 { // IEEE Std 802.11-2020, 9.4.2.2
		fail("the name of a wireless network has at most 32 bytes")
	}
	is_key := len(pass) == 64 // or characters. As in userspace/lib/wifi/typed; IEEE Std 802.11-2020, J.4
	for c in transmute([]u8)pass {
		if is_key ? strings.index_byte("0123456789abcdef", c | 0x20) < 0 : c < ' ' || c > '~' {
			fail("a passphrase has only ASCII characters, and a key of 64 only hexadecimal digits")
		}
	}
	if pass != "" && (len(pass) < 8 || len(pass) > 64) {
		fail("a passphrase has 8 to 63 characters, or is a key of 64 hexadecimal digits")
	}
	return transmute([]u8)fmt.tprintf("# The wireless network that the machine connects to when it starts\n[network]\nssid = %s\npassphrase = %s\n", ssid, pass)
}