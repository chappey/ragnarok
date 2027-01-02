#+vet !unused-procedures
package dom

import "lib:math"
import "lib:web/canvas"
import "lib:web/js"

/*
VideoFrame and VideoColorSpace of WebCodecs: one picture of a video, in the bytes of its pixel format.
https://w3c.github.io/webcodecs/#videoframe-interface

Frames that are made of each other share their bytes, which never change and which no script gets.

Left out: encoders and decoders, `metadata`, `rotation` and `flip`, and a frame in a message. HDR is cut off at white, not
made to fit. A <video> needs a `timestamp` as well.
*/

@(private = "file")
Pixel_Format :: enum u8 {
	I420, I420P10, I420P12, I420A, I420AP10, I420AP12, I422, I422P10, I422P12, I422A, I422AP10, I422AP12,
	I444, I444P10, I444P12, I444A, I444AP10, I444AP12, NV12, RGBA, RGBX, BGRA, BGRX,
}

// https://w3c.github.io/webcodecs/#pixel-format
@(private = "file")
Format :: struct {
	name:      string,
	planes:    int,
	depth:     uint, // bits of a sample. More than 8 are in two bytes, the lower one first
	shifts:    [2]uint, // how much smaller the planes of the colors are
	kind:      enum u8 {Planar, Pairs, Rgb, Bgr}, // Pairs: U and V are in one plane
	has_alpha: bool,
	opaque:    Pixel_Format, // the same without alpha
}

@(private = "file", rodata)
FORMATS := [Pixel_Format]Format {
	.I420     = {"I420", 3, 8, {1, 1}, .Planar, false, .I420},
	.I420P10  = {"I420P10", 3, 10, {1, 1}, .Planar, false, .I420P10},
	.I420P12  = {"I420P12", 3, 12, {1, 1}, .Planar, false, .I420P12},
	.I420A    = {"I420A", 4, 8, {1, 1}, .Planar, true, .I420},
	.I420AP10 = {"I420AP10", 4, 10, {1, 1}, .Planar, true, .I420P10},
	.I420AP12 = {"I420AP12", 4, 12, {1, 1}, .Planar, true, .I420P12},
	.I422     = {"I422", 3, 8, {1, 0}, .Planar, false, .I422},
	.I422P10  = {"I422P10", 3, 10, {1, 0}, .Planar, false, .I422P10},
	.I422P12  = {"I422P12", 3, 12, {1, 0}, .Planar, false, .I422P12},
	.I422A    = {"I422A", 4, 8, {1, 0}, .Planar, true, .I422},
	.I422AP10 = {"I422AP10", 4, 10, {1, 0}, .Planar, true, .I422P10},
	.I422AP12 = {"I422AP12", 4, 12, {1, 0}, .Planar, true, .I422P12},
	.I444     = {"I444", 3, 8, {0, 0}, .Planar, false, .I444},
	.I444P10  = {"I444P10", 3, 10, {0, 0}, .Planar, false, .I444P10},
	.I444P12  = {"I444P12", 3, 12, {0, 0}, .Planar, false, .I444P12},
	.I444A    = {"I444A", 4, 8, {0, 0}, .Planar, true, .I444},
	.I444AP10 = {"I444AP10", 4, 10, {0, 0}, .Planar, true, .I444P10},
	.I444AP12 = {"I444AP12", 4, 12, {0, 0}, .Planar, true, .I444P12},
	.NV12     = {"NV12", 2, 8, {1, 1}, .Pairs, false, .NV12},
	.RGBA     = {"RGBA", 1, 8, {0, 0}, .Rgb, true, .RGBX},
	.RGBX     = {"RGBX", 1, 8, {0, 0}, .Rgb, false, .RGBX},
	.BGRA     = {"BGRA", 1, 8, {0, 0}, .Bgr, true, .BGRX},
	.BGRX     = {"BGRX", 1, 8, {0, 0}, .Bgr, false, .BGRX},
}

@(private = "file")
PLANES_MOST :: 4
@(private = "file")
CODED_MOST  :: 1 << 20 // our choice: pixels in a row, and rows, so that no product of sizes wraps
@(private = "file")
U32_MOST    :: 1 << 32 - 1

@(private = "file")
Plane :: struct {
	offset, stride: int, // in bytes
}

@(private = "file")
Layout :: struct {
	planes: [PLANES_MOST]Plane,
	size:   int, // of all of them, in bytes
}

@(private = "file")
Area :: struct {
	x, y, w, h: int,
}

@(private = "file")
Range_Of :: enum u8 {None, Full, Limited}

