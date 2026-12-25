#+vet !unused-procedures
package page

import "lib:css"
import "lib:html"

// What the pointer and the keyboard change about the looks. https://www.w3.org/TR/selectors-4/#useraction-pseudos

Pointed :: struct {
	hovered, pressed: html.Ref, // the innermost element, or none
	focus:   html.Ref, // the control that has the keyboard
	by_keys: bool, // the control with the keyboard got it so, and wants to show that
}

// The control that has the keyboard, or 0
focused :: proc "contextless" (p: ^Page) -> Id {
	return html.find(&p.d, p.focus)
}

// Whether a node is in the page, and not only taken out of it.
is_there :: proc "contextless" (p: ^Page, id: Id) -> bool {
	return is_in(p, id, html.ROOT)
}

@(private)
is_in :: proc "contextless" (p: ^Page, inner, outer: Id) -> bool {
	for at := inner; at != 0; at = p.d.nodes[at].parent {
		if at == outer {
			return true
		}
	}
	return false
}

// For lib:css. `user_ptr` is the page.
is_state :: proc "contextless" (user_ptr: rawptr, id: Id, state: css.State) -> bool {
	p := (^Page)(user_ptr)
	switch state {
	case .Hover:        return is_in(p, html.find(&p.d, p.hovered), id)
	case .Active:       return is_in(p, html.find(&p.d, p.pressed), id)
	case .Focus_Within: return is_in(p, focused(p), id)
	case .Focus:        return focused(p) == id
	case .Focus_Visible: // https://www.w3.org/TR/selectors-4/#the-focus-visible-pseudo
		kind := html.control_of(&p.d, id)
		return focused(p) == id && (p.by_keys || kind == .Text || kind == .Password || kind == .Area)
	case .Checked:
		kind := html.control_of(&p.d, id)
		if p.values != nil && (kind == .Checkbox || kind == .Radio) {
			_, on := p.values(p.user_ptr, id)
			return on
		}
		_, on := html.attr(&p.d, id, "selected")
		return on && p.d.nodes[id].tag == .Option
	case .Placeholder_Shown: // https://www.w3.org/TR/selectors-4/#placeholder
		if _, has := html.attr(&p.d, id, "placeholder"); !has {
			return false
		}
		value := ""
		if p.values != nil {
			value, _ = p.values(p.user_ptr, id)
		}
		return value == ""
	}
	return false
}

CHAIN_MOST :: 2 * html.DEPTH_MOST

// Takes note of what is under the pointer. True if a sheet has something to say about the change: then call `restyle`.
point :: proc "contextless" (p: ^Page, to: Id, state: css.State) -> bool {
	at := &p.hovered if state == .Hover else &p.pressed if state == .Active else &p.focus
	from := html.find(&p.d, at^)
	at^ = html.ref_of(&p.d, to)
	if from == to {
		return false
	}
	changed: [CHAIN_MOST]Id
	count := 0
	for pair in ([2][2]Id{{from, to}, {to, from}}) {
		for id := pair[0]; id != 0 && count < len(changed); id = p.d.nodes[id].parent {
			if is_in(p, pair[1], id) {
				break // and so is all around it
			}
			if p.d.nodes[id].kind == .Element {
				changed[count] = id
				count += 1
			}
		}
	}
	states := bit_set[css.State]{state}
	if state == .Focus {
		states += {.Focus_Within, .Focus_Visible}
	}
	return css.state_matters(&p.c, changed[:count], states)
}

// The styles anew. The places are only found again if something about them changed: then it is true.
restyle :: proc "contextless" (p: ^Page, top: Id) -> bool {
	before := css.places_hash(&p.c)
	css.styles_make(&p.c)
	if css.places_hash(&p.c) == before {
		return false
	}
	lay_again(p, top)
	return true
}
