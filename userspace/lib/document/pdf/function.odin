#+vet !unused-procedures
package lib_pdf

import "lib:dsa"
import "lib:math"

// Functions from numbers to numbers, 7.10, which colors and gradients are made with.

FUNCTION_NUMBERS_MOST :: 32 // our choice, that go in or come out
FUNCTION_BYTES_MOST   :: 1 << 20 // our choice, of samples or of a program
FUNCTIONS_MOST        :: 8 // our choice, one in the other

Numbers :: [FUNCTION_NUMBERS_MOST]f64

// The streams that functions have used, so that they are unpacked once for many calls. Lives as long as what is on
// the arena of the document after it was made.
@(private)
Functions :: struct {
	d:     ^Document,
	count: int,
	kept:  [8]struct {
		body:  int,
		bytes: []u8,
	},
}

@(private)
function_bytes :: proc "contextless" (fs: ^Functions, v: Value) -> []u8 {
	for k in fs.kept[:fs.count] {
		if k.body == v.body {
			return k.bytes
		}
	}
	if fs.count == len(fs.kept) {
		return nil
	}
	arena := &fs.d.arena
	// The bytes go below the stages that unpack them, so there is room first and what is left of it goes back.
	room := min((len(arena.memory) - arena.used) / 2, FUNCTION_BYTES_MOST)
	into := dsa.arena_reserve(arena, room, 16)
	if into == nil {
		return nil
	}
	keep := arena.used - room
	count := 0
	if s, ok := stream_open(fs.d, v); ok && s.codec == .None {
		count, _ = stream_load(fs.d, &s, into)
	}
	arena.used = keep + count
	fs.kept[fs.count] = {v.body, into[:count]}
	fs.count += 1
	return into[:count]
}

@(private)
between :: proc "contextless" (x, x0, x1, y0, y1: f64) -> f64 {
	return y0 + (x - x0) * (y1 - y0) / (x1 - x0) if x1 != x0 else y0
}

// How many numbers came out; 0 if it cannot be worked out. An array is one function for each number.
@(private)
function_eval :: proc "contextless" (fs: ^Functions, f: Value, given: []f64, out: ^Numbers, depth := 0) -> (count: int) {
	d := fs.d
	if depth > FUNCTIONS_MOST || !charge(d, 64) {
		return
	}
	if f.kind == .Array {
		at := 0
		for one in item_get(d, f, &at) {
			small: Numbers
			if one.kind == .Array || count == len(out) || function_eval(fs, one, given, &small, depth + 1) < 1 {
				break
			}
			out[count] = small[0]
			count += 1
		}
		return
	}
	if !has_entries(f) {
		return
	}
	domain, range: [2 * FUNCTION_NUMBERS_MOST]f64
	inputs := min(numbers_get(d, get(d, f, "Domain"), domain[:]) / 2, len(given))
	ranges := numbers_get(d, get(d, f, "Range"), range[:]) / 2
	x: Numbers
	for i in 0 ..< inputs {
		x[i] = clamp(given[i], domain[2 * i], max(domain[2 * i], domain[2 * i + 1]))
	}
	if inputs == 0 {
		return
	}
	switch integer(get(d, f, "FunctionType"), -1) {
	case 0: count = function_samples(fs, f, x[:inputs], domain[:], range[:2 * ranges], out)
	case 2: // 7.10.3
		c0, c1: Numbers
		c1[0] = 1
		count = 1
		if n := numbers_get(d, get(d, f, "C0"), c0[:]); n > 0 {
			count = n
		}
		if n := numbers_get(d, get(d, f, "C1"), c1[:]); n > 0 {
			count = n
		}
		power := get(d, f, "N").number
		t := x[0] if power == 1 else math.pow(max(x[0], 0), power)
		for i in 0 ..< count {
			out[i] = c0[i] + t * (c1[i] - c0[i])
		}
	case 3: // 7.10.4
		bounds: Numbers
		bounds_count := numbers_get(d, get(d, f, "Bounds"), bounds[:])
		which := 0
		for which < bounds_count && x[0] >= bounds[which] {
			which += 1
		}
		low := bounds[which - 1] if which > 0 else domain[0]
		high := bounds[which] if which < bounds_count else domain[1]
		encode := [2]f64{0, 1}
		at := 0
		list := get(d, f, "Encode")
		for i in 0 ..< 2 * which + 2 {
			v := item_get(d, list, &at) or_break
			if i >= 2 * which {
				encode[i - 2 * which] = v.number
			}
		}
		inner: Value
		at = 0
		list = get(d, f, "Functions")
		for _ in 0 ..= which {
			inner = item_get(d, list, &at) or_break
		}
		t := [1]f64{between(x[0], low, high, encode[0], encode[1])}
		if inner.kind != .Array {
			count = function_eval(fs, inner, t[:], out, depth + 1)
		}
	case 4:
		m := Machine{d = d, bytes = function_bytes(fs, f)}
		m.count = copy(m.stack[:], x[:inputs])
		at := 0
		if v, next, _ := value_read(m.bytes, at); v.kind == .Word && string(v.data) == "{" {
			at = next
			if !machine_run(&m, &at, 0) {
				return 0
			}
		}
		count = min(ranges, m.count)
		copy(out[:count], m.stack[m.count - count:m.count])
	case: return
	}
	for i in 0 ..< min(ranges, count) {
		out[i] = clamp(out[i], range[2 * i], max(range[2 * i], range[2 * i + 1]))
	}
	return
}

