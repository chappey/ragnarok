package lib_ssh

/*
How SSH writes its values, all big-endian. https://www.rfc-editor.org/rfc/rfc4251.html#section-5
*/

// What is left of a message. Anything beyond its end is empty, and `bad` says so afterwards.
Reader :: struct {
	rest: []u8,
	bad:  bool,
}

@(private)
read_bytes :: proc "contextless" (r: ^Reader, count: int) -> (bytes: []u8) {
	if count > len(r.rest) {
		r.bad, r.rest = true, nil
		return
	}
	bytes, r.rest = r.rest[:count], r.rest[count:]
	return
}

@(private)
read_u8 :: proc "contextless" (r: ^Reader) -> u8 {
	bytes := read_bytes(r, 1)
	return bytes[0] if len(bytes) == 1 else 0
}

@(private)
read_u32 :: proc "contextless" (r: ^Reader) -> u32 {
	bytes := read_bytes(r, 4)
	return u32_load(bytes) if len(bytes) == 4 else 0
}

// A string is any bytes behind their number.
@(private)
read_string :: proc "contextless" (r: ^Reader) -> []u8 {
	return read_bytes(r, int(read_u32(r)))
}

@(private)
read_text :: proc "contextless" (r: ^Reader) -> string {
	return string(read_string(r))
}

@(private)
u32_load :: proc "contextless" (b: []u8) -> u32 {
	return u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
}

@(private)
u32_store :: proc "contextless" (b: []u8, value: u32) {
	b[0], b[1], b[2], b[3] = u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)
}

// What does not fit is left out, and `full` says so afterwards.
Writer :: struct {
	into:  []u8,
	count: int,
	full:  bool,
}

@(private)
put_bytes :: proc "contextless" (w: ^Writer, bytes: []u8) {
	if len(bytes) > len(w.into) - w.count {
		w.full = true
		return
	}
	w.count += copy(w.into[w.count:], bytes)
}

@(private)
put_u8 :: proc "contextless" (w: ^Writer, value: u8) {
	put_bytes(w, {value})
}

@(private)
put_u32 :: proc "contextless" (w: ^Writer, value: u32) {
	bytes: [4]u8
	u32_store(bytes[:], value)
	put_bytes(w, bytes[:])
}

@(private)
put_string :: proc "contextless" (w: ^Writer, bytes: []u8) {
	put_u32(w, u32(len(bytes)))
	put_bytes(w, bytes)
}

@(private)
put_text :: proc "contextless" (w: ^Writer, text: string) {
	put_string(w, transmute([]u8)text)
}

// Whether a list of names, with commas between them, has this one.
@(private)
list_has :: proc "contextless" (list, name: string) -> bool {
	rest := list
	for len(rest) > 0 {
		if list_next(&rest) == name {
			return true
		}
	}
	return false
}

@(private)
list_next :: proc "contextless" (rest: ^string) -> (name: string) {
	end := 0
	for end < len(rest) && rest[end] != ',' {
		end += 1
	}
	name = rest[:end]
	rest^ = rest[min(end + 1, len(rest)):]
	return
}

// The first of ours that they have too. https://www.rfc-editor.org/rfc/rfc4253.html#section-7.1
@(private)
list_choose :: proc "contextless" (ours, theirs: string) -> string {
	rest := ours
	for len(rest) > 0 {
		if name := list_next(&rest); list_has(theirs, name) {
			return name
		}
	}
	return ""
}
