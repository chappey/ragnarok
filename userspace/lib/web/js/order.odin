#+vet !unused-procedures
package js

import "base:intrinsics"

/*
Keys of IndexedDB as bytes, so that comparing the bytes compares the keys: numbers before dates before texts before binary
before arrays. No key is the beginning of another one, so one can stand behind another. https://w3c.github.io/IndexedDB/#compare-two-keys

	1 number, 2 date: 8 bytes, the highest first, with the sign turned around, and all bits of a negative number
	3 text, 4 binary: each unit in 1 to 3 bytes, none of which begins with 0, and a 0
	5 array:          its keys, and a 0
*/

@(private="file")
ORDER_DEPTH :: 32 // our choice: arrays in each other

Order_Result :: enum u8 {
	Fine,
	Invalid, // it is no key
	Long, // it does not fit
}

@(private="file")
Order :: struct {
	into:   []u8,
	count:  int,
	result: Order_Result,
}

@(private="file")
order_put :: proc "contextless" (o: ^Order, byte: u8) {
	if o.count < len(o.into) {
		o.into[o.count] = byte
		o.count += 1
	} else {
		o.result = .Long
	}
}

@(private="file")
order_unit :: proc "contextless" (o: ^Order, unit: u32) {
	switch {
	case unit < 0x7F: order_put(o, u8(unit + 1))
	case unit < 0x7F + 0x4000:
		order_put(o, u8(0x80 | (unit - 0x7F) >> 8))
		order_put(o, u8(unit - 0x7F))
	case:
		order_put(o, 0xC0)
		order_put(o, u8(unit >> 8))
		order_put(o, u8(unit))
	}
}

// Runs no script: an array whose items are not simply there is no key.
order_pack :: proc "contextless" (v: Value, into: []u8) -> (count: int, result: Order_Result) {
	o := Order{into = into}
	order_value(&o, v, 0)
	return o.count, o.result
}

@(private="file")
order_value :: proc "contextless" (o: ^Order, v: Value, depth: int) {
	number :: proc "contextless" (o: ^Order, kind: u8, f: f64) {
		if f != f {
			o.result = .Invalid
			return
		}
		bits := transmute(u64)(f + 0) // -0 is the same key as 0
		bits ~= 1 << 63 if bits >> 63 == 0 else ~u64(0)
		order_put(o, kind)
		for shift := uint(64); shift > 0; {
			shift -= 8
			order_put(o, u8(bits >> shift))
		}
	}
	if o.result != .Fine {
		return
	}
	if is_number(v) {
		number(o, 1, as_number(v))
		return
	}
	if is_string(v) {
		s := as_string(v)
		order_put(o, 3)
		for i in 0 ..< int(s.length) {
			order_unit(o, u32(unit_at(s, i)))
			if o.result != .Fine {
				return
			}
		}
		order_put(o, 0)
		return
	}
	if bytes, is_bytes := vm_bytes(v); is_bytes {
		buffer := (^Buffer)(as_object(v)) if is_buffer(v) else (^View)(as_object(v)).buffer
		if buffer.is_detached {
			o.result = .Invalid
			return
		}
		order_put(o, 4)
		for byte in bytes {
			order_unit(o, u32(byte))
			if o.result != .Fine {
				return
			}
		}
		order_put(o, 0)
		return
	}
	if !is_object(v) {
		o.result = .Invalid
		return
	}
	#partial switch as_object(v).kind {
	case .Date: number(o, 2, as_number((^Wrapper)(as_object(v)).primitive))
	case .Array:
		a := (^Array)(as_object(v))
		if a.length != a.count || depth >= ORDER_DEPTH {
			o.result = .Invalid
			return
		}
		order_put(o, 5)
		for item in a.items[:a.count] {
			order_value(o, item, depth + 1)
		}
		order_put(o, 0)
	case: o.result = .Invalid
	}
}

