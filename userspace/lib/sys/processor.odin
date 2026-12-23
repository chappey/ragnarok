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
