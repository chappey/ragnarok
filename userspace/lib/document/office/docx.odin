#+vet !unused-procedures
package lib_office

import "lib:checksum"
import "lib:compress/zip"
import "lib:document/bundle"
import "lib:document/formulas"
import "lib:encoding/hex"
import "lib:encoding/xml"
import "lib:strconv"
import "lib:strings"
import "lib:text/utf8"

/*
Texts: ECMA-376-1, clause 17. The main part has paragraphs (17.3.1) of runs (17.3.2) and tables (17.4). What a paragraph is, a
heading or an item of a list, stands in styles (17.7) and in definitions of lists (17.9), which are parts of their own, as
are the footnotes (17.11). The text is handed out while it is unpacked, one piece after another, and where a program has
tracked changes, as if all of them were taken.

	document_open(&d, size, read, user_ptr, memory, watch)
	document_read(&d, &me, take)
	document_picture(&d, path)               afterwards, for the pictures that were named
	document_close(&d)                       after an error too
*/
// [spec:ecma-376-1#17]

// Our choices
LEVELS         :: 9 // of a list. This one is of 17.9.3
STYLES_KNOWN   :: 4096
LISTS_MOST     :: 1024
NUMBERS_MOST   :: 4096 // lists that share the look of another
NUMBER_IDS     :: 1 << 16 // a list with another id has no numbers
NOTES_MOST     :: 4096
MARKER_BYTES   :: 1024 // all numbers of the longest label
LABEL_BYTES    :: 64 // of the text around the numbers of a level. A longer one is left out, as half a number is another one
NOTE_BYTES     :: 16 // the longest number of a note, mmmdccclxxxviii, and one more for whoever puts a dot behind it
ADDRESS_BYTES  :: 2048
FIELDS_MOST    :: 16 // within each other, as the next two
BOXES_MOST     :: 8
TABLES_MOST    :: 16
SPAN_MOST      :: 64 // columns that one cell can take
CHAIN_MOST     :: 16 // styles that follow from each other

Look :: enum u8 {
	Strong,
	Emphasis,
	Raised, // as in 10²
	Lowered,
}

Piece_Kind :: enum u8 {
	Paragraph, // begins. `level`, `marker`, `number`, `left` and `is_quote` say what it is
	Paragraph_End,
	Text,
	Break, // of a line
	Table, // begins, with `number` columns
	Table_End,
	Row,
	Row_End,
	Cell, // begins, and the one before it took `number` columns. For the first cell these are free ones
	Link, // begins, to the address in `text`, or to the Place of that name if it is `is_inside`
	Link_End,
	Place, // has a name for links, in `text`
	Note, // stands here. `text` is its number
	Note_Text, // the pieces from here on are what that note says. They come last
	Picture, // the part `text`, of `size`, and `about` says what is on it. No part if it is not in the file
}

Piece :: struct {
	kind:      Piece_Kind,
	text:      string, // valid until `take` returns, but the part of a Picture stays until document_close
	is_raw:    bool, // the text, as in xml.Token
	about:     string, // with references
	look:      bit_set[Look],
	level:     int, // of a heading, from 1, or 0
	marker:    string, // such as "1.a)" or "•"
	number:    int, // if the marker is that number and a dot, or BULLET. Else 0
	left:      int, // how deep in a list, from 1, or 0
	is_apart:  bool, // there is room above it, or its first line is moved in
	is_quote:  bool,
	is_inside: bool,
	size:      [2]int, // in 1/96 of an inch. 0 if it is not said
}

Piece_Take :: proc "contextless" (user_ptr: rawptr, p: ^Piece) -> bool

BULLET :: -1

@(private = "file")
Property :: enum u8 { // toggles. 17.7.3
	Strong,
	Emphasis,
	Hidden,
}

@(private = "file")
Properties :: [Property]i8 // 1, 0, or -1 if it does not say

// In 1/1440 of an inch, or -1 if it does not say
@(private = "file")
Room :: enum u8 {
	Before, // 17.3.1.33
	After,
	First, // how far the first line is moved in. 17.3.1.12
}

@(private = "file")
Rooms :: [Room]i16
@(private = "file")
ROOMS_OPEN :: Rooms{.Before = -1, .After = -1, .First = -1}

@(private = "file")
Style :: struct {
	hash, based_on: u32, // of their ids. 0: none
	properties:     Properties,
	outline:        i8, // from 0. -1: it does not say. 9: none
	is_title:       bool,
	is_quote:       bool,
	level:          i8, // of its list. -1: it does not say
	number:         i32, // of the list, 0 for none, or -1
	rooms:          Rooms,
}

// How numbers are written. 17.18.59
@(private = "file")
Number_Format :: enum u8 {
	Decimal,
	None,
	Bullet,
	Zero, // 01
	Roman,
	Roman_Small,
	Letter,
	Letter_Small,
}

@(private = "file")
Level :: struct { // 17.9.6
	start:       i32,
	restart:     i8, // the level, from 1, that begins it anew. 0: none does, -1: any above
	format:      Number_Format,
	is_decimal:  bool, // with all numbers of the levels above. 17.9.4
	style:       u32, // the hash of the one that has this level
	label:       [LABEL_BYTES]u8,
	label_count: u8,
}

@(private = "file")
List :: struct { // 17.9.1
	id:     int,
	link:   u32, // the hash of the style whose list it is. 17.9.21
	levels: [LEVELS]Level,
	counts: [LEVELS]i32,
	active: [LEVELS]bool, // it has a number already
}

@(private = "file")
Numbers :: struct { // 17.9.15
	list, counted: i32, // whose levels it has, and with which one it counts
	starts:        [LEVELS]i32, // -1: as the list
	begun:         [LEVELS]bool,
}

@(private = "file")
Paragraph :: struct {
	style:       int, // or -1
	number:      int, // of the list, or -1 if only the style says it
	level:       int,
	outline:     int, // or -1
	is_open:     bool, // `take` knows of it
	is_joined:   bool, // its end was taken away, so the next one goes on in it
	is_rest:     bool, // what follows a box that is in it
	rooms:       Rooms,
}

@(private = "file")
Table :: struct {
	columns:       int,
	is_open:       bool,
	row_is_open:   bool,
	row_goes:      bool, // it was deleted
	span:          int, // of the cell before
}

@(private = "file")
Field :: struct { // 17.16.18
	is_result: bool,
	is_link:   bool,
	is_simple: bool,
	first:     int, // of its code
	is_checked, is_set: bool, // for a box to check
}

@(private = "file")
Note :: struct {
	id:     int,
	is_end: bool,
	number: int,
}

