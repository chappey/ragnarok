package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:office"

// Texts of office programs, written out so that a test can say in a line what has to come

Word_Test :: struct {
	d:        office.Document,
	memory:   office.Memory,
	out:      strings.Builder,
	context_: runtime.Context,
	most:     int, // pieces that are taken. 0: all
}

word_piece :: proc "contextless" (user_ptr: rawptr, p: ^office.Piece) -> bool {
	w := (^Word_Test)(user_ptr)
	context = w.context_
	b := &w.out
	switch p.kind {
	case .Paragraph:
		for _ in 0 ..< p.level {
			strings.write_byte(b, '#')
		}
		strings.write_string(b, "> " if p.is_quote else "")
		if p.marker != "" {
			fmt.sbprintf(b, "{{%d %s}}", p.left, p.marker)
		}
		if p.number > 0 {
			testing.expect(cast(^testing.T)context.user_ptr, fmt.tprintf("%d.", p.number) == p.marker)
		}
	case .Paragraph_End: strings.write_byte(b, '\n')
	case .Text:
		signs := [office.Look]string{.Strong = "*", .Emphasis = "/", .Raised = "^", .Lowered = "_"}
		for look in p.look {
			strings.write_string(b, signs[look])
		}
		strings.write_string(b, p.text)
		#reverse for sign, look in signs {
			strings.write_string(b, sign if look in p.look else "")
		}
	case .Break:     strings.write_byte(b, '|')
	case .Table:     fmt.sbprintf(b, "<%d", p.number)
	case .Table_End: strings.write_byte(b, '>')
	case .Row:       strings.write_byte(b, '[')
	case .Row_End:   strings.write_byte(b, ']')
	case .Cell:      fmt.sbprintf(b, "%d:", p.number)
	case .Link:      fmt.sbprintf(b, "(%s%s ", "#" if p.is_inside else "", p.text)
	case .Link_End:  strings.write_byte(b, ')')
	case .Place:     fmt.sbprintf(b, "@%s ", p.text)
	case .Note:      fmt.sbprintf(b, "[^%s]", p.text)
	case .Note_Text: fmt.sbprintf(b, "%s: ", p.text)
	case .Picture:   fmt.sbprintf(b, "(picture %s %dx%d %s)", p.text, p.size.x, p.size.y, p.about)
	}
	w.most -= 1
	return w.most != 0
}

