#+vet !unused-procedures
/*
HTML as the browsers read it, mistakes and all: from the bytes of a page to a tree. Services 61

HTML Living Standard, of December 2026
https://html.spec.whatwg.org/multipage/parsing.html
https://html.spec.whatwg.org/multipage/named-characters.html

This is the whole algorithm for a page, with or without scripts, and for a part of one. Left out: `document.write`,
and the encodings for simplified Chinese.
*/
// [doc:services/61#61]
package html

import "lib:encoding/charset"
import "lib:strings"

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
	Free, // none at all. Those that can be used again are in a list through `next`
}

Node :: struct {
	kind:        Kind,
	tag:         Tag,
	space:       Space,   // it is part of a drawing or a formula
	marks:       Marks,
	parent, first, last, before, next: Id,
	shadow:      Id, // the root of its shadow tree, or 0. See shadow.odin
	slot:        Id, // which shows it in the shadow tree of its parent, or 0
	using _: struct #raw_union {
		text:    Span, // of a Text or Comment, the data of an Instruction, or the name of a Doctype or of an element that is Unknown or .Named
		content: Id, // of a <template>: the Fragment with what is in it, which has the <template> here. Of a shadow root its host,
		             // and of a <slot> the first that it shows, or 0
	},
	attrs:       u32, // the first of them. For a Doctype and an Instruction it is what `pair_of` gives
	attr_count:  u16,
	serial:      u16, // of what has this number: one more each time that a node is freed
	user:        u32, // of whoever reads the tree
}

Marks :: bit_set[Mark; u8]
Mark :: enum u8 {
	Shares, // another node may have the same attributes, so none of them is changed in its place
	Field, // an element of a script that counts as a control of a form
	Named, // an element whose `text` is its name as a script or an XML document gave it, see namespace.odin
	Prefixed, // and that has a prefix
	Cdata, // a Text that is a CDATA section
}

// The namespace of an element. https://infra.spec.whatwg.org/#namespaces
Space :: enum u8 {
	None,
	Svg,
	Math,
	Other, // or none, which its name says: see namespace.odin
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
	charset:    charset.Encoding, // that the page was in
	quirks:     bool, // https://dom.spec.whatwg.org/#concept-document-quirks
	cut:        bool, // there was no room for all of it
	html, head, body: Id,
	serial:     u16, // of a node in a place that was not used before
	free, dead: Id, // of the lists of what can be used again, now and later
	packed_used, packed_attrs: int, // how much there was after the last `compact`
	has_shadows: bool, // some element has or had a shadow tree
	has_base:   bool, // there is or was some <base>
	marks:      [MARKS_MOST]Ref, // the instructions that a <template for> can be for, and some that are gone: see patch.odin
	mark_count: int,
	marks_lost: bool, // there was no room for one of them
	work:       int, // grows with what was looked at for slots and patches, so that a caller can say what something cost
}

ROOT :: Id(1) // the Document itself

text_of :: proc "contextless" (d: ^Document, s: Span) -> string {
	return string(d.bytes[s.at:][:s.count])
}

// The public and the system identifier of a Doctype, or the target and the data of an Instruction
pair_of :: proc "contextless" (d: ^Document, id: Id) -> (first, second: string) {
	n := &d.nodes[id]
	a := d.attrs[n.attrs]
	return text_of(d, a.name), text_of(d, n.text if n.kind == .Instruction else a.value)
}

// How an element is called, without a prefix. `element_name` has all of its name, as a script sees it.
name_of :: proc "contextless" (d: ^Document, id: Id) -> string {
	n := &d.nodes[id]
	if n.tag != .Unknown {
		return tag_names[n.tag]
	}
	return text_of(d, n.text) if .Named not_in n.marks else element_name(d, id).local
}

// Names lose their capitals, as in HTML, and those of SVG and MathML get them back for whoever needs them.
// https://html.spec.whatwg.org/multipage/parsing.html#adjust-svg-attributes and creating-elements there
capital_name :: proc "contextless" (space: Space, name: string) -> string {
	switch space {
	case .None, .Other:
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

lower :: strings.lower

is_letter :: strings.is_letter

is_digit :: strings.is_digit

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
