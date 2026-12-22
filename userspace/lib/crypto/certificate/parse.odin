// Takes one X.509 certificate apart into the fields a chain is checked by. Everything it returns is a
// slice of the certificate. RFC 5280, 4: https://www.rfc-editor.org/rfc/rfc5280.html#section-4
package certificate

import "../curve"

// Object identifiers, as the bytes inside their element.
OID_KEY_USAGE        :: "\x55\x1d\x0f" // RFC 5280, 4.2.1.3
OID_ALT_NAME         :: "\x55\x1d\x11" // 4.2.1.6
OID_CONSTRAINTS      :: "\x55\x1d\x13" // 4.2.1.9
OID_NAME_CONSTRAINTS :: "\x55\x1d\x1e" // 4.2.1.10
OID_POLICIES         :: "\x55\x1d\x20" // 4.2.1.4
OID_PURPOSES         :: "\x55\x1d\x25" // 4.2.1.12
OID_ANY_PURPOSE      :: "\x55\x1d\x25\x00"
OID_SERVER_AUTH      :: "\x2b\x06\x01\x05\x05\x07\x03\x01"
// RFC 8017, A.1 and RFC 5480, 2.1.1
OID_RSA              :: "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01"
OID_EC               :: "\x2a\x86\x48\xce\x3d\x02\x01"
OID_P256             :: "\x2a\x86\x48\xce\x3d\x03\x01\x07"
OID_P384             :: "\x2b\x81\x04\x00\x22"

Extension :: enum u8 {Key_Usage, Alt_Name, Constraints, Purposes}

Certificate :: struct {
	signed:      []u8, // TBSCertificate with its header: what the signature is over
	algorithm:   []u8, // what is in the AlgorithmIdentifier of the signature
	signature:   []u8,
	issuer:      []u8, // names with their headers, compared byte for byte
	subject:     []u8,
	alt_names:   []u8, // what is in the GeneralNames; empty if there are none
	key:         Public_Key,
	key_info:    []u8, // SubjectPublicKeyInfo with its header
	not_before:  i64,
	not_after:   i64,
	version:     u8, // 1 to 3
	present:     bit_set[Extension],
	is_ca:       bool,
	path_length: int, // -1: no limit
	usage:       u8, // the first byte of keyUsage: bit 0 of the specification is 0x80
	for_servers: bool, // an extendedKeyUsage that allows it
	error:       Error, // why it cannot be used, or None
}

USAGE_DIGITAL_SIGNATURE :: 0x80 // RFC 5280, 4.2.1.3
USAGE_CERTIFICATE_SIGN  :: 0x04

// RFC 5280, 4.1: https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1
// On an error the fields read before it are set, the subject among them if the key or an extension
// is what we cannot use.
certificate_read :: proc "contextless" (data: []u8, c: ^Certificate) -> Error {
	c^ = {version = 1, path_length = -1}
	outer := Der{data = data}
	all := Der{data = der_read(&outer, SEQUENCE)}
	c.signed = der_whole(&all, SEQUENCE)
	algorithm := der_read(&all, SEQUENCE)
	c.signature = der_bytes(&all)
	if !der_done(&outer) || !der_done(&all) {
		return .Malformed
	}
	return body_read(c, algorithm)
}

