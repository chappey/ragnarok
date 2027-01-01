package svg

import "lib:encoding/hex"
import "lib:encoding/xml"
import "lib:math"
import "lib:strings"
import "lib:web/css"

/*
Filters: https://www.w3.org/TR/filter-effects-1/
All that an element asks for, <filter> elements and functions alike, is read as one list of steps, which layer.odin
carries out. A filter with a step that is not known is left out, and the element drawn without it.
*/

@(private)
STEPS_MOST   :: 48 // our choice, like the next one: for one element
@(private)
FILTERS_MOST :: 4 // within each other. Each one draws all that is in it twice

@(private)
Step_Kind :: enum u8 {
	Empty,
	Flood, // color
	Blur, // blur
	Offset, // by
	Shadow, // by, blur and color
	Blend, // word: the mode
	Composite, // word: the operator, and k1 to k4 in numbers
	Matrix, // numbers
	Transfer, // at: what is in the element, or 0
	Image, // at: the element that is drawn, and by: where its corner goes
	Back, // what is behind the element in the group around it, if that is an isolated one
	Paint, // fill or stroke of the element, by the word
	Tile, // tile. This one and those that follow are in primitive.odin, and read `attributes`
	Morph, // by: how far, and word: the operator
	Displace, // by: how far at most, twice
	Convolve,
	Noise,
	Light, // color, word: the name of the element, and at: what is in it, or 0
}

@(private)
SOURCE  :: -1 // the element itself, as an Input
@(private)
NOTHING :: -2

@(private)
Input :: struct {
	from:       int, // the step that made it, or one of the two above
	alpha_only: bool,
}

@(private)
Step :: struct {
	kind:          Step_Kind,
	is_light:      bool, // it counts with light, and not with the numbers of sRGB
	is_everywhere: bool, // a function has no region
	is_boxed:      bool, // as Chain.is_boxed
	is_tainted:    bool, // currentColor is in it, which a page may not find out: see displace_do
	attributes:    string,
	tile:          [4]f64, // the area of what is repeated
	name:          string,
	word:          string,
	inputs:        [2]Input,
	area:          [4]f64, // that it can paint, in the coordinates of the element
	by, blur:      [2]f64, // in those as well
	color:         u32, // 0xAARRGGBB
	at:            int,
	numbers:       [20]f32,
	last:          int, // the last step that needs what this one makes
	slot:          int, // where that is kept
}

@(private)
Chain :: struct {
	box, ink:         [4]f64, // of the element: without its strokes, and with them
	steps:            [STEPS_MOST]Step,
	count:            int,
	is_full:          bool,
	filters:          int, // that are elements
	functions:        int,
	low, high:        [2]f64, // around the regions of all of them
	// While it is read:
	source, previous: Input,
	first:            int, // step of this filter
	region:           [4]f64,
	is_everywhere:    bool,
	is_boxed:         bool, // its lengths are parts of the box
	space:            string, // color-interpolation-filters, as what is around the filter has it
	is_mirrored:      bool, // it is for a backdrop: beyond an edge of the layer comes what is before it, and not nothing
}

@(private)
Chain_State :: enum u8 {
	Without, // the element is drawn as if it had no filter
	Nothing, // the element is not drawn
	Filter,
}

