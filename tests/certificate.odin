package tests

import "core:crypto/ecdsa"
import "core:crypto/rsa"
import "core:slice"
import "core:testing"
import "lib:crypto/certificate"
import "lib:crypto/hash"

/*
Whom TLS trusts. Certificates are made here, piece by piece, and signed by core, so that each one can be wrong in one way.
What has to come out is what RFC 5280 and RFC 9525 say, and where ours is stricter, services 14.
https://www.rfc-editor.org/rfc/rfc5280.html#section-6.1
*/

NOW        :: 1767225600 // 2026-01-01
FROM       :: "250101000000Z"
UNTIL      :: "270101000000Z"
FROM_TIME  :: 1735689600
UNTIL_TIME :: 1798761600

// Object identifiers, https://www.rfc-editor.org/rfc/rfc5280.html#appendix-A
KEY_USAGE        :: "\x55\x1d\x0f"
ALT_NAME         :: "\x55\x1d\x11"
CONSTRAINTS      :: "\x55\x1d\x13"
NAME_CONSTRAINTS :: "\x55\x1d\x1e"
POLICIES         :: "\x55\x1d\x20"
PURPOSES         :: "\x55\x1d\x25"
UNKNOWN          :: "\x55\x1d\x63" // nothing has this one
FOR_SERVERS      :: "\x2b\x06\x01\x05\x05\x07\x03\x01"
FOR_CLIENTS      :: "\x2b\x06\x01\x05\x05\x07\x03\x02"
FOR_ANYTHING     :: "\x55\x1d\x25\x00"

extension :: proc(id: string, value: []u8, critical := false) -> []u8 {
	return der(0x30, der_text(0x06, id), der(0x01, {0xFF}) if critical else nil, der(0x04, value))
}

alt_names :: proc(names: ..string) -> []u8 {
	list := make([dynamic]u8, context.temp_allocator)
	for name in names {
		append(&list, ..der_text(0x82, name))
	}
	return extension(ALT_NAME, der(0x30, list[:]))
}

authority :: proc(path_length := -1) -> []u8 {
	return extension(CONSTRAINTS, der(0x30, der(0x01, {0xFF}), der(0x02, {u8(path_length)}) if path_length >= 0 else nil), true)
}

key_usage :: proc(bits: u8) -> []u8 { // the first bit of the specification is the highest
	unused: u8
	for b := bits; b & 1 == 0; b >>= 1 {
		unused += 1
	}
	return extension(KEY_USAGE, der(0x03, {unused, bits}), true)
}

purposes :: proc(id: string) -> []u8 {
	return extension(PURPOSES, der(0x30, der_text(0x06, id)))
}

directory_name :: proc(name: string) -> []u8 {
	return der(0x30, der(0x31, der(0x30, der_text(0x06, "\x55\x04\x03"), der_text(0x0C, name))))
}

SIGNING_EC256   :: "\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02"
SIGNING_EC384   :: "\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x03"
SIGNING_EC512   :: "\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x04"
SIGNING_EC_SHA1 :: "\x06\x07\x2a\x86\x48\xce\x3d\x04\x01"
SIGNING_RSA256  :: "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0b\x05\x00"
SIGNING_RSA512  :: "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0d\x05\x00"

Signer :: struct {
	ec:   ecdsa.Private_Key,
	rsa:  Rsa_Signer,
	is_rsa: bool,
	info: []u8, // SubjectPublicKeyInfo
}

// One certificate, before it is signed
Plan :: struct {
	subject, issuer: string,
	key, signer:     int,
	from, until:     string, // a UTCTime
	extensions:      [][]u8,
	version:         int,
	algorithm:       string,
	outer:           string, // what the algorithm is outside of what is signed, if it is another
	info:            []u8, // the key, if it is none of ours
	tail:            []u8, // more at the end of what is signed
	pss_hash:        hash.Kind, // for an RSA key, and only with a salt
	pss_salt:        int,
}

// Keys 0 to 3 are on P-256, 4 is on P-384 and 5 is of RSA. Root 0 has key 0 and the name "Root".
Office :: struct {
	signers: [6]Signer,
	roots:   []certificate.Root,
	dice:    Dice,
}

