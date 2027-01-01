#+vet !unused-procedures
package svg

import "lib:draw"
import "lib:draw/font"
import "lib:dsa"
import "lib:math"
import "lib:web/css"

/*
Filters for a picture that somebody else draws, such as a box of a page (lib:web/page):

    layer_filter_open    reads the list of filters, and says what there is to do
    layer_filter_rect    the pixels that are needed for those that can be seen
    layer_filter_run     carries the filters out, on a layer as layer_join makes it
    layer_clip           leaves only what is in a <clipPath>
*/

Layer_Ask :: struct {
	list:        []css.Filter, // with lengths in pixels
	names:       []string, // for each of them, the id of a <filter> in `text` if it is a url()
	text:        string, // an SVG drawing that has those
	box:         draw.Rect, // the one that they are for, in pixels
	scale:       f64, // how many pixels one of the drawing has
	letter:      f64, // the size of the font, in those of the drawing
	color:       u32, // currentColor
	is_mirrored: bool, // for a backdrop: nothing beyond the edges of the layer can be seen in it
	is_wide:     bool, // what it makes is enlarged and then cut to `region`, so it goes on to the next whole pixel
}

Layer_State :: enum u8 {
	Without, // it is to be drawn as if there was no filter
	Nothing, // nothing of it is to be seen
	Filter,
}

Layer_Filter :: struct {
	state:  Layer_State,
	slots:  int, // layers that it takes, the one with the picture first
	reach:  [2]int, // how far from a pixel another one can change it
	drawing:   ^Drawing,
	render:    Render,
	chain:     Chain,
	own:       State,
	region:    [4]f64, // if there is but one filter, and that a <filter>: where it paints, in pixels, or else nothing
	job:       Job,
	m:         draw.Mat2D, // from the coordinates of the drawing to the pixels of the page
	has_shape: bool, // a step draws something
}

// Takes its memory from `a`. nil if that has not enough. What it gives keeps the texts, but not the list.
layer_filter_open :: proc "contextless" (a: ^dsa.Arena, ask: ^Layer_Ask) -> ^Layer_Filter {
	f := (^Layer_Filter)(raw_data(dsa.arena_push(a, size_of(Layer_Filter), 16)))
	if f == nil {
		return nil
	}
	c, r := &f.chain, &f.render
	size := [2]f64{f64(ask.box.w), f64(ask.box.h)} / ask.scale
	f.m = draw.mat2d_concat(draw.mat2d_scale(ask.scale, ask.scale), draw.mat2d_translate(f64(ask.box.x), f64(ask.box.y)))
	c.source, c.previous = {from = SOURCE}, {from = SOURCE}
	c.low, c.high = 1e300, -1e300
	c.box, c.is_mirrored = {0, 0, size.x, size.y}, ask.is_mirrored
	if ask.text != "" {
		f.drawing = (^Drawing)(raw_data(dsa.arena_reserve(a, size_of(Drawing), 16)))
		if f.drawing == nil {
			return nil
		}
		if open(f.drawing, ask.text) != .None {
			return f
		}
		f.drawing.color = ask.color
	}
	r.d, r.view = f.drawing, size
	r.work = WORK_LEAST
	if f.drawing != nil {
		f.own = state_first(f.drawing, f.m, {}, nil)
	}
	f.own.color, f.own.letter, f.own.view = ask.color, ask.letter, size
	for &one, i in ask.list {
		if one.kind != .Url {
			c.functions += 1
			c.is_everywhere = true
			by := one
			by.by, by.blur = one.by / f32(ask.scale), one.blur / f32(ask.scale)
			function_add(c, &by)
			continue
		}
		// https://www.w3.org/TR/filter-effects-1/#FilterProperty: with a link that leads nowhere, no filter of the list counts
		at := id_find(r, ask.names[i]) if f.drawing != nil else nil
		if at == nil {
			return f
		}
		switch filter_read(r, &f.own, c, at.at, len(ask.list) == 1) {
		case .Without: return f
		case .Nothing:
			if len(ask.list) == 1 {
				// Without a size there are no parts of it: https://www.w3.org/TR/SVG2/coords.html#ObjectBoundingBoxUnits
				f.state = .Nothing if size.x > 0 && size.y > 0 else .Without
				return f
			}
			step_add(c, .Empty)
		case .Filter:
		}
	}
	if c.is_full || c.count == 0 {
		return f
	}
	f.state = .Filter
	f.slots = slots_settle(c, f.drawing != nil && f.drawing.has_clips)
	f.job = {chain = c, own = &f.own, m = f.m, scale = ask.scale, level = 1, is_wide = ask.is_wide}
	if c.functions == 0 && c.filters == 1 {
		f.region = {f.m.e + c.region[0] * ask.scale, f.m.f + c.region[1] * ask.scale, c.region[2] * ask.scale, c.region[3] * ask.scale}
	}
	for &step in c.steps[:c.count] {
		reach := step_reach(c, &step, ask.scale)
		f.has_shape ||= step.kind == .Image || step.kind == .Paint
		reach = {math.ceil(min(reach.x * ask.scale, FAR)), math.ceil(min(reach.y * ask.scale, FAR))}
		f.reach += {int(reach.x), int(reach.y)}
	}
	return f
}

