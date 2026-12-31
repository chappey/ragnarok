package init

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// Remote control over the network, for whoever has the key. The user turns it on and off in `settings`,
// and it is on after a boot if the key file exists. [doc:services/24-bridge#24] (24.12),
// [doc:services/40-settings#40] (40.8), [doc:security#3] (3.24)

REMOTE_KEY_BYTES :: 32

// Whether remote control was set up: the key file is on the first writable volume.
remote_key_is_there :: proc "contextless" () -> bool {
	own := volume_own()
	return own >= 0 && volume_call(own, .Open, ipc.PUPPET_KEY_FILE) == .None && g_volumes[own].files.channel.size == REMOTE_KEY_BYTES
}

remote_start :: proc "contextless" () {
	if g_net >= 0 && g_puppet < 0 && remote_key_is_there() {
		g_puppet = service_new(.Puppet)
	}
}

// Starts the mesh, if its file is on the first writable volume. [doc:services/76-mesh#76]
mesh_start :: proc "contextless" () {
	own := volume_own()
	if g_net >= 0 && own >= 0 && volume_call(own, .Open, ipc.MESH_FILE) == .None {
		g_mesh = service_new(.Mesh)
	}
}

// Stops the bridge and with it all its connections, and waits for its end.
remote_stop :: proc "contextless" () {
	number := g_puppet
	if number < 0 {
		return
	}
	g_puppet = -1 // so that it is not restarted
	if p := &g_programs[number]; p.task == 0 { // it had ended and was about to restart
		program_free(number)
	} else {
		program_stop(number)
		sys.event_wait(p.task)
		program_ended(number)
		sys.event_raise(s.wake) // whatever else that was for
	}
}

// Handles requests of `settings`, which itself can access neither the key file nor its folder.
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
		remote_stop() // ends connections made with the old key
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