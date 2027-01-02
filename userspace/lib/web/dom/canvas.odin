#+vet !unused-procedures
package dom

import "base:intrinsics"
import "lib:draw"
import "lib:draw/image"
import "lib:draw/svg"
import "lib:encoding/base64"
import "lib:encoding/hex"
import "lib:math"
import "lib:strconv"
import "lib:web/canvas"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

/*
<canvas>, and what a script draws on it: https://html.spec.whatwg.org/multipage/canvas.html

All memory comes from the VM: the pixels, the paths and what the rasterizer needs. So it counts as memory of the script, and a
collection frees it with the canvas. No script ever gets one of these buffers, so they never move nor lose their bytes.
A canvas on which a picture of another site was drawn can still be seen, but no longer be read.
*/

@(private = "file")
STATES_MOST :: 64 // our choice: `save` within each other. After that it only counts
@(private = "file")
SIDE_MOST   :: 16384 // our choice, like the next ones. A larger canvas has no pixels
@(private = "file")
AREA_MOST   :: 1 << 26
@(private = "file")
DASHES_MOST :: 16
@(private = "file")
EDGES_LEAST :: 8192
@(private = "file")
EDGES_MOST  :: 1 << 18
@(private = "file")
SCRATCH_OPS :: 8192 // of the path for texts and strokes
@(private = "file")
POINTS_MOST :: 1 << 20 // of one path

@(private = "file")
Align :: enum u8 {Start, End, Left, Right, Center}
@(private = "file", rodata)
ALIGN_NAMES := [Align]string{.Start = "start", .End = "end", .Left = "left", .Right = "right", .Center = "center"}
@(private = "file")
Baseline :: enum u8 {Alphabetic, Top, Hanging, Middle, Ideographic, Bottom}
@(private = "file", rodata)
BASELINE_NAMES := [Baseline]string{.Alphabetic = "alphabetic", .Top = "top", .Hanging = "hanging", .Middle = "middle", .Ideographic = "ideographic", .Bottom = "bottom"}
@(private = "file", rodata)
CAP_NAMES := [draw.Cap]string{.Butt = "butt", .Round = "round", .Square = "square"}
@(private = "file", rodata)
JOIN_NAMES := [draw.Join]string{.Miter = "miter", .Round = "round", .Bevel = "bevel"}

@(private = "file")
Ink :: enum {Fill, Stroke}

@(private = "file")
State :: struct {
	m:          draw.Mat2D,
	clip:       draw.Clip, // its masks are put in when it is used
	line:       draw.Stroke, // and so are its dashes
	dashes:     [DASHES_MOST]f64,
	dash_count: int,
	colors:     [Ink]u32,
	alpha:      f64,
	mode:       canvas.Mode,
	font:       canvas.Font,
	align:      Align,
	baseline:   Baseline,
	is_smooth:  bool,
}

// What the record of a context or a Path2D has
@(private = "file")
C_OPS    :: 0 // buffers
@(private = "file")
C_POINTS :: 1
@(private = "file")
C_HEAD   :: 2 // a Head, or for a Path2D only its path
@(private = "file")
C_NODE   :: 3 // the element or OffscreenCanvas
@(private = "file")
C_PIXELS :: 4 // UNDEFINED if there are none
@(private = "file")
C_MASKS  :: 5
@(private = "file")
C_WIDE   :: 6 // the light of pixels with colors that `space` does not have, or UNDEFINED
@(private = "file")
C_STATES :: 7 // for each state the two inks, if they are no colors, and the font as it was written
@(private = "file")
STATE_SLOTS :: 3
@(private = "file")
C_COUNT  :: C_STATES + STATES_MOST * STATE_SLOTS

@(private = "file")
Head :: struct {
	using path:    draw.Path, // in pixels
	states:        [STATES_MOST]State,
	depth:         int,
	deeper:        int, // `save` that had no room
	width, height: int, // of its pixels
	is_stale:      bool, // the size of the element was set, so it begins anew
	is_tainted:    bool,
	space:         canvas.Space, // of its pixels. Always sRGB for an element, as the page shows them as they are
	type:          Color_Type,
}

// https://html.spec.whatwg.org/multipage/canvas.html#canvascolortype
// All is drawn with 8 bits. With float16, what `putImageData` puts also keeps the colors outside of the color space, until something is drawn.
@(private)
Color_Type :: enum u8 {Unorm8, Float16}
@(private = "file", rodata)
COLOR_TYPE_NAMES := [Color_Type]string{.Unorm8 = "unorm8", .Float16 = "float16"}

// Linear light in the color space of the canvas, not cut off. If it is not set, the pixel itself has the color.
@(private = "file")
Wide :: struct {
	light:  [3]f32,
	is_set: b32,
}

@(private)
Canvas_Tools :: struct {
	key:     Value, // the hidden name of the context on its element, or UNDEFINED
	room:    ^js.Buffer, // of all that follows, or nil
	raster:  draw.Raster,
	edges:   int,
	scratch: draw.Path,
	is_new:  bool, // something was drawn that nobody has seen yet
}

@(private)
canvas_open :: proc "contextless" (d: ^Dom) {
	d.canvas = {key = js.UNDEFINED}
}

@(private)
canvas_mark :: proc "contextless" (d: ^Dom) {
	js.vm_mark(&d.vm, d.canvas.key)
	if d.canvas.room != nil {
		js.vm_mark(&d.vm, js.object_value(d.canvas.room))
	}
}

// Whether something was drawn since the last call
canvas_drawn :: proc "contextless" (d: ^Dom) -> bool {
	defer d.canvas.is_new = false
	return d.canvas.is_new
}

// What a <canvas> shows, until a script runs. Without a context it is only as large as that.
canvas_surface :: proc "contextless" (d: ^Dom, id: Id) -> (s: draw.Surface, size: [2]int) {
	size = canvas_size(d, id)
	if h := context_of(d, id); h != nil {
		if head := head_of(h); !head.is_stale && slot(h, C_PIXELS)^ != js.UNDEFINED {
			s = draw.surface(raw_data(pixels_of(h)), head.width, head.width, head.height)
		}
	}
	return
}

// https://html.spec.whatwg.org/multipage/canvas.html#attr-canvas-width
@(private = "file")
canvas_size :: proc "contextless" (d: ^Dom, id: Id) -> (size: [2]int) {
	size = {300, 150}
	for name, i in ([2]string{"width", "height"}) {
		text, has := html.attr(doc(d), id, name)
		value, count := 0, 0
		for c in transmute([]u8)text {
			if c >= '0' && c <= '9' {
				value = min(value * 10 + int(c - '0'), 1 << 30)
				count += 1
			} else if count > 0 || c != ' ' && c != '+' && !(c >= '\t' && c <= '\r') {
				break
			}
		}
		if has && count > 0 {
			size[i] = value
		}
	}
	return
}

@(private = "file")
context_of :: proc "contextless" (d: ^Dom, id: Id) -> ^js.Host {
	if h := d.wrappers[id]; h != nil && d.canvas.key != js.UNDEFINED {
		if c, ok := js.as_host(js.hidden_get(h, d.canvas.key)); ok {
			return c
		}
	}
	return nil
}

// Setting its size makes it empty, also if it stays the same. https://html.spec.whatwg.org/multipage/canvas.html#concept-canvas-set-bitmap-dimensions
@(private)
canvas_note :: proc "contextless" (d: ^Dom, id: Id, name: string) {
	if name == "width" || name == "height" {
		if h := context_of(d, id); h != nil {
			head_of(h).is_stale = true
			d.canvas.is_new = true
		}
	}
}

// The same for an OffscreenCanvas
@(private)
context_resized :: proc "contextless" (h: ^js.Host) {
	head_of(h).is_stale = true
}

@(private)
buffer_of :: #force_inline proc "contextless" (v: Value) -> ^js.Buffer {
	return (^js.Buffer)(js.as_object(v))
}

@(private = "file")
head_of :: #force_inline proc "contextless" (h: ^js.Host) -> ^Head {
	return (^Head)(buffer_of(slot(h, C_HEAD)^).bytes)
}

@(private = "file")
pixels_of :: #force_inline proc "contextless" (h: ^js.Host) -> []u32 {
	b := buffer_of(slot(h, C_PIXELS)^)
	return ([^]u32)(b.bytes)[:b.length / 4]
}

// nil if there are none
@(private = "file")
wide_of :: proc "contextless" (h: ^js.Host) -> []Wide {
	v := slot(h, C_WIDE)^
	if v == js.UNDEFINED {
		return nil
	}
	b := buffer_of(v)
	return ([^]Wide)(b.bytes)[:int(b.length) / size_of(Wide)]
}

@(private = "file")
state_of :: #force_inline proc "contextless" (head: ^Head) -> ^State {
	return &head.states[head.depth]
}

@(private = "file")
state_slot :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> ^Value {
	return slot(h, C_STATES + head_of(h).depth * STATE_SLOTS + index)
}

// All as it was in the beginning, but the pixels. https://html.spec.whatwg.org/multipage/canvas.html#reset-the-rendering-context-to-its-default-state
@(private = "file")
state_begin :: proc "contextless" (h: ^js.Host) {
	head := head_of(h)
	draw.path_clear(&head.path)
	head.depth, head.deeper, head.is_tainted = 0, 0, false
	head.states[0] = {
		m = draw.MAT2D_ONE, clip = draw.clip_open({0, 0, head.width, head.height}, nil), line = {width = 1, miter = 10}, colors = {.Fill = 0xFF000000, .Stroke = 0xFF000000},
		alpha = 1, font = canvas.FONT_USUAL, is_smooth = true,
	}
	for i in 0 ..< STATE_SLOTS {
		state_slot(h, i)^ = js.UNDEFINED
	}
}

