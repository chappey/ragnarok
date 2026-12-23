; The one way into the kernel, and what the compiler expects to find. Kernel ABI 4.1
; SYSCALL overwrites rcx and r11, so the first argument travels in r10. AMD64 APM vol. 2, 6.1.1

bits 64
default rel
section .text

; The number and up to three arguments, in rcx, rdx, r8 and r9
global sys_call
sys_call:
    mov eax, ecx
    mov r10, rdx
    mov rdx, r8
    mov r8, r9
    syscall
    ret

; To rcx from rdx, r8 pixels of 32 bits, two at a time. The compiler has a loop over single bytes for this.
; Intel SDM vol. 1, 7.3.9.2. The direction flag is clear and rsi and rdi are to be kept:
; https://learn.microsoft.com/en-us/cpp/build/x64-calling-convention#callercallee-saved-registers
global sys_pixels_copy
sys_pixels_copy:
    push rsi
    push rdi
    mov rdi, rcx
    mov rsi, rdx
    mov rcx, r8
    shr rcx, 1
    rep movsq
    test r8, 1
    jz .even
    movsd
.even:
    pop rdi
    pop rsi
    ret

global __chkstk
__chkstk:
    ret

section .data
global _fltused
_fltused: dd 0
