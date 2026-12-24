#+build freestanding
package sys

// What the compiler expects to find in every program and in the kernel, as there is no C library.

// Called before a procedure takes more than a page of stack, to touch each page in turn. Every stack
// here is mapped from the start, so there is nothing to do. It must keep all registers.
@(private, link_name="__chkstk", linkage="strong", require)
stack_probe :: proc "c" () {}

// Referred to by all code that uses floating point.
@(private, link_name="_fltused", linkage="strong", require)
floats_used: i32