@(private = "file")
Colors :: struct {
	primaries: canvas.Primaries,
	transfer:  canvas.Transfer,
	matrix_:   canvas.Coefficients,
	range:     Range_Of,
}

@(private = "file")
Frame_Head :: struct {
	format:       Pixel_Format,
	coded:        [2]int,
	visible:      Area,
	display:      [2]int,
	timestamp:    int, // in microseconds, like `duration`
	duration:     int,
	has_duration: bool,
	colors:       Colors,
	layout:       Layout,
}

// The slots of a frame. The last three are objects that were asked for before.
@(private = "file")
VF_HEAD, VF_BYTES, VF_RECT, VF_CODED_RECT, VF_COLORS :: 0, 1, 2, 3, 4

// -- VideoColorSpace --

@(private = "file")
colors_object :: proc "contextless" (d: ^Dom, c: Colors, proto: ^js.Object) -> (v: Value, ok: bool) {
	name :: proc "contextless" (vm: ^VM, text: string) -> (v: Value, ok: bool) {
		if text == "" {
			return js.NULL, true
		}
		v = text_value(vm, text) or_return
		return js.keep(vm, v), true
	}
	vm := &d.vm
	primaries := name(vm, canvas.PRIMARIES_NAMES[c.primaries]) or_return
	transfer := name(vm, canvas.TRANSFER_NAMES[c.transfer]) or_return
	coefficients := name(vm, canvas.COEFFICIENTS_NAMES[c.matrix_]) or_return
	range := js.NULL if c.range == .None else js.bool_value(c.range == .Full)
	h := record_on(d, proto, .Video_Space, &RECORD_CLASS, primaries, transfer, coefficients, range) or_return
	return js.keep(vm, js.object_value(h)), true
}

// https://w3c.github.io/webcodecs/#dictdef-videocolorspaceinit
@(private = "file")
colors_read :: proc "contextless" (vm: ^VM, v: Value) -> (c: Colors, ok: bool) {
	options_check(vm, v) or_return
	if !js.is_object(v) {
		return c, true
	}
	member :: proc "contextless" (vm: ^VM, v: Value, name: string) -> (given: Value, ok: bool) {
		given = option_get(vm, v, name) or_return
		return js.UNDEFINED if given == js.NULL else js.keep(vm, given), true
	}
	if range := member(vm, v, "fullRange") or_return; range != js.UNDEFINED {
		c.range = .Full if js.to_boolean(range) else .Limited
	}
	c.matrix_ = enum_read(vm, member(vm, v, "matrix") or_return, &canvas.COEFFICIENTS_NAMES, canvas.Coefficients.None) or_return
	c.primaries = enum_read(vm, member(vm, v, "primaries") or_return, &canvas.PRIMARIES_NAMES, canvas.Primaries.None) or_return
	c.transfer = enum_read(vm, member(vm, v, "transfer") or_return, &canvas.TRANSFER_NAMES, canvas.Transfer.None) or_return
	return c, true
}

@(private)
video_space_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	return colors_object(of(vm), colors_read(vm, js.arg(args, 0)) or_return, proto)
}

@(private = "file")
video_space_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	which := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Video_Space) or_return
	return slot(h, which)^, true
}

@(private = "file")
video_space_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Video_Space) or_return
	o := js.plain_new(vm)
	(o != nil) or_return
	js.keep(vm, js.object_value(o))
	for name, i in ([?]string{"primaries", "transfer", "matrix", "fullRange"}) {
		js.define(vm, o, js.key_of(vm, name) or_return, slot(h, i)^) or_return
	}
	return js.object_value(o), true
}

// -- Formats and layouts --

@(private = "file")
format_read :: proc "contextless" (vm: ^VM, v: Value) -> (format: Pixel_Format, ok: bool) {
	buffer: [16]u8
	text := js.string_text(js.to_string(vm, v) or_return, buffer[:])
	for f, i in FORMATS {
		if f.name == text {
			return i, true
		}
	}
	return .I420, js.throw_type(vm, "There is no such pixel format")
}

@(private = "file")
is_rgb :: #force_inline proc "contextless" (format: Pixel_Format) -> bool {
	return format >= .RGBA
}

// What a plane has of a part of the picture: where that begins, the bytes of a row, and the rows. Half a sample counts as one.
@(private = "file")
plane_part :: proc "contextless" (format: Pixel_Format, plane: int, area: Area) -> (x, y, row, rows: int) {
	f := FORMATS[format]
	shifts := f.shifts if plane == 1 || plane == 2 else 0
	unit := 4 if is_rgb(format) else 2 if f.depth > 8 || f.kind == .Pairs && plane == 1 else 1
	x, y = area.x >> shifts.x * unit, area.y >> shifts.y
	row, rows = (area.w + 1 << shifts.x - 1) >> shifts.x * unit, (area.h + 1 << shifts.y - 1) >> shifts.y
	return
}