@(private="file")
order_take :: proc "contextless" (from: []u8, at: ^int) -> (unit: u32, ok: bool) {
	(at^ < len(from)) or_return
	first := u32(from[at^])
	size := 1 if first < 0x80 else 2 if first < 0xC0 else 3
	(first != 0 && first <= 0xC0 && at^ + size <= len(from)) or_return
	switch size {
	case 1: unit = first - 1
	case 2: unit = (first & 0x3F) << 8 + u32(from[at^ + 1]) + 0x7F
	case 3: unit = u32(from[at^ + 1]) << 8 | u32(from[at^ + 2])
	}
	at^ += size
	return unit, true
}

// How many bytes the first key takes, or 0 if there is none that is whole.
order_size :: proc "contextless" (from: []u8) -> (count: int) {
	depth := 0
	for count < len(from) {
		kind := from[count]
		count += 1
		switch kind {
		case 0:
			if depth == 0 {
				return 0
			}
			depth -= 1
		case 1, 2: count += 8
		case 3, 4:
			for {
				_ = order_take(from, &count) or_break
			}
			if count >= len(from) || from[count] != 0 {
				return 0
			}
			count += 1
		case 5:
			depth += 1
			if depth > ORDER_DEPTH {
				return 0
			}
		case: return 0
		}
		if depth == 0 {
			return count if count <= len(from) else 0
		}
	}
	return 0
}

// The first key of these bytes, which can come from a damaged file: then it is undefined.
order_unpack :: proc "contextless" (vm: ^VM, from: []u8) -> (v: Value, ok: bool) {
	if order_size(from) == 0 {
		return UNDEFINED, true
	}
	at := 0
	return order_read(vm, from, &at)
}

// `order_size` has been through them, so it is not as deep as the stack.
@(private="file")
order_read :: proc "contextless" (vm: ^VM, from: []u8, at: ^int) -> (v: Value, ok: bool) {
	kind := from[at^]
	at^ += 1
	burn(vm, 1) or_return
	switch kind {
	case 1, 2:
		bits := intrinsics.byte_swap(intrinsics.unaligned_load((^u64)(&from[at^])))
		at^ += 8
		bits ~= 1 << 63 if bits >> 63 != 0 else ~u64(0)
		v = number_value(transmute(f64)bits)
		if kind == 2 {
			w := object_new(vm, Wrapper, .Date, vm.protos[.Date])
			(w != nil) or_return
			w.primitive = v
			v = object_value(w)
		}
		return keep(vm, v), true
	case 3, 4:
		began, count, is_wide := at^, 0, false
		for {
			unit := order_take(from, at) or_break
			count += 1
			is_wide |= unit >= 0x80
		}
		burn(vm, count >> 4) or_return
		end := at^ + 1
		at^ = began
		if kind == 4 {
			b := vm_new_buffer(vm, count) or_return
			for i in 0 ..< count {
				unit, _ := order_take(from, at)
				b.bytes[i] = u8(unit)
			}
			v = object_value(b)
		} else {
			s := string_reserve(vm, count, is_wide)
			(s != nil) or_return
			for i in 0 ..< count {
				unit, _ := order_take(from, at)
				if is_wide {
					wide(s)[i] = u16(unit)
				} else {
					narrow(s)[i] = u8(unit)
				}
			}
			v = string_value(s)
		}
		at^ = end
		return keep(vm, v), true
	case 5:
		a := array_new(vm)
		(a != nil) or_return
		v = keep(vm, object_value(a))
		for from[at^] != 0 {
			item := order_read(vm, from, at) or_return
			array_push(vm, a, item) or_return
		}
		at^ += 1
		return v, true
	}
	return
}

// What a copy of `clone` has itself under this name, for key paths: no script runs, and nothing from above it counts.
clone_get :: proc "contextless" (vm: ^VM, v: Value, name: string) -> (value: Value, has, ok: bool) {
	key := key_of(vm, name) or_return
	if is_string(v) {
		return count_value(int(as_string(v).length)), key == vm.names[.Length], true
	}
	if !is_object(v) {
		return UNDEFINED, false, true
	}
	found: Found
	found, has = find_own(vm, as_object(v), key)
	return found.value, has, vm.error == .None
}
