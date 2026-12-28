package terminal

import "lib:ipc"
import "lib:strconv"
import "lib:system/registry"

// `ping` and `net trace`: the network service sends one echo for each request, and these count. Services 4.33

PING_US     :: u64(1_000_000) // our choice: from one to the next
HOPS_MOST   :: 30 // our choice: longer than any path that is right
TRACE_TRIES :: 3 // our choice, for each host on the way: some are slow to respond, and packets get lost
QUIET_MOST  :: 4 // our choice: hosts in a row that say nothing, before the path counts as broken

Echo :: struct {
	result:  ipc.Ping_Result,
	us:      u64,
	by:      string, // until the next one
	problem: string, // it could not even be sent
}

// Where the last echo went: a name stands for the same address until the end
g_echo_to: [64]u8

// Sends one and waits for what comes back, at most a second. False if there is no point in going on.
echo_send :: proc "contextless" (host: string, hops: u32) -> (e: Echo, to: string, ok: bool) {
	c := g_net.channel
	if c == nil {
		error_write("There is no network card\n")
		return
	}
	c.op, c.hops = .Ping, hops
	c.text_count = u32(copy(c.text[:], host))
	if !net_respond() {
		return
	}
	c.turn = .Idle
	data := string(c.data[:min(c.data_count, ipc.NET_DATA_BYTES)])
	if c.response != .End {
		return {problem = data}, host, true
	}
	e = {result = ipc.Ping_Result(c.status), us = u64(c.taken), by = data}
	return e, string(g_echo_to[:copy(g_echo_to[:], c.text[:min(c.text_count, len(g_echo_to))])]), true
}

command_ping :: proc "contextless" (args: []string) {
	host := ""
	most, is_number := max(u64), true
	reader := registry.Reader{entry = &registry.utilities[.Ping]}
	for arg in args {
		kind, _ := registry.word_read(&reader, arg)
		#partial switch kind {
		case .Operand: host = arg
		case .Value:   most, is_number = strconv.parse_u64(arg)
		case .Option:
			if len(arg) > 2 {
				most, is_number = strconv.parse_u64(arg[2:]) // -c4
			}
		}
	}
	if !is_number || most == 0 {
		error_write("How many times?\n")
		return
	}
	sent, replied, sum, least, longest := u64(0), u64(0), u64(0), max(u64), u64(0)
	for sent < most && !line_over() {
		next := ipc.now_us() + PING_US
		e, to := echo_send(host, 0) or_break
		if e.problem != "" && sent == 0 {
			error_write(e.problem, "\n")
			return
		}
		host = to
		sent += 1
		out_puts("  ", to, "  ")
		switch {
		case e.problem != "": out_puts(e.problem)
		case e.result == .Reply:
			replied += 1
			sum += e.us
			least, longest = min(least, e.us), max(longest, e.us)
			ms_put(e.us)
		case e.result == .Silent:  out_puts("no answer")
		case e.result == .Too_Far: out_puts("too far, says ", e.by)
		case:                      out_puts("no way there, says ", e.by)
		}
		out_putc('\n')
		for sent < most && !line_over() && ipc.now_us() < next {
			wait(next)
		}
	}
	if sent == 0 {
		return
	}
	out_puts("  ")
	out_u64(sent)
	out_puts(" sent, ")
	out_u64(replied)
	out_puts(" answered, ")
	out_u64((sent - replied) * 100 / sent)
	out_puts("% lost\n")
	if replied == 0 {
		if !g_cancelled {
			error_write("No answer\n")
		}
		return
	}
	out_puts("  at best ")
	ms_put(least)
	out_puts(", on average ")
	ms_put(sum / replied)
	out_puts(", at worst ")
	ms_put(longest)
	out_putc('\n')
}

ms_put :: proc "contextless" (us: u64) {
	out_u64(us / 1000)
	out_putc('.')
	out_u64(us / 100 % 10)
	out_puts(" ms")
}

// Each host on the way, which responds when an echo ends there. https://www.rfc-editor.org/rfc/rfc792.html, Time Exceeded
trace :: proc "contextless" (host: string) {
	e, to, ok := echo_send(host, 0)
	if !ok {
		return
	}
	if e.problem != "" {
		error_write(e.problem, "\n")
		return
	}
	answers := e.result == .Reply
	out_puts("  to ", to, "\n")
	quiet := 0
	for hops in u32(1) ..= HOPS_MOST {
		out_u64(u64(hops), 4)
		out_puts("  ")
		for _ in 0 ..< TRACE_TRIES {
			e, _, ok = echo_send(to, hops)
			if !ok || line_over() {
				out_putc('\n')
				return
			}
			if e.problem != "" || e.result != .Silent {
				break
			}
		}
		switch {
		case e.problem != "":
			out_putc('\n')
			error_write(e.problem, "\n")
			return
		case e.result == .Silent:
			quiet += 1
			out_puts("no answer")
		case:
			quiet = 0
			out_puts(e.by, "  ")
			ms_put(e.us)
		}
		out_putc('\n')
		#partial switch e.result {
		case .Reply: return
		case .No_Way:
			error_write("It knows no way to go on\n")
			return
		}
		if quiet == QUIET_MOST && !answers {
			error_write("Nobody answers any more, and neither does the host\n")
			return
		}
	}
	error_write("It is further away than that\n")
}