// A text with this body, and other parts
word_file :: proc(body: string, more: ..[2]string) -> ^Office_File {
	parts := make([dynamic][2]string, context.temp_allocator)
	append(&parts,
		[2]string{"_rels/.rels", RELATIONS + `<Relationship Id="rId1" Type="` + OFFICE + `officeDocument" Target="word/document.xml"/></Relationships>`},
		[2]string{"word/document.xml" if body != "" else "none", fmt.tprintf(`<w:document xmlns:w="x" xmlns:r="y"><w:body>%s<w:sectPr><w:p><w:r><w:t>not this</w:t></w:r></w:p></w:sectPr></w:body></w:document>`, body)},
		[2]string{"word/_rels/document.xml.rels", RELATIONS +
			`<Relationship Id="rId1" Type="` + OFFICE + `styles" Target="styles.xml"/><Relationship Id="rId2" Type="` + OFFICE + `numbering" Target="numbering.xml"/>` +
			`<Relationship Id="rId3" Type="` + OFFICE + `footnotes" Target="footnotes.xml"/><Relationship Id="rId4" Type="` + OFFICE + `endnotes" Target="/word/endnotes.xml"/>` +
			`<Relationship Id="rId5" Type="` + OFFICE + `hyperlink" TargetMode="External" Target="https://example.com/?a=1&amp;b=2"/>` +
			`<Relationship Id="rId6" Type="` + OFFICE + `image" Target="media/one.png"/><Relationship Id="rId7" Type="` + OFFICE + `image" TargetMode="External" Target="https://example.com/spy.png"/></Relationships>`},
	)
	names := [?]string{"word/styles.xml", "word/numbering.xml", "word/footnotes.xml", "word/endnotes.xml", "word/media/one.png"}
	texts := [?]string{
		`<w:styles><w:docDefaults><w:pPrDefault><w:pPr><w:spacing w:after="0"/></w:pPr></w:pPrDefault></w:docDefaults>` +
			`<w:style w:type="paragraph" w:default="1" w:styleId="N"><w:name w:val="Normal"/></w:style>` +
			`<w:style w:type="paragraph" w:styleId="H1"><w:name w:val="heading 1"/><w:basedOn w:val="N"/><w:pPr><w:numPr><w:numId w:val="9"/></w:numPr></w:pPr><w:rPr><w:b/></w:rPr></w:style>` +
			`<w:style w:type="paragraph" w:styleId="H2"><w:name w:val="heading 2"/><w:basedOn w:val="H1"/><w:pPr><w:numPr><w:ilvl w:val="5"/></w:numPr></w:pPr></w:style>` +
			`<w:style w:type="paragraph" w:styleId="Own"><w:name w:val="My heading"/><w:basedOn w:val="H2"/><w:pPr><w:numPr><w:numId w:val="0"/></w:numPr></w:pPr></w:style>` +
			`<w:style w:type="paragraph" w:styleId="Q"><w:name w:val="Quote"/><w:rPr><w:i/></w:rPr></w:style>` +
			`<w:style w:type="character" w:styleId="S"><w:name w:val="Strong"/><w:rPr><w:b/></w:rPr></w:style>` +
			`<w:style w:type="paragraph" w:styleId="A"><w:name w:val="a"/><w:basedOn w:val="B"/></w:style><w:style w:type="paragraph" w:styleId="B"><w:name w:val="b"/><w:basedOn w:val="A"/></w:style></w:styles>`,
		`<w:numbering><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>` +
			`<w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/></w:lvl><w:lvl w:ilvl="2"><w:start w:val="3"/><w:numFmt w:val="lowerRoman"/><w:lvlText w:val="(%3)"/></w:lvl></w:abstractNum>` +
			`<w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="&#xF0B7;"/></w:lvl></w:abstractNum>` +
			`<w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:start w:val="4"/><w:numFmt w:val="upperRoman"/><w:pStyle w:val="H1"/><w:lvlText w:val="%1"/></w:lvl>` +
			`<w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:pStyle w:val="H2"/><w:isLgl/><w:lvlText w:val="%1.%2"/></w:lvl></w:abstractNum>` +
			`<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>` +
			`<w:num w:numId="3"><w:abstractNumId w:val="0"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="7"/></w:lvlOverride></w:num><w:num w:numId="9"><w:abstractNumId w:val="2"/></w:num></w:numbering>`,
		`<w:footnotes><w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:t>line</w:t></w:r></w:p></w:footnote><w:footnote w:id="1"><w:p><w:r><w:t>first in the file</w:t></w:r></w:p></w:footnote>` +
			`<w:footnote w:id="2"><w:p><w:r><w:footnoteRef/></w:r><w:r><w:t>named first</w:t></w:r></w:p></w:footnote><w:footnote w:id="3"><w:p><w:r><w:t>by nobody</w:t></w:r></w:p></w:footnote></w:footnotes>`,
		`<w:endnotes><w:endnote w:id="1"><w:p><w:r><w:t>at the end</w:t></w:r></w:p></w:endnote></w:endnotes>`,
		"\x89PNG\r\n\x1a\n\r\n",
	}
	for name, i in names {
		found := false
		for m in more {
			found |= m[0] == name
		}
		if !found {
			append(&parts, [2]string{name, texts[i]})
		}
	}
	append(&parts, ..more)
	for m in more {
		if m[0] == parts[2][0] { // the first of two of the same name counts
			parts[2] = m
		}
	}
	return office_file(..parts[:])
}

word_make :: proc() -> ^Word_Test {
	s := sheet_make()
	w := new(Word_Test)
	w.memory = office.Memory(s.memory)
	sheet_free(s)
	return w
}

word_free :: proc(w: ^Word_Test) {
	strings.builder_destroy(&w.out)
	free(w)
}

