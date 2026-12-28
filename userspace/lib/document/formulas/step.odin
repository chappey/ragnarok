#+vet !unused-procedures
package lib_formulas

import "lib:math"

// Numbers along the axes of graphs and charts.

// The distance of lines beside an axis: 1, 2 or 5 times a power of ten, and at least that long, as far as numbers go.
Step :: struct {
	digit, exponent: int,
	size:            f64,
}

step_find :: proc "contextless" (wanted: f64) -> Step {
	least := clamp(wanted, 1e-300, 1e300) // so that there always is one
	exponent := int(math.floor(math.log10(least))) - 1
	for {
		for digit in ([3]int{1, 2, 5}) {
			if size := number_from_decimal(u64(digit), exponent); size >= least {
				return {digit, exponent, size}
			}
		}
		exponent += 1
	}
}

// The number at a line, without what adding up steps would lose.
step_text :: proc "contextless" (buffer: ^[FORMAT_BYTES]u8, s: Step, line: int) -> string {
	number := number_from_decimal(u64(abs(line) * s.digit), s.exponent)
	return number_format(buffer, -number if line < 0 else number)
}
