#+vet !unused-procedures
/*
HTML as the browsers read it, mistakes and all: from the bytes of a page to a tree. Services 61

HTML Living Standard, of December 2026
https://html.spec.whatwg.org/multipage/parsing.html
https://html.spec.whatwg.org/multipage/named-characters.html

This is the whole algorithm for a page without scripts. Left out: scripts, so <noscript> counts, shadow trees, parsing
a part of a page, and the encodings for Chinese, Japanese and Korean.
*/
package html

Id :: distinct u32 // of a node. 0 is none

// Bytes of Document.bytes
Span :: struct {
	at, count: u32,
}

Kind :: enum u8 {
	Document,
	Element,
	Text,
	Comment,
	Doctype,
	Instruction, // <?target data>
	Fragment, // nodes that are not in the page, such as what is in a <template>
}

Node :: struct {
	kind:        Kind,
	tag:         Tag,
	space:       Space,   // it is part of a drawing or a formula
	parent, first, last, before, next: Id,
	using _: struct #raw_union {
		text:    Span, // of a Text or Comment, or the name of a Doctype or of an element that is Unknown
		content: Id, // of a <template>: the Fragment with what is in it, which has the <template> here
	},
	attrs:       u32, // the first of them. For a Doctype and an Instruction it is what `pair_of` gives
	attr_count:  u16,
	user:        u32, // of whoever reads the tree
}

// The namespace of an element. https://infra.spec.whatwg.org/#namespaces
Space :: enum u8 {
	None,
	Svg,
	Math,
}

Attr :: struct {
	name, value: Span,
}

Document :: struct {
	nodes:      []Node,
	node_count: int, // with 0, which is none
	attrs:      []Attr,
	attr_count: int,
	bytes:      []u8,
	used:       int,
	charset:    Charset, // that the page was in
	quirks:     bool, // https://dom.spec.whatwg.org/#concept-document-quirks
	cut:        bool, // there was no room for all of it
	html, head, body: Id,
}

ROOT :: Id(1) // the Document itself

text_of :: proc "contextless" (d: ^Document, s: Span) -> string {
	return string(d.bytes[s.at:][:s.count])
}

// The public and the system identifier of a Doctype, or the target and the data of an Instruction
pair_of :: proc "contextless" (d: ^Document, id: Id) -> (first, second: string) {
	a := d.attrs[d.nodes[id].attrs]
	return text_of(d, a.name), text_of(d, a.value)
}

// How an element is called.
name_of :: proc "contextless" (d: ^Document, id: Id) -> string {
	n := &d.nodes[id]
	return tag_names[n.tag] if n.tag != .Unknown else text_of(d, n.text)
}

// Names lose their capitals, as in HTML, and those of SVG and MathML get them back for whoever needs them.
// https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-attributes and creating-elements there
capital_name :: proc "contextless" (space: Space, name: string) -> string {
	switch space {
	case .None:
	case .Math: return "definitionURL" if same(name, "definitionURL") else name
	case .Svg:
		for one in SVG_NAMES {
			if same(one, name) {
				return one
			}
		}
	}
	return name
}

@(private, rodata)
SVG_NAMES := [?]string {
	"altGlyph", "altGlyphDef", "altGlyphItem", "animateColor", "animateMotion", "animateTransform", "attributeName",
	"attributeType", "baseFrequency", "baseProfile", "calcMode", "clipPath", "clipPathUnits", "diffuseConstant", "edgeMode",
	"feBlend", "feColorMatrix", "feComponentTransfer", "feComposite", "feConvolveMatrix", "feDiffuseLighting",
	"feDisplacementMap", "feDistantLight", "feDropShadow", "feFlood", "feFuncA", "feFuncB", "feFuncG", "feFuncR",
	"feGaussianBlur", "feImage", "feMerge", "feMergeNode", "feMorphology", "feOffset", "fePointLight", "feSpecularLighting",
	"feSpotLight", "feTile", "feTurbulence", "filterUnits", "foreignObject", "glyphRef", "gradientTransform",
	"gradientUnits", "kernelMatrix", "kernelUnitLength", "keyPoints", "keySplines", "keyTimes", "lengthAdjust",
	"limitingConeAngle", "linearGradient", "markerHeight", "markerUnits", "markerWidth", "maskContentUnits", "maskUnits",
	"numOctaves", "pathLength", "patternContentUnits", "patternTransform", "patternUnits", "pointsAtX", "pointsAtY",
	"pointsAtZ", "preserveAlpha", "preserveAspectRatio", "primitiveUnits", "radialGradient", "refX", "refY", "repeatCount",
	"repeatDur", "requiredExtensions", "requiredFeatures", "specularConstant", "specularExponent", "spreadMethod",
	"startOffset", "stdDeviation", "stitchTiles", "surfaceScale", "systemLanguage", "tableValues", "targetX", "targetY",
	"textLength", "textPath", "viewBox", "viewTarget", "xChannelSelector", "yChannelSelector", "zoomAndPan",
}
attr :: proc "contextless" (d: ^Document, id: Id, name: string) -> (value: string, ok: bool) {
	n := &d.nodes[id]
	for a in d.attrs[n.attrs:][:n.attr_count] {
		if text_of(d, a.name) == name {
			return text_of(d, a.value), true
		}
	}
	return
}