office_make :: proc(o: ^Office) {
	for &s, i in o.signers {
		if i == 5 {
			s.is_rsa = true
			rsa_signer_make(&s.rsa)
			key := der(0x30, der(0x02, {0}, s.rsa.modulus[:]), der(0x02, RSA_EXPONENT[:]))
			s.info = der(0x30, der(0x30, der_text(0x06, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01"), der(0x05)), der(0x03, {0}, key))
			continue
		}
		public: [97]u8
		size := 48 if i == 4 else 32
		assert(ecdsa.private_key_set_bytes(&s.ec, .SECP384R1 if i == 4 else .SECP256R1, roll_bytes(&o.dice, size)))
		ecdsa.private_key_public_bytes(&s.ec, public[:2 * size + 1])
		s.info = key_info("\x2b\x81\x04\x00\x22" if i == 4 else "\x2a\x86\x48\xce\x3d\x03\x01\x07", public[:2 * size + 1])
	}
	o.roots = make([]certificate.Root, 2, context.temp_allocator)
	o.roots[0] = {directory_name("Root"), o.signers[0].info}
	o.roots[1] = {directory_name("RSA Root"), o.signers[5].info}
}

key_info :: proc(curve_id: string, point: []u8) -> []u8 {
	return der(0x30, der(0x30, der_text(0x06, "\x2a\x86\x48\xce\x3d\x02\x01"), der_text(0x06, curve_id)), der(0x03, {0}, point))
}

plan_server :: proc() -> Plan {
	extensions := slice.clone([][]u8{alt_names("www.example.com"), key_usage(0x80), purposes(FOR_SERVERS)}, context.temp_allocator)
	return {"", "Middle", 1, 2, FROM, UNTIL, extensions, 3, SIGNING_EC256, "", nil, nil, {}, 0}
}

plan_middle :: proc() -> Plan {
	extensions := slice.clone([][]u8{authority(0), key_usage(0x04)}, context.temp_allocator)
	return {"Middle", "Root", 2, 0, FROM, UNTIL, extensions, 3, SIGNING_EC256, "", nil, nil, {}, 0}
}

sign :: proc(o: ^Office, p: Plan) -> []u8 {
	list := slice.concatenate(p.extensions, context.temp_allocator)
	signed := der(0x30,
		der(0xA0, der(0x02, {u8(p.version - 1)})) if p.version > 1 else nil,
		der(0x02, {0x11}),
		der_text(0x30, p.algorithm),
		directory_name(p.issuer),
		der(0x30, der_text(0x17, p.from), der_text(0x17, p.until)),
		directory_name(p.subject),
		p.info if p.info != nil else o.signers[p.key].info,
		der(0xA3, der(0x30, list)) if p.extensions != nil else nil,
		p.tail)
	s := &o.signers[p.signer]
	kind := CORE_HASHES[.Sha256]
	switch p.algorithm {
	case SIGNING_EC384:                 kind = .SHA384
	case SIGNING_EC512, SIGNING_RSA512: kind = .SHA512
	case SIGNING_EC_SHA1:               kind = .Insecure_SHA1
	}
	signature: []u8
	if s.is_rsa && p.pss_salt > 0 {
		signature = make([]u8, 256, context.temp_allocator)
		assert(rsa.sign_pss(&s.rsa.key, CORE_HASHES[p.pss_hash], p.pss_salt, signed, signature))
	} else if s.is_rsa {
		signature = make([]u8, 256, context.temp_allocator)
		assert(rsa.sign_pkcs1(&s.rsa.key, kind, signed, signature))
	} else {
		ok: bool
		signature, ok = ecdsa.sign_asn1(&s.ec, kind, signed, context.temp_allocator, deterministic = true)
		assert(ok)
	}
	return der(0x30, signed, der_text(0x30, p.outer if p.outer != "" else p.algorithm), der(0x03, {0}, signature))
}

// What comes of a chain of these
judge :: proc(o: ^Office, plans: ..Plan, name := "www.example.com", now := i64(NOW)) -> certificate.Error {
	chain := make([dynamic][]u8, context.temp_allocator)
	for p in plans {
		append(&chain, sign(o, p))
	}
	_, error := certificate.chain_check(chain[:], name, now, o.roots)
	return error
}

want :: proc(t: ^testing.T, got, wanted: certificate.Error, what: string, loc := #caller_location) {
	testing.expectf(t, got == wanted, "%s: %v and not %v", what, got, wanted, loc = loc)
}

@(test)
certificate_paths :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	server, middle := plan_server(), plan_middle()
	stranger := Plan{"Stranger", "Nobody", 3, 3, FROM, UNTIL, {authority()}, 3, SIGNING_EC256, "", nil, nil, {}, 0}
	root := Plan{"Root", "Root", 0, 0, FROM, UNTIL, {authority()}, 3, SIGNING_EC256, "", nil, nil, {}, 0}

	want(t, judge(o, server, middle), .None, "a server and one intermediate")
	want(t, judge(o, server, stranger, root, middle), .None, "with others, in another order")
	want(t, judge(o, server), .Untrusted, "without its intermediate")
	want(t, judge(o, server, stranger), .Untrusted, "with a stranger only")
	want(t, judge(o), .Malformed, "nothing")
	want(t, judge(o, middle, server), .Wrong_Name, "the server not first")
	key, error := certificate.chain_check([][]u8{sign(o, server), sign(o, middle)}, "www.example.com", NOW, o.roots)
	testing.expect(t, error == .None && key.kind == .P256)
	_, error = certificate.chain_check([][]u8{sign(o, server), sign(o, middle)}, "www.example.com", NOW, nil)
	want(t, error, .Untrusted, "without any root")

	direct := server
	direct.issuer, direct.signer = "Root", 0
	want(t, judge(o, direct), .None, "a server right below the root")
	for algorithm in ([]string{SIGNING_EC384, SIGNING_EC512}) {
		direct.algorithm = algorithm
		want(t, judge(o, direct), .None, "another hash")
	}
	direct.issuer, direct.signer = "RSA Root", 5
	for algorithm in ([]string{SIGNING_RSA256, SIGNING_RSA512}) {
		direct.algorithm = algorithm
		want(t, judge(o, direct), .None, "an RSA root")
	}
	mixed, large := server, middle
	mixed.signer, large.key = 4, 4
	want(t, judge(o, mixed, large), .None, "an intermediate on P-384")

	// Right names with wrong keys
	forged := server
	forged.signer = 3
	want(t, judge(o, forged, middle), .Bad_Signature, "a server that somebody else signed")
	forged = middle
	forged.signer = 3
	want(t, judge(o, server, forged), .Bad_Signature, "an intermediate that somebody else signed")
	own := root // a root of the attacker, with the name of ours
	own.key, own.signer = 3, 3
	forged.issuer = "Root"
	want(t, judge(o, server, forged, own), .Bad_Signature, "a root that the server made up")
	alone := server
	alone.subject, alone.issuer, alone.signer = "Alone", "Alone", 1
	want(t, judge(o, alone), .Untrusted, "a server that signs itself")

	// Two that sign each other lead nowhere, and it ends.
	a, b := middle, middle
	a.issuer, a.signer = "Other", 3
	b.subject, b.issuer, b.key, b.signer = "Other", "Middle", 3, 2
	want(t, judge(o, server, a, b), .Untrusted, "a loop")
}

// https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1.2.5: both ends are in it.
@(test)
certificate_times :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	server, middle := plan_server(), plan_middle()
	want(t, judge(o, server, middle, now = FROM_TIME), .None, "the first second")
	want(t, judge(o, server, middle, now = FROM_TIME - 1), .Expired, "a second before")
	want(t, judge(o, server, middle, now = UNTIL_TIME), .None, "the last second")
	want(t, judge(o, server, middle, now = UNTIL_TIME + 1), .Expired, "a second after")
	old := middle
	old.until = "251231235959Z"
	want(t, judge(o, server, old), .Expired, "an intermediate that is over")
	old.until = "260101000000Z"
	want(t, judge(o, server, old), .None, "one that is just not over")
	early := middle
	early.from = "260101000001Z"
	want(t, judge(o, server, early), .Expired, "one that begins in a second")

	wide := server // of two digits, 49 is 2049 and 50 is 1950
	wide.from, wide.until = "500101000000Z", "491231235959Z"
	want(t, judge(o, wide, middle), .None, "1950 to 2049")
	for bad in ([]string{"", "2601010000Z", "260101000000", "260101000000+0100", "261301000000Z", "260230000000Z", "260101240000Z", "26010100000xZ"}) {
		wide.until = bad
		want(t, judge(o, wide, middle), .Malformed, bad)
	}
}

// https://www.rfc-editor.org/rfc/rfc9525.html#section-6.3
@(test)
certificate_names :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	Case :: struct {presented, asked: string, good: bool}
	cases := [?]Case {
		{"example.com", "example.com", true},
		{"EXAMPLE.com", "example.COM", true},
		{"example.com", "www.example.com", false},
		{"www.example.com", "example.com", false},
		{"example.com", "badexample.com", false},
		{"example.com", "example.com.evil.net", false},
		{"example.com\x00.evil.net", "example.com", false},
		{"*.example.com", "www.example.com", true},
		{"*.example.com", "WWW.Example.com", true},
		{"*.example.com", "example.com", false},
		{"*.example.com", "a.b.example.com", false},
		{"*.example.com", ".example.com", false},
		{"w*.example.com", "www.example.com", false},
		{"www.*.com", "www.example.com", false},
		{"*.*.com", "www.example.com", false},
		{"*.com", "example.com", false}, // ours: two labels have to follow
		{"*", "localhost", false},
		{"*.", "localhost", false},
		{"192.0.2.1", "192.0.2.1", false}, // addresses are no names. RFC 9525, 6.5
		{"*.0.2.1", "192.0.2.1", false},
		{"", "", false},
	}
	middle, server := plan_middle(), plan_server()
	server.extensions[0] = alt_names("elsewhere.net", "")
	for c in cases {
		server.extensions[0] = alt_names("elsewhere.net", c.presented)
		want(t, judge(o, server, middle, name = c.asked), .None if c.good else .Wrong_Name, c.presented)
	}
	server.extensions[0] = extension(ALT_NAME, der(0x30, der(0x87, {192, 0, 2, 1}), der_text(0x81, "www.example.com"), der_text(0x86, "www.example.com")))
	want(t, judge(o, server, middle), .Wrong_Name, "the name as an address of mail and of a page")
	server.extensions = server.extensions[1:]
	server.subject = "www.example.com"
	want(t, judge(o, server, middle), .Wrong_Name, "the name in the subject only")
}

