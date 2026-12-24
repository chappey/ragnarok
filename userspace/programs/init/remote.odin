package init

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// The second bridge, which whoever has a key can drive this machine with over the network. The user turns it on and off
// in `settings`, and it is on after a start if there is a key. Services 24.12, 40.8, Security 3.24

REMOTE_KEY_BYTES :: 32

// Whether this machine was set up to be driven over the network: by a file where the settings are.
remote_key_is_there :: proc "contextless" () -> bool {
	own := volume_own()
	return own >= 0 && volume_call(own, .Open, ipc.PUPPET_KEY_FILE) == .None && g_volumes[own].files.channel.size == REMOTE_KEY_BYTES
}

remote_start :: proc "contextless" () {
	if g_net >= 0 && g_puppet < 0 && remote_key_is_there() {
		g_puppet = service_new(.Puppet)
	}
}

// For a machine that was set up as part of a mesh. Services 76
mesh_start :: proc "contextless" () {
	own := volume_own()
	if g_net >= 0 && own >= 0 && volume_call(own, .Open, ipc.MESH_FILE) == .None {
		g_mesh = service_new(.Mesh)
	}
}

// Returns once it is gone, and with it everybody who was connected.
remote_stop :: proc "contextless" () {
	number := g_puppet
	if number < 0 {
		return
	}
	g_puppet = -1 // so that it does not start again
	if p := &g_programs[number]; p.task == 0 { // it had ended, and waited for that
		program_forget(number)
	} else {
		program_stop(number)
		sys.event_wait(p.task)
		program_ended(number)
		sys.event_raise(s.wake) // whatever else that was for
	}
}

// For `settings`, which has nothing of this itself: neither the file nor the folder that it is in.
remote_handle :: proc "contextless" (p: ^Program, r: ^ipc.Request) -> ipc.Fs_Error {
	if .Remote not_in p.grants {
		return .Refused
	}
	own := volume_own()
	if own < 0 {
		return .No_Volume
	}
	c := g_volumes[own].files.channel
	what := intrinsics.volatile_load(&r.id)
	switch what {
	case ipc.REMOTE_ASK:
	case ipc.REMOTE_ON:
		key: [REMOTE_KEY_BYTES]u8 // our copy, as the caller can still write there
		if intrinsics.volatile_load(&r.text_count) != len(key) {
			return .Refused
		}
		copy(key[:], r.text[:len(key)])
		volume_call(own, .Make_Directory, ".ragnarok")
		volume_call(own, .Create, ipc.PUPPET_KEY_FILE) or_return
		c.count = u32(copy(c.data.bytes[:], key[:]))
		error := volume_call(own, .Write)
		if end := volume_call(own, .Keep if error == .None else .Forget); error == .None {
			error = end
		}
		if error != .None {
			return error
		}
		remote_stop() // or whoever is connected with the old key would stay
		remote_start()
	case ipc.REMOTE_OFF:
		remote_stop()
		if error := volume_call(own, .Remove, ipc.PUPPET_KEY_FILE); error != .None && error != .Not_Found {
			return error
		}
	case:
		return .Refused
	}
	r.id, r.text_count = 0, 0
	if remote_key_is_there() {
		c.offset, c.count = 0, REMOTE_KEY_BYTES
		volume_call(own, .Read) or_return
		r.text_count = u32(copy(r.text[:], c.data.bytes[:min(c.count, REMOTE_KEY_BYTES)]))
		r.id = 1 if g_puppet >= 0 else 0
	}
	return .None
}