// https://www.w3.org/TR/filter-effects-1/#FilterProperty
@(private)
chain_read :: proc "contextless" (r: ^Render, own: ^State, c: ^Chain) -> Chain_State {
	c.source, c.previous = {from = SOURCE}, {from = SOURCE}
	c.low, c.high = 1e300, -1e300
	rest := own.filter
	for items := 0; rest != ""; items += 1 {
		at, depth := 0, 0
		for at < len(rest) && rest[at] != '(' {
			at += 1
		}
		name := rest[:at]
		first := at + 1
		for ; at < len(rest); at += 1 {
			depth += 1 if rest[at] == '(' else -1 if rest[at] == ')' else 0
			if depth == 0 {
				break
			}
		}
		if at == len(rest) {
			return .Without
		}
		inside := strings.trim_controls(rest[first:at])
		item := rest[:at + 1]
		rest = strings.trim_controls(rest[at + 1:])
		if name != "url" {
			c.functions += 1
			c.is_everywhere = true
			if !function_read(own, c, name, inside) {
				return .Without
			}
			continue
		}
		// One that is not there counts as a mistake if it is alone, as in SVG 1.1, and else it is passed over.
		one := id_find(r, url_id(item))
		state := Chain_State.Nothing
		if one != nil {
			state = filter_read(r, own, c, one.at, items == 0 && rest == "")
		}
		if state == .Without || state == .Nothing && items == 0 && rest == "" {
			return state
		}
	}
	if c.is_full {
		return .Without
	}
	return .Filter if c.count > 0 else .Nothing
}

@(private)
step_add :: proc "contextless" (c: ^Chain, kind: Step_Kind, a := Input{from = NOTHING}, b := Input{from = NOTHING}) -> ^Step {
	c.is_full ||= c.count == STEPS_MOST
	at := min(c.count, STEPS_MOST - 1)
	c.count = at + 1
	c.previous = {from = at}
	step := &c.steps[at]
	step^ = {
		kind = kind, inputs = {a, b}, area = c.region, is_everywhere = c.is_everywhere, last = at, is_boxed = c.is_boxed,
		is_tainted = is_tainted(c, a) || is_tainted(c, b),
	}
	return step
}

// https://www.w3.org/TR/filter-effects-1/#element-attrdef-filter-primitive-in. A name that is not there counts as none.
@(private = "file")
input_read :: proc "contextless" (c: ^Chain, attributes, key: string) -> Input {
	name, _ := xml.attribute(attributes, key)
	name = strings.trim_controls(name)
	switch name {
	case "":
	case "SourceGraphic": return c.source
	case "SourceAlpha":   return {c.source.from, true}
	case "BackgroundImage", "BackgroundAlpha", "FillPaint", "StrokePaint": // a step of its own, which none comes after
		before := c.previous
		is_back := xml.begins(name, "Back")
		step := step_add(c, .Back if is_back else .Paint)
		step.word = name
		made := Input{c.previous.from, name == "BackgroundAlpha"}
		c.previous = before
		return made
	case:
		for i := c.count - 1; i >= c.first; i -= 1 {
			if c.steps[i].name == name {
				return {from = i}
			}
		}
	}
	return c.previous
}

// What an element says about its looks, in style="" or else as an attribute
@(private = "file")
look_find :: proc "contextless" (attributes, name: string) -> string {
	style, _ := xml.attribute(attributes, "style")
	for style != "" {
		one := part_take(&style, ';')
		if strings.trim_controls(part_take(&one, ':')) == name {
			return strings.trim_controls(part_take(&one, '!'))
		}
	}
	value, _ := xml.attribute(attributes, name)
	return strings.trim_controls(value)
}

// A number without a unit
@(private)
number_find :: proc "contextless" (attributes, name: string, usual: f64) -> f64 {
	text, _ := xml.attribute(attributes, name)
	reader := Reader{text = text}
	value, ok := number_next(&reader)
	return value if ok && strings.trim_controls(text[reader.at:]) == "" else usual
}

// https://www.w3.org/TR/filter-effects-1/#element-attrdef-fegaussianblur-stddeviation
@(private = "file")
deviation_read :: proc "contextless" (attributes: string, usual: f64) -> [2]f64 {
	text, has := xml.attribute(attributes, "stdDeviation")
	if !has {
		return usual
	}
	reader := Reader{text = text}
	x, ok := number_next(&reader)
	y, has_y := number_next(&reader)
	gap_skip(&reader)
	if !has_y {
		y = x
	}
	if !ok || x < 0 || y < 0 || reader.at < len(text) {
		return 0
	}
	return {x, y}
}

