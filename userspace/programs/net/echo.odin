package net

import "base:intrinsics"
import "lib:ipc"

/*
Echoes, https://www.rfc-editor.org/rfc/rfc792.html and https://www.rfc-editor.org/rfc/rfc4443.html#section-4.1. Each
request is for one of them. `ping` and `net trace` in the terminal count them, and wait in between. Services 4.33
*/

ECHO_US :: 1 * SECOND // our choice: the longest wait

Echo :: struct {
	id, sequence: u16be,
	ended:        u64, // when, or 0
	by:           Address, // who responded
	result:       ipc.Ping_Result,
}

ping :: proc "contextless" (host: string) -> string {
	c := g_job.client.channel
	hops := u8(min(intrinsics.volatile_load(&c.hops), 255))
	to: [2]Address
	if problem := host_find(host, &to); problem != "" {
		return problem
	}
	if problem := route_ready(to[0]); problem != "" {
		return problem
	}
	echo := &g_job.echo
	echo^ = {id = u16be(random()), sequence = u16be(random())}
	sent := now()
	p: Packet
	if packet_begin(&p, to[0], PROTOCOL_ICMP if is_v4(to[0]) else PROTOCOL_ICMPV6, hops if hops != 0 else HOPS) {
		(^Icmp)(raw_data(p.body))^ = {type = 8 if is_v4(to[0]) else 128, id = echo.id, sequence = echo.sequence}
		intrinsics.mem_zero(raw_data(p.body[size_of(Icmp):]), 32)
		packet_send(&p, size_of(Icmp) + 32)
	}
	for echo.ended == 0 && now() < sent + ECHO_US {
		pump(sent + ECHO_US)
		if client_is_gone() {
			return GONE
		}
	}
	put_address(to[0])
	c.text_count = u32(copy(c.text[:], c.data[:g_job.data_count]))
	g_job.data_count = 0
	if echo.ended != 0 {
		put_address(echo.by)
	}
	c.status, c.taken = u32(echo.result), u32(echo.ended - sent if echo.ended != 0 else 0)
	return ""
}

// Tells the job that waits for the echo, if it is one of ours. Only the first response counts.
echo_ended :: proc "contextless" (sent: ^Icmp, by: Address, result: ipc.Ping_Result) {
	for j in g_jobs {
		if j != nil && j.sp != 0 && j.op == .Ping && sent.id == j.echo.id && sent.sequence == j.echo.sequence && j.echo.ended == 0 {
			j.echo.ended, j.echo.by, j.echo.result = now(), by, result
		}
	}
}