// Of a picture of that size, one plane after the other or as `given` has them.
// https://w3c.github.io/webcodecs/#videoframe-compute-layout-and-allocation-size
@(private = "file")
layout_make :: proc "contextless" (vm: ^VM, format: Pixel_Format, size: [2]int, given: []Plane) -> (l: Layout, ok: bool) {
	count := FORMATS[format].planes
	if given != nil && len(given) != count {
		return l, js.throw_type(vm, "The layout has the wrong number of planes")
	}
	ends: [PLANES_MOST]int
	for i in 0 ..< count {
		_, _, row, rows := plane_part(format, i, {0, 0, size.x, size.y})
		p := Plane{l.size, row}
		if given != nil {
			p = given[i]
			if p.stride < row {
				return l, js.throw_type(vm, "The stride of plane %i is too small", i)
			}
		}
		ends[i] = p.offset + p.stride * rows
		if ends[i] > U32_MOST {
			return l, js.throw_type(vm, "The layout is too large")
		}
		for before, j in l.planes[:i] {
			if ends[i] > before.offset && ends[j] > p.offset {
				return l, js.throw_type(vm, "Two planes of the layout overlap")
			}
		}
		l.planes[i] = p
		l.size = max(l.size, ends[i])
	}
	return l, true
}

// The member `layout` of some options. nil if there is none
@(private = "file")
planes_read :: proc "contextless" (vm: ^VM, options: Value, room: ^[PLANES_MOST + 1]Plane) -> (given: []Plane, ok: bool) {
	v := option_get(vm, options, "layout") or_return
	if v == js.UNDEFINED {
		return nil, true
	}
	if !js.is_object(v) {
		return nil, js.throw_type(vm, "The layout is not a list")
	}
	list := js.list_from(vm, v) or_return
	js.keep(vm, js.object_value(list))
	count := min(int(list.count), len(room)) // one too many is as wrong as more
	for i in 0 ..< count {
		one := list.items[i]
		if !js.is_object(one) {
			return nil, js.throw_type(vm, "Plane %i of the layout is not an object", i)
		}
		room[i].offset = number_enforced(vm, option_get(vm, one, "offset") or_return, 0, U32_MOST) or_return
		room[i].stride = number_enforced(vm, option_get(vm, one, "stride") or_return, 0, U32_MOST) or_return
	}
	return room[:count], true
}

// A DOMRectInit in some options, which has to lie in the coded size and begin at a whole sample of each plane.
// https://w3c.github.io/webcodecs/#videoframe-parse-visible-rect
@(private = "file")
area_read :: proc "contextless" (vm: ^VM, options: Value, name: string, format: Pixel_Format, coded: [2]int, usual: Area) -> (area: Area, given, ok: bool) {
	v := option_get(vm, options, name) or_return
	if v == js.UNDEFINED {
		return usual, false, true
	}
	js.keep(vm, v)
	options_check(vm, v) or_return
	n: [4]f64
	if js.is_object(v) {
		for member, i in ([4]string{"height", "width", "x", "y"}) {
			if one := option_get(vm, v, member) or_return; one != js.UNDEFINED {
				n[i] = js.to_number(vm, one) or_return
			}
		}
	}
	h, w, x, y := n[0], n[1], n[2], n[3]
	if !(x >= 0 && y >= 0 && w >= 1 && h >= 1 && x + w <= f64(coded.x) && y + h <= f64(coded.y)) {
		return usual, true, js.throw_type(vm, "The rectangle is empty or not within the frame")
	}
	area = {int(x), int(y), int(w), int(h)}
	shifts := FORMATS[format].shifts
	if area.x & (1 << shifts.x - 1) != 0 || area.y & (1 << shifts.y - 1) != 0 {
		return usual, true, js.throw_type(vm, "The rectangle begins within a sample")
	}
	return area, true, true
}

// Copies the planes of a part of the picture. Both have room for it.
@(private = "file")
planes_copy :: proc "contextless" (format: Pixel_Format, area: Area, from: []u8, from_layout: ^Layout, to: []u8, to_layout: ^Layout) {
	f := FORMATS[format]
	for i in 0 ..< f.planes {
		x, y, row, rows := plane_part(format, i, area)
		a, b := from_layout.planes[i], to_layout.planes[i]
		for line in 0 ..< rows {
			into := to[b.offset + line * b.stride:][:row]
			copy(into, from[a.offset + (y + line) * a.stride + x:][:row])
			if is_rgb(format) && !f.has_alpha { // what nobody should look at. https://github.com/w3c/webcodecs/issues/971
				for at := 3; at < row; at += 4 {
					into[at] = 255
				}
			}
		}
	}
}