// flood-color or lighting-color: https://www.w3.org/TR/filter-effects-1/#FloodColorProperty
@(private = "file")
tint_find :: proc "contextless" (own: ^State, attributes, name: string, usual: u32) -> (color: u32, is_tainted: bool) {
	ok: bool
	color, is_tainted, ok = color_read(own, look_find(attributes, name))
	return color if ok else usual, is_tainted
}

// A color that currentColor can be a part of: is_tainted
@(private = "file")
color_read :: proc "contextless" (own: ^State, text: string) -> (color: u32, is_tainted, ok: bool) {
	NAME :: "currentcolor"
	if text == "" {
		return
	}
	if same(text, NAME) {
		return own.color, true, true
	}
	whole: [css.COLOR_BYTES_MOST]u8
	count := 0
	for i := 0; i < len(text); { // that is not known where colors are read, so it is written out
		is_own := i + len(NAME) <= len(text) && same(text[i:][:len(NAME)], NAME)
		if count + 9 > len(whole) {
			return
		}
		if !is_own {
			whole[count] = text[i]
			count, i = count + 1, i + 1
			continue
		}
		is_tainted = true
		whole[count] = '#'
		rgba := own.color << 8 | own.color >> 24
		for k in 0 ..< uint(8) {
			whole[count + 1 + int(k)] = hex.digit(u8(rgba >> (28 - 4 * k)))
		}
		count, i = count + 9, i + len(NAME)
	}
	color, ok = css.color_parse(string(whole[:count]))
	return
}

@(private = "file")
flood_read :: proc "contextless" (own: ^State, attributes: string) -> (made: u32, is_tainted: bool) {
	color: u32
	color, is_tainted = tint_find(own, attributes, "flood-color", 0xFF000000)
	part := f64(1)
	if value := look_find(attributes, "flood-opacity"); value != "" {
		part_read(&part, value)
	}
	return color & 0xFFFFFF | u32(f64(color >> 24) * part + 0.5) << 24, is_tainted
}

// Adds the steps of the <filter> that begins at `at`. What it does not say, or if it has nothing in it, the one that it
// links to has. https://www.w3.org/TR/filter-effects-1/#FilterElement
@(private)
filter_read :: proc "contextless" (r: ^Render, own: ^State, c: ^Chain, at: int, is_alone: bool) -> Chain_State {
	links: [LINKS_MOST]string // their attributes
	count := 0
	inside: xml.Scanner // behind the tag of the one with something in it
	has_inside := false
	for next := at; count < LINKS_MOST; {
		scanner := xml.Scanner{text = r.d.text, at = next}
		t := xml.token_next(&scanner) or_break
		if t.name != "filter" {
			break
		}
		links[count] = t.attributes
		count += 1
		behind := scanner
		for !has_inside && !t.is_empty {
			one := xml.token_next(&scanner) or_break
			if one.kind == .Close {
				break
			}
			if one.kind == .Open {
				inside, has_inside = behind, true
			}
		}
		charge(r, scanner.at - next)
		one := id_find(r, link_of(t.attributes))
		if one == nil {
			break
		}
		next = one.at
	}
	if !has_inside {
		return .Nothing
	}
	all := links[:count]
	units, _ := link_value(all, "filterUnits")
	inner_units, _ := link_value(all, "primitiveUnits")
	is_user := units == "userSpaceOnUse"
	c.is_boxed = inner_units == "objectBoundingBox"
	if (!is_user || c.is_boxed) && !(c.box[2] > 0 && c.box[3] > 0) { // https://www.w3.org/TR/SVG2/coords.html#ObjectBoundingBoxUnits
		return .Nothing
	}
	for name, i in ([4]string{"x", "y", "width", "height"}) {
		text, _ := link_value(all, name)
		v, ok := length_read(text)
		if !ok {
			v = {-10 if i < 2 else 120, true}
		}
		c.region[i] = length_in(r.view if is_user else 1, v, .Down if i & 1 == 1 else .Across)
	}
	if !is_user {
		c.region = boxed(c.box, c.region)
	}
	if !(c.region[2] > 0 && c.region[3] > 0) {
		return .Nothing
	}
	c.filters += 1
	c.low = {min(c.low.x, c.region[0]), min(c.low.y, c.region[1])}
	c.high = {max(c.high.x, c.region[0] + c.region[2]), max(c.high.y, c.region[1] + c.region[3])}
	c.is_everywhere = false
	c.space = space_around(r, at)
	c.source = c.previous
	c.first = c.count
	if !is_alone { // else there is nothing outside of the region
		step_add(c, .Offset, c.source)
		c.source = c.previous
		c.first = c.count
	}
	steps := 0
	for level := 1; level > 0; {
		before := inside.at
		t := xml.token_next(&inside) or_break
		charge(r, inside.at - before)
		#partial switch t.kind {
		case .Close: level -= 1
		case .Open:
			if level == 1 && xml.begins(t.name, "fe") {
				if !primitive_read(r, own, c, &t, inside, links[0]) {
					return .Without
				}
				steps += 1
			}
			level += 0 if t.is_empty else 1
		}
	}
	return .Filter if steps > 0 else .Nothing
}

