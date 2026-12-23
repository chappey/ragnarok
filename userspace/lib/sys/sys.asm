; A fast copy of pixels, and what the compiler expects to find

bits 64
default rel
section .text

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