// The context of a method, with pixels as large as its element says now
@(private = "file")
this_context :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, head: ^Head, ok: bool) {
	d, h = this_record(vm, this, .Canvas) or_return
	head = head_of(h)
	if head.is_stale {
		pixels_begin(d, h) or_return
	}
	return d, h, head, true
}

@(private = "file")
pixels_begin :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	head := head_of(h)
	size: [2]int
	if off, is_off := host_in(slot(h, C_NODE)^, .Offscreen); is_off {
		size = offscreen_size(off)
	} else {
		id, _ := node_in(d, slot(h, C_NODE)^)
		size = canvas_size(d, id)
	}
	if size.x > SIDE_MOST || size.y > SIDE_MOST || size.x * size.y > AREA_MOST {
		size = 0
	}
	if size.x * size.y == 0 {
		size = 0
	}
	slot(h, C_WIDE)^ = js.UNDEFINED
	if slot(h, C_PIXELS)^ != js.UNDEFINED && size == {head.width, head.height} {
		intrinsics.mem_zero(raw_data(pixels_of(h)), size.x * size.y * 4)
	} else {
		slot(h, C_PIXELS)^ = js.UNDEFINED
		head.width, head.height = 0, 0
		if size.x > 0 {
			b := js.vm_new_buffer(&d.vm, size.x * size.y * 4) or_return
			slot(h, C_PIXELS)^ = js.object_value(b)
		}
		head.width, head.height = size.x, size.y
		slot(h, C_MASKS)^ = js.UNDEFINED
	}
	head.is_stale = false
	state_begin(h)
	return true
}

@(private)
canvas_context :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := this_tag(vm, this, true) or_return
	buffer: [16]u8
	kind := js.string_text(arg_string(vm, args, 0) or_return, buffer[:])
	if kind != "2d" {
		return js.NULL, true
	}
	id, _ := node_in(d, this)
	if h := context_of(d, id); h != nil {
		return js.object_value(h), true
	}
	if d.canvas.key == js.UNDEFINED {
		d.canvas.key = js.hidden_name(vm) or_return
	}
	type := color_type_option(vm, js.arg(args, 1)) or_return
	if h := context_of(d, id); h != nil { // a script may have run
		return js.object_value(h), true
	}
	h := context_make(d, this, .Context_2D, .Srgb, type) or_return
	holder, _ := js.as_host(this)
	js.hidden_set(vm, holder, d.canvas.key, js.object_value(h)) or_return
	return js.object_value(h), true
}

@(private)
context_make :: proc "contextless" (d: ^Dom, holder: Value, which: Interface, space: canvas.Space, type: Color_Type) -> (h: ^js.Host, ok: bool) {
	vm := &d.vm
	values: [C_COUNT]Value
	for &v in values {
		v = js.UNDEFINED
	}
	values[C_NODE] = holder
	head := js.vm_new_buffer(vm, size_of(Head)) or_return
	values[C_HEAD] = js.object_value(head)
	h = record_new(d, which, .Canvas, &RECORD_CLASS, ..values[:]) or_return
	js.keep(vm, js.object_value(h))
	head_of(h).space, head_of(h).type = space, type
	path_room(d, h) or_return
	pixels_begin(d, h) or_return
	return h, true
}

// Room for one more piece of a path, whatever it is: the largest has some 40 points.
@(private = "file")
path_room :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	p := (^draw.Path)(buffer_of(slot(h, C_HEAD)^).bytes)
	if len(p.ops) - p.op_count >= 32 && len(p.points) - p.point_count >= 64 {
		return true
	}
	return path_grow(d, h, 2 * p.op_count + 64)
}

@(private = "file")
path_grow :: proc "contextless" (d: ^Dom, h: ^js.Host, ops: int) -> bool {
	p := (^draw.Path)(buffer_of(slot(h, C_HEAD)^).bytes)
	points := 2 * max(ops, p.point_count)
	if points > POINTS_MOST {
		return true // what does not fit is left out
	}
	a := js.vm_new_buffer(&d.vm, ops * size_of(draw.Path_Op)) or_return
	b := js.vm_new_buffer(&d.vm, points * size_of([2]f64)) or_return
	new_ops, new_points := ([^]draw.Path_Op)(a.bytes)[:ops], ([^][2]f64)(b.bytes)[:points]
	copy(new_ops, p.ops[:p.op_count])
	copy(new_points, p.points[:p.point_count])
	p.ops, p.points = new_ops, new_points
	slot(h, C_OPS)^, slot(h, C_POINTS)^ = js.object_value(a), js.object_value(b)
	return true
}

// The rasterizer, for a canvas of that size
@(private = "file")
tools_ready :: proc "contextless" (d: ^Dom, width, height: int, edges := EDGES_LEAST) -> bool {
	t := &d.canvas
	if t.room != nil && t.raster.width >= width && t.raster.height >= height && t.edges >= edges {
		return true
	}
	w, h, e := max(width, t.raster.width, 1), max(height, t.raster.height, 1), max(edges, t.edges)
	bytes := draw.raster_bytes(w, h, e)
	t.room, t.edges, t.raster.width, t.raster.height = nil, 0, 0, 0
	b := js.vm_new_buffer(&d.vm, (bytes + 15) / 16 * 16 + SCRATCH_OPS * (2 * size_of([2]f64) + size_of(draw.Path_Op))) or_return
	if !draw.raster_open(&t.raster, b.bytes[:bytes], w, h, e) {
		return js.throw_range(&d.vm, "The canvas is too large")
	}
	at := (bytes + 15) / 16 * 16
	points := ([^][2]f64)(b.bytes[at:])[:2 * SCRATCH_OPS]
	t.scratch = draw.path_open(([^]draw.Path_Op)(b.bytes[at + len(points) * size_of([2]f64):])[:SCRATCH_OPS], points)
	t.room, t.edges = b, e
	return true
}

// -- Numbers --

// Those that a method gets. Not `finite`: nothing is to happen.
@(private = "file")
numbers :: proc "contextless" (vm: ^VM, args: []Value, into: []f64, least: int) -> (finite, ok: bool) {
	need(vm, args, least) or_return
	finite = true
	for &one, i in into {
		if i < len(args) && args[i] != js.UNDEFINED || i < least {
			one = js.to_number(vm, args[i]) or_return
			finite &&= one - one == 0
		}
	}
	return finite, true
}

@(private = "file")
name_find :: proc "contextless" (names: ^[$E]string, text: string) -> (which: E, ok: bool) {
	for name, i in names {
		if name == text {
			return i, true
		}
	}
	return
}

// -- Paths --

@(private = "file")
Piece :: enum {Move, Line, Quad, Cubic, Arc, Arc_To, Ellipse, Rect, Close}

@(private = "file", rodata)
PIECE_NUMBERS := [Piece]int{.Move = 2, .Line = 2, .Quad = 4, .Cubic = 6, .Arc = 5, .Arc_To = 5, .Ellipse = 7, .Rect = 4, .Close = 0}

// The path of a context, or a Path2D, and the map for what is added to it
@(private = "file")
this_path :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, p: ^draw.Path, m: draw.Mat2D, h: ^js.Host, ok: bool) {
	is_host: bool
	if h, is_host = js.as_host(this); is_host && what_of(h) == .Path {
		d = of(vm)
		path_room(d, h) or_return
		return d, (^draw.Path)(buffer_of(slot(h, C_HEAD)^).bytes), draw.MAT2D_ONE, h, true
	}
	head: ^Head
	d, h, head = this_context(vm, this) or_return
	path_room(d, h) or_return
	return d, &head.path, state_of(head).m, h, true
}

@(private = "file")
piece_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value, piece: Piece) -> (result: Value, ok: bool) {
	n: [7]f64
	count := PIECE_NUMBERS[piece]
	_, _, _, _ = this_path(vm, this) or_return
	finite := numbers(vm, args, n[:count], count) or_return
	is_back := js.to_boolean(js.arg(args, count))
	d, p, m, _ := this_path(vm, this) or_return // a script may have run
	spend(d, 4)
	if !finite {
		return js.UNDEFINED, true
	}
	if (piece == .Arc && n[2] < 0) || (piece == .Arc_To && n[4] < 0) || (piece == .Ellipse && (n[2] < 0 || n[3] < 0)) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "The radius is negative")
	}
	switch piece {
	case .Move:    canvas.move(p, m, n[0], n[1])
	case .Line:    canvas.line(p, m, n[0], n[1])
	case .Quad:    canvas.quad(p, m, n[0], n[1], n[2], n[3])
	case .Cubic:   canvas.cubic(p, m, n[0], n[1], n[2], n[3], n[4], n[5])
	case .Arc:     canvas.arc(p, m, n[0], n[1], n[2], n[2], 0, n[3], n[4], is_back)
	case .Arc_To:  canvas.arc_to(p, m, n[0], n[1], n[2], n[3], n[4])
	case .Ellipse: canvas.arc(p, m, n[0], n[1], n[2], n[3], n[4], n[5], n[6], is_back)
	case .Rect:    canvas.rect(p, m, n[0], n[1], n[2], n[3])
	case .Close:   draw.path_close(p)
	}
	return js.UNDEFINED, true
}

@(private = "file")
path_move :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Move) }
@(private = "file")
path_line :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Line) }
@(private = "file")
path_quad :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Quad) }
@(private = "file")
path_cubic :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Cubic) }
@(private = "file")
path_arc :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Arc) }
@(private = "file")
path_arc_to :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Arc_To) }
@(private = "file")
path_ellipse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Ellipse) }
@(private = "file")
path_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Rect) }
@(private = "file")
path_shut :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return piece_add(vm, this, args, .Close) }