// What the innermost element around a place in the text says about color-interpolation-filters
@(private = "file")
space_around :: proc "contextless" (r: ^Render, at: int) -> string {
	spaces: [LEVELS_MOST]string
	level := 0
	s := xml.Scanner{text = r.d.text}
	for s.at < at {
		t := xml.token_next(&s) or_break
		if s.at > at {
			break
		}
		#partial switch t.kind {
		case .Close: level = max(level - 1, 0)
		case .Open:
			if t.is_empty {
				continue
			}
			if level < len(spaces) - 1 {
				own := look_find(t.attributes, "color-interpolation-filters")
				spaces[level + 1] = spaces[level] if own == "" || own == "inherit" else own
			}
			level += 1
		}
	}
	charge(r, at)
	return spaces[min(level, len(spaces) - 1)]
}

// Parts of a box, as they are there
@(private = "file")
boxed :: proc "contextless" (box, part: [4]f64) -> [4]f64 {
	return {box[0] + part[0] * box[2], box[1] + part[1] * box[3], part[2] * box[2], part[3] * box[3]}
}

// Adds the steps of one element in a <filter>. `inside` goes on behind its tag. False if it is not known.
// https://www.w3.org/TR/filter-effects-1/#FilterPrimitivesOverview
@(private = "file")
primitive_read :: proc "contextless" (r: ^Render, own: ^State, c: ^Chain, t: ^xml.Token, inside: xml.Scanner, filter: string) -> bool {
	a := t.attributes
	unit := c.box.zw if c.is_boxed else 1
	first := c.count
	step: ^Step
	by := [2]f64{number_find(a, "dx", 0), number_find(a, "dy", 0)}
	switch t.name {
	case "feFlood":
		step = step_add(c, .Flood)
		step.color, step.is_tainted = flood_read(own, a)
	case "feGaussianBlur":
		step = step_add(c, .Blur, input_read(c, a, "in"))
		step.blur = deviation_read(a, 0) * unit
	case "feOffset":
		step = step_add(c, .Offset, input_read(c, a, "in"))
		step.by = by * unit
	case "feDropShadow":
		step = step_add(c, .Shadow, input_read(c, a, "in"))
		step.by = [2]f64{number_find(a, "dx", 2), number_find(a, "dy", 2)} * unit
		step.blur = deviation_read(a, 2) * unit
		is_own: bool
		step.color, is_own = flood_read(own, a)
		step.is_tainted ||= is_own
	case "feBlend", "feComposite":
		over, under := input_read(c, a, "in"), input_read(c, a, "in2")
		is_blend := t.name == "feBlend"
		step = step_add(c, .Blend if is_blend else .Composite, over, under)
		step.word, _ = xml.attribute(a, "mode" if is_blend else "operator")
		for name, i in ([4]string{"k1", "k2", "k3", "k4"}) {
			step.numbers[i] = f32(number_find(a, name, 0))
		}
	case "feMerge": // https://www.w3.org/TR/filter-effects-1/#feMergeElement
		before := c.previous
		sum := Input{from = NOTHING}
		scanner := inside
		for level := 0 if t.is_empty else 1; level > 0; {
			one := xml.token_next(&scanner) or_break
			#partial switch one.kind {
			case .Close: level -= 1
			case .Open:
				if level == 1 && one.name == "feMergeNode" {
					c.previous = before
					over := input_read(c, one.attributes, "in")
					step = step_add(c, .Composite, over, sum)
					sum = c.previous
				}
				level += 0 if one.is_empty else 1
			}
		}
		if step == nil {
			step = step_add(c, .Empty)
		}
	case "feColorMatrix":
		step = step_add(c, .Matrix, input_read(c, a, "in"))
		step.numbers = matrix_read(a)
	case "feComponentTransfer":
		step = step_add(c, .Transfer, input_read(c, a, "in"))
		step.at = 0 if t.is_empty else inside.at
	case "feImage": // files are not drawn
		one := id_find(r, link_of(a))
		if one == nil {
			return false
		}
		step = step_add(c, .Image)
		step.at = one.at
	case "feTile":
		from := input_read(c, a, "in")
		step = step_add(c, .Tile, from)
		step.tile = c.region if from.from < 0 || c.steps[from.from].is_everywhere else c.steps[from.from].area
	case "feMorphology":
		x, y := pair_find(a, "radius", 0)
		step = step_add(c, .Morph, input_read(c, a, "in"))
		step.by = {x, y} * unit if x >= 0 && y >= 0 else 0
		step.word, _ = xml.attribute(a, "operator")
	case "feDisplacementMap":
		from, by := input_read(c, a, "in"), input_read(c, a, "in2")
		step = step_add(c, .Displace, from, by)
		step.by = number_find(a, "scale", 0) * (math.sqrt((unit.x * unit.x + unit.y * unit.y) / 2) if c.is_boxed else 1)
	case "feConvolveMatrix": step = step_add(c, .Convolve, input_read(c, a, "in"))
	case "feTurbulence":     step = step_add(c, .Noise)
	case "feDiffuseLighting", "feSpecularLighting":
		step = step_add(c, .Light, input_read(c, a, "in"))
		is_own: bool
		step.color, is_own = tint_find(own, a, "lighting-color", 0xFFFFFFFF)
		step.is_tainted ||= is_own
		step.word = t.name
		step.at = 0 if t.is_empty else inside.at
	case:
		return false
	}
	step.attributes = a
	step.name, _ = xml.attribute(a, "result")
	step.name = strings.trim_controls(step.name)

	// https://www.w3.org/TR/filter-effects-1/#FilterPrimitiveSubRegion
	area := c.region
	for name, i in ([4]string{"x", "y", "width", "height"}) {
		v := length_find(a, name) or_continue
		area[i] = length_in(1 if c.is_boxed else r.view, v, .Down if i & 1 == 1 else .Across)
		if c.is_boxed {
			area[i] = area[i] * c.box[2 + i & 1] + (c.box[i] if i < 2 else 0)
		}
	}
	is_empty := !(area[2] > 0 && area[3] > 0)
	if step.kind == .Image {
		step.by = area.xy
	}
	low := [2]f64{max(area[0], c.region[0]), max(area[1], c.region[1])}
	high := [2]f64{min(area[0] + area[2], c.region[0] + c.region[2]), min(area[1] + area[3], c.region[1] + c.region[3])}
	area = {low.x, low.y, max(high.x - low.x, 0), max(high.y - low.y, 0)}

	space := look_find(a, "color-interpolation-filters")
	if space == "" || space == "inherit" {
		space = look_find(filter, "color-interpolation-filters")
	}
	if space == "" || space == "inherit" {
		space = c.space
		if c.is_mirrored && (space == "" || space == "inherit") {
			space = "sRGB" // our choice, as browsers do: the first value of the property is linearRGB for backdrops too
		}
	}
	for &one in c.steps[min(first, c.count - 1):c.count] {
		one.is_light = !same(space, "sRGB")
		if one.kind == .Back || one.kind == .Paint {
			continue
		}
		one.area = area
		if is_empty {
			one.kind = .Empty
		}
	}
	return true
}

