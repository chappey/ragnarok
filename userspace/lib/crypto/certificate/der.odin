// Reads DER, the one encoding of ASN.1 that certificates use. Lengths not in their shortest form are
// refused. Services 14.1, RFC 5280, 4.1: https://www.rfc-editor.org/rfc/rfc5280.html#section-4.1
package certificate

BOOLEAN          :: 0x01
INTEGER          :: 0x02
BIT_STRING       :: 0x03
OCTET_STRING     :: 0x04
NULL             :: 0x05
OID              :: 0x06
UTF8_STRING      :: 0x0C
PRINTABLE_STRING :: 0x13
IA5_STRING       :: 0x16
UTC_TIME         :: 0x17
GENERALIZED_TIME :: 0x18
SEQUENCE         :: 0x30
SET              :: 0x31
CONTEXT          :: 0x80 // added to the number of a tagged field
CONSTRUCTED      :: 0x20

Der :: struct {
	data:   []u8,
	at:     int,
	failed: bool, // sticks: everything read after it is empty
}

// The next element: its tag, what is in it, and all of it. Tags past 30 and lengths past three
// bytes are in no certificate.
der_next :: proc "contextless" (d: ^Der) -> (tag: u8, body: []u8, whole: []u8) {
	rest := d.data[d.at:]
	if d.failed || len(rest) < 2 || rest[0] & 0x1F == 0x1F {
		d.failed = true
		return
	}
	header, length := 2, int(rest[1])
	if length >= 0x80 {
		bytes := length & 0x7F
		if bytes < 1 || bytes > 3 || len(rest) < 2 + bytes || rest[2] == 0 {
			d.failed = true
			return
		}
		length = 0
		for b in rest[2:][:bytes] {
			length = length << 8 | int(b)
		}
		header += bytes
		if length < 0x80 {
			d.failed = true
			return
		}
	}
	if length > len(rest) - header {
		d.failed = true
		return
	}
	d.at += header + length
	return rest[0], rest[header:][:length], rest[:header + length]
}

// What is in the next element, which must have this tag.
der_read :: proc "contextless" (d: ^Der, tag: u8) -> []u8 {
	found, body, _ := der_next(d)
	if found != tag {
		d.failed = true
		return nil
	}
	return body
}

// The next element with its tag and length, which must be this tag.
der_whole :: proc "contextless" (d: ^Der, tag: u8) -> []u8 {
	found, _, whole := der_next(d)
	if found != tag {
		d.failed = true
		return nil
	}
	return whole
}

// Whether another element can be read. Afterwards all was read, or `failed` is set.
der_more :: proc "contextless" (d: ^Der) -> bool {
	return !d.failed && d.at < len(d.data)
}

// Whether the next element has this tag.
der_is :: proc "contextless" (d: ^Der, tag: u8) -> bool {
	return der_more(d) && d.data[d.at] == tag
}

// True if nothing went wrong and nothing is left over.
der_done :: proc "contextless" (d: ^Der) -> bool {
	return !d.failed && d.at == len(d.data)
}

// An INTEGER that is not negative, without the zero byte that keeps its sign.
der_unsigned :: proc "contextless" (d: ^Der) -> []u8 {
	body := der_read(d, INTEGER)
	if len(body) == 0 || body[0] & 0x80 != 0 || (len(body) > 1 && body[0] == 0 && body[1] & 0x80 == 0) {
		d.failed = true
		return nil
	}
	return body[1:] if len(body) > 1 && body[0] == 0 else body
}

// A BOOLEAN that may be left out, which means false.
der_flag :: proc "contextless" (d: ^Der) -> bool {
	if !der_is(d, BOOLEAN) {
		return false
	}
	body := der_read(d, BOOLEAN)
	if len(body) != 1 || (body[0] != 0 && body[0] != 0xFF) {
		d.failed = true
		return false
	}
	return body[0] != 0
}

// A BIT STRING of whole bytes, as keys and signatures are.
der_bytes :: proc "contextless" (d: ^Der) -> []u8 {
	body := der_read(d, BIT_STRING)
	if len(body) == 0 || body[0] != 0 {
		d.failed = true
		return nil
	}
	return body[1:]
}