// A radius is a number, or has two as `x` and `y`. There are one to four of them.
@(private = "file")
path_round_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	n: [4]f64
	finite := numbers(vm, args, n[:], 4) or_return
	radii: [4][2]f64
	count := 0
	radius_read :: proc "contextless" (vm: ^VM, v: Value) -> (r: [2]f64, ok: bool) {
		if !js.is_object(v) {
			if v != js.UNDEFINED {
				r = js.to_number(vm, v) or_return
			}
			return r, true
		}
		for name, i in ([2]string{"x", "y"}) {
			if one := option_get(vm, v, name) or_return; one != js.UNDEFINED {
				r[i] = js.to_number(vm, one) or_return
			}
		}
		return r, true
	}
	list := js.arg(args, 4)
	size := js.UNDEFINED
	if js.is_object(list) {
		size = option_get(vm, list, "length") or_return
	}
	if size != js.UNDEFINED {
		many := js.to_number(vm, size) or_return
		if !(many >= 1 && many <= 4) {
			return js.UNDEFINED, js.throw_range(vm, "There must be one to four radii")
		}
		count = int(many)
		for i in 0 ..< count {
			radii[i] = radius_read(vm, js.get(vm, list, js.int_value(i32(i))) or_return) or_return
		}
	} else {
		radii[0] = radius_read(vm, list) or_return
		count = 1
	}
	for r in radii[:count] {
		finite &&= r.x - r.x == 0 && r.y - r.y == 0
		if r.x < 0 || r.y < 0 {
			return js.UNDEFINED, js.throw_range(vm, "A radius is negative")
		}
	}
	switch count { // https://html.spec.whatwg.org/multipage/canvas.html#dom-context-2d-roundrect
	case 1: radii = radii[0]
	case 2: radii[2], radii[3] = radii[0], radii[1]
	case 3: radii[3] = radii[1]
	}
	_, p, m, _ := this_path(vm, this) or_return
	if finite {
		canvas.round_rect(p, m, n[0], n[1], n[2], n[3], radii)
	}
	return js.UNDEFINED, true
}

@(private)
path_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	from: ^js.Host
	text: ^js.String
	if v := js.arg(args, 0); v != js.UNDEFINED {
		if other, is_path := js.as_host(v); is_path && what_of(other) == .Path {
			from = other
		} else {
			text = js.to_string(vm, v) or_return
		}
	}
	b := js.vm_new_buffer(vm, size_of(draw.Path)) or_return
	h := record_on(d, proto, .Path, &RECORD_CLASS, js.UNDEFINED, js.UNDEFINED, js.object_value(b)) or_return
	p := (^draw.Path)(b.bytes)
	if from != nil {
		other := (^draw.Path)(buffer_of(slot(from, C_HEAD)^).bytes)
		path_grow(d, h, other.op_count + 64) or_return
		draw.path_append(p, other, draw.MAT2D_ONE)
	} else if text != nil {
		taken := 0
		spelled := text_take(d, text, &taken) or_return
		path_grow(d, h, len(spelled) + 64) or_return // no piece takes less than a byte
		svg.path_read(p, spelled)
		p.error = .None
	}
	path_room(d, h) or_return
	return js.object_value(h), true
}

@(private = "file")
path_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	m := draw.MAT2D_ONE
	if v := js.arg(args, 1); v != js.UNDEFINED {
		m = matrix_read(vm, v) or_return
	}
	d, h := this_record(vm, this, .Path) or_return
	other, is_path := js.as_host(args[0])
	if !is_path || what_of(other) != .Path {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a Path2D")
	}
	p, from := (^draw.Path)(buffer_of(slot(h, C_HEAD)^).bytes), (^draw.Path)(buffer_of(slot(other, C_HEAD)^).bytes)
	path_grow(d, h, p.op_count + from.op_count + from.point_count + 64) or_return
	pieces := from^ // it may be the same one
	draw.path_append(p, &pieces, m)
	return js.UNDEFINED, true
}

// Something like a DOMMatrix: https://drafts.fxtf.org/geometry/#dictdef-dommatrix2dinit
@(private = "file")
matrix_read :: proc "contextless" (vm: ^VM, v: Value) -> (m: draw.Mat2D, ok: bool) {
	n := [6]f64{1, 0, 0, 1, 0, 0}
	for name, i in ([6]string{"a", "b", "c", "d", "e", "f"}) {
		if one := option_get(vm, v, name) or_return; one != js.UNDEFINED {
			n[i] = js.to_number(vm, one) or_return
		}
	}
	return transmute(draw.Mat2D)n, true
}

// -- Drawing --

// What the pen or the inside of a shape is painted with. False if that is nothing at all. `image` stays where it is while it is used.
@(private = "file")
brush_make :: proc "contextless" (d: ^Dom, h: ^js.Host, ink: Ink, image: ^canvas.Image) -> (b: canvas.Brush, any: bool) {
	head := head_of(h)
	s := state_of(head)
	b = {raster = &d.canvas.raster, clip = &s.clip, mode = s.mode, to = {pixels_of(h), head.width, head.height}}
	b.paint = {color = canvas.color_for(s.colors[ink], head.space), alpha = u8(clamp(s.alpha, 0, 1) * 255 + 0.5)}
	clip_ready(h)
	paint, is_host := js.as_host(state_slot(h, int(ink))^)
	if !is_host {
		return b, true
	}
	#partial switch what_of(paint) {
	case .Gradient:
		g := (^draw.Gradient)(buffer_of(slot(paint, 0)^).bytes)
		g.back = draw.mat2d_invert(s.m) or_return
		if g.count == 0 || g.from == g.to {
			return
		}
		b.paint.shade, b.paint.user_ptr = draw.gradient_shade, g
	case .Pattern:
		image^ = (^canvas.Image)(buffer_of(slot(paint, 1)^).bytes)^
		image.back = draw.mat2d_invert(draw.mat2d_concat(image.back, s.m)) or_return
		image.is_smooth = s.is_smooth
		b.paint.shade, b.paint.user_ptr = canvas.image_shade, image
		head.is_tainted ||= slot(paint, 2)^ == js.TRUE
	}
	return b, true
}

@(private = "file")
clip_ready :: proc "contextless" (h: ^js.Host) {
	s := state_of(head_of(h))
	s.clip.masks = nil
	if v := slot(h, C_MASKS)^; v != js.UNDEFINED {
		s.clip.masks = js.vm_bytes(v) or_else nil
	}
}

// Comes before all that changes pixels. `keeps_wide` if the caller sees to those itself, or changes none.
@(private = "file")
drawn :: proc "contextless" (d: ^Dom, h: ^js.Host, points: int, keeps_wide := false) {
	head := head_of(h)
	if !keeps_wide {
		slot(h, C_WIDE)^ = js.UNDEFINED
	}
	spend(d, points + head.width * head.height / 256)
	d.canvas.is_new = true
}

// Fills a path that is in pixels, with more room for edges if it has very many.
@(private = "file")
shape_fill :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^draw.Path, rule: draw.Rule) -> bool {
	head := head_of(h)
	if head.width == 0 {
		return true
	}
	for edges := EDGES_LEAST; edges <= EDGES_MOST; edges *= 4 {
		tools_ready(d, head.width, head.height, edges) or_return
		image: canvas.Image
		if b, any := brush_make(d, h, .Fill, &image); any {
			drawn(d, h, p.point_count)
			if canvas.fill(&b, p, draw.MAT2D_ONE, rule) == .Too_Complex && d.canvas.raster.is_full {
				continue
			}
		}
		break
	}
	return true
}

// The pen has the form that the map gives it, but the path went through maps of its own, so it is taken back first.
@(private = "file")
shape_stroke :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^draw.Path) -> bool {
	head := head_of(h)
	if head.width == 0 {
		return true
	}
	tools_ready(d, head.width, head.height) or_return
	image: canvas.Image
	b, any := brush_make(d, h, .Stroke, &image)
	path, m, seen := stroke_path(d, h, p)
	if any && seen {
		drawn(d, h, 4 * p.point_count)
		canvas.stroke(&b, path, m, stroke_line(state_of(head)))
	}
	return true
}

@(private = "file")
stroke_path :: proc "contextless" (d: ^Dom, h: ^js.Host, p: ^draw.Path) -> (path: ^draw.Path, m: draw.Mat2D, ok: bool) {
	m = state_of(head_of(h)).m
	if m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1 {
		return p, draw.MAT2D_ONE, true
	}
	back := draw.mat2d_invert(m) or_return
	path = &d.canvas.scratch
	draw.path_clear(path)
	draw.path_append(path, p, back)
	return path, m, true
}

@(private = "file")
stroke_line :: proc "contextless" (s: ^State) -> ^draw.Stroke {
	s.line.dash = s.dashes[:s.dash_count]
	return &s.line
}

// `fill(path, rule)` and the like: the path of the context if there is none
@(private = "file")
shape_args :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (d: ^Dom, h: ^js.Host, p: ^draw.Path, rule: draw.Rule, rest: []Value, ok: bool) {
	rest = args
	head: ^Head
	d, h, head = this_context(vm, this) or_return
	p = &head.path
	if other, is_host := js.as_host(js.arg(args, 0)); is_host && what_of(other) == .Path {
		rest = args[1:]
		from := (^draw.Path)(buffer_of(slot(other, C_HEAD)^).bytes)
		p = from
		if s := state_of(head); s.m != draw.MAT2D_ONE { // its points are not in pixels yet
			made := js.vm_new_buffer(vm, size_of(draw.Path) + from.op_count + 16 + from.point_count * size_of([2]f64)) or_return
			p = (^draw.Path)(made.bytes)
			points := ([^][2]f64)(made.bytes[(size_of(draw.Path) + 15) / 16 * 16:])[:from.point_count]
			p^ = draw.path_open(([^]draw.Path_Op)(raw_data(points[from.point_count:]))[:from.op_count], points)
			draw.path_append(p, from, s.m)
		}
	}
	return d, h, p, .Non_Zero, rest, true
}

