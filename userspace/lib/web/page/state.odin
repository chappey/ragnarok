#+vet !unused-procedures
package page

import "lib:web/css"
import "lib:web/html"
import "lib:web/layout"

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
	return id != 0 && html.root_of(&p.d, id, whole = true) == html.ROOT
}

@(private)
is_in :: proc "contextless" (p: ^Page, inner, outer: Id) -> bool {
	for at := inner; at != 0; at = html.flat_parent(&p.d, at) {
		if at == outer {
			return true
		}
	}
	return false
}

// For lib:web/css. `user_ptr` is the page.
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
	case .Defined: return p.is_defined == nil || p.is_defined(p.defined_user_ptr, id) // without scripts nothing waits for one
	case .Valid, .Invalid: // without a look at `pattern`, which only scripts can ask about
		if !html.is_checked_for_flaws(&p.d, id) {
			return false
		}
		flaws, _ := html.flaws_of(&p.d, id, p.sends if p.sends != nil else p.values, p.user_ptr)
		return (flaws != {} || p.has_flaw != nil && p.has_flaw(p.defined_user_ptr, id)) == (state == .Invalid)
	case .Required: return html.is_required(&p.d, id)
	case .Optional: // https://html.spec.whatwg.org/multipage/semantics-other.html#selector-optional
		#partial switch p.d.nodes[id].tag {
		case .Input, .Select, .Textarea: return p.d.nodes[id].space == .None && !html.is_required(&p.d, id)
		}
	case .Read_Write, .Read_Only: // https://html.spec.whatwg.org/multipage/semantics-other.html#selector-read-write
		_, fixed := html.attr(&p.d, id, "readonly")
		can_write := html.takes_readonly(&p.d, id) && html.control_of(&p.d, id) != .Custom && !fixed && !html.is_disabled(&p.d, id)
		if !can_write {
			edits, has := html.attr(&p.d, id, "contenteditable")
			can_write = has && !html.same(edits, "false")
		}
		return can_write == (state == .Read_Write)
	case .Popover_Open:
		ref := html.ref_of(&p.d, id)
		for top in p.tops[:p.top_count] {
			if top == ref {
				return true
			}
		}
	case .Custom: // see has_state
	}
	return false
}

@(private)
has_state :: proc "contextless" (user_ptr: rawptr, id: Id, name: string) -> bool {
	p := (^Page)(user_ptr)
	return p.has_state != nil && p.has_state(p.defined_user_ptr, id, name)
}

TOPS_MOST :: layout.TOPS_MOST

CHAIN_MOST :: 2 * html.DEPTH_MOST