Document :: struct {
	using file:   File,
	extras:       [Extra]int,
	styles:       [STYLES_KNOWN]Style,
	style_count:  int,
	style_keys:   [STYLES_KNOWN]Style_Key, // in the order of the hashes, each once
	style_keys_count: int,
	style_usual:  int, // of paragraphs that name none, or -1
	rooms_usual:  Rooms, // of all that say nothing
	lists:        [LISTS_MOST]List,
	list_count:   int,
	numbers:      [NUMBERS_MOST]Numbers,
	number_count: int,
	number_table: [NUMBER_IDS]u16, // from 1
	notes:        [NOTES_MOST]Note, // in the order of note_key
	note_count:   int,
	note_totals:  [2]int,
	note_paths:   [2][bundle.PATH_MOST]u8,
	note_lengths: [2]int,

	// While it is read
	take:         Piece_Take,
	user_ptr:     rawptr,
	error:        Error,
	skipped:      string, // the element whose end is waited for, from SKIPPED
	skip_depth:   int,
	part_kind:    enum u8 {Body, Footnotes, Endnotes},
	paragraph:    Paragraph,
	room_after:   i16, // of the one before
	boxes:        [BOXES_MOST]Paragraph, // around the text that is in a box
	box_count:    int,
	boxes_deeper: int,
	tables:       [TABLES_MOST]Table,
	table_count:  int,
	tables_deeper: int,
	fields:       [FIELDS_MOST]Field,
	field_count:  int,
	fields_deeper: int,
	links:        int, // that are open by themselves, without a field
	properties:   enum u8 {None, Paragraph, Mark, Run, Row, Cell},
	in_run:       bool,
	run:          Properties,
	run_style:    int, // or -1
	run_place:    bit_set[Look],
	into:         enum u8 {Nothing, Text, Code},
	picture:      struct {
		size:   [2]int,
		about:  [256]u8,
		about_count: int,
	},
	code:         [ADDRESS_BYTES]u8,
	code_count:   int,
	marker:       [MARKER_BYTES]u8,
}

document_open :: proc "contextless" (d: ^Document, size: u64, read: zip.Read, user_ptr: rawptr, memory: Memory, watch: Watch = nil) -> Error {
	d.extras, d.style_count, d.list_count, d.number_count, d.note_count, d.note_totals = {}, 0, 0, 0, 0, {}
	d.style_keys_count, d.number_table, d.style_usual, d.rooms_usual = 0, {}, -1, {}
	d.note_lengths = {}
	file_open(d, size, read, user_ptr, memory, watch) or_return
	d.extras[.Recovered] = int(d.is_recovered)
	styles, lists: [bundle.PATH_MOST]u8
	styles_path, lists_path: string
	main := main_path(d)
	s, _ := relations_open(d, main)
	for r in relation_next(&s) {
		switch r.type {
		case "styles":     styles_path, _ = target_path(d, main, r, styles[:])
		case "numbering":  lists_path, _ = target_path(d, main, r, lists[:])
		case "footnotes", "endnotes":
			which := 0 if r.type == "footnotes" else 1
			path, _ := target_path(d, main, r, d.note_paths[which][:])
			d.note_lengths[which] = len(path)
		case "vbaProject":            d.extras[.Macros] += 1
		case "header", "footer":       d.extras[.Headers] += 1
		case "aFChunk", "subDocument": d.extras[.Foreign] += 1
		}
	}
	document_check(d) or_return
	if styles_path != "" {
		look_error(d, looks_read(d, styles_path)) or_return
	}
	if lists_path != "" {
		look_error(d, lists_read(d, lists_path)) or_return
	}
	return .None
}

// The text of a recovered file is worth reading without its styles or numbers. `extras` says that parts may be gone.
@(private = "file")
look_error :: proc "contextless" (d: ^Document, error: Error) -> Error {
	return .None if d.is_recovered && error == .Damaged else error
}

document_close :: proc "contextless" (d: ^Document) {
	file_close(d)
}

// The bytes of a picture, until the next one.
document_picture :: proc "contextless" (d: ^Document, path: string) -> (bytes: []u8, error: Error) {
	state: bundle.State
	bytes, state = bundle.load_bytes(d, path, d.loaded)
	return bytes, .None if state == .Whole else .Too_Long if state == .Cut else .Damaged
}

// Whether the main part is a text, by its first tag.
@(private = "file")
document_check :: proc "contextless" (d: ^Document) -> Error {
	Seen :: struct {
		is_known, is_document: bool,
	}
	seen: Seen
	kept := d.left
	bundle.tokens(d, main_path(d), d.window, proc "contextless" (user_ptr: rawptr, t: ^xml.Token) -> bool {
		if t.kind != .Open {
			return true
		}
		(^Seen)(user_ptr)^ = {true, t.name == "document"}
		return false
	}, &seen)
	d.left = kept
	return .None if seen.is_document else .Not_Document if seen.is_known else .Damaged
}

// -- Styles. 17.7.4.17 --

@(private = "file")
value_of :: proc "contextless" (t: ^xml.Token) -> string {
	value, _ := xml.attribute(t.attributes, "w:val")
	return value if value != "" else attribute_prefixed(t.attributes, "val")
}

// An element that is there says yes, unless its value says no. 17.17.4
@(private = "file")
toggle_of :: proc "contextless" (t: ^xml.Token) -> i8 {
	switch value_of(t) {
	case "0", "false", "off", "none": return 0
	}
	return 1
}

@(private = "file")
integer_of :: proc "contextless" (text: string) -> (value: int, ok: bool) {
	digits := text[1:] if xml.begins(text, "-") else text
	if digits == "" || len(digits) > 12 {
		return
	}
	for i in 0 ..< len(digits) {
		if digits[i] < '0' || digits[i] > '9' {
			return 0, false
		}
		value = value * 10 + int(digits[i] - '0')
	}
	return -value if len(digits) < len(text) else value, true
}

@(private = "file")
integer_value :: proc "contextless" (t: ^xml.Token, least, most, otherwise: int) -> int {
	value, ok := integer_of(value_of(t))
	return clamp(value, least, most) if ok else otherwise
}

@(private = "file")
id_hash :: proc "contextless" (id: string) -> u32 {
	return max(checksum.fnv32a_fold(id), 1) if id != "" else 0
}

@(private = "file")
property_of :: proc "contextless" (name: string) -> (property: Property, ok: bool) {
	switch name {
	case "b":      return .Strong, true
	case "i":      return .Emphasis, true
	case "vanish": return .Hidden, true
	}
	return
}

@(private = "file")
rooms_take :: proc "contextless" (rooms: ^Rooms, t: ^xml.Token) {
	AUTOMATIC :: 280 // our choice, as is common
	NAMES := [Room]string{.Before = "before", .After = "after", .First = "firstLine"}
	for name, room in NAMES {
		value, ok := integer_of(attribute_prefixed(t.attributes, name))
		if ok {
			rooms[room] = i16(clamp(value, 0, 10000))
		}
	}
	for name, room in ([2]string{"beforeAutospacing", "afterAutospacing"}) {
		if value := attribute_prefixed(t.attributes, name); value == "1" || value == "true" || value == "on" {
			rooms[Room(room)] = AUTOMATIC
		}
	}
}

