; The two system calls, and what the compiler expects to find. Foundations 13.3
; SYSCALL overwrites rcx and r11, so the handle travels in r10 and the time in r8. AMD64 APM vol. 2, 6.1.1

bits 64
default rel
section .text

global door_wait
door_wait:
    mov r10d, ecx
    mov r8, rdx
    xor eax, eax
    syscall
    ret

global door_raise
door_raise:
    mov r10d, ecx
    mov eax, 1
    syscall
    ret

global __chkstk
__chkstk:
    ret

section .data
global _fltused
_fltused: dd 0
