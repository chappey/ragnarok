#+vet !unused-procedures
package sys

// What only an instruction can do.

// The one way into the kernel. SYSCALL overwrites rcx and r11, so the first argument travels in r10
// ([spec:amd64-apm] vol. 2, 6.1.1). Whatever else a procedure may change comes back empty. Kernel ABI 4.1 [doc:abi#4]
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

/*
Goes on with another stack, where this same procedure was left, and comes back here when something returns to what
`save` has got. A new stack begins with where to start. What a procedure has to keep goes on the stack, and the rest
is lost, as after any call. The jump instead of a return is because returns are predicted, and this one never right.
Intel SDM vol. 1, 6.4
*/
stack_switch :: asm(save: ^u64, to: u64) [
	#clobber %rax, #clobber %rcx, #clobber %rdx,
	#clobber %r8, #clobber %r9, #clobber %r10, #clobber %r11,
	#clobber %xmm0, #clobber %xmm1, #clobber %xmm2, #clobber %xmm3,
	#clobber %xmm4, #clobber %xmm5, #clobber %xmm6, #clobber %xmm7,
	#clobber %xmm8, #clobber %xmm9, #clobber %xmm10, #clobber %xmm11,
	#clobber %xmm12, #clobber %xmm13, #clobber %xmm14, #clobber %xmm15,
	#clobber memory,
	#volatile,
] {
	mov %rcx, save
	mov %rdx, to
	#byte 0x53, 0x55, 0x56, 0x57 // push rbx, rbp, rsi, rdi
	#byte 0x41, 0x54, 0x41, 0x55, 0x41, 0x56, 0x41, 0x57 // push r12 to r15
	#byte 0x48, 0x8D, 0x05, 0x0A, 0x00, 0x00, 0x00, 0x50 // lea rax, [rip + 10]; push rax
	#byte 0x48, 0x89, 0x21, 0x48, 0x89, 0xD4 // mov [rcx], rsp; mov rsp, rdx
	#byte 0x58, 0xFF, 0xE0 // pop rax; jmp rax
	#byte 0x41, 0x5F, 0x41, 0x5E, 0x41, 0x5D, 0x41, 0x5C // pop r15 to r12
	#byte 0x5F, 0x5E, 0x5D, 0x5B // pop rdi, rsi, rbp, rbx
}