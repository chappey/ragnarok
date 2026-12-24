package meta

import "core:encoding/base64"
import "core:fmt"
import "core:net"
import "core:os"
import "core:time"

// Builds the system and puts it on a machine that runs, in place of the one there. The machine only takes what the
// key has signed that its own system was signed with. docs/services.md, 73

PART_BYTES :: 512 * 1024 // what one request brings; the bridge takes up to 1 MiB of JSON

deploy :: proc(args: []string) {
	to, rest := rpc_target_read(args)
	reboot := len(rest) == 1 && rest[0] == "--reboot"
	if len(rest) > 0 && !reboot {
		fail("unknown option '%s'\n%s", rest[0], USAGE)
	}
	if !os.exists(KEY_FILE) {
		fail("there is no %s, so no machine can have a system that was signed with it. Make the stick anew with 'usb'", KEY_FILE)
	}
	if to.host != "" {
		puppet_key(path = to.key) // before all the work
	}
	key, stays := key_open()
	build_kernel()
	tree := system_tree(&key, stays, firmware_tree())

	wire := rpc_open(to)
	rpc_ask(&wire, "deploy", `{"begin":true}`)
	began := time.tick_now()
	bytes := deploy_nodes(&wire, tree, "")
	fmt.printfln("Sent %.1f MiB in %.1f s", f64(bytes) / (1 << 20), time.duration_seconds(time.tick_since(began)))
	rpc_ask(&wire, "deploy", `{"restart":true}` if reboot else `{"finish":true}`)
	net.close(wire.socket)
	if !reboot {
		fmt.println("It takes the place of the old one when the machine is started again or powered off from its menu")
		return
	}
	fmt.println("The new system is in place, and the machine starts again")
	command: [dynamic]string
	append(&command, os.args[0], "rpc", fmt.tprintf("--port=%d", to.port))
	if to.host != "" {
		append(&command, fmt.tprintf("--host=%s", to.host), fmt.tprintf("--key=%s", to.key))
	}
	append(&command, "windows")
	for time.tick_since(began) < 5 * time.Minute {
		time.sleep(3 * time.Second)
		state, _, _, err := os.process_exec({command = command[:]}, context.allocator)
		if err == nil && state.exit_code == 0 {
			fmt.println("It is back")
			return
		}
	}
	fail("it did not come back in five minutes, or has another address now")
}

deploy_nodes :: proc(wire: ^Wire, nodes: []Node, folder: string) -> (bytes: int) {
	for node in nodes {
		path := fmt.tprintf("%s%s", folder, node.name)
		if node.children != nil {
			bytes += deploy_nodes(wire, node.children, fmt.tprintf("%s/", path))
			continue
		}
		for at := 0; at == 0 || at < len(node.data); at += PART_BYTES {
			part := base64.encode(node.data[at:min(at + PART_BYTES, len(node.data))])
			rpc_ask(wire, "deploy", fmt.tprintf(`{{"path":%s,"offset":%d,"data":"%s"}}`, json_text(path), at, part))
			delete(part)
		}
		bytes += len(node.data)
	}
	return
}