// -- Colors --

// https://www.w3.org/TR/filter-effects-1/#feColorMatrixElement
@(private = "file")
matrix_read :: proc "contextless" (attributes: string) -> [20]f32 {
	text, _ := xml.attribute(attributes, "values")
	reader := Reader{text = text}
	values: [20]f32
	count := 0
	for count < 20 {
		value := number_next(&reader) or_break
		values[count] = f32(value)
		count += 1
	}
	gap_skip(&reader)
	is_whole := reader.at == len(text)
	kind, _ := xml.attribute(attributes, "type")
	switch kind {
	case "", "matrix":
		if count == 20 && is_whole {
			return values
		}
	case "saturate":
		if count == 1 && is_whole {
			return saturate_matrix(max(values[0], 0))
		}
	case "hueRotate":
		if count == 1 && is_whole {
			return hue_matrix(f64(values[0]))
		}
	case "luminanceToAlpha":
		return {15 = 0.2125, 16 = 0.7154, 17 = 0.0721}
	}
	return scale_matrix(1, 0, 1)
}

// The same for red, green and blue
@(private = "file")
scale_matrix :: proc "contextless" (part, more, alpha: f32) -> [20]f32 {
	return {0 = part, 4 = more, 6 = part, 9 = more, 12 = part, 14 = more, 18 = alpha}
}