@(private = "file")
looks_read :: proc "contextless" (d: ^Document, path: string) -> Error {
	s := part_read(d, path) or_return
	style: ^Style
	is_paragraph := false
	in_changes, in_run := 0, false
	for {
		t := xml.token_next(&s) or_break
		if !watch_token(d, &t) {
			return .Stopped
		}
		if t.kind == .Text {
			continue
		}
		switch t.name {
		case "pPrChange", "rPrChange", "tblStylePr": // what was before, and what only parts of a table have
			if !t.is_empty {
				in_changes = max(in_changes + (1 if t.kind == .Open else -1), 0)
			}
			continue
		case "rPr": in_run = t.kind == .Open && !t.is_empty
		case "spacing", "ind":
			if t.kind == .Open && !in_run { // for all if no style is open: 17.7.5.1
				rooms_take(&style.rooms if style != nil else &d.rooms_usual, &t)
			}
		}
		if in_changes > 0 {
			continue
		}
		if t.kind == .Close {
			style = nil if t.name == "style" else style
			continue
		}
		if t.name == "style" {
			style = nil
			if d.style_count == STYLES_KNOWN || t.is_empty {
				continue
			}
			style = &d.styles[d.style_count]
			style^ = {properties = {.Strong = -1, .Emphasis = -1, .Hidden = -1}, outline = -1, level = -1, number = -1, rooms = ROOMS_OPEN}
			style.hash = id_hash(attribute_prefixed(t.attributes, "styleId"))
			is_paragraph = attribute_prefixed(t.attributes, "type") == "paragraph"
			if usual := attribute_prefixed(t.attributes, "default"); is_paragraph && (usual == "1" || usual == "true") {
				d.style_usual = d.style_count
			}
			if at := style_place(d, style.hash); at == d.style_keys_count || d.style_keys[at].hash != style.hash { // the first of them counts
				copy(d.style_keys[at + 1:], d.style_keys[at:d.style_keys_count])
				d.style_keys[at] = {style.hash, u16(d.style_count)}
				d.style_keys_count += 1
			}
			d.style_count += 1
			continue
		}
		if style == nil {
			continue
		}
		if property, ok := property_of(t.name); ok && in_run {
			style.properties[property] = toggle_of(&t)
			continue
		}
		switch t.name {
		case "name":
			name := value_of(&t)
			if is_paragraph && strings.starts_fold(name, "heading ") && len(name) == 9 && name[8] >= '1' && name[8] <= '9' {
				style.outline = i8(name[8] - '1') if style.outline < 0 else style.outline
			}
			style.is_title = is_paragraph && strings.equal_fold(name, "title")
			style.is_quote = is_paragraph && (strings.equal_fold(name, "quote") || strings.equal_fold(name, "intense quote") || strings.equal_fold(name, "quotations"))
		case "basedOn":    style.based_on = id_hash(value_of(&t))
		case "outlineLvl": style.outline = i8(integer_value(&t, 0, 9, 9))
		case "ilvl":       style.level = i8(integer_value(&t, 0, LEVELS - 1, 0))
		case "numId":      style.number = i32(integer_value(&t, 0, NUMBER_IDS, 0))
		}
	}
	// What each has from others, so that nobody has to look again. The first that says something counts. 17.7.3
	for &one in d.styles[:d.style_count] {
		based_on := one.based_on
		for _ in 0 ..< CHAIN_MOST {
			at := style_find(d, based_on)
			if at < 0 {
				break
			}
			from := &d.styles[at]
			for &property, i in one.properties {
				property = from.properties[i] if property < 0 else property
			}
			one.outline = from.outline if one.outline < 0 && !one.is_title else one.outline
			one.level = from.level if one.level < 0 && one.number < 0 else one.level
			one.number = from.number if one.number < 0 else one.number
			for &room, i in one.rooms {
				room = from.rooms[i] if room < 0 else room
			}
			one.is_quote |= from.is_quote
			based_on = from.based_on
		}
	}
	return .None
}

@(private = "file")
Style_Key :: struct {
	hash:  u32,
	index: u16, // in `styles`
}

// Where the key of that hash is or would be
@(private = "file")
style_place :: proc "contextless" (d: ^Document, hash: u32) -> (at: int) {
	for end := d.style_keys_count; at < end; {
		if middle := (at + end) / 2; d.style_keys[middle].hash < hash {
			at = middle + 1
		} else {
			end = middle
		}
	}
	return
}

// Or -1
@(private = "file")
style_find :: proc "contextless" (d: ^Document, hash: u32) -> int {
	at := style_place(d, hash)
	return int(d.style_keys[at].index) if hash != 0 && at < d.style_keys_count && d.style_keys[at].hash == hash else -1
}

// -- Lists. 17.9 --

@(private = "file")
number_format_of :: proc "contextless" (name: string) -> Number_Format {
	switch name {
	case "none":        return .None
	case "bullet":      return .Bullet
	case "decimalZero": return .Zero
	case "upperRoman":  return .Roman
	case "lowerRoman":  return .Roman_Small
	case "upperLetter": return .Letter
	case "lowerLetter": return .Letter_Small
	}
	return .Decimal
}

