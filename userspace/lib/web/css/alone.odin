#+vet !unused-procedures
package css

ALONE_DEPTH_MOST :: 512 // our choice: elements around one whose style is made alone

/*
The style of one element in a document that is never laid out, such as that of a frame, for when a script asks. `c` has the
sheets of that document and nothing else. The places that `user` of its elements names are only good in `c`, so none of them
stays there. The caller has made `d.html` the first element of that document. False if there is no room or it is too deep.
*/
style_alone :: proc "contextless" (c: ^Sheets, id: Id) -> (number: u32, ok: bool) {
	d := c.d
	path: [ALONE_DEPTH_MOST]Id
	count := 0
	for at := id; d.nodes[at].kind == .Element; at = d.nodes[at].parent {
		if count == len(path) {
			return
		}
		path[count] = at
		count += 1
	}
	tables_begin(c)
	#reverse for at in path[:count] {
		number = style_make(c, at)
		if number == 0 {
			break
		}
		if at == d.html {
			c.root_font = root_font_of(&c.styles[number])
		}
		above_note(c, at, true)
	}
	for at in path[:count] {
		d.nodes[at].user = 0
	}
	return number, number != 0
}
