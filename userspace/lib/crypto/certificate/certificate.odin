#+vet !unused-procedures
/*
Reads X.509 certificates and decides whether the chain a TLS server sent ends in a root we have and
names that server. It keeps nothing: the caller owns every byte, and what is returned points into it.
Revocation is not checked. Services 14; RFC 5280, 6: https://www.rfc-editor.org/rfc/rfc5280.html#section-6
*/
package certificate

CHAIN_MOST :: 8 // certificates looked at; what a server sends past them is ignored

Public_Key :: struct {
	kind:                     enum {Rsa, P256, P384},
	modulus, exponent, point: []u8, // slices of the certificate
}

// A trusted root: the DER of its name and of its SubjectPublicKeyInfo
Root :: struct {
	subject, key: []u8,
}

Error :: enum u8 {
	None,
	Malformed, // not a certificate, or not as RFC 5280 wants them
	Expired, // or not valid yet
	Wrong_Name,
	Untrusted, // no path to a root, or a certificate that may not be used as it is here
	Bad_Signature,
	Unsupported, // an algorithm, a key or a critical extension that we do not know
}

/*
The key of the server `server`, if `chain`, its certificate first, is good at `now`, seconds since
1970. The others may come in any order and include strangers, and the root is normally not among
them. RFC 8446, 4.4.2: https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.2
*/
chain_check :: proc "contextless" (chain: [][]u8, server: string, now: i64, roots: []Root) -> (key: Public_Key, error: Error) {
	count := min(len(chain), CHAIN_MOST)
	if count == 0 {
		return {}, .Malformed
	}
	all: [CHAIN_MOST]Certificate
	for i in 0 ..< count {
		all[i].error = certificate_read(chain[i], &all[i])
	}

	leaf := &all[0]
	switch {
	case leaf.error != .None:
		return {}, leaf.error
	case now < leaf.not_before || now > leaf.not_after:
		return {}, .Expired
	case !server_named(leaf.alt_names, server):
		return {}, .Wrong_Name
	case .Key_Usage in leaf.present && leaf.usage & USAGE_DIGITAL_SIGNATURE == 0:
		return {}, .Untrusted
	case .Purposes in leaf.present && !leaf.for_servers:
		return {}, .Untrusted
	}
	profile_check(leaf) or_return
	error = path_find(all[:count], now, roots)
	if error != .None {
		return {}, error
	}
	return leaf.key, .None
}

// The certificate at which a chain without a path to a root ends, and the URL that it names for its issuer: empty if it does
// not. Check what is downloaded from there with is_issuer. RFC 5280, 4.2.2.1
issuer_lacking :: proc "contextless" (chain: [][]u8, now: i64) -> (at: int, url: string) {
	count := min(len(chain), CHAIN_MOST)
	all: [CHAIN_MOST]Certificate
	for i in 0 ..< count {
		all[i].error = certificate_read(chain[i], &all[i])
	}
	seen := bit_set[0 ..< CHAIN_MOST]{0}
	walk: for count > 0 {
		for i in 1 ..< count {
			if i not_in seen && issued_by(&all[at], &all[i], now) {
				at = i
				seen += {i}
				continue walk
			}
		}
		return at, all[at].issuer_url
	}
	return
}

// Whether `issuer` signed `child` and is allowed to. Comparing names is not enough, as anybody can make a certificate with any name.
is_issuer :: proc "contextless" (issuer, child: []u8, now: i64) -> bool {
	above, below: Certificate
	above.error = certificate_read(issuer, &above)
	below.error = certificate_read(child, &below)
	return below.error == .None && issued_by(&below, &above, now)
}

@(private)
issued_by :: proc "contextless" (child, issuer: ^Certificate, now: i64) -> bool {
	return string(issuer.subject) == string(child.issuer) && issuer_check(issuer, 0, now) == .None && signature_check(child, issuer.key) == .None
}