// `room`: as if so much could be unpacked at most, to be soon at the end of it
word_read :: proc(t: ^testing.T, w: ^Word_Test, f: ^Office_File, room := 0) -> (text: string, error: office.Error) {
	context.user_ptr = t
	strings.builder_reset(&w.out)
	w.context_ = context
	error = office.document_open(&w.d, u64(len(f.bytes)), office_read, f, w.memory, office_watch)
	if room > 0 {
		testing.expect(t, w.d.left <= office.UNPACKED_MOST && w.d.left > office.UNPACKED_MOST - 64 << 10)
		w.d.left = room
	}
	if error == .None {
		error = office.document_read(&w.d, w, word_piece)
	}
	office.document_close(&w.d)
	return strings.to_string(w.out), error
}

word_expect :: proc(t: ^testing.T, w: ^Word_Test, body, wanted: string, loc := #caller_location) {
	text, error := word_read(t, w, word_file(body))
	testing.expect_value(t, error, office.Error.None, loc = loc)
	testing.expectf(t, text == wanted, "\n%s\nis not\n%s", text, wanted, loc = loc)
}

P :: `<w:p><w:r><w:t>`
END :: `</w:t></w:r></w:p>`

@(test)
docx_has_looks_from_styles :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	word_expect(t, w, `<w:p><w:r><w:t xml:space="preserve">a &amp; </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>b</w:t></w:r><w:r><w:rPr><w:i w:val="1"/><w:b w:val="false"/></w:rPr><w:t>c</w:t><w:br/><w:t>d</w:t><w:tab/></w:r></w:p><w:p/>`,
		"a &amp; *b*/c/|/d//\t/\n\n")
	// Strong text is plain within a strong paragraph, but what the run itself says counts first. 17.7.3
	word_expect(t, w, `<w:p><w:pPr><w:pStyle w:val="H1"/></w:pPr><w:r><w:t>a</w:t></w:r><w:r><w:rPr><w:rStyle w:val="S"/></w:rPr><w:t>b</w:t></w:r><w:r><w:rPr><w:rStyle w:val="S"/><w:b/></w:rPr><w:t>c</w:t></w:r></w:p>`,
		"#{1 IV}*a*b*c*\n")
	word_expect(t, w, `<w:p><w:pPr><w:pStyle w:val="Q"/><w:rPr><w:b/></w:rPr></w:pPr><w:r><w:t>a</w:t></w:r></w:p><w:p><w:pPr><w:pStyle w:val="A"/></w:pPr><w:r><w:t>round</w:t></w:r></w:p>`, "> /a/\nround\n")
	word_expect(t, w, `<w:p><w:r><w:t>m</w:t></w:r><w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>2</w:t></w:r><w:r><w:rPr><w:vanish/></w:rPr><w:t>hidden</w:t></w:r><w:r><w:sym w:font="Wingdings" w:char="F0E0"/><w:sym w:font="Arial" w:char="00E9"/><w:sym w:char="zz"/></w:r></w:p>`,
		"m^2^→é\n")
	free_all(context.temp_allocator)
}

@(test)
docx_counts_its_lists :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	item :: proc(id, level: int, text: string) -> string {
		return fmt.tprintf(`<w:p><w:pPr><w:numPr><w:ilvl w:val="%d"/><w:numId w:val="%d"/></w:numPr></w:pPr><w:r><w:t>%s</w:t></w:r></w:p>`, level, id, text)
	}
	head :: proc(style, text: string) -> string {
		return fmt.tprintf(`<w:p><w:pPr><w:pStyle w:val="%s"/></w:pPr><w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t>%s</w:t></w:r></w:p>`, style, text)
	}
	body := strings.concatenate({
		item(1, 0, "a"), item(1, 1, "b"), item(1, 1, "c"), item(1, 2, "d"), item(1, 0, "e"), item(1, 1, "f"), P + "between" + END, item(1, 0, "g"),
		item(3, 0, "h"), item(3, 0, "i"), item(1, 0, "j"), item(2, 0, "k"), item(77, 0, "l"), item(0, 0, "m"),
	}, context.temp_allocator)
	word_expect(t, w, body, "{1 1.}a\n{2 a)}b\n{2 b)}c\n{3 (iii)}d\n{1 2.}e\n{2 a)}f\nbetween\n{1 3.}g\n{1 7.}h\n{1 8.}i\n{1 9.}j\n{1 •}k\nl\nm\n")
	body = strings.concatenate({head("H1", "a"), head("H2", "b"), head("H2", "c"), head("Own", "d"), head("H1", "e"), head("H2", "f")}, context.temp_allocator)
	word_expect(t, w, body, "#{1 IV}a\n##{2 4.1}b\n##{2 4.2}c\n##d\n#{1 V}e\n##{2 5.1}f\n")
	free_all(context.temp_allocator)
}

