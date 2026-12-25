package init

import "lib:fmt"
import "lib:ipc"
import "lib:sys"

// Puts another system in place of ours, which a bridge has brought to the volume with the settings. A program of its
// own does it, as it needs a lot that nothing else here does. It checks the signature itself. Services 73

UPDATE_US :: u64(600_000_000) // our choice: for a slow stick

g_update_waits: bool // until the machine stops

// Without `writes` it only looks whether all is there and signed.
update_run :: proc "contextless" (writes: bool) -> ipc.Fs_Error {
	own, boot := volume_own(), g_boot
	if own < 0 || boot < 0 {
		return .No_Volume
	}
	image := image_named("update")
	if image == 0 {
		return g_start_error
	}
	if !efi_is_ours(boot) { // also for one that waits: later there is nobody to tell
		return .Exists
	}
	number := program_new(.Program, image, nil, -1)
	if number < 0 {
		return g_start_error
	}
	if files_link(number, own, ipc.UPDATE_FOLDER, single = false, writable = false) == nil {
		program_discard(number)
		return g_start_error
	}
	// What was not brought is as it is here. One that writes reads that by itself.
	if !writes && files_link(number, boot, "", single = false, writable = false) == nil {
		program_discard(number)
		return g_start_error
	}
	if writes {
		partition := g_volumes[boot].number
		volume_drop(boot) // nobody reads there while it changes, and wait finds it again if we go on
		s.channel, s.partition, s.writable, s.system = u32(boot), partition, true, true
		good := system_call(.Bind)
		for end := ipc.now_us() + READY_US; !good && ipc.now_us() < end; { // until the disk is done with the last command
			sys.event_wait(s.wake, ipc.now_us() + 10_000)
			good = system_call(.Bind)
		}
		if !good || !hardware_connect(number, .Block, s.block[boot]) {
			program_discard(number)
			return .Broken
		}
	}
	program_start(number)
	p := &g_programs[number]
	good := program_is_ready(p, UPDATE_US)
	error := p.start.request.error
	p.parent = -1
	program_stop(number)
	sys.event_wait(p.task)
	program_ended(number)
	sys.event_raise(s.wake) // whatever else that was for
	return .None if good else error if error != .None else .Broken
}

// Puts the one that waits in place, as the machine is about to stop, and removes what was brought for it.
update_finish :: proc "contextless" () {
	if !g_update_waits {
		return
	}
	g_update_waits = false
	if update_run(writes = true) != .None {
		serial_write("The new system could not be put in place")
	}
	own := volume_own()
	if own < 0 {
		return
	}
	c := g_volumes[own].files.channel
	path: [len(ipc.UPDATE_FOLDER) + 1 + ipc.NAME_BYTES_MOST]u8
	count := copy(path[:], ipc.UPDATE_FOLDER + "/")
	for volume_call(own, .Open, ipc.UPDATE_FOLDER) == .None {
		c.offset = 0
		if volume_call(own, .Next) != .None {
			break
		}
		length := copy(path[count:], c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if volume_call(own, .Remove, string(path[:count + length])) != .None {
			break
		}
	}
	volume_call(own, .Remove, ipc.UPDATE_FOLDER)
}

// Whether nothing but us starts from there. What belongs to another system would go with the folder.
efi_is_ours :: proc "contextless" (volume: int) -> bool {
	c := g_volumes[volume].files.channel
	if volume_call(volume, .Open, ipc.SYSTEM_FOLDER) != .None {
		return false
	}
	at := u64(0)
	for {
		c.offset = at
		if error := volume_call(volume, .Next); error != .None {
			return error == .Not_Found
		}
		at = c.offset
		if !fmt.equal_fold(string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]), "BOOT") {
			return false
		}
	}
}