// https://www.rfc-editor.org/rfc/rfc5280.html#section-6.1.4 and #section-4.2.1
@(test)
certificate_rights :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	server, middle := plan_server(), plan_middle()
	NAMES := alt_names("www.example.com")

	issuers := [?]struct {extensions: [][]u8, good: bool, what: string} {
		{{authority()}, true, "an authority"},
		{{authority(), purposes(FOR_SERVERS)}, true, "one for servers"},
		{{authority(), purposes(FOR_ANYTHING)}, true, "one for anything"},
		{{authority(), key_usage(0x86)}, true, "one that also signs lists"},
		{{key_usage(0x04)}, false, "one that does not say so"},
		{{extension(CONSTRAINTS, der(0x30), true)}, false, "one that says it is none"},
		{{NAMES, key_usage(0x80), purposes(FOR_SERVERS)}, false, "another server"},
		{{authority(), key_usage(0x02)}, false, "one that only signs lists"},
		{{authority(), key_usage(0x80)}, false, "one that signs no certificates"},
		{{authority(), purposes(FOR_CLIENTS)}, false, "one for clients"},
		{nil, false, "one without extensions"},
	}
	for one in issuers {
		middle.extensions = one.extensions
		want(t, judge(o, server, middle), .None if one.good else .Untrusted, one.what)
	}
	middle.extensions, middle.version = nil, 1
	want(t, judge(o, server, middle), .Untrusted, "one of version 1")
	middle = plan_middle()

	servers := [?]struct {extensions: [][]u8, good: bool, what: string} {
		{{NAMES}, true, "a server that says nothing"},
		{{NAMES, purposes(FOR_ANYTHING)}, true, "a server for anything"},
		{{NAMES, key_usage(0xA0)}, true, "a server that also takes keys"},
		{{NAMES, key_usage(0x20)}, false, "a server that signs nothing"},
		{{NAMES, purposes(FOR_CLIENTS)}, false, "a client"},
	}
	for one in servers {
		server.extensions = one.extensions
		want(t, judge(o, server, middle), .None if one.good else .Untrusted, one.what)
	}
	server = plan_server()

	// Root, Upper, Middle, server: one intermediate is below Upper.
	upper := Plan{"Upper", "Root", 3, 0, FROM, UNTIL, {authority(1)}, 3, SIGNING_EC256, "", nil, nil, {}, 0}
	middle.issuer, middle.signer = "Upper", 3
	want(t, judge(o, server, middle, upper), .None, "one below, and one is allowed")
	upper.extensions = {authority(0)}
	want(t, judge(o, server, middle, upper), .Untrusted, "one below, and none is allowed")
	upper.extensions = {authority()}
	want(t, judge(o, server, middle, upper), .None, "one below, and no limit")
	// One that an authority gave itself, for a new key, does not count.
	middle.subject, middle.issuer = "Upper", "Upper"
	server.issuer = "Upper"
	upper.extensions = {authority(0)}
	want(t, judge(o, server, middle, upper), .None, "a new key of the same authority")
}