// 7.10.2
@(private)
function_samples :: proc "contextless" (fs: ^Functions, f: Value, x, domain, range: []f64, out: ^Numbers) -> int {
	d := fs.d
	INPUTS_MOST :: 6 // our choice: each one doubles the work
	bytes := function_bytes(fs, f)
	bits := integer(get(d, f, "BitsPerSample"))
	outputs := len(range) / 2
	if len(x) > INPUTS_MOST || bits < 1 || bits > 32 {
		return 0
	}
	size: [INPUTS_MOST]f64
	encode: [2 * INPUTS_MOST]f64
	decode: [2 * FUNCTION_NUMBERS_MOST]f64
	if numbers_get(d, get(d, f, "Size"), size[:len(x)]) != len(x) {
		return 0
	}
	has_encode := numbers_get(d, get(d, f, "Encode"), encode[:2 * len(x)]) == 2 * len(x)
	if numbers_get(d, get(d, f, "Decode"), decode[:len(range)]) != len(range) {
		copy(decode[:], range)
	}
	low: [INPUTS_MOST]int
	part: [INPUTS_MOST]f64
	for value, i in x {
		size[i] = clamp(size[i], 1, 1 << 20) // a file can say anything, even less than none
		last := size[i] - 1
		e := between(value, domain[2 * i], domain[2 * i + 1], encode[2 * i], encode[2 * i + 1]) if has_encode else between(value, domain[2 * i], domain[2 * i + 1], 0, last)
		e = clamp(e, 0, last) if e == e else 0 // it is no number if what the file says is out of all bounds
		low[i] = min(int(e), max(int(last) - 1, 0))
		part[i] = e - f64(low[i])
	}
	charge(d, outputs << uint(len(x)))
	most := f64(u64(1) << uint(bits) - 1)
	for j in 0 ..< outputs {
		sum := 0.0
		for corner in 0 ..< 1 << uint(len(x)) {
			weight, index, step := 1.0, 0, 1
			for i in 0 ..< len(x) {
				up := corner >> uint(i) & 1
				weight *= part[i] if up == 1 else 1 - part[i]
				index += step * (low[i] + up)
				step = min(step * int(size[i]), 1 << 30)
			}
			if weight == 0 {
				continue
			}
			at := (index * outputs + j) * bits
			value := u64(0)
			for b := at / 8; b < (at + bits + 7) / 8; b += 1 {
				value = value << 8 | (u64(bytes[b]) if b < len(bytes) else 0)
			}
			value = value >> uint(7 - (at + bits - 1) % 8) & (1 << uint(bits) - 1)
			sum += weight * f64(value)
		}
		out[j] = between(sum, 0, most, decode[2 * j], decode[2 * j + 1])
	}
	return outputs
}

// 7.10.5: a small part of PostScript. Truth is 1 and 0.
@(private)
Machine :: struct {
	d:     ^Document,
	bytes: []u8,
	stack: [100]f64, // our choice
	count: int,
}