@(private = "file")
rule_read :: proc "contextless" (vm: ^VM, v: Value) -> (rule: draw.Rule, ok: bool) {
	if v == js.UNDEFINED {
		return .Non_Zero, true
	}
	buffer: [16]u8
	switch js.string_text(js.to_string(vm, v) or_return, buffer[:]) {
	case "nonzero": return .Non_Zero, true
	case "evenodd": return .Even_Odd, true
	}
	return .Non_Zero, js.throw_type(vm, "There is no such fill rule")
}

@(private = "file")
context_fill :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, p, _, rest := shape_args(vm, this, args) or_return
	rule := rule_read(vm, js.arg(rest, 0)) or_return
	return js.UNDEFINED, shape_fill(d, h, p, rule)
}

@(private = "file")
context_stroke :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, p, _, _ := shape_args(vm, this, args) or_return
	return js.UNDEFINED, shape_stroke(d, h, p)
}

@(private = "file")
MASK_LAYERS_MOST :: 32 // our choice: clips within each other that are no rectangles. After that they count as if they were

@(private = "file")
context_clip :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, p, _, rest := shape_args(vm, this, args) or_return
	rule := rule_read(vm, js.arg(rest, 0)) or_return
	head := head_of(h)
	if head.width == 0 {
		return js.UNDEFINED, true
	}
	tools_ready(d, head.width, head.height) or_return
	area := head.width * head.height
	drawn(d, h, p.point_count, true)
	if p.op_count == 0 {
		state_of(head).clip.rect = {}
		return js.UNDEFINED, true
	}
	for {
		clip_ready(h)
		s := state_of(head)
		if draw.clip_path(&d.canvas.raster, &s.clip, p, draw.MAT2D_ONE, rule) != .No_Room {
			break
		}
		size := len(s.clip.masks)
		if size >= area * MASK_LAYERS_MOST {
			break
		}
		b := js.vm_new_buffer(vm, max(2 * size, area)) or_return
		copy(b.bytes[:b.length], s.clip.masks)
		slot(h, C_MASKS)^ = js.object_value(b)
	}
	return js.UNDEFINED, true
}

@(private = "file")
context_begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _, head := this_context(vm, this) or_return
	draw.path_clear(&head.path)
	return js.UNDEFINED, true
}

@(private = "file")
context_in_path :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _, p, _, rest := shape_args(vm, this, args) or_return
	n: [2]f64
	finite := numbers(vm, rest, n[:], 2) or_return
	rule := rule_read(vm, js.arg(rest, 2)) or_return
	tools_ready(d, 1, 1) or_return
	return js.bool_value(finite && canvas.has_point(&d.canvas.raster, p, n[0], n[1], rule)), true
}

@(private = "file")
context_in_stroke :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, p, _, rest := shape_args(vm, this, args) or_return
	n: [2]f64
	finite := numbers(vm, rest, n[:], 2) or_return
	tools_ready(d, 1, 1) or_return
	path, m, seen := stroke_path(d, h, p)
	return js.bool_value(finite && seen && canvas.has_point_stroke(&d.canvas.raster, path, m, stroke_line(state_of(head_of(h))), n[0], n[1])), true
}

@(private = "file")
context_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value, what: enum {Fill, Stroke, Clear}) -> (result: Value, ok: bool) {
	n: [4]f64
	finite := numbers(vm, args, n[:], 4) or_return
	d, h, head := this_context(vm, this) or_return
	if !finite || head.width == 0 || n[2] == 0 && n[3] == 0 || what != .Stroke && n[2] * n[3] == 0 {
		return js.UNDEFINED, true
	}
	tools_ready(d, head.width, head.height) or_return
	s := state_of(head)
	ops: [8]draw.Path_Op
	points: [8][2]f64
	p := draw.path_open(ops[:], points[:])
	switch what {
	case .Fill:
		canvas.rect(&p, s.m, n[0], n[1], n[2], n[3])
		return js.UNDEFINED, shape_fill(d, h, &p, .Non_Zero)
	case .Clear:
		canvas.rect(&p, s.m, n[0], n[1], n[2], n[3])
		drawn(d, h, 4)
		clip_ready(h)
		b := canvas.Brush{raster = &d.canvas.raster, clip = &s.clip, to = {pixels_of(h), head.width, head.height}}
		canvas.clear(&b, &p, draw.MAT2D_ONE)
	case .Stroke:
		canvas.rect(&p, draw.MAT2D_ONE, n[0], n[1], n[2], n[3])
		image: canvas.Image
		if b, any := brush_make(d, h, .Stroke, &image); any {
			drawn(d, h, 16)
			canvas.stroke(&b, &p, s.m, stroke_line(s))
		}
	}
	return js.UNDEFINED, true
}

@(private = "file")
context_fill_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return context_rect(vm, this, args, .Fill) }
@(private = "file")
context_stroke_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return context_rect(vm, this, args, .Stroke) }
@(private = "file")
context_clear_rect :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return context_rect(vm, this, args, .Clear) }

// -- Text --

@(private = "file")
fonts_of :: proc "contextless" (d: ^Dom) -> canvas.Fonts {
	t := &d.view.type
	return {&t.fonts, &t.bold, t.has_bold}
}

@(private = "file")
text_show :: proc "contextless" (vm: ^VM, this: Value, args: []Value, ink: Ink) -> (result: Value, ok: bool) {
	need(vm, args, 3) or_return
	text := arg_string(vm, args, 0) or_return
	n: [3]f64
	finite := numbers(vm, args[1:], n[:], 2) or_return
	d, h, head := this_context(vm, this) or_return
	has_most := js.arg(args, 3) != js.UNDEFINED
	if !finite || head.width == 0 || has_most && n[2] <= 0 || d.view == nil { // a worker has no fonts
		return js.UNDEFINED, true
	}
	tools_ready(d, head.width, head.height) or_return
	taken := 0
	spelled := text_take(d, text, &taken) or_return
	s := state_of(head)
	fonts := fonts_of(d)
	width := canvas.text_width(&fonts, &s.font, spelled)
	m := s.m
	x, y := n[0], n[1]
	if has_most && width > n[2] { // it is made narrower
		m = draw.mat2d_concat(draw.mat2d_concat(draw.mat2d_translate(-x, 0), {n[2] / width, 0, 0, 1, 0, 0}), draw.mat2d_concat(draw.mat2d_translate(x, 0), m))
	}
	x -= width * align_part(s.align)
	y += baseline_shift(s, &fonts)
	image: canvas.Image
	if b, any := brush_make(d, h, ink, &image); any {
		drawn(d, h, 32 * len(spelled))
		canvas.text_draw(&b, &d.canvas.scratch, &fonts, &s.font, spelled, x, y, m, stroke_line(s) if ink == .Stroke else nil)
	}
	return js.UNDEFINED, true
}

@(private = "file")
align_part :: proc "contextless" (a: Align) -> f64 {
	return 0 if a == .Start || a == .Left else 0.5 if a == .Center else 1
}

@(private = "file")
baseline_shift :: proc "contextless" (s: ^State, fonts: ^canvas.Fonts) -> f64 {
	up, down := canvas.text_reach(fonts, &s.font)
	switch s.baseline {
	case .Alphabetic:           return 0
	case .Top:                  return up
	case .Hanging:              return up * 0.8 // our choice
	case .Middle:               return (up - down) / 2
	case .Ideographic, .Bottom: return -down
	}
	return 0
}

@(private = "file")
context_fill_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return text_show(vm, this, args, .Fill) }
@(private = "file")
context_stroke_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return text_show(vm, this, args, .Stroke) }

// https://html.spec.whatwg.org/multipage/canvas.html#textmetrics. What letters really take is not looked at, only their font.
@(private = "file")
context_measure :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	text := arg_string(vm, args, 0) or_return
	d, _, head := this_context(vm, this) or_return
	proto := proto_of(d, .Text_Metrics) or_return
	made := js.vm_new_object(vm, proto)
	(made != nil) or_return
	js.keep(vm, js.object_value(made))
	taken := 0
	spelled := text_take(d, text, &taken) or_return
	s := state_of(head)
	width, up, down, shift: f64
	if d.view != nil { // a worker has no fonts
		fonts := fonts_of(d)
		width = canvas.text_width(&fonts, &s.font, spelled)
		up, down = canvas.text_reach(&fonts, &s.font)
		shift = baseline_shift(s, &fonts)
	}
	left := width * align_part(s.align)
	rows := [?]struct {name: string, value: f64} {
		{"width", width}, {"actualBoundingBoxLeft", left}, {"actualBoundingBoxRight", width - left}, {"fontBoundingBoxAscent", up - shift},
		{"fontBoundingBoxDescent", down + shift}, {"actualBoundingBoxAscent", up * 0.8 - shift}, {"actualBoundingBoxDescent", down + shift},
		{"alphabeticBaseline", -shift},
	}
	for row in rows {
		js.define(vm, made, js.key_of(vm, row.name) or_return, js.number_value(row.value)) or_return
	}
	return js.object_value(made), true
}

// -- States and maps --

@(private = "file")
context_save :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h, head := this_context(vm, this) or_return
	if head.depth + 1 == STATES_MOST {
		head.deeper += 1
		return js.UNDEFINED, true
	}
	held: [STATE_SLOTS]Value
	for &v, i in held {
		v = state_slot(h, i)^
	}
	head.states[head.depth + 1] = head.states[head.depth]
	head.depth += 1
	for v, i in held {
		state_slot(h, i)^ = v
	}
	return js.UNDEFINED, true
}

@(private = "file")
context_restore :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h, head := this_context(vm, this) or_return
	if head.deeper > 0 {
		head.deeper -= 1
	} else if head.depth > 0 {
		for i in 0 ..< STATE_SLOTS {
			state_slot(h, i)^ = js.UNDEFINED
		}
		head.depth -= 1
	}
	return js.UNDEFINED, true
}

