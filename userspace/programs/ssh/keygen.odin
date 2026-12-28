package ssh

import "base:intrinsics"
import "lib:ipc"
import ssh "lib:net/ssh"
import "lib:system/tool"

// Makes the one key of this machine, in the format of OpenSSH and without a passphrase: whoever can read the file has
// it, so no program but these gets the folder that it is in. Services 59.6
key_make :: proc "contextless" () -> ! {
	if tool.g_made == nil {
		stop("there is no volume to write the key to")
	}
	#partial switch error := ipc.fs_call(tool.g_made, .Open, KEY); error {
	case .Not_Found:
	case .None:
		stop("there is a key already, 1:/.ssh/" + KEY + ". Without it you may not get in where it is known, so delete it by hand if you mean it")
	case: // there may be one that cannot be read just now, and this would take its place
		stop("1:/.ssh/" + KEY + ": ", ipc.fs_error_text(error))
	}
	comment, given := tool.option("C")
	secret: [32]u8
	random_fill(nil, secret[:])
	check: [4]u8
	random_fill(nil, check[:])
	key := ssh.key_new(secret)
	name := comment.text if given else "ragnarok"
	bytes, line_bytes: [2048]u8
	file := ssh.key_write(key, name, transmute(u32)check, bytes[:])
	line := ssh.key_line(key, name, line_bytes[:])
	if file == nil || line == nil {
		stop("that comment is too long, so no key was made")
	}
	tool.save_begin(tool.g_made, KEY, KEY)
	tool.save_put(file)
	tool.save_keep()
	tool.save_begin(tool.g_made, KEY + ".pub", KEY + ".pub")
	tool.save_put(line)
	tool.save_keep()
	intrinsics.mem_zero_volatile(&secret, size_of(secret))
	intrinsics.mem_zero_volatile(&bytes, size_of(bytes))
	tool.put("This line goes into ~/.ssh/authorized_keys wherever you want in. It is in 1:/.ssh/" + KEY + ".pub too.\n")
	tool.put(line)
	tool.finish()
}