@(private = "file")
saturate_matrix :: proc "contextless" (s: f32) -> [20]f32 {
	return {
		0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0, 0,
		0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0, 0,
		0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0, 0,
		0, 0, 0, 1, 0,
	}
}

@(private = "file")
hue_matrix :: proc "contextless" (degrees: f64) -> [20]f32 {
	sine, cosine := math.sincos(math.radians(degrees))
	s, c := f32(sine), f32(cosine)
	return {
		0.213 + 0.787 * c - 0.213 * s, 0.715 - 0.715 * c - 0.715 * s, 0.072 - 0.072 * c + 0.928 * s, 0, 0,
		0.213 - 0.213 * c + 0.143 * s, 0.715 + 0.285 * c + 0.140 * s, 0.072 - 0.072 * c - 0.283 * s, 0, 0,
		0.213 - 0.213 * c - 0.787 * s, 0.715 - 0.715 * c + 0.715 * s, 0.072 + 0.928 * c + 0.072 * s, 0, 0,
		0, 0, 0, 1, 0,
	}
}

// Adds a function that is written in an attribute: https://www.w3.org/TR/filter-effects-1/#supported-filter-functions. A
// mistake in one of them makes the whole list count as none.
@(private = "file")
function_read :: proc "contextless" (own: ^State, c: ^Chain, name, inside: string) -> bool {
	f := css.Filter{amount = 1}
	switch name {
	case "blur":
		v, ok := length_read(inside, own.letter)
		if inside != "" && (!ok || v.is_part || v.number < 0) {
			return false
		}
		f.kind, f.blur = .Blur, f32(v.number)
		function_add(c, &f)
		return true
	case "drop-shadow":
		f = shadow_read(own, inside) or_return
		function_add(c, &f)
		return true
	case "hue-rotate":
		degrees, ok := angle_read(inside)
		if !ok {
			return false
		}
		f.kind, f.amount = .Hue_Rotate, f32(degrees)
		function_add(c, &f)
		return true
	case "brightness": f.kind = .Brightness
	case "contrast":   f.kind = .Contrast
	case "invert":     f.kind = .Invert
	case "opacity":    f.kind = .Opacity
	case "saturate":   f.kind = .Saturate
	case "grayscale":  f.kind = .Grayscale
	case "sepia":      f.kind = .Sepia
	case: return false
	}
	if inside != "" {
		reader := Reader{text = inside}
		value, ok := number_next(&reader)
		unit := inside[reader.at:]
		if !ok || value < 0 || unit != "" && unit != "%" {
			return false
		}
		f.amount = f32(value / 100 if unit == "%" else value)
	}
	function_add(c, &f)
	return true
}