// TBSCertificate: all that is signed. `algorithm` is the one named outside of it.
body_read :: proc "contextless" (c: ^Certificate, algorithm: []u8) -> Error {
	wrapper := Der{data = c.signed}
	tbs := Der{data = der_read(&wrapper, SEQUENCE)}
	if der_is(&tbs, CONTEXT | CONSTRUCTED) {
		version := Der{data = der_read(&tbs, CONTEXT | CONSTRUCTED)}
		number := der_unsigned(&version)
		if !der_done(&version) || len(number) != 1 || number[0] < 1 || number[0] > 2 {
			return .Malformed
		}
		c.version = number[0] + 1
	}
	der_read(&tbs, INTEGER) // the serial number
	// RFC 5280, 4.1.1.2: both must name the same algorithm.
	inner := der_read(&tbs, SEQUENCE)
	if string(inner) != string(algorithm) {
		return .Malformed
	}
	c.algorithm = algorithm
	c.issuer = der_whole(&tbs, SEQUENCE)

	validity := Der{data = der_read(&tbs, SEQUENCE)}
	from_ok, until_ok: bool
	c.not_before, from_ok = time_read(&validity)
	c.not_after, until_ok = time_read(&validity)
	if !from_ok || !until_ok || !der_done(&validity) {
		return .Malformed
	}
	c.subject = der_whole(&tbs, SEQUENCE)
	c.key_info = der_whole(&tbs, SEQUENCE)

	// The unique identifiers of issuer and subject, RFC 5280, 4.1.2.8.
	for number in u8(1) ..= 2 {
		if c.version > 1 && der_is(&tbs, CONTEXT | number) {
			der_read(&tbs, CONTEXT | number)
		}
	}
	extensions: []u8
	if c.version == 3 && der_is(&tbs, CONTEXT | CONSTRUCTED | 3) {
		explicit := Der{data = der_read(&tbs, CONTEXT | CONSTRUCTED | 3)}
		extensions = der_read(&explicit, SEQUENCE)
		if !der_done(&explicit) {
			return .Malformed
		}
	}
	if !der_done(&tbs) {
		return .Malformed
	}

	key_error: Error
	c.key, key_error = key_read(c.key_info)
	if key_error != .None {
		return key_error
	}
	return extensions_read(c, extensions)
}

// SubjectPublicKeyInfo, of a certificate or of a root. RFC 5280, 4.1.2.7; RSA keys RFC 8017, A.1.1;
// elliptic ones RFC 5480, 2: https://www.rfc-editor.org/rfc/rfc5480.html#section-2
key_read :: proc "contextless" (info: []u8) -> (key: Public_Key, error: Error) {
	outer := Der{data = info}
	all := Der{data = der_read(&outer, SEQUENCE)}
	algorithm := Der{data = der_read(&all, SEQUENCE)}
	bits := der_bytes(&all)
	kind := der_read(&algorithm, OID)
	if !der_done(&outer) || !der_done(&all) || algorithm.failed {
		return {}, .Malformed
	}
	switch string(kind) {
	case OID_RSA:
		parameters := der_read(&algorithm, NULL)
		numbers := Der{data = bits}
		pair := Der{data = der_read(&numbers, SEQUENCE)}
		modulus := der_unsigned(&pair)
		exponent := der_unsigned(&pair)
		if len(parameters) != 0 || !der_done(&algorithm) || !der_done(&numbers) || !der_done(&pair) {
			return {}, .Malformed
		}
		if len(modulus) < curve.RSA_BITS_LEAST / 8 || len(modulus) > curve.RSA_BYTES_MOST {
			return {}, .Unsupported
		}
		return {kind = .Rsa, modulus = modulus, exponent = exponent}, .None
	case OID_EC:
		name := der_read(&algorithm, OID)
		if !der_done(&algorithm) {
			return {}, .Malformed
		}
		size: int
		switch string(name) {
		case OID_P256:
			key.kind, size = .P256, 32
		case OID_P384:
			key.kind, size = .P384, 48
		case:
			return {}, .Unsupported
		}
		// RFC 5480, 2.2; the compressed form is optional and left out.
		if len(bits) != 1 + 2 * size || bits[0] != 0x04 {
			return {}, .Unsupported
		}
		key.point = bits
		return key, .None
	}
	return {}, .Unsupported
}

