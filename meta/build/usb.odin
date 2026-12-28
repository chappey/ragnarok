package build

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "../disk"
import "../host"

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
	build, rest := options_take(args)
	if len(rest) > 0 && rest[0] == "--list" {
		if len(args) > 1 {
			host.fail("--list goes alone")
		}
		usb_list()
		return
	}
	for arg in rest {
		name, value := host.option_split(arg)
		switch name {
		case "--wifi-ssid": ssid = value
		case "--wifi-pass":
			pass = value
			fmt.eprintln("Warning: a passphrase in a command stays in the history of the shell. --wifi-pass-file=<path> takes it from a file, or with - from the input")
		case "--wifi-pass-file": pass_file = value
		case "--no-puppet-key":  bare = true
		case "--firmware":  firmware = value
		case:               host.fail("unknown option '%s'. 'help' lists them", name)
		}
	}
	if pass != "" && pass_file != "" {
		host.fail("--wifi-pass and --wifi-pass-file do not go together")
	}
	if pass_file == "-" {
		pass = line_ask("Passphrase: ")
	} else if pass_file != "" {
		pass = strings.trim_right(string(host.read_file(pass_file)), "\r\n")
	}
	if (pass != "" || pass_file != "") && ssid == "" {
		host.fail("a passphrase needs --wifi-ssid")
	}
	if pass_file != "" && pass == "" {
		host.fail("there is no passphrase in %s", pass_file)
	}

	drivers := firmware_tree(firmware)

	hidden: [dynamic]disk.Node
	files: [dynamic]disk.Node

	if !bare {
		append(&hidden, disk.Node{name = PUPPET_NAME, data = puppet_key(make = true)})
		append(&files, disk.Node{name = ".ragnarok", children = hidden[:]})
	}
	if ssid != "" {
		append(&files, disk.Node{name = "wifi.ini", data = wifi_settings(ssid, pass)})
	}

	if !os.exists(KEY_FILE) { // or `deploy` could never replace what is on the stick
		key_make()
	}
	key := key_open(KEY_FILE)
	targets_build(build)
	img := make([]u8, disk.USB_SIZE)
	system: disk.Partition = {type = disk.GUID_ESP, label = disk.LABEL, guid = disk.guid_random(), size = disk.IMAGE_SIZE}
	own: disk.Partition = {type = disk.GUID_OURS, label = "FILES", guid = disk.guid_random()}
	disk.write_gpt(img, {&system, &own}, disk.guid_random())
	disk.fat_volume_make(system, system_sign(system_files(drivers, build), &key, KEY_FILE))
	disk.exfat_volume_make(own, files[:])
	host.write_file(USB_IMAGE + ".new", img) // as with SYSTEM_IMAGE
	if err := os.rename(USB_IMAGE + ".new", USB_IMAGE); err != nil {
		host.fail("cannot replace %s: %v (is it open?)", USB_IMAGE, err)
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

// Shows the disks on USB, and how one is written. It only looks: which disk is to lose all that it has is for a person
// to say, so nothing here writes to any. Services 71.7
usb_list :: proc() {
	disks := host.usb_disks()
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
		row(d.device, d.model, host.size_text(d.size) if d.size > 0 else "no medium", parts, device_width, model_width)
	}
	fmt.println("\nNothing was changed. A disk for backups can be on USB too, so compare the model and the size with the stick in your hand")
	fmt.printfln("Writing %s deletes ALL that is on the disk:", USB_IMAGE)
	fmt.println(host.USB_WRITE)
}

// What a wireless card needs, from a file that never is a part of this repository. Nil if there is none.
firmware_tree :: proc(path := "") -> []disk.Node {
	from := path if path != "" else FIRMWARE_FILE
	if path == "" && !os.exists(from) {
		return nil
	}
	return slice.clone([]disk.Node{{name = "iwl8265.ucode", data = host.read_file(from)}})
}

// The secret that a machine and this computer share.
puppet_key :: proc(make := false, path := PUPPET_FILE) -> []u8 {
	if make && !os.exists(path) {
		key: [PUPPET_BYTES]u8
		crypto.rand_bytes(key[:])
		f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
		if err != nil {
			host.fail("cannot make %s: %v", path, err)
		}
		n, write_err := os.write(f, key[:])
		os.close(f)
		if write_err != nil || n != len(key) {
			host.fail("cannot write %s: %v", path, write_err)
		}
	}
	if !os.exists(path) {
		host.fail("there is no %s, which has the key of the machine. 'pair' makes it from the one that the settings there show", path)
	}
	key := host.read_file(path)
	if len(key) != PUPPET_BYTES {
		host.fail("%s is not a key", path)
	}
	return key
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

// As lib:encoding/ini reads it: one line each, and spaces around a value do not count.
@(private = "file")
wifi_settings :: proc(ssid, pass: string) -> []u8 {
	for value in ([]string{ssid, pass}) {
		if strings.trim_space(value) != value || strings.contains_any(value, "\r\n") {
			host.fail("a name or a passphrase with spaces around it, or line breaks, cannot be used")
		}
	}
	if len(ssid) > 32 { // IEEE Std 802.11-2020, 9.4.2.2
		host.fail("the name of a wireless network has at most 32 bytes")
	}
	is_key := len(pass) == 64 // or characters. As in userspace/lib/net/wifi/typed; IEEE Std 802.11-2020, J.4
	for c in transmute([]u8)pass {
		if is_key ? strings.index_byte("0123456789abcdef", c | 0x20) < 0 : c < ' ' || c > '~' {
			host.fail("a passphrase has only ASCII characters, and a key of 64 only hexadecimal digits")
		}
	}
	if pass != "" && (len(pass) < 8 || len(pass) > 64) {
		host.fail("a passphrase has 8 to 63 characters, or is a key of 64 hexadecimal digits")
	}
	return transmute([]u8)fmt.tprintf("# The wireless network that the machine connects to when it starts\n[network]\nssid = %s\npassphrase = %s\n", ssid, pass)
}