// Sets an attribute without a value, or takes it away: `open` of <details>. False if there is no room.
attr_flip :: proc "contextless" (d: ^Document, id: Id, name: string) -> bool {
	n := &d.nodes[id]
	own := d.attrs[n.attrs:][:n.attr_count]
	for &a in own {
		if text_of(d, a.name) == name {
			a = own[len(own) - 1]
			n.attr_count -= 1
			return true
		}
	}
	// One more, so they move to the end together.
	if d.attr_count + len(own) + 1 > len(d.attrs) || d.used + len(name) > len(d.bytes) {
		return false
	}
	first := d.attr_count
	copy(d.attrs[first:], own)
	d.attrs[first + len(own)] = {name = {u32(d.used), u32(len(name))}}
	copy(d.bytes[d.used:], name)
	d.used += len(name)
	d.attr_count += len(own) + 1
	n.attrs = u32(first)
	n.attr_count += 1
	return true
}

// Gives an attribute another value, or one that was not there. False if there is no room.
attr_set :: proc "contextless" (d: ^Document, id: Id, name, value: string) -> bool {
	if _, has := attr(d, id, name); !has {
		attr_flip(d, id, name) or_return
	}
	if d.used + len(value) > len(d.bytes) {
		return false
	}
	for &a in d.attrs[d.nodes[id].attrs:][:d.nodes[id].attr_count] {
		if text_of(d, a.name) == name {
			a.value = {u32(d.used), u32(len(value))}
		}
	}
	d.used += copy(d.bytes[d.used:], value)
	return true
}

// The next node in the order of the page, within `top`, or 0. `skip`: not the ones in this one.
following :: proc "contextless" (d: ^Document, id: Id, top := ROOT, skip := false) -> Id {
	n := &d.nodes[id]
	if n.first != 0 && !skip {
		return n.first
	}
	for id := id; id != top && id != 0; id = d.nodes[id].parent {
		if next := d.nodes[id].next; next != 0 {
			return next
		}
	}
	return 0
}

// All text in a node, with one space for each run of white space. Returns how much of `into` it takes.
text_collect :: proc "contextless" (d: ^Document, top: Id, into: []u8) -> (count: int) {
	space := false
	for id := top; id != 0; id = following(d, id, top) {
		if d.nodes[id].kind != .Text {
			continue
		}
		for c in transmute([]u8)text_of(d, d.nodes[id].text) {
			if is_space(c) {
				space = count > 0
				continue
			}
			if space && count < len(into) {
				into[count] = ' '
				count += 1
			}
			space = false
			if count == len(into) {
				return
			}
			into[count] = c
			count += 1
		}
	}
	return
}

// https://infra.spec.whatwg.org/#ascii-whitespace
is_space :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\n' || c == '\t' || c == '\f' || c == '\r'
}

lower :: proc "contextless" (c: u8) -> u8 {
	return c + 32 if c >= 'A' && c <= 'Z' else c
}

is_letter :: proc "contextless" (c: u8) -> bool {
	return lower(c) >= 'a' && lower(c) <= 'z'
}

is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// Whether two are the same but for capitals.
same :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower(a[i]) != lower(b[i]) {
			return false
		}
	}
	return true
}