// -- Colors of pixels --

@(private = "file")
Sampler :: struct {
	head:      ^Frame_Head,
	bytes:     []u8,
	format:    Format,
	kr, kb:    f32, // how bright red and blue are
	is_gbr:    bool, // the planes are green, blue and red
	low, high: f32, // black and white
	middle:    f32, // no color
	spread:    f32, // between the strongest two colors
	most:      f32, // the largest sample
	converter: canvas.Converter,
}

@(private = "file")
sampler_open :: proc "contextless" (s: ^Sampler, head: ^Frame_Head, bytes: []u8, to: canvas.Space) {
	s.head, s.bytes, s.format = head, bytes, FORMATS[head.format]
	c := head.colors
	transfer := c.transfer
	if transfer == .None {
		transfer = .Srgb if is_rgb(head.format) else .Bt709
	}
	canvas.converter_open(&s.converter, c.primaries, transfer, to)
	switch c.matrix_ { // ITU-T H.273, table 4
	case .Rgb:                 s.is_gbr = true
	case .None, .Bt709:        s.kr, s.kb = 0.2126, 0.0722
	case .Bt470bg, .Smpte170m: s.kr, s.kb = 0.299, 0.114
	case .Bt2020_Ncl:          s.kr, s.kb = 0.2627, 0.0593
	}
	unit := f32(uint(1) << (s.format.depth - 8))
	s.most = 256 * unit - 1
	s.middle = 128 * unit
	s.low, s.high, s.spread = 16 * unit, 235 * unit, 224 * unit
	if c.range == .Full {
		s.low, s.high, s.spread = 0, s.most, s.most
	}
}

@(private = "file")
sample :: #force_inline proc "contextless" (s: ^Sampler, plane, x, y: int) -> f32 {
	p := s.head.layout.planes[plane]
	at := p.offset + y * p.stride
	if s.format.depth > 8 {
		at += 2 * x
		return min(f32(u32(s.bytes[at]) | u32(s.bytes[at + 1]) << 8), s.most)
	}
	return f32(s.bytes[at + x])
}

// As 0xAARRGGBB, not multiplied by the alpha
@(private = "file")
color_at :: proc "contextless" (s: ^Sampler, x, y: int) -> u32 {
	if s.format.kind == .Rgb || s.format.kind == .Bgr {
		p := s.head.layout.planes[0]
		c := s.bytes[p.offset + y * p.stride + 4 * x:][:4]
		red, blue := c[0], c[2]
		if s.format.kind == .Bgr {
			red, blue = blue, red
		}
		alpha := u32(c[3]) if s.format.has_alpha else 255
		return canvas.convert_pixel(&s.converter, alpha << 24 | u32(red) << 16 | u32(c[1]) << 8 | u32(blue))
	}
	cx, cy := x >> s.format.shifts.x, y >> s.format.shifts.y
	bright, u, v := sample(s, 0, x, y), f32(0), f32(0)
	if s.format.kind == .Pairs {
		u, v = sample(s, 1, 2 * cx, cy), sample(s, 1, 2 * cx + 1, cy)
	} else {
		u, v = sample(s, 1, cx, cy), sample(s, 2, cx, cy)
	}
	rgb: [3]f32
	if s.is_gbr {
		rgb = ([3]f32{v, bright, u} - s.low) / (s.high - s.low)
	} else {
		bright = (bright - s.low) / (s.high - s.low)
		u, v = (u - s.middle) / s.spread, (v - s.middle) / s.spread
		rgb.r = bright + 2 * (1 - s.kr) * v
		rgb.b = bright + 2 * (1 - s.kb) * u
		rgb.g = (bright - s.kr * rgb.r - s.kb * rgb.b) / (1 - s.kr - s.kb)
	}
	alpha := u32(255)
	if s.format.has_alpha {
		alpha = u32(sample(s, 3, x, y) / s.most * 255 + 0.5)
	}
	return alpha << 24 | canvas.convert(&s.converter, rgb)
}

// -- Frames --

@(private = "file")
frame_head :: #force_inline proc "contextless" (h: ^js.Host) -> ^Frame_Head {
	return (^Frame_Head)(buffer_of(slot(h, VF_HEAD)^).bytes)
}