@(test)
docx_takes_all_changes :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	word_expect(t, w, `<w:p><w:r><w:t>a</w:t></w:r><w:ins w:id="1"><w:r><w:t>b</w:t></w:r></w:ins><w:del w:id="2"><w:r><w:delText>c</w:delText><w:t>c</w:t></w:r></w:del><w:moveFrom><w:r><w:t>d</w:t></w:r></w:moveFrom><w:moveTo><w:r><w:t>e</w:t></w:r></w:moveTo></w:p>`, "abe\n")
	testing.expect_value(t, w.d.extras[.Changes], 4)
	// The end of the first paragraph was taken away, so the second goes on in it
	word_expect(t, w, `<w:p><w:pPr><w:rPr><w:del w:id="1"/></w:rPr></w:pPr><w:r><w:t>one </w:t></w:r></w:p><w:p><w:pPr><w:pStyle w:val="Q"/></w:pPr><w:r><w:t>two</w:t></w:r></w:p>` + P + "three" + END, "one /two/\nthree\n")
	// What it looked like before is not what it looks like
	word_expect(t, w, `<w:p><w:pPr><w:pPrChange><w:pPr><w:pStyle w:val="H1"/></w:pPr></w:pPrChange></w:pPr><w:r><w:rPr><w:i/><w:rPrChange><w:rPr><w:b/></w:rPr></w:rPrChange></w:rPr><w:t>a</w:t></w:r></w:p>`, "/a/\n")
	testing.expect_value(t, w.d.extras[.Changes], 2)
	word_expect(t, w, `<w:tbl><w:tblGrid><w:gridCol/><w:gridCol/></w:tblGrid><w:tr><w:tc>` + P + `a` + END + `</w:tc></w:tr><w:tr><w:trPr><w:del/></w:trPr><w:tc>` + P + `gone` + END + `</w:tc></w:tr><w:tr><w:tc>` + P + `b` + END + `</w:tc></w:tr></w:tbl>`,
		"<2[0:a\n][0:b\n]>")
	free_all(context.temp_allocator)
}

@(test)
docx_has_tables :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	cell :: `<w:tc>` + P
	word_expect(t, w, P + `before` + END + `<w:tbl><w:tblPr><w:tblStyle w:val="x"/></w:tblPr><w:tblGrid><w:gridCol w:w="1"/><w:gridCol w:w="1"/><w:gridCol w:w="1"/></w:tblGrid>` +
		`<w:tr><w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr>` + P + `a` + END + `</w:tc>` + cell + `b` + END + `</w:tc></w:tr>` +
		`<w:tr><w:trPr><w:gridBefore w:val="1"/></w:trPr>` + cell + `c` + END + P + `d` + END + `</w:tc>` +
		`<w:tc><w:tbl><w:tblGrid><w:gridCol/></w:tblGrid><w:tr>` + cell + `in` + END + `</w:tc></w:tr></w:tbl><w:p/></w:tc></w:tr></w:tbl>` + P + `after` + END,
		"before\n<3[0:a\n2:b\n][1:c\nd\n1:<1[0:in\n]>\n]>after\n")
	free_all(context.temp_allocator)
}

