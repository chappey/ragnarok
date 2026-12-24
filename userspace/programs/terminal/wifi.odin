package terminal

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"
import "lib:ui"

// `wifi`: the network service does all of it, and this asks and waits. Services 4.18

WIFI_LOOK_US    :: u64(200_000) // our choice: how often to look whether it is done
WIFI_SCAN_US    :: u64(25_000_000) // our choice
WIFI_CONNECT_US :: u64(60_000_000) // our choice: with looking for the network, and an address

command_wifi :: proc "contextless" (args: []string) {
	w, ok := wifi_ask()
	if !ok {
		return
	}
	if problem := wifi_trouble(w.state); problem != "" {
		error_write(problem, "\n")
		return
	}
	switch args[0] {
	case "status":
		wifi_print(&w)
	case "scan":
		before := w.scans
		if !wifi_send(.Wifi_Scan, "") {
			return
		}
		for end := ipc.now_us() + WIFI_SCAN_US; w.scans == before || bool(w.is_scanning); {
			if !wifi_wait(&w, end) {
				return
			}
		}
		if w.count == 0 {
			out_text(transmute([]u8)string("No networks\n"))
		}
		for &n in w.networks[:min(w.count, ipc.WIFI_NETWORKS_MOST)] {
			network_print(&n, is_ours = w.state == .Connected && n.name == w.current.name)
		}
	case "connect":
		text: [32 + 1 + 64]u8
		pass := args[2] if len(args) > 2 else ""
		if len(args[1]) > 32 || len(pass) > 64 {
			error_write("The name has at most 32 bytes, and the passphrase 63\n")
			return
		}
		count := copy(text[:], args[1])
		count += 1 + copy(text[count + 1:], pass)
		if !wifi_send(.Wifi_Join, string(text[:count])) {
			return
		}
		end := ipc.now_us() + WIFI_CONNECT_US
		for {
			if !wifi_wait(&w, end) {
				return
			}
			if w.problem_count > 0 {
				error_write(string(w.problem[:min(w.problem_count, len(w.problem))]), "\n")
				return
			}
			if w.state == .Connected {
				wifi_print(&w)
				return
			}
			if w.state == .Idle {
				error_write("Something else has ended that\n")
				return
			}
		}
	case "disconnect":
		wifi_send(.Wifi_Leave, "")
	}
}

@(private = "file")
wifi_trouble :: proc "contextless" (state: ipc.Wifi_State) -> string {
	#partial switch state {
	case .None:        return "There is no wireless card, or a cable is used"
	case .Starting:    return "The wireless card is still starting"
	case .No_Firmware: return "The wireless card needs its firmware, which is not on this disk"
	case .Blocked:     return "The radio is switched off"
	case .Failed:      return "The wireless card does not work"
	}
	return ""
}

// One request, which the service answers at once. False after a word on what went wrong.
@(private = "file")
wifi_send :: proc "contextless" (op: ipc.Net_Op, text: string) -> bool {
	c := g_net.channel
	if c == nil {
		return error_write("There is no network card\n")
	}
	c.text_count, c.op = u32(copy(c.text[:], text)), op
	intrinsics.atomic_store(&c.turn, .Requested)
	sys.event_raise(g_net.peer)
	end := ipc.now_us() + NET_US
	for intrinsics.atomic_load(&c.turn) != .Responded {
		if ipc.now_us() >= end {
			net_cancel()
			return error_write("The network does not answer\n")
		}
		wait(end)
	}
	c.turn = .Idle
	if c.response == .Failed {
		return error_write(string(c.data[:min(c.data_count, ipc.NET_DATA_BYTES)]), "\n")
	}
	return true
}

@(private = "file")
wifi_ask :: proc "contextless" () -> (w: ipc.Wifi, ok: bool) {
	wifi_send(.Wifi, "") or_return
	return (^ipc.Wifi)(&g_net.channel.data)^, true
}

// Asks again a little later.
@(private = "file")
wifi_wait :: proc "contextless" (w: ^ipc.Wifi, end: u64) -> bool {
	for until := ipc.now_us() + WIFI_LOOK_US; ipc.now_us() < until; {
		if g_cancelled {
			return false
		}
		wait(until)
	}
	if ipc.now_us() >= end {
		return error_write("That takes too long\n")
	}
	ok: bool
	w^, ok = wifi_ask()
	return ok
}

@(private = "file")
wifi_print :: proc "contextless" (w: ^ipc.Wifi) {
	if w.current.name_count == 0 {
		out_text(transmute([]u8)string("not connected\n"))
		return
	}
	out_text(transmute([]u8)string("connected\n" if w.state == .Connected else "connecting\n"))
	network_print(&w.current)
	if w.problem_count > 0 {
		out_text(w.problem[:min(w.problem_count, len(w.problem))])
		out_text({'\n'})
	}
}

// The name could hold anything, also what a terminal takes for an order.
@(private = "file")
network_print :: proc "contextless" (n: ^ipc.Wifi_Network, is_ours := false) {
	line: ui.Phrase
	name := n.name
	for &c in name {
		if c < ' ' || c == 0x7F {
			c = '?'
		}
	}
	ui.phrase_add(&line, "* " if is_ours else "  ", string(name[:min(n.name_count, 32)]))
	for ui.text_columns(ui.phrase_text(&line)) < 36 {
		ui.phrase_add(&line, " ")
	}
	if n.channel != 0 {
		ui.phrase_add(&line, "-")
		ui.phrase_number(&line, u64(-min(int(n.signal), 0)))
		ui.phrase_add(&line, " dBm  channel ")
		ui.phrase_number(&line, u64(n.channel))
		texts := [ipc.Wifi_Security]string{.Open = "  open", .Wpa2 = "  WPA2", .Other = "  not possible here"}
		ui.phrase_add(&line, texts[n.security] if n.security <= max(ipc.Wifi_Security) else "")
	}
	ui.phrase_add(&line, "\n")
	out_text(transmute([]u8)ui.phrase_text(&line))
}