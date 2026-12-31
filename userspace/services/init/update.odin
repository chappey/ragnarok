package init

import "lib:ipc"
import "lib:strings"
import "lib:sys"

// Installs a new system that a bridge has put on the first writable volume. The program `update` does the
// work and checks the signature itself. [doc:services/73-deploy#73]

UPDATE_US :: u64(600_000_000) // our choice: for a slow USB stick

g_update_waits: bool // an update is to be installed when the machine stops

// Runs `update`. Without `writes` it only checks that everything is there and signed.
update_run :: proc "contextless" (writes: bool) -> ipc.Fs_Error {
	own, boot := volume_own(), g_boot
	if own < 0 || boot < 0 {
		return .No_Volume
	}
	image := image_named("update")
	if image == 0 {
		return g_start_error
	}
	if !efi_is_ours(boot) { // checked also without `writes`, as later nobody would see the error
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
	// Unchanged files are not sent, so they are read from the current system. With `writes`, `update` reads them
	// from the partition itself.
	if !writes && files_link(number, boot, "", single = false, writable = false) == nil {
		program_discard(number)
		return g_start_error
	}
	if writes {
		partition := g_volumes[boot].number
		volume_detach(boot) // nothing may read it while it changes. `wait` attaches it again
		s.channel, s.partition, s.writable, s.system = u32(boot), partition, true, true
		good := kernel_request(.Bind)
		for end := ipc.now_us() + READY_US; !good && ipc.now_us() < end; { // until the last command is done
			sys.event_wait(s.wake, ipc.now_us() + 10_000)
			good = kernel_request(.Bind)
		}
		if !good || !hardware_connect(number, .Block, s.block[boot]) {
			program_discard(number)
			return .Broken
		}
	}
	program_start(number)
	p := &g_programs[number]
	good := ready_wait(p, UPDATE_US)
	error := p.start.request.error
	p.parent = -1
	program_stop(number)
	sys.event_wait(p.task)
	program_ended(number)
	sys.event_raise(s.wake) // whatever else that was for
	return .None if good else error if error != .None else .Broken
}

// Installs a waiting update as the machine stops, and removes its files.
update_finish :: proc "contextless" () {
	if !g_update_waits {
		return
	}
	g_update_waits = false
	if update_run(writes = true) != .None {
		serial_write("Could not install the new system")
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

// Whether /EFI/ has nothing but BOOT. The update replaces the folder, and another system's loader with it.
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
		if !strings.equal_fold(string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]), "BOOT") {
			return false
		}
	}
}