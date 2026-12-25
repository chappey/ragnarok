package tests

import "core:slice"
import "core:testing"
import "../userspace/programs/net"
import "lib:crypto/certificate"

/*
Certificates that a server left out are fetched without TLS, so anybody on the way can answer. What comes must never be
kept unless it is what the authority gave out, or all later servers that need it would fail.
https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.2.1
*/

@(private="file")
g_places: map[string][]u8 // what answers there

@(private="file")
g_fetches: int

@(private="file")
place_fetch :: proc "contextless" (address: string, into: []u8) -> []u8 {
	g_fetches += 1
	context = {}
	return into[:copy(into, g_places[address])]
}

@(test)
net_keeps_only_real_issuers :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	defer {
		delete(g_places)
		g_places = nil
		net.g_issuers = {}
	}
	with :: proc(p: Plan, address: string) -> Plan {
		p := p
		place := der(0x30, der(0x30, der_text(0x06, "\x2b\x06\x01\x05\x05\x07\x30\x02"), der_text(0x86, address)))
		p.extensions = slice.concatenate([][][]u8{p.extensions, {extension("\x2b\x06\x01\x05\x05\x07\x01\x01", place)}}, context.temp_allocator)
		return p
	}
	U, X :: "http://a.example/middle", "http://x.example/"
	real := plan_middle()
	other_key, same_key, self := with(plan_middle(), X), with(plan_middle(), X), with(plan_middle(), X)
	other_key.key = 3 // the name of the authority, and a key of the one on the way
	same_key.signer = 3 // the name and the key of the authority, but nobody has signed that
	self.key, self.signer, self.issuer = 3, 3, "Middle"
	old := plan_middle()
	old.until = "250601000000Z"
	upper, lower := plan_middle(), plan_middle() // two, one below the other
	upper.subject, upper.key, upper.extensions = "Upper", 3, slice.clone([][]u8{authority(1), key_usage(0x04)}, context.temp_allocator)
	lower.issuer, lower.signer = "Upper", 3
	lower = with(lower, "http://a.example/upper")

	visit :: proc(o: ^Office, server: Plan, now := i64(NOW), more: ..Plan) -> (error: certificate.Error, fetches: int) {
		chain: [certificate.CHAIN_MOST][]u8
		chain[0] = sign(o, server)
		for p, i in more {
			chain[1 + i] = sign(o, p)
		}
		g_fetches = 0
		_, error = net.chain_complete(&chain, 1 + len(more), "www.example.com", now, o.roots, make([]u8, 3 * net.ISSUER_BYTES_MOST, context.temp_allocator), place_fetch)
		return error, g_fetches
	}
	kept :: proc() -> (count: int) {
		for &i in net.g_issuers {
			count += int(i.count > 0)
		}
		return
	}
	w := net_begin() // for the time
	defer net_end(w)
	server := with(plan_server(), U)

	// Somebody on the way answers for the authority, and leads to the real one, or not
	for false_one, i in ([]Plan{other_key, same_key, self, old}) {
		g_places[U], g_places[X] = sign(o, false_one), sign(o, real)
		error, _ := visit(o, server)
		testing.expectf(t, error != .None && kept() == 0, "false one %d: %v, %d kept", i, error, kept())
	}
	g_places[U] = nil // nobody answers
	error, fetches := visit(o, server)
	testing.expect(t, error == .Untrusted && fetches == 1 && kept() == 0)

	// Then the authority itself
	g_places[U] = sign(o, real)
	error, fetches = visit(o, server)
	testing.expect(t, error == .None && fetches == 1 && kept() == 1)
	g_places[U] = nil
	error, fetches = visit(o, server)
	testing.expect(t, error == .None && fetches == 0 && kept() == 1)
	error, fetches = visit(o, with(plan_server(), X)) // by what it is, not by where it was
	testing.expect(t, error == .None && fetches == 0)
	error, fetches = visit(o, server, NOW, other_key) // the server sends one that is false
	testing.expect(t, error == .None && fetches == 0 && kept() == 1)
	error, _ = visit(o, plan_server()) // it does not say that anything lacks, whatever we have
	testing.expect(t, error == .Untrusted)
	error, _ = visit(o, server, UNTIL_TIME + 1)
	testing.expect(t, error == .Expired)

	// Two that lack
	net.g_issuers = {}
	g_places[U], g_places["http://a.example/upper"] = sign(o, lower), sign(o, upper)
	error, fetches = visit(o, server)
	testing.expect(t, error == .None && fetches == 2 && kept() == 2)
	error, fetches = visit(o, server)
	testing.expect(t, error == .None && fetches == 0 && kept() == 2)
}

// One that says something now and then must not hold the job that waits for it.
@(test)
net_ends_what_never_ends :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	j := new(net.Job)
	defer free(j)
	net.g_job = j
	defer net.g_job = nil
	into: [16]u8
	j.end = net.now() + 10 * net.SECOND
	net_time_set(w, 10 * net.SECOND)
	net_server_says(w, 65535, {1})
	testing.expect(t, net.tcp_read(w.c, into[:]) == 1)
	net_time_set(w, 12 * net.SECOND) // it was silent for 2 s only, but that is all it had
	testing.expect(t, net.tcp_read(w.c, into[:]) == 0 && w.c.problem != "")
}