@(private = "file")
lists_read :: proc "contextless" (d: ^Document, path: string) -> Error {
	s := part_read(d, path) or_return
	list: ^List
	numbers: ^Numbers
	numbers_named := false // they said which list they are. A second time would only cost time
	level: ^Level
	override := -1
	list_new :: proc "contextless" (d: ^Document) -> ^List {
		if d.list_count == LISTS_MOST {
			return nil
		}
		list := &d.lists[d.list_count]
		list^ = {id = -1}
		for &one in list.levels {
			one.restart = -1
		}
		d.list_count += 1
		return list
	}
	for {
		t := xml.token_next(&s) or_break
		if !watch_token(d, &t) {
			return .Stopped
		}
		if t.kind == .Text {
			continue
		}
		if t.kind == .Close {
			switch t.name {
			case "abstractNum": list = nil
			case "num":         numbers = nil
			case "lvl":         level = nil
			case "lvlOverride": override = -1
			}
			continue
		}
		switch t.name {
		case "abstractNum":
			if list = list_new(d); list != nil {
				list.id, _ = integer_of(attribute_prefixed(t.attributes, "abstractNumId"))
			}
		case "numStyleLink":
			if list != nil {
				list.link = id_hash(value_of(&t))
			}
		case "num":
			numbers = nil
			id, ok := integer_of(attribute_prefixed(t.attributes, "numId"))
			if !ok || id <= 0 || id >= NUMBER_IDS || d.number_count == NUMBERS_MOST || t.is_empty {
				continue
			}
			numbers = &d.numbers[d.number_count]
			numbers^ = {list = -1, counted = -1, starts = -1}
			numbers_named = false
			d.number_count += 1
			d.number_table[id] = u16(d.number_count)
		case "abstractNumId":
			if id, ok := integer_of(value_of(&t)); ok && numbers != nil && !numbers_named {
				numbers_named = true
				for one, i in d.lists[:d.list_count] {
					if one.id == id {
						numbers.list, numbers.counted = i32(i), i32(i)
						break
					}
				}
			}
		case "lvlOverride": override, _ = integer_of(attribute_prefixed(t.attributes, "ilvl"))
		case "startOverride":
			if numbers != nil && override >= 0 && override < LEVELS {
				numbers.starts[override] = i32(integer_value(&t, 0, 1 << 24, 0))
			}
		case "lvl":
			level = nil
			at, _ := integer_of(attribute_prefixed(t.attributes, "ilvl"))
			if at < 0 || at >= LEVELS || t.is_empty {
				continue
			}
			if list != nil {
				level = &list.levels[at]
			} else if numbers != nil && numbers.list >= 0 { // it has a look of its own, but counts on. 17.9.8
				if numbers.list == numbers.counted {
					own := list_new(d)
					if own == nil {
						continue
					}
					own.levels = d.lists[numbers.counted].levels
					numbers.list = i32(d.list_count - 1)
				}
				level = &d.lists[numbers.list].levels[at]
				level^ = {restart = -1}
			}
		}
		if level == nil {
			continue
		}
		switch t.name {
		case "start":      level.start = i32(integer_value(&t, 0, 1 << 24, 0))
		case "numFmt":     level.format = number_format_of(value_of(&t))
		case "lvlRestart": level.restart = i8(integer_value(&t, 0, LEVELS, 0))
		case "isLgl":      level.is_decimal = toggle_of(&t) != 0
		case "pStyle":     level.style = id_hash(value_of(&t))
		case "lvlText":
			count := 0
			text := xml.Token{text = value_of(&t)}
			level.label_count = u8(count) if text_put(level.label[:], &count, &text) else 0
		}
	}
	for &one in d.lists[:d.list_count] {
		if one.link == 0 {
			continue
		}
		if style := style_find(d, one.link); style >= 0 && d.styles[style].number > 0 && d.styles[style].number < NUMBER_IDS {
			if at := d.number_table[d.styles[style].number]; at > 0 && d.numbers[at - 1].list >= 0 {
				one.levels = d.lists[d.numbers[at - 1].list].levels
			}
		}
	}
	return .None
}

// Counts a paragraph, and gives what stands in front of it.
@(private = "file")
marker_make :: proc "contextless" (d: ^Document, numbers: ^Numbers, at: int) -> (marker: string, number: int) {
	list, counted := &d.lists[numbers.list], &d.lists[numbers.counted]
	level := &list.levels[at]
	switch {
	case numbers.starts[at] >= 0 && !numbers.begun[at]: counted.counts[at] = numbers.starts[at]
	case counted.active[at]:                            counted.counts[at] = min(counted.counts[at] + 1, 1 << 30)
	case:                                               counted.counts[at] = level.start
	}
	counted.active[at], numbers.begun[at] = true, true
	for below in at + 1 ..< LEVELS { // 17.9.10
		if restart := int(list.levels[below].restart); restart < 0 || restart > below || at <= restart - 1 {
			counted.active[below] = false
		}
	}
	if level.format == .Bullet {
		return "•", BULLET
	}
	count := 0
	label := level.label[:level.label_count]
	for i := 0; i < len(label); i += 1 {
		if label[i] != '%' || i + 1 == len(label) || label[i + 1] < '1' || label[i + 1] > '9' {
			count += copy(d.marker[count:], label[i:][:1])
			continue
		}
		i += 1
		which := int(label[i] - '1')
		if which > at { // 17.9.11
			continue
		}
		other := &list.levels[which]
		value := counted.counts[which] if counted.active[which] else other.start
		count += number_write(d.marker[count:], int(value), .Decimal if level.is_decimal && other.format != .None else other.format)
	}
	marker = string(d.marker[:count])
	if level.format == .Decimal && level.label_count == 3 && label[0] == '%' && int(label[1] - '1') == at && label[2] == '.' {
		number = int(counted.counts[at])
	}
	return
}

@(private = "file")
number_write :: proc "contextless" (into: []u8, value: int, format: Number_Format) -> (count: int) {
	switch format {
	case .None, .Bullet: return 0
	case .Roman, .Roman_Small:
		if value <= 0 || value >= 5000 {
			break
		}
		SIGNS := [?]struct{value: int, text: string}{{1000, "M"}, {900, "CM"}, {500, "D"}, {400, "CD"}, {100, "C"}, {90, "XC"}, {50, "L"}, {40, "XL"}, {10, "X"}, {9, "IX"}, {5, "V"}, {4, "IV"}, {1, "I"}}
		left := value
		for sign in SIGNS {
			for left >= sign.value {
				count += copy(into[count:], sign.text)
				left -= sign.value
			}
		}
		if format == .Roman_Small {
			for &c in into[:count] {
				c = strings.lower(c)
			}
		}
		return
	case .Letter, .Letter_Small: // a to z, then aa, bb and so on
		if value <= 0 || value > 26 * 8 {
			break
		}
		for _ in 0 ..= (value - 1) / 26 {
			letter := [1]u8{u8((value - 1) % 26) + ('A' if format == .Letter else 'a')}
			count += copy(into[count:], letter[:])
		}
		return
	case .Zero:
		if value < 10 {
			count = copy(into, "0")
		}
	case .Decimal:
	}
	digits: [20]u8
	return count + copy(into[count:], strconv.format_u64(&digits, u64(max(value, 0))))
}

// -- The text --

// Hands out all pieces, first those of the text and then those of the notes that it has. An error may come behind a part of
// them, which is good all the same.
document_read :: proc "contextless" (d: ^Document, user_ptr: rawptr, take: Piece_Take) -> Error {
	d.take, d.user_ptr = take, user_ptr
	for &list in d.lists[:d.list_count] {
		list.counts, list.active = {}, {}
	}
	for &numbers in d.numbers[:d.number_count] {
		numbers.begun = {}
	}
	d.note_count, d.note_totals = 0, {}
	d.part_kind = .Body
	pieces_read(d, main_path(d)) or_return
	for kind, which in ([2]type_of(d.part_kind){.Footnotes, .Endnotes}) {
		if d.note_totals[which] > 0 && d.note_lengths[which] > 0 {
			d.part_kind = kind
			pieces_read(d, string(d.note_paths[which][:d.note_lengths[which]])) or_return
		}
	}
	return .None
}