@(private = "file")
frame_make :: proc "contextless" (d: ^Dom, head: ^Frame_Head, bytes: Value, proto: ^js.Object) -> (v: Value, ok: bool) {
	b := js.vm_new_buffer(&d.vm, size_of(Frame_Head)) or_return
	(^Frame_Head)(b.bytes)^ = head^
	h := record_on(d, proto, .Video_Frame, &RECORD_CLASS, js.object_value(b), bytes, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED) or_return
	return js.object_value(h), true
}

// A frame that is not closed
@(private = "file")
this_frame :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	d, h = this_record(vm, this, .Video_Frame) or_return
	return d, h, slot(h, VF_BYTES)^ != js.UNDEFINED || throw_dom(d, .Invalid_State, "The VideoFrame is closed")
}

// What `drawImage` takes of a frame
@(private)
video_frame_source :: proc "contextless" (d: ^Dom, h: ^js.Host, space: canvas.Space) -> (s: Drawable, ok: bool) {
	_, _ = this_frame(&d.vm, js.object_value(h)) or_return
	head := frame_head(h)
	area := head.visible
	b := js.vm_new_buffer(&d.vm, area.w * area.h * 4) or_return
	to := ([^]u32)(b.bytes)[:area.w * area.h]
	sampler: Sampler
	sampler_open(&sampler, head, js.vm_bytes(slot(h, VF_BYTES)^) or_else nil, space)
	for y in 0 ..< area.h {
		for x in 0 ..< area.w {
			to[y * area.w + x] = color_at(&sampler, area.x + x, area.y + y)
		}
	}
	spend(d, len(to) / 2)
	return {
		pixels = to, pitch = area.w, size = {area.w, area.h}, whole = {f64(head.display.x), f64(head.display.y)}, is_there = true, space = space,
	}, true
}

// What both kinds of options have. `display` stays as it is without them, and `is_sized` says whether they are there.
@(private = "file")
times_read :: proc "contextless" (vm: ^VM, options: Value, head: ^Frame_Head, needs_time: bool) -> (is_sized, ok: bool) {
	if v := option_get(vm, options, "duration") or_return; v != js.UNDEFINED {
		head.duration, head.has_duration = number_enforced(vm, v, 0, 1 << 53 - 1) or_return, true
	}
	if v := option_get(vm, options, "timestamp") or_return; v != js.UNDEFINED {
		head.timestamp = number_enforced(vm, v, -(1 << 53 - 1), 1 << 53 - 1) or_return
	} else if needs_time {
		return false, js.throw_type(vm, "The frame needs a timestamp")
	}
	size: [2]int
	has: [2]bool
	for name, i in ([2]string{"displayWidth", "displayHeight"}) {
		if v := option_get(vm, options, name) or_return; v != js.UNDEFINED {
			size[i], has[i] = number_enforced(vm, v, 0, U32_MOST) or_return, true
		}
	}
	if has[0] != has[1] || has[0] && (size.x == 0 || size.y == 0) {
		return false, js.throw_type(vm, "displayWidth and displayHeight have to be there both and not be 0")
	}
	if has[0] {
		head.display = size
	}
	return has[0], true
}

// https://w3c.github.io/webcodecs/#dom-videoframe-videoframe
@(private)
video_frame_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	proto := proto_for_new(vm) or_return
	options := js.arg(args, 1)
	options_check(vm, options) or_return
	if _, is_bytes := js.vm_bytes(args[0]); is_bytes {
		if !js.is_object(options) {
			return js.UNDEFINED, js.throw_type(vm, "The frame needs a format, a size and a timestamp")
		}
		return frame_from_bytes(vm, args[0], options, proto)
	}
	return frame_from_picture(vm, args[0], options, proto)
}

