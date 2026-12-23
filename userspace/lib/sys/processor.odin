#+vet !unused-procedures
package sys

// What only an instruction can do.

// The one way into the kernel. SYSCALL overwrites rcx and r11, so the first argument travels in r10
// (AMD64 APM vol. 2, 6.1.1). Whatever else a procedure may change comes back empty. Kernel ABI 4.1
@(private)
syscall :: asm(number, a, b, c: u64) -> (result: i64) [
	number -> result = %rax,
	#clobber %rcx, #clobber %rdx,
	#clobber %r8, #clobber %r9, #clobber %r10, #clobber %r11,
	#clobber %xmm0, #clobber %xmm1, #clobber %xmm2,
	#clobber %xmm3, #clobber %xmm4, #clobber %xmm5,
	#clobber memory,
	#volatile,
] {
	mov %r10, a
	mov %rdx, b
	mov %r8, c
	#byte 0x0F, 0x05 // SYSCALL by its name would end the template, as if it did not come back
}

// Copies a row of pixels to where it does not overlap. Many times faster than what `copy` becomes here.
pixels_copy :: proc "contextless" (to, from: [^]u32, count: int) {
	pixel_pairs_copy(to, from, count / 2)
	if count % 2 == 1 {
		to[count - 1] = from[count - 1]
	}
}

// Intel SDM vol. 1, 7.3.9.2
@(private)
pixel_pairs_copy :: asm(to, from: [^]u32, pairs: int) [
	#clobber %rdi, #clobber %rsi, #clobber %rcx,
	#clobber memory,
	#volatile,
] {
	mov %rdi, to
	mov %rsi, from
	mov %rcx, pairs
	cld
	rep
	movsq
}
