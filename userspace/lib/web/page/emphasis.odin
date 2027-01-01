package page

import "lib:draw"
import "lib:web/css"
import "lib:web/layout"

// Draws the marks at the letters of a text, each at the middle of its letter, in their own color or in the one that is given. `by` is
// how far away from their place. https://www.w3.org/TR/css-text-decor-4/#emphasis-marks
@(private)
marks_paint :: proc "contextless" (p: ^Page, to: draw.Surface, w: ^Written, by := [2]int{}, color := u32(0)) {
	o := w.o
	s := &p.styles[o.style]
	mark := layout.emphasis_of(&p.c, s)
	ink := color if color != 0 else css.emphasis_color(s)
	if mark == "" || ink >> 24 == 0 || is_hidden(s) || s.family == .Icons {
		return
	}
	t := &p.type
	like := css.emphasis_style(s)
	f := face_of(t, &like)
	y := o.y + o.h + o.marked + f.ascent if css.emphasis_is_under(s) else o.y - o.marked - f.descent
	baseline := at_pixel(y, w.from.y, w.corner.y) + by.y
	wide := text_wide(t, &like, mark)
	how := writing_of(t, s)
	apart := int(s.length[.Letter_Spacing].px * 64)
	pen := w.pen + by.x * 64 + (text_wide(t, s, o.text) if o.turned else 0)
	for at := 0; at < len(o.text); {
		c := layout.char_next(o.text, &at)
		if layout.is_unseen(c) {
			continue
		}
		letter := letter_of(t, &how, c)
		pen -= letter.wide if o.turned else 0
		if layout.is_emphasized(c) {
			text_draw(t, to, &like, pen + (letter.wide - apart - wide) / 2, baseline, mark, ink)
		}
		pen += letter.wide if !o.turned else 0
	}
}
