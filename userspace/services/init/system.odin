package init

import "base:intrinsics"
import "lib:crypto/lms"
import "lib:ipc"
import "lib:sys"
import "lib:system/manifest"

// The system volume: the one whose manifest, a list of files, is signed with the key of this kernel. Only
// files on that list are used from it. [doc:services/21-manifest#21], [doc:security#5] (5.1)

// The public key that meta/ has made for this build
@(rodata)
g_key := #load("../../../build/cache/lms.pub")

g_boot: int // the system volume, or -1
g_signed: []manifest.Entry // in a mapping of its own
g_start_error: ipc.Fs_Error // why the last file_load, image_named, program_new, link_new or keeping_connect has failed
g_looked_at: [ipc.PARTITIONS_MOST]u32 // serials of partitions already searched for the system

// Reads and checks the manifest of a volume. True if the system is on it.
system_open :: proc "contextless" (volume: int) -> bool {
	region, bytes := file_read(volume, manifest.PATH)
	if region == 0 {
		return false
	}
	sys.handle_close(region) // the mapping keeps the memory
	signed: []manifest.Entry
	ok := len(bytes) <= manifest.FILE_BYTES_MOST && len(g_key) == size_of(lms.Public_Key)
	if ok {
		signed, ok = manifest.open(bytes, (^lms.Public_Key)(raw_data(g_key)))
	}
	if !ok {
		sys.region_unmap(raw_data(bytes), pages_of(u64(len(bytes))))
		serial_write("Skipping a volume: its " + manifest.PATH + " is not signed for this kernel")
		return false
	}
	if g_signed != nil { // from before the system volume was away
		at := uintptr(raw_data(g_signed)) &~ (sys.PAGE_BYTES - 1)
		sys.region_unmap(rawptr(at), pages_of(u64(uintptr(raw_data(g_signed)) - at) + u64(len(g_signed) * size_of(manifest.Entry))))
	}
	g_signed = signed
	return true
}

// Writes a line to COM1, as there may be no window manager to show it. Not while a terminal runs there,
// which reports errors itself.
serial_write :: proc "contextless" (parts: ..string) {
	if s.serial.region == 0 || (g_serial >= 0 && g_programs[g_serial].task != 0) {
		return
	}
	at, error := sys.region_map(s.serial.region, {.Read, .Write})
	if error != .None {
		return
	}
	serial := (^ipc.Serial)(at)
	count := serial.put.count
	put :: proc "contextless" (serial: ^ipc.Serial, count: ^u64, text: string) {
		for c in transmute([]u8)text {
			if count^ - intrinsics.atomic_load(&serial.put_read.count) < ipc.SERIAL_BYTES { // otherwise it is lost
				serial.put_bytes[count^ % ipc.SERIAL_BYTES] = c
				count^ += 1
			}
		}
	}
	for part in parts {
		put(serial, &count, part)
	}
	put(serial, &count, "\r\n")
	intrinsics.atomic_store(&serial.put.count, count)
	sys.region_unmap(at, size_of(ipc.Serial) / sys.PAGE_BYTES)
	sys.event_raise(s.serial.notify)
}