@(test)
docx_has_links_and_notes :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	word_expect(t, w, `<w:p><w:hyperlink r:id="rId5"><w:r><w:t>there</w:t></w:r></w:hyperlink><w:hyperlink w:anchor="x"><w:r><w:t>here</w:t></w:r></w:hyperlink><w:hyperlink r:id="rId99"><w:r><w:t>nowhere</w:t></w:r></w:hyperlink><w:bookmarkStart w:id="0" w:name="x"/></w:p>`,
		"(https://example.com/?a=1&amp;b=2 there)(#x here)nowhere@x \n")
	field :: `<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> `
	then :: `</w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>`
	done :: `</w:t></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r>`
	word_expect(t, w, `<w:p>` + field + `HYPERLINK "https://example.com/a b" \o "a tip"` + then + `one` + done + field + `HYPERLINK \l "x"` + then + `two` + done + field + `PAGE` + then + `3` + done +
		field + `IF ` + field + `PAGE` + then + `not this` + done + `<w:r><w:instrText> = 1</w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>four` + done +
		`<w:fldSimple w:instr=" HYPERLINK &quot;b&quot; "><w:r><w:t>five</w:t></w:r></w:fldSimple></w:p>`,
		"(https://example.com/a b one)(#x two)3four(b five)\n")
	// Numbered by where the text names them, and nothing that it does not name
	word_expect(t, w, `<w:p><w:r><w:t>a</w:t><w:footnoteReference w:id="2"/></w:r><w:r><w:t>b</w:t><w:endnoteReference w:id="1"/><w:footnoteReference w:id="1"/></w:r></w:p>`,
		"a[^1]b[^i][^2]\n2: first in the file\n1: named first\ni: at the end\n")
	free_all(context.temp_allocator)
}

@(test)
docx_says_that_notes_are_missing :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	body := strings.builder_make(context.temp_allocator)
	strings.write_string(&body, "<w:p><w:r>")
	for i in 1 ..= office.NOTES_MOST + 3 {
		fmt.sbprintf(&body, `<w:footnoteReference w:id="%d"/>`, i)
	}
	strings.write_string(&body, `<w:footnoteReference w:id="1"/></w:r></w:p>`) // that one has a place
	text, error := word_read(t, w, word_file(strings.to_string(body)))
	testing.expect_value(t, error, office.Error.None)
	testing.expect(t, strings.contains(text, "[^4095][^4096][^1]\n"))
	testing.expect_value(t, w.d.extras[.Notes], 3)
}
@(test)
docx_has_pictures_and_boxes :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	picture :: `<w:r><w:drawing><wp:inline><wp:extent cx="952500" cy="190500"/><wp:docPr id="1" descr="a &quot;raven&quot;"/><a:graphic><a:blip r:embed="`
	word_expect(t, w, `<w:p>` + picture + `rId6"/></a:graphic></wp:inline></w:drawing></w:r>` + picture + `rId7"/></a:graphic></wp:inline></w:drawing></w:r>` + picture + `rId8"/></a:graphic></wp:inline></w:drawing></w:r></w:p>`,
		"(picture word/media/one.png 100x20 a \"raven\")(picture  100x20 a \"raven\")\n")
	word_expect(t, w, `<w:p><w:r><w:pict><v:shape style="position:absolute;width:75pt;height:1in"><v:imagedata r:id="rId6"/></v:shape></w:pict></w:r></w:p>`, "(picture word/media/one.png 100x96 )\n")
	// The text of a box stands in front of what follows it, and not twice
	word_expect(t, w, `<w:p><w:r><w:t>a</w:t></w:r><w:r><mc:AlternateContent><mc:Choice><w:drawing><w:txbxContent>` + P + `box` + END + `</w:txbxContent></w:drawing></mc:Choice><mc:Fallback><w:txbxContent>` + P + `box` + END + `</w:txbxContent></mc:Fallback></mc:AlternateContent></w:r><w:r><w:t>b</w:t></w:r></w:p>`,
		"a\nbox\nb\n")
	word_expect(t, w, `<w:sdt><w:sdtPr><w:alias w:val="x"/><w:rPr><w:b/></w:rPr></w:sdtPr><w:sdtContent>` + P + `in` + END + `</w:sdtContent></w:sdt>`, "in\n")
	word_expect(t, w, `<w:p><w:r><w:fldChar w:fldCharType="begin"><w:ffData><w:checkBox><w:default w:val="1"/><w:checked w:val="0"/></w:checkBox></w:ffData></w:fldChar></w:r><w:r><w:instrText>FORMCHECKBOX</w:instrText></w:r><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>`, "□\n")
	word_expect(t, w, `<w:p><m:oMath><m:f><m:num><m:r><m:t>1</m:t></m:r></m:num><m:den><m:r><m:t>x</m:t></m:r></m:den></m:f><m:sSup><m:e><m:r><m:t>y</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup></m:oMath></w:p>`, "(1)/(x)y^(2)\n")
	testing.expect_value(t, w.d.extras[.Equations], 1)
	free_all(context.temp_allocator)
}

