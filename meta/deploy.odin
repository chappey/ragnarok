package meta

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:time"

// Builds the system and puts it on a machine that runs, in place of the one there. The machine only takes what the
// key has signed that its own system was signed with. docs/services.md, 73

PART_BYTES :: 512 * 1024 // what one request brings; the bridge takes up to 1 MiB of JSON
BACK_LIMIT :: 5 * time.Minute // our choice: for a slow stick

deploy :: proc(args: []string) {
	build, given := build_options_take(args)
	to, rest := rpc_target_read(given)
	reboot, bare := false, false
	firmware: string
	for arg in rest {
		name, value := option_split(arg)
		switch {
		case arg == "--reboot":                    reboot = true
		case arg == "--no-firmware":               bare = true
		case name == "--firmware" && value != "":  firmware = value
		case:                                      fail("unknown option '%s'\n%s", arg, USAGE)
		}
	}
	if bare && firmware != "" {
		fail("--firmware and --no-firmware do not go together")
	}
	drivers := firmware_tree(firmware) if !bare else nil
	if drivers == nil && !bare {
		// The new system has only what we send, so the wireless card would be gone, and with it perhaps the way back.
		if to.host != "" || to.mesh.peer != "" || os.exists(FIRMWARE_FOLDER) {
			fail("there is no %s, and without it a wireless card there stops working. Name it with --firmware=<path>, or say --no-firmware", FIRMWARE_FILE)
		}
	}
	if !os.exists(KEY_FILE) {
		fail("there is no %s, so no machine can have a system that was signed with it. Make the stick anew with 'usb'", KEY_FILE)
	}
	if to.host != "" {
		puppet_key(path = to.key) // before all the work
	}
	key := key_open(KEY_FILE)
	build_targets(build)
	tree := system_sign(system_files(drivers, build), &key, KEY_FILE)

	wire := rpc_open(to)
	rpc_ask(&wire, "deploy", `{"begin":true}`)
	began := time.tick_now()
	bytes := deploy_nodes(&wire, tree, "")
	fmt.printfln("Sent %.1f MiB in %.1f s", f64(bytes) / (1 << 20), time.duration_seconds(time.tick_since(began)))
	rpc_ask(&wire, "deploy", `{"restart":true}` if reboot else `{"finish":true}`)
	wire_close(&wire)
	if !reboot {
		fmt.println("It takes the place of the old one when the machine is started again or powered off from its menu")
		return
	}
	fmt.println("The new system is in place, and the machine starts again")
	restarted := time.tick_now()
	for time.tick_since(restarted) < BACK_LIMIT {
		time.sleep(3 * time.Second) // more than the old one goes on for
		wire = rpc_try(to, 5)
		if wire.broken == "" {
			if to.host != "" { // on this computer it was asked already
				rpc_ask(&wire, "windows", "{}")
			}
			wire_close(&wire)
			fmt.println("It is back")
			return
		}
		wire_close(&wire)
	}
	fail("it did not come back in five minutes, or has another address now: %s", wire.broken)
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