@(private = "file")
context_reset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h, _ := this_context(vm, this) or_return
	d.canvas.is_new = true
	return js.UNDEFINED, pixels_begin(d, h)
}

@(private = "file")
Turn :: enum {Scale, Rotate, Move, Add, Set}

@(private = "file")
map_change :: proc "contextless" (vm: ^VM, this: Value, args: []Value, turn: Turn) -> (result: Value, ok: bool) {
	n := [6]f64{1, 0, 0, 1, 0, 0}
	if turn == .Set && len(args) < 2 {
		if v := js.arg(args, 0); v != js.UNDEFINED {
			n = transmute([6]f64)(matrix_read(vm, v) or_return)
		}
	} else {
		count := 2 if turn == .Scale || turn == .Move else 1 if turn == .Rotate else 6
		numbers(vm, args, n[:count], count) or_return
	}
	_, _, head := this_context(vm, this) or_return
	for one in n {
		if one - one != 0 {
			return js.UNDEFINED, true
		}
	}
	s := state_of(head)
	switch turn {
	case .Scale:  s.m = draw.mat2d_concat(draw.mat2d_scale(n[0], n[1]), s.m)
	case .Rotate: s.m = draw.mat2d_concat(draw.mat2d_rotate(n[0]), s.m)
	case .Move:   s.m = draw.mat2d_concat(draw.mat2d_translate(n[0], n[1]), s.m)
	case .Add:    s.m = draw.mat2d_concat(transmute(draw.Mat2D)n, s.m)
	case .Set:    s.m = transmute(draw.Mat2D)n
	}
	return js.UNDEFINED, true
}

@(private = "file")
context_scale :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return map_change(vm, this, args, .Scale) }
@(private = "file")
context_rotate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return map_change(vm, this, args, .Rotate) }
@(private = "file")
context_translate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return map_change(vm, this, args, .Move) }
@(private = "file")
context_transform :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return map_change(vm, this, args, .Add) }
@(private = "file")
context_set_transform :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return map_change(vm, this, args, .Set) }
@(private = "file")
context_reset_transform :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return map_change(vm, this, {}, .Set) }

// There is no DOMMatrix, only its numbers.
@(private = "file")
context_get_transform :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _, head := this_context(vm, this) or_return
	made := js.vm_new_object(vm)
	(made != nil) or_return
	js.keep(vm, js.object_value(made))
	n := transmute([6]f64)state_of(head).m
	for name, i in ([6]string{"a", "b", "c", "d", "e", "f"}) {
		js.define(vm, made, js.key_of(vm, name) or_return, js.number_value(n[i])) or_return
	}
	return js.object_value(made), true
}

@(private = "file")
context_set_dash :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	size := js.to_number(vm, option_get(vm, args[0], "length") or_return) or_return
	dashes: [DASHES_MOST]f64
	count := int(clamp(size, 0, DASHES_MOST)) if size == size else 0
	for i in 0 ..< count {
		one := js.to_number(vm, js.get(vm, args[0], js.int_value(i32(i))) or_return) or_return
		if !(one >= 0) || one - one != 0 {
			return js.UNDEFINED, true
		}
		dashes[i] = one
	}
	if count & 1 == 1 && 2 * count <= DASHES_MOST {
		copy(dashes[count:], dashes[:count])
		count *= 2
	}
	_, _, head := this_context(vm, this) or_return
	s := state_of(head)
	s.dashes, s.dash_count = dashes, count
	return js.UNDEFINED, true
}

@(private = "file")
context_get_dash :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _, head := this_context(vm, this) or_return
	s := state_of(head)
	values: [DASHES_MOST]Value
	for one, i in s.dashes[:s.dash_count] {
		values[i] = js.number_value(one)
	}
	list := js.array_of(vm, ..values[:s.dash_count])
	return js.object_value(list), list != nil
}

@(private = "file")
Field :: enum i32 {Canvas, Fill, Stroke, Alpha, Mode, Width, Cap, Join, Miter, Dash_Offset, Font, Align, Baseline, Smooth}

@(private = "file")
context_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	field := Field(js.as_int(vm.callee.data[0]))
	_, h, head := this_context(vm, this) or_return
	s := state_of(head)
	switch field {
	case .Canvas: return slot(h, C_NODE)^, true
	case .Fill, .Stroke:
		ink := Ink.Fill if field == .Fill else .Stroke
		if v := state_slot(h, int(ink))^; v != js.UNDEFINED {
			return v, true
		}
		return color_text(vm, s.colors[ink])
	case .Alpha:       return js.number_value(s.alpha), true
	case .Mode:        return text_value(vm, canvas.MODE_NAMES[s.mode])
	case .Width:       return js.number_value(s.line.width), true
	case .Cap:         return text_value(vm, CAP_NAMES[s.line.cap])
	case .Join:        return text_value(vm, JOIN_NAMES[s.line.join])
	case .Miter:       return js.number_value(s.line.miter), true
	case .Dash_Offset: return js.number_value(s.line.phase), true
	case .Font:
		if v := state_slot(h, 2)^; v != js.UNDEFINED {
			return v, true
		}
		return text_value(vm, "10px sans-serif")
	case .Align:       return text_value(vm, ALIGN_NAMES[s.align])
	case .Baseline:    return text_value(vm, BASELINE_NAMES[s.baseline])
	case .Smooth:      return js.bool_value(s.is_smooth), true
	}
	return js.UNDEFINED, true
}

// https://html.spec.whatwg.org/multipage/canvas.html#serialisation-of-a-color
@(private = "file")
color_text :: proc "contextless" (vm: ^VM, color: u32) -> (v: Value, ok: bool) {
	buffer: [48]u8
	if color >> 24 == 255 {
		buffer[0] = '#'
		hex.format(buffer[1:7], u64(color))
		return text_value(vm, string(buffer[:7]))
	}
	number: [20]u8
	at := copy(buffer[:], "rgba(")
	for shift in ([3]u32{16, 8, 0}) {
		at += copy(buffer[at:], strconv.format_u64(&number, u64(color >> shift & 255)))
		at += copy(buffer[at:], ", ")
	}
	at += copy(buffer[at:], "0")
	if part := (color >> 24 * 1000 + 127) / 255; part > 0 { // in thousandths
		buffer[at] = '.'
		at += 1
		for unit := u32(100); part > 0; unit /= 10 {
			buffer[at] = '0' + u8(part / unit)
			part %= unit
			at += 1
		}
	}
	at += copy(buffer[at:], ")")
	return text_value(vm, string(buffer[:at]))
}

// What cannot be understood changes nothing.
@(private = "file")
context_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	field := Field(js.as_int(vm.callee.data[0]))
	v := js.arg(args, 0)
	_, _, _ = this_context(vm, this) or_return
	number: f64
	text: string
	written: ^js.String
	buffer: [512]u8
	#partial switch field {
	case .Alpha, .Width, .Miter, .Dash_Offset:
		number = js.to_number(vm, v) or_return
		if number - number != 0 {
			return js.UNDEFINED, true
		}
	case .Mode, .Cap, .Join, .Font, .Align, .Baseline:
		written = js.to_string(vm, v) or_return
		text = js.string_text(written, buffer[:])
	}
	if field == .Fill || field == .Stroke {
		if paint, is_host := js.as_host(v); !is_host || what_of(paint) != .Gradient && what_of(paint) != .Pattern {
			written = js.to_string(vm, v) or_return
			text = js.string_text(written, buffer[:])
		}
	}
	_, h, head := this_context(vm, this) or_return // a script may have run
	s := state_of(head)
	switch field {
	case .Canvas:
	case .Fill, .Stroke:
		ink := Ink.Fill if field == .Fill else .Stroke
		if written == nil {
			state_slot(h, int(ink))^ = v
		} else if color, good := css.color_parse(text); good {
			s.colors[ink] = color
			state_slot(h, int(ink))^ = js.UNDEFINED
		}
	case .Alpha:       s.alpha = number if number >= 0 && number <= 1 else s.alpha
	case .Mode:        s.mode = name_find(&canvas.MODE_NAMES, text) or_else s.mode
	case .Width:       s.line.width = number if number > 0 else s.line.width
	case .Cap:         s.line.cap = name_find(&CAP_NAMES, text) or_else s.line.cap
	case .Join:        s.line.join = name_find(&JOIN_NAMES, text) or_else s.line.join
	case .Miter:       s.line.miter = number if number > 0 else s.line.miter
	case .Dash_Offset: s.line.phase = number
	case .Font:
		if f, good := canvas.font_parse(text); good {
			s.font = f
			state_slot(h, 2)^ = js.string_value(written)
		}
	case .Align:       s.align = name_find(&ALIGN_NAMES, text) or_else s.align
	case .Baseline:    s.baseline = name_find(&BASELINE_NAMES, text) or_else s.baseline
	case .Smooth:      s.is_smooth = js.to_boolean(v)
	}
	return js.UNDEFINED, true
}

// -- Gradients, pictures and patterns --

@(private = "file")
gradient_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_radial: bool) -> (result: Value, ok: bool) {
	n: [6]f64
	count := 6 if is_radial else 4
	finite := numbers(vm, args, n[:count], count) or_return
	d, _, head := this_context(vm, this) or_return
	if !finite {
		return js.UNDEFINED, js.throw_type(vm, "A number is not finite")
	}
	if is_radial && (n[2] < 0 || n[5] < 0) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "The radius is negative")
	}
	b := js.vm_new_buffer(vm, size_of(draw.Gradient)) or_return
	g := (^draw.Gradient)(b.bytes)
	g.is_radial = is_radial
	if is_radial {
		g.from, g.to = {n[0], n[1], n[2]}, {n[3], n[4], n[5]}
	} else {
		g.from, g.to = {n[0], n[1], 0}, {n[2], n[3], 0}
	}
	h := record_new(d, .Canvas_Gradient, .Gradient, &RECORD_CLASS, js.object_value(b), js.int_value(i32(head.space))) or_return
	return js.object_value(h), true
}