// https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2
@(test)
certificate_extensions :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	with :: proc(p: Plan, more: ..[]u8) -> Plan {
		p := p
		p.extensions = slice.concatenate([][][]u8{p.extensions, more}, context.temp_allocator)
		return p
	}
	server, middle := plan_server(), plan_middle()
	limits := der(0x30, der(0xA0, der(0x30, der_text(0x82, "example.com"))))
	policies := der(0x30, der(0x30, der_text(0x06, "\x67\x81\x0c\x01\x02\x01")))
	more := [?]struct {extension: []u8, wanted: certificate.Error, what: string} {
		{extension(UNKNOWN, {1, 2, 3}), .None, "an unknown one"},
		{extension(UNKNOWN, {1, 2, 3}, true), .Unsupported, "an unknown one that is critical"},
		{extension(POLICIES, policies, true), .None, "policies"},
		{extension(NAME_CONSTRAINTS, limits, true), .Unsupported, "limits of names"}, // ours: nobody is trusted who has them
		{extension(NAME_CONSTRAINTS, limits), .Unsupported, "limits of names that are not critical"},
		{key_usage(0x84), .Malformed, "a second one of the same kind"},
		{der(0x30, der_text(0x06, UNKNOWN)), .Malformed, "one without a value"},
		{der(0x30, der_text(0x06, UNKNOWN), der(0x01, {1}), der(0x04)), .Malformed, "one that is half critical"},
		{der(0x30), .Malformed, "an empty one"},
	}
	for m in more {
		want(t, judge(o, with(server, m.extension), middle), m.wanted, m.what)
		want(t, judge(o, server, with(middle, m.extension)), m.wanted, m.what)
	}

	// What must be there once is read as a whole.
	twice := slice.concatenate([][]u8{der(0x03, {7, 0x80}), {5, 0}}, context.temp_allocator)
	for value in ([][]u8{nil, der(0x30), der(0x03), der(0x03, {0}), der(0x03, {8, 0x80}), der(0x03, {1, 0x81}), der(0x02, {7, 0x80}), twice}) {
		bad := server
		bad.extensions = {alt_names("www.example.com"), extension(KEY_USAGE, value)}
		want(t, judge(o, bad, middle), .Malformed, "a key usage that makes no sense")
	}
}

