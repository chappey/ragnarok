/*
Puts a new system in place of the one that the machine started from. init gives it the folder with the new files, and
the partition, if it is meant to write. What is not in the folder is as the system that runs has it, and is taken from
there. It takes nothing, from either, that is not in the signed list, and writes the bytes that it has checked, so
nobody can exchange anything in between. [doc:services/73-deploy#73]

  update.odin the signed list, and what is done with it
  source.odin where each file is read from
*/
package update

import "lib:crypto/hash"
import "lib:crypto/lms"
import "lib:fs/fat"
import "lib:ipc"
import "lib:system/manifest"

KERNEL :: "EFI/BOOT/BOOTX64.EFI" // a list without it is not of a whole system

// The same key as init's: a kernel only takes the next one from whoever signed for this one.
@(rodata)
g_key := #load("../../../build/cache/lms.pub")

g_staged: ipc.Files // the folder with the new files
g_running: ipc.Files // the system that runs, but only while we do not write: then its volume has no service
g_list: [manifest.FILE_BYTES_MOST]u8
g_replacer: fat.Replacer

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	good := true
	for m in ipc.message_pop() {
		if m.kind == .Connect && m.service == .Files {
			if m.text_count > 0 { // the one is a folder, the other a whole volume
				g_staged = ipc.files_open(m)
			} else {
				g_running = ipc.files_open(m)
			}
		} else if m.kind == .Connect && m.service == .Block {
			good = ipc.block_connect(m)
		}
	}
	start.request.error = replace() if good else .Broken
	ipc.request(.Ready)
	ipc.exit()
}

replace :: proc "contextless" () -> ipc.Fs_Error {
	size := staged_open(manifest.PATH) or_return
	if size > len(g_list) {
		return .Refused
	}
	if count := ipc.fs_load(&g_staged, g_list[:size]) or_return; count != int(size) {
		return .Broken
	}
	entries, signed := manifest.open(g_list[:size], (^lms.Public_Key)(raw_data(g_key)))
	if !signed {
		return .Refused
	}

	writes := ipc.g_block != nil
	r := &g_replacer
	if writes {
		b := ipc.g_block
		if b.block_size != fat.SECTOR {
			return .No_Volume
		}
		bytes := fat.replace_table_bytes(b.blocks)
		table := ipc.memory_new(bytes)
		if table == nil {
			return .Full
		}
		error_of(fat.replace_open(r, move, nil, b.blocks, ([^]u32)(table)[:bytes / size_of(u32)])) or_return
	}
	kernel := false
	@(static) chunk: [ipc.FILE_BYTES]u8 // our copy, as the service of that volume can still write there
	for &entry in entries {
		length := 0
		for length < len(entry.path) && entry.path[length] != 0 {
			length += 1
		}
		path := string(entry.path[:length])
		kernel ||= path == KERNEL
		from := source_open(path) or_return
		if writes {
			error_of(fat.file_begin(r, path, from.size)) or_return
		}
		h: hash.Sha256
		hash.sha256_begin(&h)
		for from.at < from.size {
			data := source_read(&from, chunk[:]) or_return
			hash.sha256_add(&h, data)
			if writes {
				error_of(fat.file_add(r, data)) or_return
			}
		}
		if hash.sha256_end(&h) != entry.digest {
			return .Refused if from.is_staged else .Not_Found // what runs is no part of the new one, so that has to be brought
		}
	}
	if !kernel {
		return .Refused
	}
	if writes {
		error_of(fat.file_begin(r, manifest.PATH, size)) or_return
		error_of(fat.file_add(r, g_list[:size])) or_return
		error_of(fat.replace_commit(r)) or_return
	}
	return .None
}

error_of :: proc "contextless" (error: fat.Error) -> ipc.Fs_Error {
	switch error {
	case .None:      return .None
	case .Disk, .Damaged, .Misuse: return .Broken
	case .No_Volume: return .No_Volume
	case .Full:      return .Full
	case .Name:      return .Refused
	}
	return .Broken
}

// A fat.Move over the channel to the disk
move :: proc "contextless" (_: rawptr, write: bool, sector: u64, data: []u8) -> bool {
	#assert(fat.RUN_BYTES <= ipc.BLOCK_BYTES)
	bytes := ipc.g_block.data.bytes[:]
	count := u32(len(data) / fat.SECTOR)
	if write {
		copy(bytes, data)
		return ipc.block_move(.Write, sector, count, 0)
	}
	ipc.block_move(.Read, sector, count, 0) or_return
	copy(data, bytes)
	return true
}