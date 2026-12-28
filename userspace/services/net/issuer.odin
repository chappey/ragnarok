package net

import "lib:crypto/certificate"
import "lib:net/url"

/*
Certificates that a server should have sent and did not. Its own says where that of its issuer is. That is fetched
without TLS, so anybody on the way can answer. What comes only counts if it has signed the one below it, whether it was
fetched now or kept from before. So where it came from says nothing, and nobody can put a false one in its place.
https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.2.1. Services 10.10
*/

ISSUERS           :: 8 // our choice: servers that need this are few
ISSUERS_LACKING   :: 3 // our choice, for one server: nearly always it is one
ISSUER_BYTES_MOST :: 4096 // our choice: they have 1 to 2 KiB
ISSUER_US         :: 10 * SECOND // our choice, for all of one, as the server waits meanwhile

Issuer :: struct {
	data:  [ISSUER_BYTES_MOST]u8,
	count: int,
	used:  u64,
}

g_issuers: [ISSUERS]Issuer // only those that were on a path to a root

// As certificate.chain_check, for a chain of which the server has sent `sent`. If it has no path to a root, those that
// lack are added behind them, with their bytes in `room`.
chain_complete :: proc "contextless" (chain: ^[certificate.CHAIN_MOST][]u8, sent: int, name: string, now: i64, roots: []certificate.Root, room: []u8, fetch: proc "contextless" (address: string, into: []u8) -> []u8) -> (key: certificate.Public_Key, error: certificate.Error) {
	key, error = certificate.chain_check(chain[:sent], name, now, roots)
	count, rest := sent, room
	// Bad_Signature: it sent one that only has the right name, such as that from before its issuer had a new key
	for (error == .Untrusted || error == .Bad_Signature) && count < min(len(chain), sent + ISSUERS_LACKING) {
		at, address := certificate.issuer_lacking(chain[:count], now)
		if address == "" {
			return
		}
		one := issuer_kept(chain[at], now, rest)
		if len(one) == 0 {
			one = fetch(address, rest[:min(len(rest), ISSUER_BYTES_MOST)])
			if !certificate.is_issuer(one, chain[at], now) {
				return
			}
		}
		chain[count] = one
		count += 1
		rest = rest[len(one):]
		key, error = certificate.chain_check(chain[:count], name, now, roots)
	}
	if error == .None { // each has signed the one before it, and a root the last
		for one in chain[sent:count] {
			issuer_keep(one)
		}
	}
	return
}

@(private="file")
issuer_kept :: proc "contextless" (child: []u8, unix: i64, into: []u8) -> []u8 {
	for &i in g_issuers {
		if i.count > 0 && certificate.is_issuer(i.data[:i.count], child, unix) {
			i.used = now()
			return into[:copy(into, i.data[:i.count])]
		}
	}
	return nil
}

@(private="file")
issuer_keep :: proc "contextless" (data: []u8) {
	row := &g_issuers[0]
	for &i in g_issuers {
		if string(i.data[:i.count]) == string(data) {
			return
		}
		if i.used < row.used {
			row = &i
		}
	}
	row.count, row.used = copy(row.data[:], data), now()
}

// Whatever is at that address, or nothing. The job has not sent its request yet, so the places for a response are free.
issuer_fetch :: proc "contextless" (address: string, into: []u8) -> []u8 {
	to, ok := url.parse(address)
	if !ok || to.secure || to.port != 80 || len(address) > url.BYTES_MOST || len(to.host) > NAME_BYTES_MOST {
		return nil
	}

	// Any server can name any host here, so it must not be one at home.
	j, r := g_job, &g_job.response
	c, stream, secure, is_public, end := r.c, r.stream, r.secure, j.is_public, j.end
	j.is_public, j.end = true, now() + ISSUER_US
	defer {
		r.c, r.stream, r.secure, r.heard, j.is_public, j.end = c, stream, secure, false, is_public, end
		r.at, r.count, r.head_count = 0, 0, 0
	}
	connection, problem := host_connect(to.host, to.port)
	if problem != "" {
		return nil
	}
	defer tcp_close(connection)
	r.c, r.stream, r.secure = connection, nil, false
	r.at, r.count, r.header_left, r.stays = 0, 0, HEADER_BYTES_MOST, false
	size := 0
	for part in ([?]string{"GET ", "/" if to.path == "" || to.path[0] != '/' else "", to.path, " HTTP/1.1\r\nHost: "}) {
		out_put(r, &size, part)
	}
	authority_put(r, &size, to)
	out_put(r, &size, "\r\nAccept: */*\r\nConnection: close\r\n\r\n")
	tcp_write(connection, r.out[:size])
	head: Head
	head, problem = head_read(r)
	if problem != "" || head.status != 200 || head.packing != .None {
		return nil
	}
	j.body = {chunked = head.chunked, to_end = !head.chunked && head.length < 0, room = i64(len(into)), left = max(head.length, 0)}
	if j.body.to_end {
		j.body.left = i64(len(into))
	}
	count := 0
	for part := body_next(); len(part) > 0; part = body_next() {
		if len(part) > len(into) - count {
			return nil
		}
		count += copy(into[count:], part)
	}
	return into[:count] if j.body.problem == "" else nil
}