// RSASSA-PSS says in the certificate which hashes and which salt it has, and we take the three ways that TLS has names for.
// https://www.rfc-editor.org/rfc/rfc8017.html#appendix-A.2.3
@(test)
certificate_pss :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	algorithm :: proc(digest, mask: hash.Kind, salt: int, null := true) -> string {
		ids := [hash.Kind]string {
			.Sha256 = "\x60\x86\x48\x01\x65\x03\x04\x02\x01",
			.Sha384 = "\x60\x86\x48\x01\x65\x03\x04\x02\x02",
			.Sha512 = "\x60\x86\x48\x01\x65\x03\x04\x02\x03",
		}
		end := der(0x05) if null else nil
		first := der(0xA0, der(0x30, der_text(0x06, ids[digest]), end))
		second := der(0xA1, der(0x30, der_text(0x06, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x08"), der(0x30, der_text(0x06, ids[mask]), end)))
		fields := der(0x30, first, second, der(0xA2, der(0x02, {u8(salt)})))
		return string(slice.concatenate([][]u8{der_text(0x06, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0a"), fields}, context.temp_allocator))
	}
	server := plan_server()
	server.issuer, server.signer = "RSA Root", 5
	for kind in hash.Kind {
		size := hash.digest_bytes(kind)
		server.pss_hash, server.pss_salt = kind, size
		server.algorithm = algorithm(kind, kind, size)
		want(t, judge(o, server), .None, "PSS")
		server.algorithm = algorithm(kind, kind, size, false)
		want(t, judge(o, server), .None, "PSS without NULL")
		other := hash.Kind.Sha384 if kind != .Sha384 else .Sha256
		server.algorithm = algorithm(kind, other, size)
		want(t, judge(o, server), .Unsupported, "PSS with two hashes")
		server.algorithm = algorithm(other, other, hash.digest_bytes(other))
		want(t, judge(o, server), .Bad_Signature, "PSS that is of another hash")
		server.pss_salt = 20
		server.algorithm = algorithm(kind, kind, 20)
		want(t, judge(o, server), .Unsupported, "PSS with a short salt")
		server.algorithm = algorithm(kind, kind, size)
		want(t, judge(o, server), .Bad_Signature, "PSS with another salt than it says")
	}
	server.algorithm = "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x0a\x30\x00" // what is left out means SHA-1
	want(t, judge(o, server), .Unsupported, "PSS with SHA-1")
}

// What is not a certificate, or has what we do not know
@(test)
certificate_shapes :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	server, middle := plan_server(), plan_middle()

	bad := server
	bad.algorithm = SIGNING_EC_SHA1
	want(t, judge(o, bad, middle), .Unsupported, "SHA-1")
	bad = server
	bad.outer = SIGNING_EC384
	want(t, judge(o, bad, middle), .Malformed, "two algorithms") // RFC 5280, 4.1.1.2
	bad = server
	bad.tail = {5, 0}
	want(t, judge(o, bad, middle), .Malformed, "more than there is")
	bad = server
	bad.version = 2
	want(t, judge(o, bad, middle), .Malformed, "extensions in version 2")
	bad.version = 4
	want(t, judge(o, bad, middle), .Malformed, "version 4")

	keys := [?]struct {info: []u8, wanted: certificate.Error, what: string} {
		{key_info("\x2b\x81\x04\x00\x23", make([]u8, 133, context.temp_allocator)), .Unsupported, "P-521"},
		{key_info("\x2a\x86\x48\xce\x3d\x03\x01\x07", slice.concatenate([][]u8{{2}, make([]u8, 32, context.temp_allocator)}, context.temp_allocator)), .Unsupported, "a compressed point"},
		{key_info("\x2a\x86\x48\xce\x3d\x03\x01\x07", zero_key(48)), .Unsupported, "a point of P-384 on P-256"},
		{der(0x30, der(0x30, der_text(0x06, "\x2b\x65\x70")), der(0x03, {0}, make([]u8, 32, context.temp_allocator))), .Unsupported, "Ed25519"},
		{rsa_info(128), .Unsupported, "1024 bits of RSA"},
		{rsa_info(256), .None, "2048 bits of RSA"},
		{rsa_info(513), .Unsupported, "4104 bits of RSA"},
		{der(0x30), .Malformed, "no key"},
	}
	for k in keys {
		bad = server
		bad.info = k.info
		want(t, judge(o, bad, middle), k.wanted, k.what)
	}

	whole, above := sign(o, server), sign(o, middle)
	look :: proc(o: ^Office, one, above: []u8) -> certificate.Error {
		_, error := certificate.chain_check([][]u8{one, above}, "www.example.com", NOW, o.roots)
		return error
	}
	want(t, look(o, whole, above), .None, "the whole")
	for count in 0 ..< len(whole) {
		want(t, look(o, whole[:count], above), .Malformed, "a part")
	}
	want(t, look(o, slice.concatenate([][]u8{whole, {0}}, context.temp_allocator), above), .Malformed, "a byte more")
	// Lengths in other forms: longer than need be, without an end, and too long to count. RFC 5280, 4.1 wants DER.
	body := whole[4:]
	n := len(body)
	for header in ([][]u8{{0x30, 0x83, 0, u8(n >> 8), u8(n)}, {0x30, 0x80}, {0x30, 0x84, 0, 0, u8(n >> 8), u8(n)}, {0x30, 0xFF}, {0x30, 0x83, 0xFF, 0xFF, 0xFF}, {0x3F, 0x82, u8(n >> 8), u8(n)}, {0x31, 0x82, u8(n >> 8), u8(n)}}) {
		want(t, look(o, slice.concatenate([][]u8{header, body, []u8{0, 0} if header[1] == 0x80 else nil}, context.temp_allocator), above), .Malformed, "another length")
	}

	// Nothing that is changed is good, in whichever of the two it is, and nothing breaks.
	for round in 0 ..< 400 {
		one, two := slice.clone(whole, context.temp_allocator), slice.clone(above, context.temp_allocator)
		target, before := one if round % 2 == 0 else two, whole if round % 2 == 0 else above
		if round % 3 == 0 {
			target[roll(&o.dice, len(target))] ~= 1 << uint(roll(&o.dice, 8))
		} else {
			damage(&o.dice, target)
		}
		if !slice.equal(target, before) {
			testing.expectf(t, look(o, one, two) != .None, "takes what was changed in round %d", round)
		}
	}
}

rsa_info :: proc(size: int) -> []u8 {
	modulus := slice.repeat([]u8{0xAB}, size, context.temp_allocator)
	key := der(0x30, der(0x02, {0}, modulus), der(0x02, RSA_EXPONENT[:]))
	return der(0x30, der(0x30, der_text(0x06, "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01"), der(0x05)), der(0x03, {0}, key))
}

// Where a chain that ends too early says that it goes on. https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.2.1
@(test)
certificate_issuer_places :: proc(t: ^testing.T) {
	o := new(Office, context.temp_allocator)
	office_make(o)
	access :: proc(method, name: string, tag := u8(0x86)) -> []u8 {
		return der(0x30, der_text(0x06, method), der_text(tag, name))
	}
	ISSUERS :: "\x2b\x06\x01\x05\x05\x07\x30\x02"
	OCSP :: "\x2b\x06\x01\x05\x05\x07\x30\x01"
	ACCESS :: "\x2b\x06\x01\x05\x05\x07\x01\x01"
	with :: proc(p: Plan, places: ..[]u8) -> Plan {
		p := p
		p.extensions = slice.concatenate([][][]u8{p.extensions, {extension(ACCESS, der(0x30, slice.concatenate(places, context.temp_allocator)))}}, context.temp_allocator)
		return p
	}
	server, middle, stranger := plan_server(), plan_middle(), plan_middle()
	stranger.subject = "Stranger"
	server_places := with(server, access(OCSP, "http://a.example/ocsp"), access(ISSUERS, "ldap://a.example/"), access(ISSUERS, "http://a.example/middle", 0x82), access(ISSUERS, "http://a.example/middle"), access(ISSUERS, "http://a.example/other"))
	middle_places := with(middle, access(ISSUERS, "http://a.example/root"))
	loop := middle_places
	loop.issuer = "Middle"
	false_middle := with(middle, access(ISSUERS, "http://a.example/wrong"))
	false_middle.key = 3
	broken := server
	broken.extensions = slice.concatenate([][][]u8{server.extensions, {extension(ACCESS, {0x30, 0x7F, 1})}}, context.temp_allocator)
	for c in ([]struct {
		what:  string,
		plans: []Plan,
		place: string,
	}{
		{"the server's alone", {server_places}, "http://a.example/middle"},
		{"the one above it is there", {server_places, middle_places}, "http://a.example/root"},
		{"a stranger is there", {server_places, with(stranger, access(ISSUERS, "http://a.example/wrong"))}, "http://a.example/middle"},
		{"one with the name and another key is there", {server_places, false_middle}, "http://a.example/middle"},
		{"no place", {server}, ""},
		{"one that signs itself", {server_places, loop}, "http://a.example/root"},
		{"only for OCSP", {with(server, access(OCSP, "http://a.example/ocsp"))}, ""},
		{"only with TLS", {with(server, access(ISSUERS, "https://a.example/middle"))}, ""},
		{"damaged", {broken}, ""},
		{"nothing at all", {}, ""},
	}) {
		chain := make([dynamic][]u8, context.temp_allocator)
		for p in c.plans {
			append(&chain, sign(o, p))
		}
		_, place := certificate.issuer_lacking(chain[:], NOW)
		testing.expectf(t, place == c.place, "%s: %s", c.what, place)
	}
	want(t, judge(o, broken, middle), .None, "what only helps to find something is damaged")
}