@(test)
docx_from_elsewhere_is_refused_with_a_reason :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	refused :: proc(t: ^testing.T, w: ^Word_Test, f: ^Office_File, wanted: office.Error, loc := #caller_location) {
		_, error := word_read(t, w, f)
		testing.expect_value(t, error, wanted, loc = loc)
		testing.expect(t, office.error_text(&w.d, error) != "", loc = loc)
	}
	refused(t, w, workbook_file("", ""), .Not_Document)
	refused(t, w, office_file({"a.txt", "hello"}), .Not_Office)
	refused(t, w, word_file("", {"word/document.xml", ""}), .Damaged)
	refused(t, w, word_file("", {"word/document.xml", "plain text"}), .Damaged)
	// 5 MiB of nothing, where 3 MiB have room. What came before it stays
	bomb := word_file(strings.concatenate({P + "start" + END, office_nothing(5 << 20)}, context.temp_allocator))
	_, error := word_read(t, w, bomb, 3 * office.WINDOW_BYTES)
	testing.expect_value(t, error, office.Error.Too_Long)
	testing.expect(t, strings.has_prefix(strings.to_string(w.out), "start\n"))
	// Deep, and never closed. All that was opened is closed
	deep := strings.repeat(`<w:tbl><w:tblGrid><w:gridCol/></w:tblGrid><w:tr><w:tc><w:p><w:r><w:txbxContent><w:fldSimple w:instr="HYPERLINK a">`, 200, context.temp_allocator)
	text: string
	text, error = word_read(t, w, word_file(deep))
	testing.expect_value(t, error, office.Error.None)
	testing.expect_value(t, strings.count(text, "<"), strings.count(text, ">"))
	testing.expect_value(t, strings.count(text, "["), strings.count(text, "]"))
	free_all(context.temp_allocator)
}

// The numbers of notes and lists come whole, however long they are.
@(test)
docx_writes_long_numbers :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	NOTES :: 3888
	body, notes := strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
	strings.write_string(&body, `<w:p><w:r>`)
	strings.write_string(&notes, `<w:endnotes>`)
	for i in 1 ..= NOTES { // named from the last to the first
		fmt.sbprintf(&body, `<w:endnoteReference w:id="%d"/>`, NOTES + 1 - i)
		fmt.sbprintf(&notes, `<w:endnote w:id="%d">%s%d%s</w:endnote>`, i, P, i, END)
	}
	strings.write_string(&body, `</w:r></w:p>`)
	strings.write_string(&notes, `</w:endnotes>`)
	text, error := word_read(t, w, word_file(strings.to_string(body), {"word/endnotes.xml", strings.to_string(notes)}))
	testing.expect_value(t, error, office.Error.None)
	for wanted in ([?]string{"[^i][^ii]", "[^lxxxviii][^lxxxix]", "[^mmmdccclxxxviii]\n", "\nlxxxviii: 3801\n", "\nmmmdccclxxxviii: 1\n", "\ni: 3888\n"}) {
		testing.expect(t, strings.contains(text, wanted), wanted)
	}
	testing.expect(t, len("mmmdccclxxxviii") < office.NOTE_BYTES)

	// A label with all levels, each a long number, and one that is too long, which is left out
	lists := strings.builder_make(context.temp_allocator)
	long := strings.repeat("x", 63, context.temp_allocator)
	for label, i in ([2]string{"%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1/%1", fmt.tprintf("%s%%1", long)}) {
		fmt.sbprintf(&lists, `<w:abstractNum w:abstractNumId="%d"><w:lvl w:ilvl="0"><w:start w:val="3888"/><w:numFmt w:val="upperRoman"/><w:lvlText w:val="%s"/></w:lvl></w:abstractNum>`, i, label)
	}
	numbering := fmt.tprintf(`<w:numbering>%s<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/><w:abstractNumId w:val="0"/></w:num></w:numbering>`, strings.to_string(lists))
	item :: `<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="`
	text, error = word_read(t, w, word_file(item + `1"/></w:numPr></w:pPr></w:p>` + item + `2"/></w:numPr></w:pPr></w:p>`, {"word/numbering.xml", numbering}))
	testing.expect_value(t, error, office.Error.None)
	number := strings.repeat("MMMDCCCLXXXVIII/", 21, context.temp_allocator)
	testing.expect_value(t, text, fmt.tprintf("{{1 %s}}\n\n", number[:len(number) - 1]))
	free_all(context.temp_allocator)
}