// Adds the step of any function but url(). Its lengths are in the coordinates of the element.
@(private)
function_add :: proc "contextless" (c: ^Chain, f: ^css.Filter) {
	source := c.previous
	part := min(f.amount, 1)
	numbers: [20]f32
	#partial switch f.kind {
	case .Blur:
		step_add(c, .Blur, source).blur = f64(f.blur)
		return
	case .Drop_Shadow:
		step := step_add(c, .Shadow, source)
		step.by, step.blur, step.color = {f64(f.by.x), f64(f.by.y)}, f64(f.blur), f.color
		step.is_tainted ||= f.is_tainted
		return
	case .Hue_Rotate: numbers = hue_matrix(f64(f.amount))
	case .Brightness: numbers = scale_matrix(f.amount, 0, 1)
	case .Contrast:   numbers = scale_matrix(f.amount, 0.5 - 0.5 * f.amount, 1)
	case .Invert:     numbers = scale_matrix(1 - 2 * part, part, 1)
	case .Opacity:    numbers = scale_matrix(1, 0, part)
	case .Saturate:   numbers = saturate_matrix(f.amount)
	case .Grayscale:  numbers = saturate_matrix(1 - part)
	case .Sepia:
		i := 1 - part
		numbers = {
			0.393 + 0.607 * i, 0.769 - 0.769 * i, 0.189 - 0.189 * i, 0, 0,
			0.349 - 0.349 * i, 0.686 + 0.314 * i, 0.168 - 0.168 * i, 0, 0,
			0.272 - 0.272 * i, 0.534 - 0.534 * i, 0.131 + 0.869 * i, 0, 0,
			0, 0, 0, 1, 0,
		}
	}
	step_add(c, .Matrix, source).numbers = numbers
}

// Two or three lengths, and a color in front of them or behind.
// https://www.w3.org/TR/filter-effects-1/#funcdef-filter-drop-shadow
@(private = "file")
shadow_read :: proc "contextless" (own: ^State, inside: string) -> (f: css.Filter, ok: bool) {
	color, is_tainted := own.color, true
	lengths: [3]f32
	count := 0
	has_color := false
	rest := inside
	for rest != "" {
		end, depth := 0, 0
		for end < len(rest) && (depth > 0 || !strings.is_space(rest[end])) {
			depth += 1 if rest[end] == '(' else -1 if rest[end] == ')' else 0
			end += 1
		}
		word := rest[:end]
		rest = strings.trim_controls(rest[end:])
		if v, is_length := length_read(word, own.letter); is_length {
			if count == 3 || v.is_part {
				return
			}
			lengths[count] = f32(v.number)
			count += 1
			continue
		}
		one, is_own, is_color := color_read(own, word)
		if has_color || !is_color || count > 0 && rest != "" {
			return
		}
		has_color = true
		color, is_tainted = one, is_own
	}
	if count < 2 || lengths[2] < 0 {
		return
	}
	return {kind = .Drop_Shadow, by = lengths.xy, blur = lengths[2], color = color, is_tainted = is_tainted}, true
}

// In degrees. https://www.w3.org/TR/css-values-4/#angles
@(private = "file")
angle_read :: proc "contextless" (text: string) -> (degrees: f64, ok: bool) {
	if text == "" {
		return 0, true
	}
	reader := Reader{text = text}
	degrees = number_next(&reader) or_return
	unit := text[reader.at:]
	switch {
	case same(unit, "deg"):
	case same(unit, "grad"): degrees *= 0.9
	case same(unit, "rad"):  degrees = math.degrees(degrees)
	case same(unit, "turn"): degrees *= 360
	case: return degrees, unit == "" && degrees == 0
	}
	return degrees, true
}
