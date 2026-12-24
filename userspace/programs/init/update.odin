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
		return g_load_error
	}
	if writes && !efi_is_ours(boot) {
		return .Exists
	}
	number := program_new(.Program, image, nil, -1)
	if number < 0 {
		return .Full
	}
	if files_link(number, own, ipc.UPDATE_FOLDER, single = false, writable = false) == nil {
		program_discard(number)
		return .Full
	}
	if writes {
		partition := g_volumes[boot].number
		volume_drop(boot) // nobody reads there while it changes, and wait finds it again if we go on
		s.channel, s.partition, s.writable, s.system = u32(boot), partition, true, true
		if !system_call(.Bind) || !hardware_connect(number, .Block, s.block[boot]) {
			program_discard(number)
			return .Broken
		}
	}
	program_start(number)
	p := &g_programs[number]
	good := volume_is_ready(p, UPDATE_US)
	error := p.start.request.error
	p.parent = -1
	program_stop(number)
	sys.event_wait(p.task)
	program_ended(number)
	sys.event_raise(s.wake) // whatever else that was for
	return .None if good else error if error != .None else .Broken
}

// Whether nothing but us starts from there. What belongs to another system would go with the folder.
efi_is_ours :: proc "contextless" (volume: int) -> bool {
	c := g_volumes[volume].files.channel
	if volume_call(volume, .Open, "EFI") != .None {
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