// RFC 5280, 4.2: https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2
// A critical extension that is not read here fails the certificate. So does any name constraint,
// critical or not: it limits what an issuer may name, and we do not enforce it.
extensions_read :: proc "contextless" (c: ^Certificate, data: []u8) -> Error {
	list := Der{data = data}
	error := Error.None
	for der_more(&list) {
		one := Der{data = der_read(&list, SEQUENCE)}
		id := der_read(&one, OID)
		critical := der_flag(&one)
		value := Der{data = der_read(&one, OCTET_STRING)}
		if !der_done(&one) {
			return .Malformed
		}
		kind: Extension
		good: bool
		switch string(id) {
		case OID_KEY_USAGE:
			kind, good = .Key_Usage, key_usage_read(c, &value)
		case OID_ALT_NAME:
			kind, good = .Alt_Name, alt_names_read(c, &value)
		case OID_CONSTRAINTS:
			kind, good = .Constraints, constraints_read(c, &value)
		case OID_PURPOSES:
			kind, good = .Purposes, purposes_read(c, &value)
		case OID_NAME_CONSTRAINTS:
			error = .Unsupported
			continue
		case OID_POLICIES: // we ask for no policy, so any set of them will do: 6.1
			continue
		case:
			if critical {
				error = .Unsupported
			}
			continue
		}
		// RFC 5280, 4.2: no extension twice.
		if !good || !der_done(&value) || kind in c.present {
			return .Malformed
		}
		c.present += {kind}
	}
	return .Malformed if list.failed else error
}

// RFC 5280, 4.2.1.3
key_usage_read :: proc "contextless" (c: ^Certificate, value: ^Der) -> bool {
	bits := der_read(value, BIT_STRING)
	if len(bits) < 2 || bits[0] > 7 {
		return false
	}
	c.usage = bits[1]
	return true
}

// RFC 5280, 4.2.1.6
alt_names_read :: proc "contextless" (c: ^Certificate, value: ^Der) -> bool {
	c.alt_names = der_read(value, SEQUENCE)
	names := Der{data = c.alt_names}
	for der_more(&names) {
		der_next(&names)
	}
	return !names.failed
}

// RFC 5280, 4.2.1.9
constraints_read :: proc "contextless" (c: ^Certificate, value: ^Der) -> bool {
	fields := Der{data = der_read(value, SEQUENCE)}
	c.is_ca = der_flag(&fields)
	if der_is(&fields, INTEGER) {
		length := der_unsigned(&fields)
		c.path_length = int(length[0]) if len(length) == 1 else CHAIN_MOST
	}
	return der_done(&fields)
}

// RFC 5280, 4.2.1.12
purposes_read :: proc "contextless" (c: ^Certificate, value: ^Der) -> bool {
	purposes := Der{data = der_read(value, SEQUENCE)}
	for der_more(&purposes) {
		switch string(der_read(&purposes, OID)) {
		case OID_SERVER_AUTH, OID_ANY_PURPOSE:
			c.for_servers = true
		}
	}
	return !purposes.failed
}

// A time, as seconds since 1970. RFC 5280, 4.1.2.5:
// https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1.2.5
time_read :: proc "contextless" (d: ^Der) -> (seconds: i64, ok: bool) {
	tag, text, _ := der_next(d)
	year_digits := 2 if tag == UTC_TIME else 4
	if (tag != UTC_TIME && tag != GENERALIZED_TIME) || len(text) != year_digits + 11 || text[len(text) - 1] != 'Z' {
		return
	}
	for c in text[:len(text) - 1] {
		if c < '0' || c > '9' {
			return
		}
	}
	number :: proc "contextless" (digits: []u8) -> (n: int) {
		for c in digits {
			n = n * 10 + int(c - '0')
		}
		return
	}
	year := number(text[:year_digits])
	if tag == UTC_TIME {
		year += 1900 if year >= 50 else 2000
	}
	rest := text[year_digits:]
	month, day := number(rest[0:2]), number(rest[2:4])
	hour, minute, second := number(rest[4:6]), number(rest[6:8]), number(rest[8:10])
	leap := year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
	// Months of 31 days are the odd ones up to July and the even ones from August.
	days := (29 if leap else 28) if month == 2 else 30 + (month + month / 8) % 2
	if year < 1 || month < 1 || month > 12 || day < 1 || day > days || hour > 23 || minute > 59 || second > 59 {
		return
	}
	// Days since 1970, counting years from March so that the leap day is the last one. 719468 is
	// the number of days from 1 March of year 0 to 1970.
	y := year - 1 if month <= 2 else year
	in_year := (153 * ((month + 9) % 12) + 2) / 5 + day - 1
	since := i64(y) * 365 + i64(y / 4 - y / 100 + y / 400) + i64(in_year) - 719468
	return since * 86400 + i64(hour * 3600 + minute * 60 + second), true
}
