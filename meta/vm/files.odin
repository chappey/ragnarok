package vm

import "core:fmt"
import "core:os"
import "../disk"
import "../host"

// The disk for the user's files, 1:/ in the system: one partition of our own type, with an exFAT volume.

FILES_IMAGE :: host.BUILD_DIR + "/files.img" // kept by `clean`
EMPTY_IMAGE :: host.CACHE_DIR + "/empty.img" // for ephemeral machines

// Replaces the user's disk with an empty one.
files_image_reset :: proc() {
	if host.is_written(FILES_IMAGE) {
		host.fail("a machine is using %s", FILES_IMAGE)
	}
	if os.exists(FILES_IMAGE) {
		if err := os.remove(FILES_IMAGE); err != nil {
			host.fail("cannot delete %s: %v", FILES_IMAGE, err)
		}
	}
	files_image_make(FILES_IMAGE)
	fmt.printfln("Made a new, empty %s", FILES_IMAGE)
}

// Makes an empty disk, unless the file exists.
files_image_make :: proc(path: string) {
	if os.exists(path) {
		return
	}
	img := make([]u8, disk.FILES_SIZE)
	files: disk.Partition = {type = disk.GUID_OURS, label = "FILES", guid = disk.guid_fixed(3)}
	disk.write_gpt(img, {&files}, disk.guid_fixed(4))
	disk.exfat_volume_make(files, nil)
	// Whole or not at all, as others may be waiting to start from it.
	new := fmt.tprintf("%s.%d", path, os.get_pid())
	if path == EMPTY_IMAGE {
		host.image_write(new, img)
	} else { // all of its room is taken now, and not when the computer of the user has none left
		host.write_file(new, img)
	}
	if err := os.rename(new, path); err != nil {
		os.remove(new)
		if !os.exists(path) {
			host.fail("cannot make %s: %v", path, err)
		}
	}
}