// The pixels that the layer has to have if `shown` is seen of it and there is something to draw within `ink`.
layer_filter_rect :: proc "contextless" (f: ^Layer_Filter, ink, shown: draw.Rect) -> draw.Rect {
	scale := f.job.scale
	f.job.ink = {(f64(ink.x) - f.m.e) / scale.x, (f64(ink.y) - f.m.f) / scale.y, f64(ink.w) / scale.x, f64(ink.h) / scale.y}
	f.job.m = f.m
	return layer_rect(&f.job, shown, draw.MAT2D_ONE)
}

/*
Carries the filters out. `pixels` has f.slots layers of that size behind each other, with the picture in the first one, as
0xAARRGGBB and premultiplied, and so is what it gives, which is one of them. Not ok if there is too little memory or too
much to do.
*/
layer_filter_run :: proc "contextless" (f: ^Layer_Filter, a: ^dsa.Arena, pixels: []u32, rect: draw.Rect, fonts: [Family]^font.Font) -> (made: []u32, ok: bool) {
	temp := dsa.arena_temp_begin(a)
	defer dsa.arena_temp_end(temp)
	r, job := &f.render, &f.job
	long := max(rect.w, rect.h) + 2 * BLUR_PAD
	lines := dsa.arena_reserve(a, 2 * long * size_of(u32), 16)
	if lines == nil {
		return
	}
	job.lines = {([^]u32)(raw_data(lines))[:long], ([^]u32)(raw_data(lines))[long:][:long]}
	job.width, job.height, job.size = rect.w, rect.h, rect.w * rect.h
	job.pixels = pixels
	job.m = draw.mat2d_concat(f.m, draw.mat2d_translate(-f64(rect.x), -f64(rect.y)))
	r.work = work_most(rect.w, rect.h)
	r.asked = min(int)
	if f.has_shape {
		shapes_open(f, a, rect) or_return
		f.drawing.fonts = fonts
	}
	if f.drawing != nil && f.drawing.has_clips {
		job.masks = ([^]u8)(raw_data(pixels[2 * job.size:]))[:CLIPS_MOST * job.size]
	}
	for &step in f.chain.steps[:f.chain.count] {
		if r.work <= 0 {
			return
		}
		step_do(r, job, &step)
	}
	return slot(job, f.chain.steps[f.chain.count - 1].slot), true
}

// What it takes to draw shapes into a layer
@(private = "file")
shapes_open :: proc "contextless" (f: ^Layer_Filter, a: ^dsa.Arena, rect: draw.Rect) -> bool {
	POINTS :: 16 * 1024 // our choice, like the next one: less than for a whole drawing
	EDGES  :: 16 * 1024
	made := room_open(a, f.drawing, rect.w, rect.h, POINTS, EDGES, 0)
	if made == nil {
		return false
	}
	r := &f.render
	r.raster, r.path, r.outline = made.raster, made.path, made.outline
	r.states[0] = state_first(f.drawing, f.m, {}, nil)
	return true
}

Clip_Ask :: struct {
	text:  string, // an SVG drawing
	name:  string, // the id of a <clipPath> in that
	box:   [4]f64, // what it is for, in pixels: x, y, width and height
	scale: f64, // how many pixels one of the drawing has
	view:  [2]f64, // what parts of a width and a height are of, in those of the drawing
}

@(private = "file")
CLIP_EDGES :: 16 * 1024 // our choice

// Leaves only what the <clipPath> has inside, as clip_apply does. With too little memory, or if there is none with that name, the
// clip stays as it is. What is taken of `a` for that is for the caller to give back.
layer_clip :: proc "contextless" (a: ^dsa.Arena, ask: Clip_Ask, clip: ^draw.Clip, fonts: [Family]^font.Font) {
	d := (^Drawing)(raw_data(dsa.arena_reserve(a, size_of(Drawing), 16)))
	if d == nil || draw.is_empty(clip.rect) || open(d, ask.text) != .None {
		return
	}
	d.fonts = fonts
	r := room_open(a, d, clip.rect.w, clip.rect.h, CLIP_POINTS, CLIP_EDGES, 0)
	if r == nil {
		return
	}
	r.work, r.view = WORK_LEAST, ask.view
	s := &r.states[0]
	s^ = state_first(d, draw.mat2d_concat(draw.mat2d_scale(ask.scale, ask.scale), draw.mat2d_translate(ask.box.x, ask.box.y)), clip.rect, nil)
	s.clip, s.view, s.clip_id = clip^, ask.view, ask.name
	draw.path_clear(&r.path)
	draw.path_rect(&r.path, 0, 0, ask.box[2] / ask.scale, ask.box[3] / ask.scale)
	clip_apply(r, s, &r.path)
	clip^ = s.clip
}
