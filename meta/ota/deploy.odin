package ota

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../../userspace/lib/crypto/lms"
import "../../userspace/lib/fs/fat"
import "../../userspace/lib/system/manifest"

// Builds the signed system via `meta` and puts it on a machine that runs, in place of the one there. The machine only
// takes what the key has signed that its own system was signed with, and it keeps the files that it has already. Services 73

PART_BYTES :: 512 * 1024 // what one request brings; the bridge takes up to 1 MiB of JSON
BACK_LIMIT :: 5 * time.Minute // our choice: for a slow stick

deploy :: proc(args: []string) {
	build_args, given := build_flags_take(args)
	to, rest := rpc_target_read(given)
	reboot, bare, full := false, false, false
	firmware: string
	for arg in rest {
		name, value := option_split(arg)
		switch {
		case arg == "--reboot":                   reboot = true
		case arg == "--no-firmware":              bare = true
		case arg == "--full":                     full = true
		case name == "--firmware" && value != "": firmware = value
		case:                                     fail("unknown option '%s'\n%s", arg, USAGE)
		}
	}
	if bare && firmware != "" {
		fail("--firmware and --no-firmware do not go together")
	}
	fw := ""
	if !bare {
		fw = firmware if firmware != "" else FIRMWARE_FILE if os.exists(FIRMWARE_FILE) else ""
		if fw == "" {
			// The new system has only what we send, so the wireless card would be gone, and with it perhaps the way back.
			if to.host != "" || to.mesh.peer != "" || os.exists(FIRMWARE_FOLDER) {
				fail("there is no %s, and without it a wireless card there stops working. Name it with --firmware=<path>, or say --no-firmware", FIRMWARE_FILE)
			}
		}
	}
	if !os.exists(KEY_FILE) {
		fail("there is no %s, so no machine can have a system that was signed with it. Make the stick anew with 'usb'", KEY_FILE)
	}
	if to.host != "" {
		puppet_key(path = to.key) // before all the work
	}

	cmd: [dynamic]string
	append(&cmd, "odin", "run", "meta", "--", "build", "--sign")
	if fw != "" {
		append(&cmd, fmt.tprintf("--firmware=%s", fw))
	}
	append(&cmd, ..build_args)
	p, err := os.process_start({command = cmd[:], stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
	if err != nil {
		fail("cannot run 'odin run meta': %v", err)
	}
	state, wait_err := os.process_wait(p)
	if wait_err != nil || state.exit_code != 0 {
		fail("build failed")
	}

	pub_bytes := read_file(PUBLIC_FILE)
	if len(pub_bytes) != size_of(lms.Public_Key) {
		fail("%s is not a public key", PUBLIC_FILE)
	}
	pub_key := (^lms.Public_Key)(raw_data(pub_bytes))^
	files := image_read_files(SYSTEM_IMAGE)

	wire := rpc_open(to)
	_, begun := rpc_ask(&wire, "deploy", `{"begin":true}`)
	d := Delivery{wire = &wire}
	if !full {
		d.there = manifest_read(begun, &pub_key)
	}
	began := time.tick_now()
	for f in files {
		d.files += 1
		if digest, has := d.there[f.path]; has && digest == digest_of(f.data) {
			d.skipped_bytes += len(f.data)
			continue
		}
		for at := 0; at == 0 || at < len(f.data); at += PART_BYTES {
			part := base64.encode(f.data[at:min(at + PART_BYTES, len(f.data))])
			rpc_ask(d.wire, "deploy", fmt.tprintf(`{{"path":%s,"offset":%d,"data":"%s"}}`, json_text(f.path), at, part))
			delete(part)
		}
		d.sent += 1
		d.sent_bytes += len(f.data)
	}
	MIB :: 1 << 20
	fmt.printfln("Sent %d of %d files (%.1f MiB, skipped %.1f MiB unchanged) in %.1fs", d.sent, d.files, f64(d.sent_bytes) / MIB, f64(d.skipped_bytes) / MIB, time.duration_seconds(time.tick_since(began)))
	rpc_ask(&wire, "deploy", `{"restart":true}` if reboot else `{"finish":true}`)
	wire_close(&wire)
	if !reboot {
		fmt.println("It takes the place of the old one when the machine is started again or powered off from its menu")
		return
	}
	fmt.println("The new system is in place, and the machine starts again")
	restarted := time.tick_now()
	for time.tick_since(restarted) < BACK_LIMIT {
		time.sleep(3 * time.Second) // more than the old one goes on for
		wire = rpc_try(to, 20)
		if wire.broken == "" {
			if to.host != "" { // on this computer it was asked already
				rpc_ask(&wire, "windows", "{}")
			}
			wire_close(&wire)
			fmt.println("It is back")
			return
		}
		wire_close(&wire)
	}
	fail("it did not come back in five minutes, or has another address now: %s", wire.broken)
}

build_flags_take :: proc(args: []string) -> (build, rest: []string) {
	b, r: [dynamic]string
	for arg in args {
		name, _ := option_split(arg)
		switch {
		case arg == "--release", arg == "--fast", arg == "--debug", arg == "--rebuild", arg == "--force", arg == "--all",
			name == "--jobs", strings.has_prefix(arg, "-j"):
			append(&b, arg)
		case:
			append(&r, arg)
		}
	}
	return b[:], r[:]
}

Delivery :: struct {
	wire:          ^Wire,
	there:         map[string]Digest, // the files that the machine has, by their paths
	sent, files:   int,
	sent_bytes:    int,
	skipped_bytes: int,
}

// What the machine says that it has. Nothing, so that all is sent, if it is too old to say, or if our key has not signed
// that: it would not take a new system from us then, and says so itself.
manifest_read :: proc(begun: json.Object, key: ^lms.Public_Key) -> (there: map[string]Digest) {
	text, _ := begun["manifest"].(json.String)
	file, err := base64.decode(text)
	if text == "" || err != nil {
		return
	}
	entries, signed := manifest.open(file, key)
	if !signed {
		return
	}
	for &entry in entries {
		there[strings.truncate_to_byte(string(entry.path[:]), 0)] = entry.digest
	}
	return
}

// -- Extracting files from build/ragnarok.img (GPT + FAT32) --

Image_File :: struct {
	path: string,
	data: []u8,
}

@(private = "file")
Fat_Image :: struct {
	fat_table:     []u32le,
	data:          []u8,
	cluster_bytes: int,
}

// Reads every file in the FAT32 EFI system partition of a Ragnarök disk image.
image_read_files :: proc(path: string) -> []Image_File {
	SECTOR :: 512
	PART_START :: 2048 // 1 MiB alignment, as in meta/disk/gpt.odin
	img := read_file(path)
	if len(img) < (PART_START + 64) * SECTOR {
		fail("%s is too small to be a system image", path)
	}
	part := img[PART_START * SECTOR:]
	if string(part[82:90]) != "FAT32   " {
		fail("%s does not contain a FAT32 volume at sector %d", path, PART_START)
	}
	sec_per_clus := int(part[13])
	reserved := int((^u16le)(&part[14])^)
	num_fats := int(part[16])
	fat_sectors := int((^u32le)(&part[36])^)
	root_cluster := (^u32le)(&part[44])^
	data_start := reserved + num_fats * fat_sectors
	f := Fat_Image{
		fat_table     = ([^]u32le)(&part[reserved * SECTOR])[:fat_sectors * SECTOR / 4],
		data          = part[data_start * SECTOR:],
		cluster_bytes = sec_per_clus * SECTOR,
	}
	files: [dynamic]Image_File
	fat_walk(&f, u32(root_cluster), "", &files)
	return files[:]
}

@(private = "file")
fat_chain_read :: proc(f: ^Fat_Image, first: u32, size := -1) -> []u8 {
	out: [dynamic]u8
	for c := first; c >= 2 && int(c) < len(f.fat_table) && c < fat.ENTRY_END; {
		off := int(c - 2) * f.cluster_bytes
		if off + f.cluster_bytes > len(f.data) {
			break
		}
		append(&out, ..f.data[off:off + f.cluster_bytes])
		if size >= 0 && len(out) >= size {
			return out[:size]
		}
		c = u32(f.fat_table[c]) & 0x0FFF_FFFF
	}
	return out[:min(len(out), size)] if size >= 0 else out[:]
}

@(private = "file")
fat_walk :: proc(f: ^Fat_Image, cluster: u32, prefix: string, files: ^[dynamic]Image_File) {
	dir := fat_chain_read(f, cluster)
	long: fat.Long_Name
	name_buf: [fat.NAME_UNITS_MOST]u8
	for off := 0; off + size_of(fat.Dir_Entry) <= len(dir); off += size_of(fat.Dir_Entry) {
		e := (^fat.Dir_Entry)(&dir[off])
		if e.name[0] == fat.NAME_END {
			break
		}
		if e.name[0] == fat.NAME_DELETED {
			fat.long_forget(&long)
			continue
		}
		if e.attributes & fat.ATTR_LONG_NAME_MASK == fat.ATTR_LONG_NAME {
			fat.long_add(&long, (^fat.Long_Entry)(e))
			continue
		}
		if e.attributes & fat.ATTR_VOLUME_ID != 0 {
			fat.long_forget(&long)
			continue
		}
		name := strings.clone(fat.name_ascii(&long, e.name, &name_buf))
		if name == "." || name == ".." {
			continue
		}
		child_cluster := u32(e.cluster_high) << 16 | u32(e.cluster_low)
		full := fmt.tprintf("%s%s", prefix, name)
		if e.attributes & fat.ATTR_DIRECTORY != 0 {
			fat_walk(f, child_cluster, fmt.tprintf("%s/", full), files)
		} else {
			append(files, Image_File{path = full, data = fat_chain_read(f, child_cluster, int(e.size))})
		}
	}
}