@(private = "file")
pieces_read :: proc "contextless" (d: ^Document, path: string) -> Error {
	relations, _ := relations_open(d, path)
	relations_index(d, relations)
	d.error, d.skipped, d.skip_depth = .None, "", 0
	d.paragraph, d.box_count, d.boxes_deeper, d.table_count, d.tables_deeper = {}, 0, 0, 0, 0
	d.field_count, d.fields_deeper, d.links, d.code_count = 0, 0, 0, 0
	d.properties, d.in_run, d.into, d.room_after = .None, false, .Nothing, 0
	d.run_style = -1
	state := bundle.tokens(d, path, d.window, proc "contextless" (user_ptr: rawptr, t: ^xml.Token) -> bool {
		d := (^Document)(user_ptr)
		d.error = piece_take(d, t) if watch_token(d, t) else .Stopped
		return d.error == .None
	}, d)
	if d.error == .None { // what a damaged file has left open
		d.paragraph.is_joined = false
		paragraph_end(d)
		for d.error == .None && d.table_count > 0 {
			d.error = table_end(d)
		}
	}
	switch state {
	case .Whole:
	case .Missing, .Damaged: return .Damaged if d.error == .None else d.error
	case .Cut:               return .Too_Long if d.error == .None else d.error
	}
	return d.error
}

@(private = "file")
hand :: proc "contextless" (d: ^Document, piece: Piece) -> Error {
	piece := piece
	return .None if d.take(d.user_ptr, &piece) else .Stopped
}

@(private = "file")
skip :: proc "contextless" (d: ^Document, t: ^xml.Token) {
	if t.is_empty {
		return
	}
	@(static, rodata) SKIPPED := [?]string{
		"pPrChange", "rPrChange", "sectPrChange", "tblPrChange", "tblPrExChange", "tcPrChange", "trPrChange", "tblGridChange", "numberingChange",
		"del", "moveFrom", "sectPr", "sdtPr", "sdtEndPr", "tblPr", "tblPrEx", "rPr", "rt", "Fallback", "fldData", "tr", "footnote", "endnote",
	}
	for name in SKIPPED { // the one of the token goes away
		if name == t.name {
			d.skipped, d.skip_depth = name, 1
		}
	}
}

@(private = "file")
is_visible :: proc "contextless" (d: ^Document) -> bool {
	return d.field_count == 0 || d.fields[d.field_count - 1].is_result
}

// Tells of the paragraph, once all is known that stands at its start.
@(private = "file")
paragraph_begin :: proc "contextless" (d: ^Document) -> Error {
	p := &d.paragraph
	if p.is_open {
		return .None
	}
	p.is_open = true
	piece := Piece{kind = .Paragraph}
	style: ^Style
	if at := p.style if p.style >= 0 else d.style_usual; at >= 0 {
		style = &d.styles[at]
		piece.is_quote = style.is_quote
	}
	outline := p.outline if p.outline >= 0 else int(style.outline) if style != nil else -1
	rooms := p.rooms
	for &room, i in rooms {
		room = style.rooms[i] if room < 0 && style != nil else room
		room = d.rooms_usual[i] if room < 0 else room
	}
	APART :: 60 // our choice: 3 points
	piece.is_apart = max(d.room_after, rooms[.Before], rooms[.First]) >= APART
	d.room_after = rooms[.After]
	piece.level = outline + 1 if outline >= 0 && outline < 9 else 1 if style != nil && style.is_title else 0
	number, level := p.number, p.level
	if number < 0 && style != nil && style.number >= 0 {
		number, level = int(style.number), max(int(style.level), 0) if level < 0 else level
	}
	if p.is_rest || number <= 0 || number >= NUMBER_IDS || d.number_table[number] == 0 || d.numbers[d.number_table[number] - 1].list < 0 {
		return hand(d, piece)
	}
	numbers := &d.numbers[d.number_table[number] - 1]
	if p.number < 0 && style != nil { // the list says which level that style has. 17.9.23
		for &one, i in d.lists[numbers.list].levels {
			if one.style == style.hash && one.style != 0 {
				level = i
				break
			}
		}
	}
	level = max(level, 0)
	piece.marker, piece.number = marker_make(d, numbers, level)
	piece.left = level + 1
	return hand(d, piece)
}

@(private = "file")
paragraph_end :: proc "contextless" (d: ^Document) -> Error {
	p := &d.paragraph
	if p.is_joined || !p.is_open {
		return .None
	}
	p.is_open = false
	return hand(d, {kind = .Paragraph_End})
}

@(private = "file")
table_begin :: proc "contextless" (d: ^Document, table: ^Table) -> Error {
	if table.is_open {
		return .None
	}
	table.is_open = true
	d.paragraph.is_joined = false
	paragraph_end(d) or_return
	return hand(d, {kind = .Table, number = table.columns})
}

@(private = "file")
table_end :: proc "contextless" (d: ^Document) -> Error {
	if d.tables_deeper > 0 {
		d.tables_deeper -= 1
		return .None
	}
	if d.table_count == 0 {
		return .None
	}
	row_end(d) or_return
	d.table_count -= 1
	return hand(d, {kind = .Table_End}) if d.tables[d.table_count].is_open else .None
}

@(private = "file")
row_end :: proc "contextless" (d: ^Document) -> Error {
	if d.table_count == 0 || d.tables_deeper > 0 || !d.tables[d.table_count - 1].row_is_open {
		return .None
	}
	d.tables[d.table_count - 1].row_is_open = false
	return hand(d, {kind = .Row_End})
}

// What a run looks like. 17.7.3
@(private = "file")
look_of :: proc "contextless" (d: ^Document) -> (look: bit_set[Look], is_hidden: bool) {
	paragraph := d.paragraph.style if d.paragraph.style >= 0 else d.style_usual
	set: bit_set[Property]
	for value, property in d.run {
		is_set := value == 1
		if value < 0 {
			is_set = paragraph >= 0 && d.styles[paragraph].properties[property] == 1
			is_set ~= d.run_style >= 0 && d.styles[d.run_style].properties[property] == 1
		}
		set += {property} if is_set else {}
	}
	look = d.run_place
	look += {.Strong} if .Strong in set else {}
	look += {.Emphasis} if .Emphasis in set else {}
	return look, .Hidden in set
}

@(private = "file")
text_hand :: proc "contextless" (d: ^Document, text: string, is_raw := true) -> Error {
	look, is_hidden := look_of(d)
	if is_hidden || !is_visible(d) {
		return .None
	}
	paragraph_begin(d) or_return
	return hand(d, {kind = .Text, text = text, is_raw = is_raw, look = look})
}

@(private = "file")
link_hand :: proc "contextless" (d: ^Document, address: string, is_inside: bool, is_raw := false) -> Error {
	paragraph_begin(d) or_return
	return hand(d, {kind = .Link, text = address, is_inside = is_inside, is_raw = is_raw})
}