/*
Looks for a path from all[0] to a root. Two things depend on the way to a certificate: how many
intermediates are below it, and their names, which an issuer above may not allow. Each certificate is
taken once, by the shortest way that all issuers on it allow, so at most CHAIN_MOST * CHAIN_MOST
signatures are checked among them, whatever names and loops the server made up. What is lost is a path
that needs a longer way to a certificate because of the constraints of one further up.

Where there is no path, the error is the first reason a certificate with the right name was not good.
*/
path_find :: proc "contextless" (all: []Certificate, now: i64, roots: []Root) -> (error: Error) {
	error = .Untrusted
	note :: proc "contextless" (error: ^Error, why: Error) {
		if error^ == .Untrusted {
			error^ = why
		}
	}

	below: [CHAIN_MOST]int // intermediates between the first certificate and this one
	child: [CHAIN_MOST]int // the one that it was reached from
	compared_left := COMPARED_MOST
	reached, taken: bit_set[0 ..< CHAIN_MOST]
	reached = {0}
	for {
		at := -1
		for i in 0 ..< len(all) {
			if i in reached && i not_in taken && (at < 0 || below[i] < below[at]) {
				at = i
			}
		}
		if at < 0 {
			return
		}
		taken += {at}
		c := &all[at]

		for root in roots {
			if string(root.subject) != string(c.issuer) {
				continue
			}
			key, why := key_read(root.key)
			if why == .None {
				why = signature_check(c, key)
			}
			if why == .None {
				return .None
			}
			note(&error, why)
		}

		// RFC 5280, 6.1.4: a certificate issued to its own issuer's name does not count.
		next := below[at] + (1 if at != 0 && string(c.issuer) != string(c.subject) else 0)
		for j in 1 ..< len(all) {
			issuer := &all[j]
			// Names are compared as they are encoded; RFC 5280, 7.1 allows more, and no chain of a
			// public server needs it.
			if j in taken || string(issuer.subject) != string(c.issuer) || (j in reached && below[j] <= next) {
				continue
			}
			why := issuer_check(issuer, next, now)
			if why == .None {
				why = signature_check(c, issuer.key)
			}
			if why == .None {
				why = constraints_check(issuer, all, child[:], at, &compared_left)
			}
			if why != .None {
				note(&error, why)
				continue
			}
			reached += {j}
			below[j], child[j] = next, at
		}
	}
}

// Whether a certificate may sign another that has `below` intermediates under it.
// RFC 5280, 6.1.4: https://www.rfc-editor.org/rfc/rfc5280.html#section-6.1.4
issuer_check :: proc "contextless" (c: ^Certificate, below: int, now: i64) -> Error {
	switch {
	case c.error != .None:
		return c.error
	case now < c.not_before || now > c.not_after:
		return .Expired
	case c.version != 3 || !c.is_ca:
		return .Untrusted
	case .Key_Usage in c.present && c.usage & USAGE_CERTIFICATE_SIGN == 0:
		return .Untrusted
	case c.path_length >= 0 && below > c.path_length:
		return .Untrusted
	case .Purposes in c.present && !c.for_servers: // an issuer limited to other purposes
		return .Untrusted
	}
	return profile_check(c)
}

// What every certificate on a path must have, beyond what it takes to read it. Roots are not held to it: we only have
// their names and keys, and some that everybody trusts have 0 as their serial number.
// RFC 5280, 4: https://www.rfc-editor.org/rfc/rfc5280.html#section-4
profile_check :: proc "contextless" (c: ^Certificate) -> Error {
	SERIAL_BYTES_MOST :: 20 // 4.1.2.2
	NOBODY :: "\x30\x00" // a Name without parts

	number := Der{data = c.serial}
	serial := der_unsigned(&number)
	switch {
	case number.failed || len(serial) > SERIAL_BYTES_MOST || string(serial) == "\x00":
		return .Malformed
	case string(c.issuer) == NOBODY: // 4.1.2.4
		return .Malformed
	case string(c.subject) == NOBODY && .Alt_Name not_in c.critical: // 4.1.2.6
		return .Malformed
	case len(c.issuer_key) == 0 && string(c.issuer) != string(c.subject): // 4.2.1.1, where only those that sign themselves may lack it
		return .Malformed
	case c.is_ca && .Subject_Key not_in c.present: // 4.2.1.2
		return .Malformed
	case !c.is_ca && c.usage & USAGE_CERTIFICATE_SIGN != 0: // 4.2.1.9
		return .Malformed
	}
	return .None
}
