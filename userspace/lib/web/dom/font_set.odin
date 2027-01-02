#+vet !unused-procedures
package dom

import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

/*
`document.fonts`. https://drafts.csswg.org/css-font-loading-3/#FontFaceSet-interface

A text is laid out with one of our fonts at once, with the measures that @font-face gives it (lib:web/css, face.odin), and keeps
its place when one from the network comes. So no place of anything waits for a font, and `ready` comes once the page has loaded.

Left out: `FontFace`, and with it all that could be in the set: it stays empty, also if the page has @font-face, and `add` takes
nothing. So there is nothing to load, and no `loading`, `loadingdone` or `loadingerror`. Frames share the set of the page.
*/

@(private = "file")
FS_READY, FS_FACES :: 0, 1 // a promise, and a set in which nothing is

@(private)
FONTS_METHODS := [?]js.Method {
	{"add", fonts_add, 1}, {"check", fonts_check, 1}, {"clear", fonts_clear, 0}, {"delete", fonts_delete, 1}, {"entries", fonts_entries, 0},
	{"forEach", fonts_each, 1}, {"has", fonts_has, 1}, {"keys", fonts_values, 0}, {"load", fonts_load, 1}, {"values", fonts_values, 0},
}
@(private)
FONTS_ROWS := [?]js.Accessor_Row{{"ready", fonts_ready, nil, 0}, {"size", fonts_size, nil, 0}, {"status", fonts_status, nil, 0}}

@(private)
document_get_fonts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_node(vm, this) or_return
	if d.fonts != js.UNDEFINED {
		return d.fonts, true
	}
	ready := js.keep(vm, pending(vm) or_return)
	faces := js.own_set_new(vm, nil)
	(faces != nil) or_return
	js.keep(vm, js.object_value(faces))
	h := record_new(d, .Font_Face_Set, .Fonts, &RECORD_CLASS, ready, js.object_value(faces)) or_return
	d.fonts = js.object_value(h)
	return d.fonts, d.state != .Complete || js.promise_resolve(vm, promise_in(ready), d.fonts)
}

// The page has loaded.
@(private)
fonts_settle :: proc "contextless" (d: ^Dom) {
	if d.fonts == js.UNDEFINED {
		return
	}
	as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		h, _ := host_in(d.fonts, .Fonts)
		return js.promise_resolve(&d.vm, promise_in(slot(h, FS_READY)^), d.fonts)
	}, nil)
}

@(private = "file")
fonts_ready :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Fonts) or_return
	return slot(h, FS_READY)^, true
}

@(private = "file")
fonts_status :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Fonts) or_return
	return text_value(vm, "loaded")
}

@(private = "file")
fonts_size :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Fonts) or_return
	return js.int_value(0), true
}

// -- What a script looks for in it --

// Whether the first argument is what the property `font` takes, without words that ask another element for it
// https://drafts.csswg.org/css-font-loading-3/#find-the-matching-font-faces
@(private = "file")
font_arg :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> bool {
	d, _ := this_record(vm, this, .Fonts) or_return
	need(vm, args, 1) or_return
	s := arg_string(vm, args, 0) or_return
	if len(args) > 1 && args[1] != js.UNDEFINED {
		_ = arg_string(vm, args, 1) or_return
	}
	taken := 0
	text := strings.trim_controls(text_take(d, s, &taken) or_return)
	spend(d, 1 + min(len(text), css.BLOCK_BYTES_MOST))
	fits := strings.find_fold(text, "var(") < 0 && css.supports_value(&d.view.c, "font", text)
	for word in ([?]string{"inherit", "initial", "unset", "revert", "revert-layer"}) {
		fits &&= !html.same(text, word)
	}
	return fits || throw_dom(d, .Syntax, "This is no valid font")
}

// No face of the set is needed for any font, so nothing has to come first.
@(private = "file")
fonts_check :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.TRUE, font_arg(vm, this, args)
}

@(private = "file")
fonts_load :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !font_arg(vm, this, args) {
		return promised(vm, js.UNDEFINED, false)
	}
	list := js.array_new(vm)
	(list != nil) or_return
	return promised(vm, js.object_value(list), true)
}

// -- As a set --

@(private = "file")
face_arg :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> bool {
	_, _ = this_record(vm, this, .Fonts) or_return
	need(vm, args, 1) or_return
	return js.throw_type(vm, "Argument 1 is not a FontFace") // nothing is
}

@(private = "file")
fonts_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return this, face_arg(vm, this, args)
}

@(private = "file")
fonts_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.FALSE, face_arg(vm, this, args)
}

@(private = "file")
fonts_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return js.FALSE, face_arg(vm, this, args)
}

@(private = "file")
fonts_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Fonts) or_return
	return js.UNDEFINED, true
}

@(private = "file")
fonts_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Fonts) or_return
	return js.own_set_iterate(vm, js.as_object(slot(h, FS_FACES)^), false)
}

@(private = "file")
fonts_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Fonts) or_return
	return js.own_set_iterate(vm, js.as_object(slot(h, FS_FACES)^), true)
}

@(private = "file")
fonts_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Fonts) or_return
	return js.UNDEFINED, js.is_callable(js.arg(args, 0)) || js.throw_type(vm, "Argument 1 is not a function")
}