// Only the visible part is kept, so that is the coded size from then on.
@(private = "file")
frame_from_bytes :: proc "contextless" (vm: ^VM, data, options: Value, proto: ^js.Object) -> (result: Value, ok: bool) {
	d := of(vm)
	head: Frame_Head
	format := option_get(vm, options, "format") or_return
	head.format = format_read(vm, format) or_return // without one it is "undefined", which is none
	for name, i in ([2]string{"codedWidth", "codedHeight"}) {
		head.coded[i] = number_enforced(vm, option_get(vm, options, name) or_return, 1, CODED_MOST) or_return
	}
	area, _ := area_read(vm, options, "visibleRect", head.format, head.coded, {0, 0, head.coded.x, head.coded.y}) or_return
	is_sized := times_read(vm, options, &head, true) or_return
	if !is_sized {
		head.display = {area.w, area.h}
	}
	if v := option_get(vm, options, "colorSpace") or_return; v != js.UNDEFINED {
		js.keep(vm, v)
		head.colors = colors_read(vm, v) or_return
	} else if is_rgb(head.format) {
		head.colors = {.Bt709, .Srgb, .Rgb, .Full}
	} else {
		head.colors = {.Bt709, .Bt709, .Bt709, .Limited}
	}
	room: [PLANES_MOST + 1]Plane
	given := planes_read(vm, options, &room) or_return
	from := layout_make(vm, head.format, head.coded, given) or_return
	moved := js.array_new(vm)
	(moved != nil) or_return
	js.keep(vm, js.object_value(moved))
	if v := option_get(vm, options, "transfer") or_return; v != js.UNDEFINED {
		if !js.is_object(v) {
			return js.UNDEFINED, js.throw_type(vm, "The transfer list is not a list")
		}
		moved = js.list_from(vm, v) or_return
		js.keep(vm, js.object_value(moved))
	}
	for one, i in moved.items[:moved.count] {
		is_twice := false
		for other in moved.items[:i] {
			is_twice ||= other == one
		}
		if is_twice || !js.vm_can_detach(one) {
			return js.UNDEFINED, throw_dom(d, .Data_Clone, "A value in the transfer list cannot be transferred")
		}
	}
	head.layout = layout_make(vm, head.format, {area.w, area.h}, nil) or_return
	// The size is looked at before memory is taken for it, and no script runs from here on.
	if bytes, _ := js.vm_bytes(data); len(bytes) < from.size {
		return js.UNDEFINED, js.throw_type(vm, "The data is too short for the frame")
	}
	b := js.vm_new_buffer(vm, head.layout.size) or_return
	bytes, _ := js.vm_bytes(data)
	planes_copy(head.format, area, bytes, &from, b.bytes[:b.length], &head.layout)
	spend(d, head.layout.size / 64)
	head.coded = {area.w, area.h}
	head.visible = {0, 0, area.w, area.h}
	for one in moved.items[:moved.count] {
		js.vm_detach(one)
	}
	return frame_make(d, &head, js.object_value(b), proto)
}

@(private = "file")
Alpha :: enum u8 {Keep, Discard}
@(private = "file", rodata)
ALPHA_NAMES := [Alpha]string{.Keep = "keep", .Discard = "discard"}

// Of another frame, or of anything else that can be drawn
@(private = "file")
frame_from_picture :: proc "contextless" (vm: ^VM, picture, options: Value, proto: ^js.Object) -> (result: Value, ok: bool) {
	d := of(vm)
	head: Frame_Head
	bytes: Value
	other, is_frame := host_in(picture, .Video_Frame)
	if is_frame {
		_, _ = this_frame(vm, picture) or_return
		head, bytes = frame_head(other)^, slot(other, VF_BYTES)^
	} else {
		if !js.is_object(options) {
			_ = source_read(d, picture) or_return
			return js.UNDEFINED, js.throw_type(vm, "The frame needs a timestamp")
		}
		s := source_read(d, picture) or_return
		if s.is_foreign {
			return js.UNDEFINED, throw_dom(d, .Security, "The picture is of another site")
		}
		if s.size.x == 0 || s.size.y == 0 || s.size.x > CODED_MOST || s.size.y > CODED_MOST {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "The picture has no pixels yet")
		}
		size := s.size
		head.format, head.coded, head.visible = .RGBA, size, {0, 0, size.x, size.y}
		head.display = {max(int(s.whole.x + 0.5), 1), max(int(s.whole.y + 0.5), 1)}
		head.colors = {canvas.space_primaries(s.space), .Srgb, .Rgb, .Full}
		head.layout = layout_make(vm, .RGBA, size, nil) or_return
		b := js.vm_new_buffer(vm, head.layout.size) or_return
		s = source_read(d, picture) or_return // making room can have taken it away
		if s.size != size {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "The picture has no pixels any more")
		}
		for y in 0 ..< (size.y if s.is_there else 0) {
			for x in 0 ..< size.x {
				c := s.pixels[y * s.pitch + x]
				to := b.bytes[(y * size.x + x) * 4:][:4]
				to[0], to[1], to[2], to[3] = u8(c >> 16), u8(c >> 8), u8(c), u8(c >> 24)
			}
		}
		spend(d, size.x * size.y / 16)
		bytes = js.object_value(b)
	}
	js.keep(vm, bytes)
	if js.is_object(options) {
		alpha := enum_read(vm, option_get(vm, options, "alpha") or_return, &ALPHA_NAMES, Alpha.Keep) or_return
		before, shown := head.visible, head.display
		area, is_cut := area_read(vm, options, "visibleRect", head.format, head.coded, before) or_return
		head.visible = area
		is_sized := times_read(vm, options, &head, !is_frame) or_return
		if is_cut && !is_sized { // its pixels stay as large as they were
			head.display.x = int(math.floor(f64(shown.x) * f64(area.w) / f64(before.w) + 0.5))
			head.display.y = int(math.floor(f64(shown.y) * f64(area.h) / f64(before.h) + 0.5))
			if head.display.x == 0 || head.display.y == 0 {
				return js.UNDEFINED, js.throw_type(vm, "Nothing would be seen of the frame")
			}
		}
		if alpha == .Discard {
			head.format = FORMATS[head.format].opaque
		}
	}
	return frame_make(d, &head, bytes, proto)
}