// The code of a field, once it is whole. True if it is a link. 17.16.5.25
@(private = "file")
code_take :: proc "contextless" (d: ^Document, code: string) -> (is_link: bool, error: Error) {
	at := 0
	word :: proc "contextless" (code: string, at: ^int) -> string {
		for at^ < len(code) && strings.is_space(code[at^]) {
			at^ += 1
		}
		first := at^
		if first < len(code) && code[first] == '"' {
			at^ += 1
			for at^ < len(code) && code[at^] != '"' {
				at^ += 1
			}
			text := code[first + 1:at^]
			at^ = min(at^ + 1, len(code))
			return text
		}
		for at^ < len(code) && !strings.is_space(code[at^]) {
			at^ += 1
		}
		return code[first:at^]
	}
	if !strings.equal_fold(word(code, &at), "HYPERLINK") {
		return
	}
	address, place := "", ""
	for at < len(code) {
		switch text := word(code, &at); text {
		case "":
		case "\\l":              place = word(code, &at)
		case "\\o", "\\t":       word(code, &at)
		case "\\m", "\\n", "\\h":
		case:                    address = text if address == "" else address
		}
	}
	if address == "" && place == "" {
		return
	}
	return true, link_hand(d, address if address != "" else place, address == "", is_raw = true)
}

@(private = "file")
field_push :: proc "contextless" (d: ^Document, field: Field) {
	if d.field_count == FIELDS_MOST {
		d.fields_deeper += 1
		return
	}
	d.fields[d.field_count] = field
	d.field_count += 1
}

@(private = "file")
field_pop :: proc "contextless" (d: ^Document) -> Error {
	if d.fields_deeper > 0 {
		d.fields_deeper -= 1
		return .None
	}
	if d.field_count == 0 {
		return .None
	}
	d.field_count -= 1
	field := d.fields[d.field_count]
	d.code_count = field.first
	return hand(d, {kind = .Link_End}) if field.is_link else .None
}

// Where the note is or would be. An id has at most 12 digits.
@(private = "file")
note_place :: proc "contextless" (d: ^Document, id: int, is_end: bool) -> (at: int, is_there: bool) {
	note_key :: proc "contextless" (id: int, is_end: bool) -> int {
		return 2 * id + int(is_end)
	}
	key := note_key(id, is_end)
	for end := d.note_count; at < end; {
		if middle := (at + end) / 2; note_key(d.notes[middle].id, d.notes[middle].is_end) < key {
			at = middle + 1
		} else {
			end = middle
		}
	}
	return at, at < d.note_count && d.notes[at].id == id && d.notes[at].is_end == is_end
}

@(private = "file")
note_hand :: proc "contextless" (d: ^Document, id: int, is_end: bool, kind: Piece_Kind) -> Error {
	at, is_there := note_place(d, id, is_end)
	if !is_there {
		if kind == .Note_Text {
			return .None
		}
		if d.note_count == NOTES_MOST {
			d.extras[.Notes] += 1
			return .None
		}
		d.note_totals[int(is_end)] += 1
		copy(d.notes[at + 1:], d.notes[at:d.note_count])
		d.notes[at] = {id, is_end, d.note_totals[int(is_end)]}
		d.note_count += 1
	}
	buffer: [NOTE_BYTES]u8
	return hand(d, {kind = kind, text = string(buffer[:number_write(buffer[:], d.notes[at].number, .Roman_Small if is_end else .Decimal)]), is_raw = true})
}

// A picture that a part of the file has, or one that is somewhere else
@(private = "file")
picture_hand :: proc "contextless" (d: ^Document, id: string) -> Error {
	r, named, ok := relation_of(d, id)
	if !ok || !is_visible(d) {
		return .None
	}
	piece := Piece{kind = .Picture, size = d.picture.size, about = string(d.picture.about[:d.picture.about_count]), is_raw = true}
	path := main_path(d) if d.part_kind == .Body else string(d.note_paths[int(d.part_kind) - 1][:d.note_lengths[int(d.part_kind) - 1]])
	piece.text = relation_entry(d, path, r, named)
	paragraph_begin(d) or_return
	hand(d, piece) or_return
	d.picture = {}
	return .None
}

// Such as width:200pt;height:1in in the style of a VML shape, in 1/96 of an inch. Part 4, 19.1.2.19
@(private = "file")
vml_length :: proc "contextless" (style, name: string) -> int {
	for at := 0; at < len(style); {
		first := at
		for at < len(style) && style[at] != ';' {
			at += 1
		}
		one := formulas.trim(style[first:at])
		at += 1
		if !strings.starts_fold(one, name) || len(one) <= len(name) || one[len(name)] != ':' {
			continue
		}
		value := formulas.trim(one[len(name) + 1:])
		if len(value) < 3 {
			return 0
		}
		number, ok := number_read(value[:len(value) - 2])
		if !ok || number < 0 || number > 1e5 {
			return 0
		}
		switch value[len(value) - 2:] {
		case "pt": number *= 96.0 / 72
		case "in": number *= 96
		case "cm": number *= 96 / 2.54
		case "mm": number *= 96 / 25.4
		case "px":
		case:      return 0
		}
		return int(number)
	}
	return 0
}

// Signs of fonts that have pictures in place of letters: those that lists and forms use. The rest is a box.
@(private = "file")
symbol_of :: proc "contextless" (font: string, code: int) -> string {
	code := code & 0xFF if code >= 0xF000 && code <= 0xF0FF else code
	if strings.starts_fold(font, "Wingdings") {
		switch code {
		case 0x6C, 0x9F:       return "•"
		case 0x6E, 0xA7:       return "■"
		case 0x6F, 0xA8, 0x71: return "□"
		case 0xE0, 0xE8, 0xF0: return "→"
		case 0xDF:             return "←"
		case 0xFB, 0xFD:       return "✗"
		case 0xFC, 0xFE:       return "✓"
		}
		return "□"
	}
	if strings.equal_fold(font, "Symbol") {
		switch code {
		case 0x61: return "α"
		case 0x62: return "β"
		case 0x67: return "γ"
		case 0x64: return "δ"
		case 0x65: return "ε"
		case 0x6C: return "λ"
		case 0x6D: return "μ"
		case 0x70: return "π"
		case 0x73: return "σ"
		case 0x77: return "ω"
		case 0x44: return "Δ"
		case 0x53: return "Σ"
		case 0x57: return "Ω"
		case 0xA3: return "≤"
		case 0xB3: return "≥"
		case 0xB0: return "°"
		case 0xB1: return "±"
		case 0xB4: return "×"
		case 0xB7: return "•"
		case 0xB9: return "≠"
		case 0xBB: return "≈"
		case 0xAC: return "←"
		case 0xAE: return "→"
		case 0xD6: return "√"
		case 0xA5: return "∞"
		}
		return "□"
	}
	return ""
}