@(private = "file")
context_linear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return gradient_make(vm, this, args, false) }
@(private = "file")
context_radial :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) { return gradient_make(vm, this, args, true) }

@(private = "file")
gradient_stop :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	part := js.to_number(vm, args[0]) or_return
	written := arg_string(vm, args, 1) or_return
	d, h := this_record(vm, this, .Gradient) or_return
	if !(part >= 0 && part <= 1) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "The place is not from 0 to 1")
	}
	buffer: [512]u8
	color, good := css.color_parse(js.string_text(written, buffer[:]))
	if !good {
		return js.UNDEFINED, throw_dom(d, .Syntax, "There is no such color")
	}
	color = canvas.color_for(color, canvas.Space(int_of(h, 1)))
	g := (^draw.Gradient)(buffer_of(slot(h, 0)^).bytes)
	if g.count == draw.GRADIENT_STOPS_MOST {
		return js.UNDEFINED, true
	}
	at := g.count
	for at > 0 && g.parts[at - 1] > f32(part) {
		g.parts[at], g.colors[at] = g.parts[at - 1], g.colors[at - 1]
		at -= 1
	}
	g.parts[at], g.colors[at] = f32(part), {f32(color >> 16 & 255), f32(color >> 8 & 255), f32(color & 255), f32(color >> 24)}
	g.count += 1
	return js.UNDEFINED, true
}

@(private)
Drawable :: struct {
	pixels:        []u32,
	pitch:         int,
	size:          [2]int, // in these pixels
	whole:         [2]f64, // as a script knows it
	is_foreign:    bool,
	is_there:      bool, // otherwise nothing is drawn
	space:         canvas.Space,
}

// What `source_read` has, in the colors of a canvas. Of a VideoFrame as well.
@(private)
source_for :: proc "contextless" (d: ^Dom, v: Value, space: canvas.Space) -> (s: Drawable, ok: bool) {
	if f, is_frame := host_in(v, .Video_Frame); is_frame {
		return video_frame_source(d, f, space)
	}
	s = source_read(d, v) or_return
	if s.space == space || !s.is_there {
		return s, true
	}
	b := js.vm_new_buffer(&d.vm, s.size.x * s.size.y * 4) or_return
	s = source_read(d, v) or_return // making room can have taken it away
	if !s.is_there || s.size.x * s.size.y * 4 != int(b.length) {
		s.is_there = false
		return s, true
	}
	to := ([^]u32)(b.bytes)[:s.size.x * s.size.y]
	c: canvas.Converter
	canvas.converter_open(&c, canvas.space_primaries(s.space), .Srgb, space)
	for y in 0 ..< s.size.y {
		for x in 0 ..< s.size.x {
			to[y * s.size.x + x] = canvas.convert_pixel(&c, s.pixels[y * s.pitch + x])
		}
	}
	spend(d, len(to) / 2)
	s.pixels, s.pitch, s.space = to, s.size.x, space
	return s, true
}

// The pixels of an <img>, <canvas>, <video> or OffscreenCanvas. They stay until a script runs or another picture is asked for.
// Of a canvas that nobody has drawn on, there is only the size.
@(private)
source_read :: proc "contextless" (d: ^Dom, v: Value) -> (s: Drawable, ok: bool) {
	if off, is_off := host_in(v, .Offscreen); is_off {
		s.size = offscreen_size(off)
		s.whole = {f64(s.size.x), f64(s.size.y)}
		if s.size.x == 0 || s.size.y == 0 {
			return s, throw_dom(d, .Invalid_State, "The canvas is empty")
		}
		if h, has := js.as_host(slot(off, OFF_CONTEXT)^); has {
			head := head_of(h)
			if head.is_stale {
				pixels_begin(d, h) or_return
			}
			s.space, s.is_foreign = head.space, head.is_tainted
			if head.width > 0 {
				s.pixels, s.pitch, s.is_there = pixels_of(h), head.width, true
			}
		}
		return s, true
	}
	id := node_in(d, v) or_else 0
	if id == 0 {
		return s, js.throw_type(&d.vm, "This is nothing that can be drawn")
	}
	#partial switch doc(d).nodes[id].tag {
	case .Img:
		if d.hooks.picture_pixels == nil {
			return s, true
		}
		p := picture_of(d, id, true)
		if p.state == .Broken {
			return s, throw_dom(d, .Invalid_State, "The picture is broken")
		}
		if from, is_ours := d.hooks.picture_pixels(d.hooks.user_ptr, html.ref_of(doc(d), id)); p.state == .There && from.pixels != nil {
			s = {from.pixels[:from.pitch * from.height], from.pitch, {from.width, from.height}, {f64(p.width), f64(p.height)}, !is_ours, p.width > 0 && p.height > 0, .Srgb}
		}
		return s, true
	case .Canvas:
		from, size := canvas_surface(d, id)
		if size.x == 0 || size.y == 0 {
			return s, throw_dom(d, .Invalid_State, "The canvas is empty")
		}
		s.size, s.whole = size, {f64(size.x), f64(size.y)}
		if from.pixels != nil {
			s = {from.pixels[:size.x * size.y], from.pitch, size, s.whole, head_of(context_of(d, id)).is_tainted, true, .Srgb}
		}
		return s, true
	case .Video:
		if from, size, is_ours := video_surface(d, id); from.pixels != nil {
			s = {from.pixels[:from.pitch * from.height], from.pitch, {from.width, from.height}, {f64(size.x), f64(size.y)}, !is_ours, true, .Srgb}
		}
		return s, true // nothing is drawn before its file is there
	}
	return s, js.throw_type(&d.vm, "This is nothing that can be drawn")
}

@(private = "file")
context_picture :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 3) or_return
	n: [8]f64
	count := 8 if len(args) >= 9 else 4 if len(args) >= 5 else 2
	finite := numbers(vm, args[1:], n[:count], count) or_return
	d, h, head := this_context(vm, this) or_return
	if head.width > 0 {
		tools_ready(d, head.width, head.height) or_return
	}
	source := source_for(d, args[0], head.space) or_return
	if !finite || !source.is_there || head.width == 0 {
		return js.UNDEFINED, true
	}
	from, to := [4]f64{0, 0, source.whole.x, source.whole.y}, [4]f64{n[0], n[1], source.whole.x, source.whole.y}
	switch count {
	case 4: to = {n[0], n[1], n[2], n[3]}
	case 8: from, to = {n[0], n[1], n[2], n[3]}, {n[4], n[5], n[6], n[7]}
	}
	for way in 0 ..< 2 {
		if from[2 + way] < 0 {
			from[way] += from[2 + way]
			from[2 + way] = -from[2 + way]
		}
		if to[2 + way] < 0 {
			to[way] += to[2 + way]
			to[2 + way] = -to[2 + way]
		}
		if from[2 + way] == 0 || to[2 + way] == 0 {
			return js.UNDEFINED, true
		}
		// What is outside of the picture is not drawn.
		low, high := max(from[way], 0), min(from[way] + from[2 + way], source.whole[way])
		if low >= high {
			return js.UNDEFINED, true
		}
		scale := to[2 + way] / from[2 + way]
		to[way] += (low - from[way]) * scale
		to[2 + way] = (high - low) * scale
		from[way], from[2 + way] = low, high - low
	}
	if slot(h, C_PIXELS)^ != js.UNDEFINED && raw_data(source.pixels) == raw_data(pixels_of(h)) { // of itself, as it is now
		copied := js.vm_new_buffer(vm, len(source.pixels) * 4) or_return
		same := ([^]u32)(copied.bytes)[:len(source.pixels)]
		copy(same, source.pixels)
		source.pixels = same
	}
	s := state_of(head)
	back, seen := draw.mat2d_invert(s.m)
	if !seen {
		return js.UNDEFINED, true
	}
	density := [2]f64{f64(source.size.x) / source.whole.x, f64(source.size.y) / source.whole.y}
	image := canvas.Image{pixels = source.pixels, pitch = source.pitch, width = source.size.x, height = source.size.y, is_smooth = s.is_smooth}
	scale := [2]f64{from[2] / to[2] * density.x, from[3] / to[3] * density.y}
	image.back = draw.mat2d_concat(back, {scale.x, 0, 0, scale.y, from[0] * density.x - to[0] * scale.x, from[1] * density.y - to[1] * scale.y})
	for way in 0 ..< 2 {
		image.from[way] = clamp(int(math.floor(from[way] * density[way] + 1e-6)), 0, source.size[way] - 1)
		image.to[way] = clamp(int(math.ceil((from[way] + from[2 + way]) * density[way] - 1e-6)), image.from[way] + 1, source.size[way])
	}
	clip_ready(h)
	b := canvas.Brush{raster = &d.canvas.raster, clip = &s.clip, mode = s.mode, to = {pixels_of(h), head.width, head.height}}
	b.paint = {alpha = u8(clamp(s.alpha, 0, 1) * 255 + 0.5), shade = canvas.image_shade, user_ptr = rawptr(&image)}
	ops: [8]draw.Path_Op
	points: [8][2]f64
	p := draw.path_open(ops[:], points[:])
	canvas.rect(&p, s.m, to[0], to[1], to[2], to[3])
	head.is_tainted ||= source.is_foreign
	drawn(d, h, head.width * head.height / 32)
	canvas.fill(&b, &p, draw.MAT2D_ONE, .Non_Zero)
	return js.UNDEFINED, true
}