// From behind a { up to its }. False if the program makes no sense.
@(private)
machine_run :: proc "contextless" (m: ^Machine, at: ^int, depth: int) -> bool {
	if depth > FUNCTIONS_MOST {
		return false
	}
	blocks: [2]int // where the last two began
	for {
		v, next, _ := value_read(m.bytes, at^)
		if v.kind == .None || !charge(m.d, 32 + next - at^) {
			return false
		}
		at^ = next
		if is_number(v) {
			if m.count == len(m.stack) {
				return false
			}
			m.stack[m.count] = v.number
			m.count += 1
			continue
		}
		if v.kind != .Word {
			return false
		}
		word := string(v.data)
		switch word {
		case "}": return true
		case "{":
			blocks = {blocks[1], next}
			nested := 1
			for nested > 0 {
				before := next
				v, next, _ = value_read(m.bytes, next)
				if v.kind == .None || !charge(m.d, 8 + next - before) {
					return false
				}
				if v.kind == .Word {
					nested += 1 if string(v.data) == "{" else -1 if string(v.data) == "}" else 0
				}
			}
			at^ = next
			continue
		case "if", "ifelse":
			if m.count < 1 {
				return false
			}
			m.count -= 1
			from := blocks[1]
			if m.stack[m.count] == 0 {
				if word == "if" {
					continue
				}
			} else if word == "ifelse" {
				from = blocks[0]
			}
			if from == 0 || !machine_run(m, &from, depth + 1) {
				return false
			}
			continue
		}
		if !machine_step(m, word) {
			return false
		}
	}
}

@(private)
machine_step :: proc "contextless" (m: ^Machine, word: string) -> bool {
	whole :: proc "contextless" (x: f64) -> int {
		return int(clamp(x, -1 << 31, 1 << 31))
	}
	s := m.stack[:m.count]
	switch word {
	case "true", "false":
		if m.count == len(m.stack) {
			return false
		}
		m.stack[m.count] = 1 if word == "true" else 0
		m.count += 1
		return true
	}
	if len(s) < 1 {
		return false
	}
	top := &s[len(s) - 1]
	switch word {
	case "abs":             top^ = abs(top^)
	case "neg":             top^ = -top^
	case "ceiling":         top^ = math.ceil(top^)
	case "floor":           top^ = math.floor(top^)
	case "round":           top^ = math.floor(top^ + 0.5)
	case "truncate", "cvi": top^ = math.trunc(top^)
	case "cvr":
	case "sqrt":            top^ = math.sqrt(max(top^, 0))
	case "sin":             top^ = math.sin(math.radians(top^))
	case "cos":             top^ = math.cos(math.radians(top^))
	case "ln":              top^ = math.log(max(top^, 1e-300))
	case "log":             top^ = math.log10(max(top^, 1e-300))
	case "not":             top^ = 1 - top^ if top^ == 0 || top^ == 1 else f64(~whole(top^))
	case "pop":             m.count -= 1
	case "dup":
		if m.count == len(m.stack) {
			return false
		}
		m.stack[m.count] = top^
		m.count += 1
	case "copy":
		n := whole(top^)
		m.count -= 1
		if n < 0 || n > m.count || m.count + n > len(m.stack) {
			return false
		}
		copy(m.stack[m.count:][:n], m.stack[m.count - n:][:n])
		m.count += n
	case "index":
		n := whole(top^)
		if n < 0 || n > len(s) - 2 {
			return false
		}
		top^ = s[len(s) - 2 - n]
	case:
		if len(s) < 2 {
			return false
		}
		a, b := s[len(s) - 2], top^
		result: f64
		switch word {
		case "add":      result = a + b
		case "sub":      result = a - b
		case "mul":      result = a * b
		case "div":      result = a / b if b != 0 else 0
		case "idiv":     result = f64(whole(a) / whole(b)) if whole(b) != 0 else 0
		case "mod":      result = f64(whole(a) %% whole(b)) if whole(b) != 0 else 0
		case "exp":      result = math.pow(a, b)
		case "atan":
			result = math.degrees(math.atan2(a, b))
			result += 360 if result < 0 else 0
		case "eq":       result = 1 if a == b else 0
		case "ne":       result = 1 if a != b else 0
		case "gt":       result = 1 if a > b else 0
		case "ge":       result = 1 if a >= b else 0
		case "lt":       result = 1 if a < b else 0
		case "le":       result = 1 if a <= b else 0
		case "and":      result = f64(whole(a) & whole(b))
		case "or":       result = f64(whole(a) | whole(b))
		case "xor":      result = f64(whole(a) ~ whole(b))
		case "bitshift": result = f64(whole(a) << uint(min(whole(b), 31)) if b >= 0 else whole(a) >> uint(min(-whole(b), 31)))
		case "exch":
			s[len(s) - 2], top^ = b, a
			return true
		case "roll":
			n, by := whole(a), whole(b)
			m.count -= 2
			if n < 0 || n > m.count {
				return false
			}
			if n > 0 {
				part := m.stack[m.count - n:][:n]
				old := m.stack
				from := old[m.count - n:][:n]
				for value, i in from {
					part[(i + by) %% n] = value
				}
			}
			return true
		case: return false
		}
		m.count -= 1
		s[len(s) - 2] = result if result - result == 0 else 0 // no infinity
	}
	return true
}