@(private = "file")
piece_take :: proc "contextless" (d: ^Document, t: ^xml.Token) -> Error {
	if d.skipped != "" {
		if t.kind != .Text && !t.is_empty && t.name == d.skipped {
			d.skip_depth += 1 if t.kind == .Open else -1
			if d.skip_depth == 0 {
				name := d.skipped
				d.skipped = ""
				if name == "tr" {
					return row_end(d)
				}
			}
		}
		return .None
	}
	switch t.kind {
	case .Text:
		switch d.into {
		case .Nothing:
		case .Text: return text_hand(d, t.text, t.is_raw)
		case .Code: text_put(d.code[:], &d.code_count, t)
		}
		return .None
	case .Close: return element_close(d, t)
	case .Open:
		element_open(d, t) or_return
		if t.is_empty {
			return element_close(d, t)
		}
	}
	return .None
}

@(private = "file")
element_open :: proc "contextless" (d: ^Document, t: ^xml.Token) -> Error {
	p := &d.paragraph
	table := &d.tables[d.table_count - 1] if d.table_count > 0 && d.tables_deeper == 0 else nil
	switch d.properties {
	case .None:
	case .Paragraph: // 17.3.1.26
		switch t.name {
		case "pStyle":     p.style = style_find(d, id_hash(value_of(t)))
		case "ilvl":       p.level = integer_value(t, 0, LEVELS - 1, 0)
		case "numId":      p.number = integer_value(t, 0, NUMBER_IDS, 0)
		case "outlineLvl": p.outline = integer_value(t, 0, 9, 9)
		case "rPr":        d.properties = .Mark if !t.is_empty else .Paragraph
		case "pPrChange":
			d.extras[.Changes] += 1
			skip(d, t)
		case "sectPr": skip(d, t)
		case "spacing", "ind": rooms_take(&p.rooms, t)
		}
		return .None
	case .Mark: // the end of the paragraph. 17.13.5.15
		switch t.name {
		case "del", "moveFrom":
			p.is_joined = true
			d.extras[.Changes] += 1
		case "ins", "moveTo": d.extras[.Changes] += 1
		case "rPrChange":     skip(d, t)
		}
		return .None
	case .Run: // 17.3.2
		if property, ok := property_of(t.name); ok {
			d.run[property] = toggle_of(t)
			return .None
		}
		switch t.name {
		case "rStyle": d.run_style = style_find(d, id_hash(value_of(t)))
		case "vertAlign":
			switch value_of(t) {
			case "superscript": d.run_place = {.Raised}
			case "subscript":   d.run_place = {.Lowered}
			case:               d.run_place = {}
			}
		case "rPrChange":
			d.extras[.Changes] += 1
			skip(d, t)
		}
		return .None
	case .Row: // 17.4.81
		switch t.name {
		case "gridBefore":
			if table != nil {
				table.span = integer_value(t, 0, SPAN_MOST, 0)
			}
		case "del":
			if table != nil {
				table.row_goes = true
			}
			d.extras[.Changes] += 1
		case "ins": d.extras[.Changes] += 1
		case "trPrChange": skip(d, t)
		}
		return .None
	case .Cell:
		switch t.name {
		case "gridSpan":
			if table != nil {
				table.span = integer_value(t, 1, SPAN_MOST, 1)
			}
		case "tcPrChange": skip(d, t)
		}
		return .None
	}
	switch t.name {
	case "p":
		if !p.is_joined {
			paragraph_end(d) or_return
			p^ = {style = -1, number = -1, level = -1, outline = -1, rooms = ROOMS_OPEN}
		}
		p.is_joined = false
	case "pPr": d.properties = .Paragraph
	case "rPr":
		if d.in_run {
			d.properties = .Run
		} else {
			skip(d, t)
		}
	case "r":
		d.in_run, d.run, d.run_style, d.run_place = true, {.Strong = -1, .Emphasis = -1, .Hidden = -1}, -1, {}
	case "t": d.into = .Text
	case "instrText": d.into = .Code
	case "tab":
		if d.in_run {
			return text_hand(d, "\t")
		}
	case "br", "cr":
		if d.in_run && is_visible(d) {
			paragraph_begin(d) or_return
			return hand(d, {kind = .Break})
		}
	case "noBreakHyphen": return text_hand(d, "-")
	case "sym": // 17.3.3.30
		code := 0
		text := attribute_prefixed(t.attributes, "char")
		for i in 0 ..< min(len(text), 5) {
			digit := hex.digit_value(text[i])
			if digit >= 16 {
				return .None
			}
			code = code * 16 + int(digit)
		}
		if sign := symbol_of(attribute_prefixed(t.attributes, "font"), code); sign != "" {
			return text_hand(d, sign)
		}
		if code >= ' ' {
			bytes, count := utf8.encode_rune(rune(code))
			return text_hand(d, string(bytes[:count]))
		}
	case "del", "moveFrom":
		if !t.is_empty { // what a mark has is above
			d.extras[.Changes] += 1
			skip(d, t)
		}
	case "ins", "moveTo": d.extras[.Changes] += 1
	case "sectPr", "sdtPr", "sdtEndPr", "tblPr", "tblPrEx", "rt", "Fallback", "fldData", "sectPrChange", "tblPrChange", "tblGridChange", "tblPrExChange": skip(d, t)

	// Links and fields
	case "hyperlink": // 17.16.22
		if t.is_empty || !is_visible(d) {
			return .None
		}
		address, is_inside := "", false
		if r, _, ok := relation_of(d, attribute_prefixed(t.attributes, "id")); ok {
			address = r.target
		} else {
			address, is_inside = attribute_prefixed(t.attributes, "anchor"), true
		}
		if address != "" {
			d.links += 1
			return link_hand(d, address, is_inside)
		}
	case "fldSimple": // 17.16.19
		if t.is_empty {
			return .None
		}
		code_memory: [ADDRESS_BYTES]u8
		count := 0
		code := xml.Token{text = attribute_prefixed(t.attributes, "instr")}
		text_put(code_memory[:], &count, &code)
		is_link := false
		if is_visible(d) {
			is_link = code_take(d, string(code_memory[:count])) or_return
		}
		field_push(d, {is_result = is_visible(d), is_link = is_link, is_simple = true, first = d.code_count})
	case "fldChar":
		switch attribute_prefixed(t.attributes, "fldCharType") {
		case "begin": field_push(d, {first = d.code_count})
		case "separate":
			if d.fields_deeper > 0 || d.field_count == 0 || d.fields[d.field_count - 1].is_result {
				return .None
			}
			field := &d.fields[d.field_count - 1]
			if d.field_count == 1 || d.fields[d.field_count - 2].is_result {
				field.is_result = true
				field.is_link = code_take(d, string(d.code[field.first:d.code_count])) or_return
			}
		case "end":
			if d.field_count > 0 && !d.fields[d.field_count - 1].is_simple {
				return field_pop(d)
			}
		}
	case "default", "checked": // of a box, 17.16.12 and 17.16.8
		if d.field_count > 0 && d.fields_deeper == 0 {
			if field := &d.fields[d.field_count - 1]; !field.is_set {
				field.is_checked, field.is_set = toggle_of(t) != 0, t.name == "checked"
			}
		}
	case "bookmarkStart": // 17.13.6.2
		if name := attribute_prefixed(t.attributes, "name"); name != "" && name != "_GoBack" {
			return hand(d, {kind = .Place, text = name})
		}

	// Notes
	case "footnoteReference", "endnoteReference":
		if id, ok := integer_of(attribute_prefixed(t.attributes, "id")); ok && d.part_kind == .Body && is_visible(d) {
			paragraph_begin(d) or_return
			return note_hand(d, id, t.name == "endnoteReference", .Note)
		}
	case "footnote", "endnote":
		type := attribute_prefixed(t.attributes, "type")
		id, ok := integer_of(attribute_prefixed(t.attributes, "id"))
		_, found := note_place(d, id, d.part_kind == .Endnotes)
		if !ok || !found || type != "" && type != "normal" { // the line above the notes is one too. 17.18.33
			skip(d, t)
			return .None
		}
		return note_hand(d, id, d.part_kind == .Endnotes, .Note_Text)

	// Tables. 17.4
	case "tbl":
		if d.table_count == TABLES_MOST {
			d.tables_deeper += 1
			return .None
		}
		d.tables[d.table_count] = {}
		d.table_count += 1
	case "gridCol":
		if table != nil {
			table.columns += 1
		}
	case "tr":
		if table != nil {
			row_end(d) or_return
			table.row_goes, table.span = false, 0
			return table_begin(d, table)
		}
	case "trPr": d.properties = .Row
	case "tcPr": d.properties = .Cell
	case "tc":
		if table != nil {
			if !table.row_is_open {
				table_begin(d, table) or_return // a cell can be there without its row
				table.row_is_open = true
				hand(d, {kind = .Row}) or_return
			}
			hand(d, {kind = .Cell, number = table.span}) or_return
			table.span = 1
		}

	// Pictures and what else is drawn
	case "txbxContent": // 20.4.2.38
		if d.box_count == BOXES_MOST {
			d.boxes_deeper += 1
			return .None
		}
		if p.is_open {
			p.is_open = false
			hand(d, {kind = .Paragraph_End}) or_return
			p.is_rest = true
		}
		d.boxes[d.box_count] = p^
		d.box_count += 1
		p^ = {style = -1, number = -1, level = -1, outline = -1, rooms = ROOMS_OPEN}
	case "drawing", "pict": d.picture = {}
	case "object":
		d.picture = {}
		d.extras[.Objects] += 1
	case "extent": // 20.4.2.7
		if d.picture.size == {} {
			for name, i in ([2]string{"cx", "cy"}) {
				value, _ := number_of(t.attributes, name)
				d.picture.size[i] = min(value / 9525, 1 << 16) // EMU in 1/96 of an inch
			}
		}
	case "docPr": // 20.4.2.5
		about, _ := xml.attribute(t.attributes, "descr")
		if d.picture.about_count == 0 {
			text := xml.Token{text = about}
			text_put(d.picture.about[:], &d.picture.about_count, &text)
		}
	case "blip": // 20.1.8.13
		id := attribute_prefixed(t.attributes, "embed")
		return picture_hand(d, id if id != "" else attribute_prefixed(t.attributes, "link"))
	case "shape", "rect":
		style, _ := xml.attribute(t.attributes, "style")
		d.picture.size = {vml_length(style, "width"), vml_length(style, "height")}
	case "imagedata": return picture_hand(d, attribute_prefixed(t.attributes, "id"))
	case "chart", "relIds": // 21.2.2.26 of a chart, and 21.4.2.22 of a diagram
		d.extras[.Charts] += 1
	case "control": d.extras[.Controls] += 1
	case "commentReference": d.extras[.Comments] += 1

	// Equations. 22.1.2
	case "oMath":            d.extras[.Equations] += 1
	case "num":              return text_hand_plain(d, "(")
	case "den":              return text_hand_plain(d, "/(")
	case "sup":              return text_hand_plain(d, "^(")
	case "sub":              return text_hand_plain(d, "_(")
	}
	return .None
}