@(private = "file")
context_pattern :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d, _, head := this_context(vm, this) or_return
	repeats := [2]bool{true, true}
	if !js.is_nullish(args[1]) {
		buffer: [16]u8
		switch js.string_text(arg_string(vm, args, 1) or_return, buffer[:]) {
		case "", "repeat":
		case "repeat-x":  repeats.y = false
		case "repeat-y":  repeats.x = false
		case "no-repeat": repeats = false
		case: return js.UNDEFINED, throw_dom(d, .Syntax, "There is no such way to repeat a pattern")
		}
	}
	info := js.vm_new_buffer(vm, size_of(canvas.Image)) or_return
	source := source_for(d, args[0], head.space) or_return
	if !source.is_there {
		return js.NULL, true
	}
	size := source.size
	b := js.vm_new_buffer(vm, size.x * size.y * 4) or_return
	source = source_for(d, args[0], head.space) or_return // making room can have taken it away
	if !source.is_there || source.size != size {
		return js.NULL, true
	}
	pixels := ([^]u32)(b.bytes)[:size.x * size.y]
	for y in 0 ..< size.y {
		copy(pixels[y * size.x:][:size.x], source.pixels[y * source.pitch:][:size.x])
	}
	spend(d, size.x * size.y / 16)
	(^canvas.Image)(info.bytes)^ = {
		pixels = pixels, pitch = size.x, width = size.x, height = size.y, to = size, is_pattern = true, repeats = repeats,
		back = {source.whole.x / f64(size.x), 0, 0, source.whole.y / f64(size.y), 0, 0},
	}
	h := record_new(d, .Canvas_Pattern, .Pattern, &RECORD_CLASS, js.object_value(b), js.object_value(info), js.bool_value(source.is_foreign)) or_return
	return js.object_value(h), true
}

@(private = "file")
pattern_transform :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	m := draw.MAT2D_ONE
	if v := js.arg(args, 0); v != js.UNDEFINED {
		m = matrix_read(vm, v) or_return
	}
	_, h := this_record(vm, this, .Pattern) or_return
	(^canvas.Image)(buffer_of(slot(h, 1)^).bytes).back = m
	return js.UNDEFINED, true
}

// -- Pixels --

@(private = "file")
Pixels_Get :: enum i32 {Data, Width, Height, Space}

@(private = "file")
pixels_new :: proc "contextless" (d: ^Dom, width, height: int, space: canvas.Space, proto: ^js.Object = nil, data := js.UNDEFINED) -> (h: ^js.Host, bytes: []u8, ok: bool) {
	on := proto
	if on == nil {
		on = proto_of(d, .Image_Data) or_return
	}
	view := data
	if view == js.UNDEFINED {
		if width > SIDE_MOST || height > SIDE_MOST || width * height > AREA_MOST {
			return nil, nil, js.throw_range(&d.vm, "That are too many pixels")
		}
		b := js.vm_new_buffer(&d.vm, width * height * 4) or_return
		v := js.vm_new_view(&d.vm, .Uint8_Clamped, b, 0, width * height * 4) or_return
		view = js.object_value(v)
	}
	h = record_on(d, on, .Pixels, &RECORD_CLASS, view, js.int_value(i32(width)), js.int_value(i32(height)), js.int_value(i32(space))) or_return
	bytes, _ = js.vm_bytes(view)
	return h, bytes, true
}

@(private = "file")
pixels_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := js.as_int(vm.callee.data[0])
	_, h := this_record(vm, this, .Pixels) or_return
	if Pixels_Get(what) == .Space {
		return text_value(vm, canvas.SPACE_NAMES[canvas.Space(int_of(h, int(what)))])
	}
	return slot(h, int(what))^, true
}

// The member `colorSpace` of ImageDataSettings and others. https://html.spec.whatwg.org/multipage/canvas.html#predefinedcolorspace
@(private)
space_option :: proc "contextless" (vm: ^VM, options: Value, usual: canvas.Space) -> (space: canvas.Space, ok: bool) {
	options_check(vm, options) or_return
	if !js.is_object(options) {
		return usual, true
	}
	v := option_get(vm, options, "colorSpace") or_return
	return enum_read(vm, v, &canvas.SPACE_NAMES, usual)
}

// The member `colorType` of CanvasRenderingContext2DSettings
@(private)
color_type_option :: proc "contextless" (vm: ^VM, options: Value) -> (type: Color_Type, ok: bool) {
	if !js.is_object(options) {
		return .Unorm8, true
	}
	v := option_get(vm, options, "colorType") or_return
	return enum_read(vm, v, &COLOR_TYPE_NAMES, Color_Type.Unorm8)
}

// A value of an enumeration of Web IDL, by its names
@(private)
enum_read :: proc "contextless" (vm: ^VM, v: Value, names: ^[$E]string, usual: E) -> (which: E, ok: bool) {
	if v == js.UNDEFINED {
		return usual, true
	}
	buffer: [32]u8
	s := js.to_string(vm, v) or_return
	text := js.string_text(s, buffer[:])
	if found, has := name_find(names, text); has && text != "" {
		return found, true
	}
	return usual, js.throw_type(vm, "An option has a value that does not exist")
}

// https://html.spec.whatwg.org/multipage/canvas.html#dom-imagedata
@(private)
pixels_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	d := of(vm)
	proto := proto_for_new(vm) or_return
	n: [2]f64
	if bytes, is_data := js.vm_bytes(args[0]); is_data {
		numbers(vm, args[1:], n[:], 1) or_return
		if bytes, _ = js.vm_bytes(args[0]); js.as_object(args[0]).kind != .View || (^js.View)(js.as_object(args[0])).item != .Uint8_Clamped {
			return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a Uint8ClampedArray")
		}
		if len(bytes) == 0 || len(bytes) % 4 != 0 {
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "The array has no whole pixels")
		}
		if !(n[0] >= 1 && n[0] <= SIDE_MOST) || len(bytes) / 4 % int(n[0]) != 0 || len(args) > 2 && args[2] != js.UNDEFINED && n[1] != f64(len(bytes) / 4 / int(n[0])) {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "The array does not have that many pixels")
		}
		space := space_option(vm, js.arg(args, 3), .Srgb) or_return
		if bytes, _ = js.vm_bytes(args[0]); len(bytes) == 0 { // a script may have run
			return js.UNDEFINED, throw_dom(d, .Invalid_State, "The array has no whole pixels")
		}
		h, _ := pixels_new(d, int(n[0]), len(bytes) / 4 / int(n[0]), space, proto, args[0]) or_return
		return js.object_value(h), true
	}
	numbers(vm, args, n[:], 2) or_return
	if !(n[0] >= 1 && n[1] >= 1 && n[0] <= SIDE_MOST && n[1] <= SIDE_MOST) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "There is no picture of that size")
	}
	space := space_option(vm, js.arg(args, 2), .Srgb) or_return
	h, _ := pixels_new(d, int(n[0]), int(n[1]), space, proto) or_return
	return js.object_value(h), true
}

@(private = "file")
context_new_pixels :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	if other, is_host := js.as_host(args[0]); is_host && what_of(other) == .Pixels {
		h, _ := pixels_new(d, int_of(other, 1), int_of(other, 2), canvas.Space(int_of(other, 3))) or_return
		return js.object_value(h), true
	}
	n: [2]f64
	numbers(vm, args, n[:], 2) or_return
	_, _, head := this_context(vm, this) or_return
	space := space_option(vm, js.arg(args, 2), head.space) or_return
	w, h := abs(n[0]), abs(n[1])
	if !(w >= 1 && h >= 1 && w <= SIDE_MOST && h <= SIDE_MOST) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "There is no picture of that size")
	}
	made, _ := pixels_new(d, int(w), int(h), space) or_return
	return js.object_value(made), true
}

@(private = "file")
context_get_pixels :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	n: [4]f64
	numbers(vm, args, n[:], 4) or_return
	_, _, head := this_context(vm, this) or_return
	space := space_option(vm, js.arg(args, 4), head.space) or_return
	d, h, _ := this_context(vm, this) or_return // a script may have run
	if head.is_tainted {
		return js.UNDEFINED, throw_dom(d, .Security, "The canvas has a picture of another site")
	}
	for one in n {
		if !(abs(one) <= 1 << 30) {
			return js.UNDEFINED, js.throw_type(vm, "A number is too large")
		}
	}
	x, y, w, high := int(n[0]), int(n[1]), int(n[2]), int(n[3])
	if w == 0 || high == 0 {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "There is no picture of that size")
	}
	x, w = min(x, x + w), abs(w)
	y, high = min(y, y + high), abs(high)
	made, bytes := pixels_new(d, w, high, space) or_return
	spend(d, w * high / 16)
	if head.width == 0 {
		return js.object_value(made), true
	}
	c: canvas.Converter
	canvas.converter_open(&c, canvas.space_primaries(head.space), .Srgb, space)
	from := pixels_of(h)
	wide := wide_of(h) if !c.is_same else nil // in its own color space all of them are cut off, as the pixels are
	for row in max(y, 0) ..< min(y + high, head.height) {
		for column in max(x, 0) ..< min(x + w, head.width) {
			at := row * head.width + column
			color := from[at]
			if wide != nil && wide[at].is_set {
				color = color & 0xFF000000 | canvas.light_write(&c, c.turn * wide[at].light)
			} else {
				color = canvas.convert_pixel(&c, color)
			}
			to := bytes[((row - y) * w + column - x) * 4:][:4]
			to[0], to[1], to[2], to[3] = u8(color >> 16), u8(color >> 8), u8(color), u8(color >> 24)
		}
	}
	return js.object_value(made), true
}

