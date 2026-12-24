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
	ssid, pass, firmware: string
	for arg in args {
		name, value := option_split(arg)
		switch name {
		case "--wifi-ssid": ssid = value
		case "--wifi-pass": pass = value
		case "--firmware":  firmware = value
		case:               fail("unknown option '%s'\n%s", name, USAGE)
		}
	}
	if pass != "" && ssid == "" {
		fail("--wifi-pass needs --wifi-ssid")
	}

	drivers := firmware_tree(firmware)

	hidden: [dynamic]Node
	append(&hidden, Node{name = PUPPET_NAME, data = puppet_key(make = true)})
	files: [dynamic]Node
	append(&files, ..samples_tree())
	append(&files, Node{name = ".ragnarok", children = hidden[:]})
	if ssid != "" {
		append(&files, Node{name = "wifi.ini", data = wifi_settings(ssid, pass)})
	}

	if !os.exists(KEY_FILE) { // or `deploy` could never replace what is on the stick
		key_make()
	}
	key := key_open(stays = true)
	build_kernel()
	img := make([]u8, USB_SIZE)
	system: Partition = {type = GUID_ESP, label = LABEL, guid = guid_random(), size = IMAGE_SIZE}
	own: Partition = {type = GUID_OURS, label = "FILES", guid = guid_random()}
	write_gpt(img, {&system, &own}, guid_random())
	fat_volume_make(system, system_tree(&key, true, drivers))
	exfat_volume_make(own, files[:])
	write_file(USB_IMAGE + ".new", img) // as with SYSTEM_IMAGE
	if err := os.rename(USB_IMAGE + ".new", USB_IMAGE); err != nil {
		fail("cannot replace %s, perhaps because something has it open: %v", USB_IMAGE, err)
	}

	fmt.printfln("Made %s. Write it to a stick as it is, which deletes ALL that is on the stick", USB_IMAGE)
	if drivers == nil {
		fmt.println("There is no firmware for a wireless card in it")
	}
	if ssid != "" {
		fmt.println("The passphrase of the network is in it, readable for whoever has the stick")
	}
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
	key := read_file(path)
	if len(key) != PUPPET_BYTES {
		fail("%s is not a key", path)
	}
	return key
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
	if pass != "" && (len(pass) < 8 || len(pass) > 63) { // IEEE Std 802.11-2020, Annex J
		fail("a passphrase has 8 to 63 characters")
	}
	return transmute([]u8)fmt.tprintf("# The wireless network that the machine connects to when it starts\n[network]\nssid = %s\npassphrase = %s\n", ssid, pass)
}