@(private = "file")
text_hand_plain :: proc "contextless" (d: ^Document, text: string) -> Error {
	d.run, d.run_style, d.run_place = {}, -1, {}
	return text_hand(d, text)
}

@(private = "file")
element_close :: proc "contextless" (d: ^Document, t: ^xml.Token) -> Error {
	p := &d.paragraph
	switch t.name {
	case "pPr": d.properties = .None
	case "rPr": d.properties = .Paragraph if d.properties == .Mark else .None if d.properties == .Run else d.properties
	case "tcPr": d.properties = .None
	case "trPr":
		d.properties = .None
		if d.table_count > 0 && d.tables_deeper == 0 && d.tables[d.table_count - 1].row_goes {
			d.skipped, d.skip_depth = "tr", 1
		}
	case "r": d.in_run = false
	case "t", "instrText": d.into = .Nothing
	case "p":
		d.in_run, d.properties = false, .None
		if !p.is_joined {
			paragraph_begin(d) or_return // an empty one counts too
			return paragraph_end(d)
		}
	case "hyperlink":
		if d.links > 0 && !t.is_empty {
			d.links -= 1
			return hand(d, {kind = .Link_End})
		}
	case "fldSimple":
		if !t.is_empty && d.field_count > 0 && d.fields[d.field_count - 1].is_simple {
			return field_pop(d)
		}
	case "checkBox": // 17.16.7. It is not in the text of the field
		if d.fields_deeper > 0 || d.field_count == 0 || d.field_count > 1 && !d.fields[d.field_count - 2].is_result {
			return .None
		}
		paragraph_begin(d) or_return
		return hand(d, {kind = .Text, text = "■" if d.fields[d.field_count - 1].is_checked else "□", is_raw = true})
	case "tr":  return row_end(d)
	case "tbl":
		p.is_joined = false
		paragraph_end(d) or_return
		return table_end(d)
	case "txbxContent":
		if d.boxes_deeper > 0 {
			d.boxes_deeper -= 1
		} else if d.box_count > 0 {
			p.is_joined = false
			paragraph_end(d) or_return
			d.box_count -= 1
			p^ = d.boxes[d.box_count]
			d.in_run = true
		}
	case "num", "den", "sup", "sub": return text_hand_plain(d, ")")
	}
	return .None
}