@(private = "file")
Frame_Get :: enum i32 {Format, Timestamp, Duration, Coded_Width, Coded_Height, Coded_Rect, Visible_Rect, Display_Width, Display_Height, Colors}

@(private = "file")
video_frame_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Frame_Get(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Video_Frame) or_return
	head := frame_head(h)
	is_closed := slot(h, VF_BYTES)^ == js.UNDEFINED
	rect :: proc "contextless" (d: ^Dom, h: ^js.Host, index: int, area: Area) -> (v: Value, ok: bool) {
		if slot(h, index)^ == js.UNDEFINED {
			proto := proto_of(d, .Dom_Rect) or_return
			v = rect_on(d, proto, f64(area.x), f64(area.y), f64(area.w), f64(area.h)) or_return
			slot(h, index)^ = v
		}
		return slot(h, index)^, true
	}
	switch what {
	case .Format:         return js.NULL if is_closed else text_value(vm, FORMATS[head.format].name) or_return, true
	case .Timestamp:      return js.number_value(f64(head.timestamp)), true
	case .Duration:       return js.number_value(f64(head.duration)) if head.has_duration else js.NULL, true
	case .Coded_Width:    return js.number_value(0 if is_closed else f64(head.coded.x)), true
	case .Coded_Height:   return js.number_value(0 if is_closed else f64(head.coded.y)), true
	case .Display_Width:  return js.number_value(0 if is_closed else f64(head.display.x)), true
	case .Display_Height: return js.number_value(0 if is_closed else f64(head.display.y)), true
	case .Coded_Rect:
		if is_closed {
			return js.NULL, true
		}
		return rect(d, h, VF_CODED_RECT, {0, 0, head.coded.x, head.coded.y})
	case .Visible_Rect:
		if is_closed {
			return js.NULL, true
		}
		return rect(d, h, VF_RECT, head.visible)
	case .Colors:
		if slot(h, VF_COLORS)^ == js.UNDEFINED {
			proto := proto_of(d, .Video_Space) or_return
			made := colors_object(d, {} if is_closed else head.colors, proto) or_return
			slot(h, VF_COLORS)^ = made
		}
		return slot(h, VF_COLORS)^, true
	}
	return js.UNDEFINED, true
}

@(private = "file")
video_frame_clone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_frame(vm, this) or_return
	proto := proto_of(d, .Video_Frame) or_return
	head := frame_head(h)^
	return frame_make(d, &head, slot(h, VF_BYTES)^, proto)
}

@(private = "file")
video_frame_close :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Video_Frame) or_return
	for i in VF_BYTES ..= VF_COLORS {
		slot(h, i)^ = js.UNDEFINED
	}
	return js.UNDEFINED, true
}

@(private = "file")
Copy_Wish :: struct {
	area:     Area,
	format:   Pixel_Format,
	converts: bool, // to `format`, with the colors of `space`
	space:    canvas.Space,
	layout:   Layout,
}

// https://w3c.github.io/webcodecs/#videoframe-parse-videoframecopytooptions
@(private = "file")
copy_wish :: proc "contextless" (d: ^Dom, h: ^js.Host, options: Value) -> (w: Copy_Wish, ok: bool) {
	vm := &d.vm
	head := frame_head(h)^
	w.area, w.format = head.visible, head.format
	options_check(vm, options) or_return
	room: [PLANES_MOST + 1]Plane
	given: []Plane
	if js.is_object(options) {
		w.space = space_option(vm, options, .Srgb) or_return
		if v := option_get(vm, options, "format") or_return; v != js.UNDEFINED {
			w.format = format_read(vm, v) or_return
			w.converts = is_rgb(w.format)
			if !w.converts && w.format != head.format {
				return w, throw_dom(d, .Not_Supported, "A frame can only be converted to RGB")
			}
		}
		given = planes_read(vm, options, &room) or_return
		w.area, _ = area_read(vm, options, "rect", head.format, head.coded, head.visible) or_return
	}
	w.layout = layout_make(vm, w.format, {w.area.w, w.area.h}, given) or_return
	return w, true
}