// A cell without a row opens the table all the same, so that nobody takes it for one of the table around it.
@(test)
docx_opens_tables_for_lone_cells :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	word_expect(t, w, `<w:tbl><w:tblGrid><w:gridCol/><w:gridCol/></w:tblGrid><w:tr><w:tc>` + P + `a` + END + `</w:tc><w:tc><w:tbl><w:tblGrid><w:gridCol/></w:tblGrid><w:tc>` + P + `in` + END + `</w:tc></w:tbl></w:tc></w:tr></w:tbl>`,
		"<2[0:a\n1:<1[0:in\n]>]>")
	free_all(context.temp_allocator)
}

// Each of any number of elements finds its relation, and the reader can be stopped where nothing is handed out.
@(test)
docx_has_many_relations :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	COUNT :: 12000
	relations, body := strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
	strings.write_string(&relations, `<Relationships><Relationship Id="none"/>`)
	strings.write_string(&body, `<w:p>`)
	for i in 0 ..< COUNT {
		at := i * 7919 % COUNT // out of order
		fmt.sbprintf(&relations, `<Relationship Id="r%d" Type="a/hyperlink" Target="t%d"/>`, at, at)
		fmt.sbprintf(&body, `<w:hyperlink r:id="r%d"/><w:hyperlink r:id="r%d"></w:hyperlink>`, i, i)
	}
	strings.write_string(&relations, `<Relationship Id="r5" Type="a/hyperlink" Target="second"/></Relationships>`)
	strings.write_string(&body, `<w:hyperlink r:id="none"></w:hyperlink><w:hyperlink r:id="r"></w:hyperlink></w:p>`)
	wanted := strings.builder_make(context.temp_allocator)
	for i in 0 ..< COUNT {
		fmt.sbprintf(&wanted, "(t%d )", i)
	}
	strings.write_byte(&wanted, '\n')
	text, error := word_read(t, w, word_file(strings.to_string(body), {"word/_rels/document.xml.rels", strings.to_string(relations)}))
	testing.expect_value(t, error, office.Error.None)
	testing.expect(t, text == strings.to_string(wanted))

	// Links to nowhere show nothing
	nowhere := strings.concatenate({P + "start" + END, strings.repeat(`<w:hyperlink r:id="x"></w:hyperlink>`, 200000, context.temp_allocator)}, context.temp_allocator)
	f := word_file(nowhere, {"word/_rels/document.xml.rels", strings.to_string(relations)})
	text, error = word_read(t, w, f)
	testing.expect_value(t, text, "start\n")
	testing.expect(t, f.watched > 50)
	f.watched, f.most = 0, 3
	_, error = word_read(t, w, f)
	testing.expect_value(t, error, office.Error.Stopped)
	testing.expect_value(t, f.watched, 3)
	// While it is opened too
	f = word_file(P + "a" + END, {"word/styles.xml", strings.repeat(`<w:style/>`, 100000, context.temp_allocator)})
	f.most = 2
	_, error = word_read(t, w, f)
	testing.expect_value(t, error, office.Error.Stopped)
	free_all(context.temp_allocator)
}

