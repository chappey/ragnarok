#+vet !unused-procedures
package image

// A picture as it is to be seen: cut, turned and mirrored. It only says where in the pixels to begin and how to
// go on, so none of these needs memory or moves a pixel, and doing the opposite loses nothing.

Shape :: struct {
	width, height:  int,
	start:          int, // the pixel at the top left, counted through all rows of the picture
	step_x, step_y: int, // to the next one, right and down
}

shape_whole :: proc "contextless" (p: ^Picture) -> Shape {
	return {width = p.width, height = p.height, step_x = 1, step_y = p.width}
}

// False if any of the part is outside, or it is empty.
shape_cut :: proc "contextless" (s: ^Shape, x, y, width, height: int) -> bool {
	if x < 0 || y < 0 || width < 1 || height < 1 || x > s.width - width || y > s.height - height {
		return false
	}
	s.start += x * s.step_x + y * s.step_y
	s.width, s.height = width, height
	return true
}

// By a quarter, clockwise: what was the bottom of the left side comes to the top left.
shape_turn :: proc "contextless" (s: ^Shape) {
	s.start += (s.height - 1) * s.step_y
	s.step_x, s.step_y = -s.step_y, s.step_x
	s.width, s.height = s.height, s.width
}

// Left becomes right or, if not `across`, top becomes bottom.
shape_flip :: proc "contextless" (s: ^Shape, across: bool) {
	if across {
		s.start += (s.width - 1) * s.step_x
		s.step_x = -s.step_x
	} else {
		s.start += (s.height - 1) * s.step_y
		s.step_y = -s.step_y
	}
}

// Writes one row as 0xAARRGGBB. What was never decoded is transparent black.
shape_row :: proc "contextless" (p: ^Picture, s: Shape, y: int, into: []u32) {
	at, end := s.start + y * s.step_y, p.rows * p.width
	for &out in into[:s.width] {
		out = 0
		if at < end {
			pixel := p.pixels[at * 3:]
			alpha := p.alpha[at] if p.alpha != nil else 255
			out = u32(alpha) << 24 | u32(pixel[0]) << 16 | u32(pixel[1]) << 8 | u32(pixel[2])
		}
		at += s.step_x
	}
}