@(private = "file")
video_frame_size :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_frame(vm, this) or_return
	w := copy_wish(d, h, js.arg(args, 0)) or_return
	return js.number_value(f64(w.layout.size)), true
}

@(private = "file")
video_frame_copy :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	planes, good := frame_copy(vm, this, args)
	return promised(vm, planes, good)
}

// https://w3c.github.io/webcodecs/#dom-videoframe-copyto
@(private = "file")
frame_copy :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (planes: Value, ok: bool) {
	need(vm, args, 1) or_return
	if _, is_bytes := js.vm_bytes(args[0]); !is_bytes {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not an ArrayBuffer or a view of one")
	}
	d, h := this_frame(vm, this) or_return
	w := copy_wish(d, h, js.arg(args, 1)) or_return
	_, _ = this_frame(vm, this) or_return // a script may have run
	list := js.array_new(vm)
	(list != nil) or_return
	planes = js.keep(vm, js.object_value(list))
	for p in w.layout.planes[:FORMATS[w.format].planes] {
		o := js.plain_new(vm)
		(o != nil) or_return
		js.keep(vm, js.object_value(o))
		js.define(vm, o, js.key_of(vm, "offset") or_return, js.number_value(f64(p.offset))) or_return
		js.define(vm, o, js.key_of(vm, "stride") or_return, js.number_value(f64(p.stride))) or_return
		js.array_push(vm, list, js.object_value(o)) or_return
	}
	// Nothing is made in the VM from here on.
	target := js.as_object(args[0])
	into := (^js.Buffer)(target) if target.kind == .Buffer else (^js.View)(target).buffer
	to, _ := js.vm_bytes(args[0])
	if into.is_immutable || len(to) < w.layout.size {
		return js.UNDEFINED, js.throw_type(vm, "The frame does not fit into that buffer")
	}
	head := frame_head(h)
	from, _ := js.vm_bytes(slot(h, VF_BYTES)^)
	if !w.converts {
		planes_copy(w.format, w.area, from, &head.layout, to, &w.layout)
		spend(d, w.layout.size / 64)
		return planes, true
	}
	sampler: Sampler
	sampler_open(&sampler, head, from, w.space)
	f := FORMATS[w.format]
	for y in 0 ..< w.area.h {
		row := to[w.layout.planes[0].offset + y * w.layout.planes[0].stride:][:4 * w.area.w]
		for x in 0 ..< w.area.w {
			c := color_at(&sampler, w.area.x + x, w.area.y + y)
			red, blue := u8(c >> 16), u8(c)
			if f.kind == .Bgr {
				red, blue = blue, red
			}
			row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = red, u8(c >> 8), blue, u8(c >> 24) if f.has_alpha else 255
		}
	}
	spend(d, w.area.w * w.area.h / 2)
	return planes, true
}

@(private, rodata)
VIDEO_FRAME_METHODS := [?]js.Method {
	{"allocationSize", video_frame_size, 0}, {"clone", video_frame_clone, 0}, {"close", video_frame_close, 0}, {"copyTo", video_frame_copy, 1},
}
@(private)
VIDEO_FRAME_ROWS := [?]js.Accessor_Row {
	{"format", video_frame_get, nil, i32(Frame_Get.Format)}, {"timestamp", video_frame_get, nil, i32(Frame_Get.Timestamp)},
	{"duration", video_frame_get, nil, i32(Frame_Get.Duration)}, {"codedWidth", video_frame_get, nil, i32(Frame_Get.Coded_Width)},
	{"codedHeight", video_frame_get, nil, i32(Frame_Get.Coded_Height)}, {"codedRect", video_frame_get, nil, i32(Frame_Get.Coded_Rect)},
	{"visibleRect", video_frame_get, nil, i32(Frame_Get.Visible_Rect)}, {"displayWidth", video_frame_get, nil, i32(Frame_Get.Display_Width)},
	{"displayHeight", video_frame_get, nil, i32(Frame_Get.Display_Height)}, {"colorSpace", video_frame_get, nil, i32(Frame_Get.Colors)},
}
@(private, rodata)
VIDEO_SPACE_METHODS := [?]js.Method{{"toJSON", video_space_json, 0}}
@(private)
VIDEO_SPACE_ROWS := [?]js.Accessor_Row {
	{"primaries", video_space_get, nil, 0}, {"transfer", video_space_get, nil, 1}, {"matrix", video_space_get, nil, 2}, {"fullRange", video_space_get, nil, 3},
}
