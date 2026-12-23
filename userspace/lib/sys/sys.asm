; What the compiler expects to find

bits 64
default rel
section .text

global __chkstk
__chkstk:
    ret

section .data
global _fltused
_fltused: dd 0
