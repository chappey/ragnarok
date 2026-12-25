#+vet !unused-procedures
package js

import "base:intrinsics"
import "lib:math"

// Math.sumPrecise: the sum of numbers as if only its end was rounded
// https://262.ecma-international.org/17.0/#sec-math.sumprecise

/*
Every finite number is a whole multiple of 2^-1074, and none reaches 2^1024, so the whole sum is one integer: the limbs have
32 of its bits each, from the lowest on, and room above these for what they still have to carry. That way an addition only
touches three of them, however many there are.
*/
@(private="file")
Sum :: struct {
	limbs: [68]i64, // 2,098 bits of the largest number, and 78 more for how many there can be
	count: int, // of additions since the last carry
}

@(private="file")
sum_add :: proc "contextless" (s: ^Sum, f: f64) {
	bits := transmute(u64)f
	exponent := int(bits >> 52 & 0x7FF)
	digits := bits & (1 << 52 - 1)
	if exponent > 0 {
		digits |= 1 << 52
		exponent -= 1
	}
	at, shift := exponent >> 5, uint(exponent & 31)
	parts := [3]i64{i64(digits << shift & 0xFFFF_FFFF), i64(digits >> (32 - shift) & 0xFFFF_FFFF), i64(digits >> 32 >> (32 - shift))}
	for part, i in parts {
		s.limbs[at + i] += -part if f < 0 else part
	}
	s.count += 1
	if s.count == 1 << 30 { // Each limb has less than 2^62 now.
		sum_carry(s)
	}
}

// Leaves 32 bits in each limb but the last, which has the sign.
@(private="file")
sum_carry :: proc "contextless" (s: ^Sum) {
	for i in 0 ..< len(s.limbs) - 1 {
		s.limbs[i + 1] += s.limbs[i] >> 32
		s.limbs[i] &= 0xFFFF_FFFF
	}
	s.count = 0
}

// The number next to it, or the even one of two that are as near
@(private="file")
sum_round :: proc "contextless" (s: ^Sum) -> f64 {
	sum_carry(s)
	is_negative := s.limbs[len(s.limbs) - 1] < 0
	if is_negative {
		for &limb in s.limbs {
			limb = -limb
		}
		sum_carry(s)
	}
	top := len(s.limbs) - 1
	for top >= 0 && s.limbs[top] == 0 {
		top -= 1
	}
	if top < 0 {
		return 0
	}
	length := top * 32 + 64 - int(intrinsics.count_leading_zeros(u64(s.limbs[top])))
	digits := u64(0)
	from := max(length - 53, 0)
	for i := top; i >= from >> 5; i -= 1 {
		shift := i * 32 - from
		digits |= u64(s.limbs[i]) << uint(shift) if shift >= 0 else u64(s.limbs[i]) >> uint(-shift)
	}
	bits := digits // With the highest digit of a number that is not too small for one it is one exponent more.
	if from > 0 {
		bits += u64(from) << 52
		half := from - 1
		is_half := s.limbs[half >> 5] >> uint(half & 31) & 1 != 0
		is_more := s.limbs[half >> 5] & (1 << uint(half & 31) - 1) != 0
		for i in 0 ..< half >> 5 {
			is_more ||= s.limbs[i] != 0
		}
		if is_half && (is_more || digits & 1 != 0) {
			bits += 1
		}
	}
	return math.copy_sign(transmute(f64)min(bits, 0x7FF << 52), -1 if is_negative else 1)
}

@(private)
math_sum_precise :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	iterator, next := iterator_open(vm, arg(args, 0)) or_return
	sum: Sum
	special := f64(0) // Infinities and NaN add up by themselves.
	is_minus_zero := true
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			break
		}
		if !is_number(v) {
			throw_type(vm, "Math.sumPrecise only adds numbers")
			iterator_close(vm, iterator, true)
			return
		}
		f := as_number(v)
		is_minus_zero &&= f == 0 && transmute(u64)f != 0
		if f - f != 0 {
			special += f
		} else {
			sum_add(&sum, f)
		}
	}
	switch {
	case special != 0:  return number_value(special), true
	case is_minus_zero: return number_value(math.copy_sign(f64(0), -1)), true
	}
	return number_value(sum_round(&sum)), true
}
