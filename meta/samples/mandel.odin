// Draws the Mandelbrot set with letters. This is the source of mandel.wasm:
//   odin build mandel.odin -file -target:wasi_wasm32 -o:size -no-bounds-check -source-code-locations:none
// Run it with: wasm 1:/samples/mandel.wasm
package mandel

import "core:sys/wasm/wasi"

COLUMNS :: 76
ROWS    :: 28
STEPS   :: 200

main :: proc() {
	shades := " .:-=+*#%@"
	for row in 0 ..< ROWS {
		line: [COLUMNS + 1]u8
		for column in 0 ..< COLUMNS {
			x0 := f64(column) / COLUMNS * 3.2 - 2.3
			y0 := f64(row) / (ROWS - 1) * 2.4 - 1.2
			x, y: f64
			step := 0
			for ; step < STEPS && x * x + y * y < 4; step += 1 {
				x, y = x * x - y * y + x0, 2 * x * y + y0
			}
			line[column] = shades[len(shades) - 1] if step == STEPS else shades[min(step / 2, len(shades) - 2)]
		}
		line[COLUMNS] = '\n'
		wasi.fd_write(1, {transmute(wasi.ciovec_t)line[:]})
	}
}
