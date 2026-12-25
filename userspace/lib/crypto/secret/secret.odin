#+vet !unused-procedures
/*
For whoever holds a secret: forgetting it, and comparing it without telling where it differs. What the processor keeps in its registers, and copies
that a caller has made, are beyond this.
*/
package secret

import "base:intrinsics"

// Zeroes that the compiler has to write, although nobody reads them.
wipe :: proc "contextless" (x: ^$T) {
	intrinsics.mem_zero_volatile(x, size_of(T))
}

wipe_bytes :: proc "contextless" (bytes: []u8) {
	intrinsics.mem_zero_volatile(raw_data(bytes), len(bytes))
}

/*
Wipes what calls that have returned left on the stack: their locals, copies that the compiler made, and registers that
it put aside. So whoever works with a secret does it in a procedure that is #force_no_inline, and calls this after it.
`BYTES` has to be as much as that one and all below it take.
*/
stack_wipe :: #force_no_inline proc "contextless" ($BYTES: int) {
	area: [BYTES]u8 = ---
	intrinsics.mem_zero_volatile(&area, BYTES)
}

// All ones if a <= x <= b, or else 0, for numbers below 2^31. For looking something up without a table or a jump.
between :: proc "contextless" (x, a, b: u32) -> u32 {
	return 0 - ((a - 1 - x) & (x - b - 1)) >> 31 // both wrap below zero, and only then
}

// All ones if `yes` is 1, or 0 if it is 0, to choose with & and ~. It takes a way that the compiler does not see through:
// one that knows that there are only these two can make a jump of the choice.
mask :: #force_inline proc "contextless" (yes: u64) -> u64 {
	hidden := -yes
	return intrinsics.volatile_load(&hidden)
}

// Looks at all bytes, wherever the first difference is.
equal :: proc "contextless" (a, b: [$N]u8) -> bool {
	differs: u8
	for i in 0 ..< N {
		differs |= a[i] ~ b[i]
	}
	return differs == 0
}