// Takes note of what is under the pointer. True if a sheet can have something to say about the change: then call `restyle`.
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
		for id := pair[0]; id != 0 && count < len(changed); id = html.flat_parent(&p.d, id) {
			if is_in(p, pair[1], id) && (state != .Focus || id != pair[0]) { // :focus is about this one alone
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
	return css.states_changed(&p.c, changed[:count], states)
}

// Something was typed into a control, or it was switched on or off. True as in `point`.
value_changed :: proc "contextless" (p: ^Page, id: Id) -> bool {
	ids := [1]Id{id}
	return css.states_changed(&p.c, ids[:], {.Checked, .Placeholder_Shown, .Valid, .Invalid})
}

// A script has made a class for this element.
defined_changed :: proc "contextless" (p: ^Page, id: Id) -> bool {
	ids := [1]Id{id}
	return css.states_changed(&p.c, ids[:], {.Defined})
}

// It says something else about what the element holds.
validity_changed :: proc "contextless" (p: ^Page, id: Id) -> bool {
	ids := [1]Id{id}
	return css.states_changed(&p.c, ids[:], {.Valid, .Invalid})
}

// An element came to the top layer, or left it. `restyle` has something to do then.
top_changed :: proc "contextless" (p: ^Page, id: Id) {
	ids := [1]Id{id}
	css.states_changed(&p.c, ids[:], {.Popover_Open})
	p.places_due = true // it can be shown all the time, and is above others only now
}

// It gave the element another state, or took one away.
custom_state_changed :: proc "contextless" (p: ^Page, id: Id) -> bool {
	ids := [1]Id{id}
	return css.states_changed(&p.c, ids[:], {.Custom})
}

// An attribute was set or removed. `before` is what it was, or "". True as in `point`.
attr_changed :: proc "contextless" (p: ^Page, id: Id, name, before: string) -> bool {
	is_read := true
	switch name {
	case "class", "id", "style", "lang", "href", "title": is_read = false
	}
	if len(name) > 5 && (name[:5] == "data-" || name[:5] == "aria-") {
		is_read = false
	}
	p.places_due |= is_read || p.c.shows_attrs
	return css.attr_changed(&p.c, id, name, before) || p.places_due
}

// A node was put into the page, or taken out of what is `up`. `restyle` has something to do then. After all such changes
// that belong together, in the Document or its <html>, the caller has to call html.roots_find, once.
node_added :: proc "contextless" (p: ^Page, id: Id) {
	css.node_added(&p.c, id)
	kids_changed(p, p.d.nodes[id].parent)
}

node_removed :: proc "contextless" (p: ^Page, id, up: Id) {
	css.node_removed(&p.c, id, up)
	kids_changed(p, up)
}

// Another text, in `up`
text_changed :: proc "contextless" (p: ^Page, up: Id) {
	css.kids_changed(&p.c, up)
	kids_changed(p, up)
}

@(private)
kids_changed :: proc "contextless" (p: ^Page, up: Id) {
	host := html.host_of(&p.d, up)
	p.places_due |= p.d.nodes[host if host != 0 else up].user != 0 || up == html.ROOT
}

// Makes room for new nodes and text in the middle of a script. What was drawn is forgotten, as it named some of the old
// ones, so there has to be a `restyle` before anything is painted.
room_make :: proc "contextless" (p: ^Page) {
	p.l.out_count, p.l.box_count, p.mark_count = 0, min(p.l.box_count, 1), 0
	p.places_due = true
	html.compact(&p.d, ([^]u8)(&p.group)[:size_of(p.group)], nil if p.parser.over else &p.parser)
	html.places_reuse(&p.d)
}

// Only the looks as they are now, for a script that asks for many of them while it changes the page. The next `restyle` finds
// the places. What it says is how much work that was.
styles_refresh :: proc "contextless" (p: ^Page) -> (steps: int) {
	if !p.c.is_made {
		style(p)
		p.places_due = true
	} else if css.is_marked(&p.c) {
		changed_note(p, css.styles_update(&p.c))
	} else {
		return 0
	}
	return 16 + p.c.all_steps / 4 // our choice
}

// The same after css.moves_on, for elements that go on with a transition: that is no change which another one could start for.
styles_move :: proc "contextless" (p: ^Page) -> (steps: int) {
	if !p.c.is_made || !css.is_marked(&p.c) {
		return 0
	}
	changed_note(p, css.styles_move(&p.c))
	return 16 + p.c.all_steps / 4 // our choice
}

@(private)
changed_note :: proc "contextless" (p: ^Page, changed: css.Changed) {
	p.places_due |= changed == .Places
	p.colors_due |= changed != .Nothing
}

// Shows what changed since the last time, with as little work as that takes. The places are only found again if
// something about them is another one: then it is Places.
restyle :: proc "contextless" (p: ^Page, top: Id) -> (changed: css.Changed) {
	if p.c.is_made {
		changed = css.styles_update(&p.c)
	} else {
		style(p)
		p.places_due = true
	}
	if p.colors_due {
		changed = max(changed, css.Changed.Colors)
	}
	p.colors_due = false
	if changed == .Places || p.places_due {
		lay_again(p, top)
		return .Places
	}
	if changed == .Colors {
		layout.ground_color(&p.l)
	}
	return
}