@(private = "file")
context_put_pixels :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 3) or_return
	n: [6]f64
	numbers(vm, args[1:], n[:], 2) or_return
	d, h, head := this_context(vm, this) or_return
	_, from := this_record(vm, args[0], .Pixels) or_return
	for one in n {
		if !(abs(one) <= 1 << 30) {
			return js.UNDEFINED, true
		}
	}
	w, high := int_of(from, 1), int_of(from, 2)
	bytes, _ := js.vm_bytes(slot(from, 0)^)
	if len(bytes) < w * high * 4 {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The pixels were given away")
	}
	part := draw.Rect{0, 0, w, high}
	if len(args) >= 7 {
		x0, x1 := int(min(n[2], n[2] + n[4])), int(max(n[2], n[2] + n[4]))
		y0, y1 := int(min(n[3], n[3] + n[5])), int(max(n[3], n[3] + n[5]))
		part = draw.intersect(part, {x0, y0, x1 - x0, y1 - y0})
	}
	x, y := int(n[0]), int(n[1])
	seen := draw.intersect({part.x + x, part.y + y, part.w, part.h}, {0, 0, head.width, head.height})
	if seen.w <= 0 || seen.h <= 0 {
		return js.UNDEFINED, true
	}
	converter: canvas.Converter
	canvas.converter_open(&converter, canvas.space_primaries(canvas.Space(int_of(from, 3))), .Srgb, head.space)
	if head.type == .Float16 && !converter.is_same && slot(h, C_WIDE)^ == js.UNDEFINED {
		b := js.vm_new_buffer(vm, head.width * head.height * size_of(Wide)) or_return
		slot(h, C_WIDE)^ = js.object_value(b)
	}
	drawn(d, h, seen.w * seen.h / 16, true)
	to, wide := pixels_of(h), wide_of(h)
	for row in seen.y ..< seen.y + seen.h {
		for column in seen.x ..< seen.x + seen.w {
			c := bytes[((row - y) * w + column - x) * 4:][:4]
			at := row * head.width + column
			color := u32(c[3]) << 24 | u32(c[0]) << 16 | u32(c[1]) << 8 | u32(c[2])
			to[at] = canvas.convert_pixel(&converter, color)
			if wide != nil {
				wide[at] = {}
				if !converter.is_same {
					wide[at] = {canvas.light_read(&converter, canvas.color_parts(color)), true}
				}
			}
		}
	}
	return js.UNDEFINED, true
}

// The canvas as the file of a picture, which is always a PNG. nil if it has no pixels.
@(private = "file")
canvas_file :: proc "contextless" (d: ^Dom, this: Value) -> (file: ^js.Buffer, size: int, ok: bool) {
	id, _ := node_in(d, this)
	h := context_of(d, id)
	if h != nil && head_of(h).is_tainted && !head_of(h).is_stale {
		return nil, 0, throw_dom(d, .Security, "The canvas has a picture of another site")
	}
	from, whole := canvas_surface(d, id)
	return surface_file(d, from, whole)
}

@(private)
surface_file :: proc "contextless" (d: ^Dom, from: draw.Surface, whole: [2]int) -> (file: ^js.Buffer, size: int, ok: bool) {
	if whole.x == 0 || whole.y == 0 || whole.x > SIDE_MOST || whole.y > SIDE_MOST || whole.x * whole.y > AREA_MOST {
		return nil, 0, true
	}
	e := js.vm_new_buffer(&d.vm, size_of(image.Encoder)) or_return
	raw := (whole.x * 4 + 1) * whole.y
	file = js.vm_new_buffer(&d.vm, raw + raw / 7 + raw / 1024 + 1024) or_return // no byte takes more than 9 bits
	row := js.vm_new_buffer(&d.vm, whole.x * 4) or_return // for one that nobody has drawn on
	Into :: struct {
		bytes: []u8,
		count: int,
	}
	into := Into{file.bytes[:file.length], 0}
	encoder := (^image.Encoder)(e.bytes)
	image.png_begin(encoder, whole.x, whole.y, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		to := (^Into)(user_ptr)
		if len(bytes) > len(to.bytes) - to.count {
			return false
		}
		to.count += copy(to.bytes[to.count:], bytes)
		return true
	}, rawptr(&into), alpha = true)
	for y in 0 ..< whole.y {
		image.png_row(encoder, from.pixels[y * from.pitch:][:whole.x] if from.pixels != nil else ([^]u32)(row.bytes)[:whole.x])
	}
	spend(d, raw / 8)
	if !image.png_end(encoder) {
		return nil, 0, true
	}
	return file, into.count, true
}

@(private)
canvas_address :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, true) or_return
	file, size := canvas_file(d, this) or_return
	if file == nil {
		return text_value(vm, "data:,")
	}
	HEAD :: "data:image/png;base64,"
	b := js.vm_new_buffer(vm, len(HEAD) + base64.encoded_size(size)) or_return
	copy(b.bytes[:b.length], HEAD)
	base64.encode(b.bytes[len(HEAD):b.length], file.bytes[:size])
	return text_value(vm, string(b.bytes[:b.length]))
}

@(private)
canvas_blob :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := this_tag(vm, this, true) or_return
	if !js.is_callable(js.arg(args, 0)) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	file, size := canvas_file(d, this) or_return
	blob := js.NULL
	if file != nil {
		blob = file_blob(d, file, size) or_return
	}
	_ = later(d, canvas_blob_run, args[0], blob) or_return
	return js.UNDEFINED, true
}

@(private)
file_blob :: proc "contextless" (d: ^Dom, file: ^js.Buffer, size: int) -> (blob: Value, ok: bool) {
	b := js.vm_new_buffer(&d.vm, size) or_return
	copy(b.bytes[:size], file.bytes[:size])
	return blob_new(d, js.object_value(b), text_value(&d.vm, "image/png") or_return)
}

@(private = "file")
canvas_blob_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.call(vm, args[0], js.vm_global(vm), args[1])
}

@(private, rodata)
CANVAS_METHODS := [?]js.Method{{"getContext", canvas_context, 1}, {"toBlob", canvas_blob, 1}, {"toDataURL", canvas_address, 0}}
@(private, rodata)
PATH_METHODS := [?]js.Method {
	{"addPath", path_add, 1}, {"arc", path_arc, 5}, {"arcTo", path_arc_to, 5}, {"bezierCurveTo", path_cubic, 6}, {"closePath", path_shut, 0}, {"ellipse", path_ellipse, 7},
	{"lineTo", path_line, 2}, {"moveTo", path_move, 2}, {"quadraticCurveTo", path_quad, 4}, {"rect", path_rect, 4}, {"roundRect", path_round_rect, 4},
}
@(private, rodata)
CONTEXT_METHODS := [?]js.Method {
	{"arc", path_arc, 5}, {"arcTo", path_arc_to, 5}, {"beginPath", context_begin, 0}, {"bezierCurveTo", path_cubic, 6}, {"clearRect", context_clear_rect, 4},
	{"clip", context_clip, 0}, {"closePath", path_shut, 0}, {"createImageData", context_new_pixels, 1}, {"createLinearGradient", context_linear, 4},
	{"createPattern", context_pattern, 2}, {"createRadialGradient", context_radial, 6}, {"drawImage", context_picture, 3}, {"ellipse", path_ellipse, 7},
	{"fill", context_fill, 0}, {"fillRect", context_fill_rect, 4}, {"fillText", context_fill_text, 3}, {"getImageData", context_get_pixels, 4},
	{"getLineDash", context_get_dash, 0}, {"getTransform", context_get_transform, 0}, {"isPointInPath", context_in_path, 2}, {"isPointInStroke", context_in_stroke, 2},
	{"lineTo", path_line, 2}, {"measureText", context_measure, 1}, {"moveTo", path_move, 2}, {"putImageData", context_put_pixels, 3}, {"quadraticCurveTo", path_quad, 4},
	{"rect", path_rect, 4}, {"reset", context_reset, 0}, {"resetTransform", context_reset_transform, 0}, {"restore", context_restore, 0}, {"rotate", context_rotate, 1},
	{"roundRect", path_round_rect, 4}, {"save", context_save, 0}, {"scale", context_scale, 2}, {"setLineDash", context_set_dash, 1}, {"setTransform", context_set_transform, 0},
	{"stroke", context_stroke, 0}, {"strokeRect", context_stroke_rect, 4}, {"strokeText", context_stroke_text, 3}, {"transform", context_transform, 6},
	{"translate", context_translate, 2},
}
@(private)
CONTEXT_ROWS := [?]js.Accessor_Row {
	{"canvas", context_get, nil, i32(Field.Canvas)}, {"fillStyle", context_get, context_set, i32(Field.Fill)}, {"strokeStyle", context_get, context_set, i32(Field.Stroke)},
	{"globalAlpha", context_get, context_set, i32(Field.Alpha)}, {"globalCompositeOperation", context_get, context_set, i32(Field.Mode)},
	{"lineWidth", context_get, context_set, i32(Field.Width)}, {"lineCap", context_get, context_set, i32(Field.Cap)}, {"lineJoin", context_get, context_set, i32(Field.Join)},
	{"miterLimit", context_get, context_set, i32(Field.Miter)}, {"lineDashOffset", context_get, context_set, i32(Field.Dash_Offset)},
	{"font", context_get, context_set, i32(Field.Font)}, {"textAlign", context_get, context_set, i32(Field.Align)}, {"textBaseline", context_get, context_set, i32(Field.Baseline)},
	{"imageSmoothingEnabled", context_get, context_set, i32(Field.Smooth)},
}
@(private, rodata)
GRADIENT_METHODS := [?]js.Method{{"addColorStop", gradient_stop, 2}}
@(private, rodata)
PATTERN_METHODS := [?]js.Method{{"setTransform", pattern_transform, 0}}
@(private)
PIXELS_ROWS := [?]js.Accessor_Row {
	{"data", pixels_get, nil, i32(Pixels_Get.Data)}, {"width", pixels_get, nil, i32(Pixels_Get.Width)}, {"height", pixels_get, nil, i32(Pixels_Get.Height)},
	{"colorSpace", pixels_get, nil, i32(Pixels_Get.Space)},
}