@(test)
docx_survives_damage :: proc(t: ^testing.T) {
	w := word_make()
	defer word_free(w)
	body := `<w:p><w:pPr><w:pStyle w:val="H2"/><w:numPr><w:ilvl w:val="1"/><w:numId w:val="3"/></w:numPr></w:pPr><w:r><w:rPr><w:b/><w:vertAlign w:val="subscript"/></w:rPr><w:t>a&#x41;</w:t><w:footnoteReference w:id="2"/></w:r><w:hyperlink r:id="rId5"><w:r><w:t>b</w:t></w:r></w:hyperlink></w:p>` +
		`<w:tbl><w:tblGrid><w:gridCol/><w:gridCol/></w:tblGrid><w:tr><w:trPr><w:gridBefore w:val="1"/></w:trPr><w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr><w:p><w:r><w:fldChar w:fldCharType="begin"/><w:instrText>HYPERLINK "x" \l "y"</w:instrText><w:fldChar w:fldCharType="separate"/><w:t>c</w:t><w:fldChar w:fldCharType="end"/></w:r></w:p></w:tc></w:tr></w:tbl>` +
		`<w:p><w:r><w:pict><v:shape style="width:3pt;height:4in"><v:imagedata r:id="rId6"/><w:txbxContent><w:p><w:del w:id="3"><w:r><w:t>d</w:t></w:r></w:del></w:p></w:txbxContent></v:shape></w:pict><w:sym w:font="Symbol" w:char="F0B7"/></w:r></w:p>`
	styles := `<w:styles><w:style w:type="paragraph" w:default="1" w:styleId="N"><w:name w:val="Normal"/><w:pPr><w:spacing w:before="99"/></w:pPr></w:style><w:style w:type="paragraph" w:styleId="H2"><w:name w:val="heading 2"/><w:basedOn w:val="N"/><w:pPr><w:outlineLvl w:val="1"/><w:numPr><w:ilvl w:val="1"/><w:numId w:val="1"/></w:numPr></w:pPr></w:style></w:styles>`
	lists := `<w:numbering><w:abstractNum w:abstractNumId="4"><w:numStyleLink w:val="H2"/><w:lvl w:ilvl="1"><w:start w:val="9"/><w:numFmt w:val="lowerRoman"/><w:lvlRestart w:val="1"/><w:lvlText w:val="%1.%2"/></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="4"/></w:num><w:num w:numId="3"><w:abstractNumId w:val="4"/><w:lvlOverride w:ilvl="1"><w:startOverride w:val="5"/><w:lvl w:ilvl="1"><w:numFmt w:val="upperLetter"/><w:lvlText w:val="%2"/></w:lvl></w:lvlOverride></w:num></w:numbering>`
	dice: Dice
	parts := [3]string{body, styles, lists}
	for round in 0 ..< 3000 {
		kept: [3]string
		for part, i in parts {
			bad := make([]u8, len(part), context.temp_allocator)
			copy(bad, part)
			for _ in 0 ..< (1 + round % 4 if i == round % 3 else 0) {
				if at := roll(&dice, len(bad)); round % 2 == 0 {
					bad[at] = u8(roll(&dice, 256))
				} else { // a piece of it moves
					from := roll(&dice, len(bad))
					copy(bad[at:], bad[from:min(from + roll(&dice, 60), len(bad))])
				}
			}
			kept[i] = string(bad)
		}
		f := word_file(kept[0], {"word/styles.xml", kept[1]}, {"word/numbering.xml", kept[2]})
		if round % 10 == 0 { // the archive itself
			f.bytes[roll(&dice, len(f.bytes))] = u8(roll(&dice, 256))
		}
		w.most = 1 + roll(&dice, 40) if round % 7 == 0 else 0
		word_read(t, w, f)
		free_all(context.temp_allocator)
	}
}