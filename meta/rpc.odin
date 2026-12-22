package meta

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"

// The host's end of the channel to the bridge. Only a machine that was started with --rpc has one, and only
// programs on this computer reach it: they have all that the user of that machine has. docs/services.md, 24

RPC_PORT     :: 47110 // our choice
CREDIT_BYTES :: 32 * 1024 // as in userspace/programs/bridge
READY_TRIES  :: 60 // a second each, our choice: a machine starts in less
ANSWER_LIMIT :: 11 * time.Minute // the longest a call may take is ten

// What a VM gets besides, for the options behind the command.
vm_options :: proc(option: string) -> []string {
	switch option {
	case "": return nil
	case "--rpc":
		return concat({
			"-chardev", fmt.tprintf("socket,id=rpc,host=127.0.0.1,port=%d,server=on,wait=off", RPC_PORT),
			"-device", "virtio-serial-pci,disable-legacy=on,iommu_platform=on", "-device", "virtconsole,chardev=rpc",
		})
	}
	fail("unknown option '%s'\n%s", option, USAGE)
}

// Sends one request, and prints its result. With - the params come from the input.
rpc :: proc(method: string, argument: string) {
	params, picture := argument, ""
	switch {
	case method == "":
		fail("rpc needs a method; 'rpc describe' lists them")
	case argument == "-":
		input, err := os.read_entire_file(os.stdin, context.allocator)
		if err != nil {
			fail("cannot read the input: %v", err)
		}
		params = string(input)
	case method == "screenshot" && argument != "" && argument[0] != '{':
		params, picture = "", argument
	}
	if strings.trim_space(params) == "" {
		params = "{}"
	}
	if !json.is_valid(transmute([]u8)params) {
		fail("the params are not JSON: %s", params)
	}
	params, _ = strings.replace_all(params, "\r", " ")
	params, _ = strings.replace_all(params, "\n", " ") // only between values, where it means nothing

	socket, dial_err := net.dial_tcp(net.IP4_Loopback, RPC_PORT)
	if dial_err != nil {
		fail("no machine listens; start one with 'run --rpc' or 'log --rpc'")
	}
	id := fmt.tprintf("%d-%d", os.get_pid(), time.now()._nsec)
	rpc_ready(socket, id)
	rpc_wait(socket, ANSWER_LIMIT)
	rpc_send(socket, fmt.tprintf("\n{{\"id\":\"%s\",\"method\":%s,\"params\":%s}}\n", id, json_text(method), params))
	response, in_time := rpc_receive(socket, fmt.tprintf("{{\"id\":\"%s\",", id))
	net.close(socket)
	if !in_time {
		fail("the machine does not answer any more")
	}

	RESULT :: "\"result\":"
	if !strings.has_prefix(response, RESULT) {
		fail("%s", response)
	}
	result := response[len(RESULT):]
	value, json_err := json.parse_string(result, .JSON, true)
	object, is_object := value.(json.Object)
	if json_err != nil || !is_object {
		fail("the machine makes no sense: %s", result)
	}
	if picture != "" {
		text, _ := object["png"].(json.String)
		png, base64_err := base64.decode(text)
		if base64_err != nil || !(object["ok"].(json.Boolean) or_else false) {
			fail("no picture: %v", object["stderr"])
		}
		write_file(picture, png)
		fmt.println("Saved", picture)
		return
	}
	fmt.println(result)
	if !(object["ok"].(json.Boolean) or_else true) {
		os.exit(1)
	}
}

// QEMU listens before the machine has started, and what arrives before the bridge runs is lost. So this asks
// for something that changes nothing until there is an answer; only then is the request sent, and only once.
rpc_ready :: proc(socket: net.TCP_Socket, id: string) {
	rpc_wait(socket, time.Second)
	for _ in 0 ..< READY_TRIES {
		rpc_send(socket, fmt.tprintf("\n{{\"id\":\"%s-ready\",\"method\":\"windows\"}}\n", id))
		if _, in_time := rpc_receive(socket, fmt.tprintf("{{\"id\":\"%s-ready\",", id)); in_time {
			return
		}
	}
	fail("the machine does not answer: it has not started, or is busy with another request")
}

// How long the socket waits for the next bytes.
rpc_wait :: proc(socket: net.TCP_Socket, limit: time.Duration) {
	if err := net.set_option(socket, .Receive_Timeout, limit); err != nil {
		fail("cannot limit how long to wait: %v", err)
	}
}

json_text :: proc(text: string) -> string {
	data, err := json.marshal(text)
	if err != nil {
		fail("cannot write '%s' as JSON", text)
	}
	return string(data)
}

rpc_send :: proc(socket: net.TCP_Socket, text: string) {
	if _, err := net.send_tcp(socket, transmute([]u8)text); err != nil {
		fail("the machine is gone: %v", err)
	}
}

// Waits for the line that begins like that, and returns the rest of it without its last bracket. Others are
// responses that somebody before us did not wait for. False if nothing came for as long as the socket waits.
rpc_receive :: proc(socket: net.TCP_Socket, start: string) -> (string, bool) {
	line := strings.builder_make()
	chunk := make([]u8, CREDIT_BYTES)
	paid := 0
	for {
		count, err := net.recv_tcp(socket, chunk)
		if err == .Timeout || err == .Would_Block { // the second is what Linux says
			return "", false
		}
		if err != nil || count == 0 {
			fail("the machine is gone")
		}
		for c in chunk[:count] {
			if c != '\n' {
				strings.write_byte(&line, c)
				if strings.builder_len(line) - paid == CREDIT_BYTES && strings.has_prefix(strings.to_string(line), start) {
					paid += CREDIT_BYTES
					rpc_send(socket, "\n") // so that it goes on
				}
				continue
			}
			text := strings.to_string(line)
			if strings.has_prefix(text, start) {
				return text[len(start):len(text) - 1], true
			}
			if strings.contains(text, "The bridge has started again") {
				fail("the bridge failed, and has started again")
			}
			strings.builder_reset(&line)
			paid = 0
		}
	}
}
