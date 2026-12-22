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

global __chkstk
__chkstk:
    ret

section .data
global _fltused
_fltused: dd 0
