#+vet !unused-procedures
/*
Helpers for code that handles secrets: wiping memory, and comparing and selecting in constant time. Registers, and copies
that a caller made, are not wiped.
*/
package secret

import "base:intrinsics"

// The writes are volatile, or the compiler would drop them, as nothing reads the memory afterwards.
wipe :: proc "contextless" (x: ^$T) {
	intrinsics.mem_zero_volatile(x, size_of(T))
}

wipe_bytes :: proc "contextless" (bytes: []u8) {
	intrinsics.mem_zero_volatile(raw_data(bytes), len(bytes))
}

/*
Wipes what calls that have returned left on the stack: locals, copies that the compiler made, and spilled registers. To use
it, do the work with the secret in a #force_no_inline procedure, and call this from the same caller afterwards. `BYTES` is
at least the stack that this procedure and everything it calls use.
*/
stack_wipe :: #force_no_inline proc "contextless" ($BYTES: int) {
	area: [BYTES]u8 = ---
	intrinsics.mem_zero_volatile(&area, BYTES)
}

// All ones if a <= x <= b, else 0, for numbers below 2^31. Classifies a secret character without a table or a branch.
between :: proc "contextless" (x, a, b: u32) -> u32 {
	return 0 - ((a - 1 - x) & (x - b - 1)) >> 31 // both differences are negative only if x is in the range
}

// All ones if `yes` is 1, 0 if it is 0, to select with & and &~. The volatile load hides from the compiler that there are
// only two values, as it could turn the selection into a branch otherwise.
mask :: #force_inline proc "contextless" (yes: u64) -> u64 {
	hidden := -yes
	return intrinsics.volatile_load(&hidden)
}

// Takes the same time wherever the first difference is.
equal :: proc "contextless" (a, b: [$N]u8) -> bool {
	differs: u8
	for i in 0 ..< N {
		differs |= a[i] ~ b[i]
	}
	return differs == 0
}