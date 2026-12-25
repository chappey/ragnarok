package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:calc"
import "lib:office"
import "lib:sheet"
import "lib:zip"

// Files of office programs, made here as those programs write them. Nobody in them is real.

Office_File :: struct {
	bytes:   [dynamic]u8,
	watched: int, // calls of office_watch, of which the last one that is allowed says no
	most:    int,
}

// An archive with these parts, each a path and a text
office_file :: proc(parts: ..[2]string) -> ^Office_File {
	f := new(Office_File, context.temp_allocator)
	f.bytes = make([dynamic]u8, context.temp_allocator)
	w := new(zip.Writer, context.temp_allocator)
	most := 1 << 16
	for p in parts {
		most = max(most, len(p[1]) + 1024)
	}
	list, room := make([]u8, 1 << 16, context.temp_allocator), make([]u8, most, context.temp_allocator)
	Sink :: struct {
		file:    ^Office_File,
		context_: runtime.Context,
	}
	sink := Sink{f, context}
	zip.write_begin(w, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		s := (^Sink)(user_ptr)
		context = s.context_
		append(&s.file.bytes, ..bytes)
		return true
	}, &sink, list)
	for p in parts {
		zip.write_whole(w, p[0], 0, transmute([]u8)p[1], room)
	}
	zip.write_end(w)
	return f
}

office_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool {
	f := (^Office_File)(user_ptr)
	return offset <= u64(len(f.bytes)) && copy(into, f.bytes[offset:]) == len(into)
}

office_watch :: proc "contextless" (user_ptr: rawptr) -> bool {
	f := (^Office_File)(user_ptr)
	f.watched += 1
	return f.watched != f.most
}

RELATIONS :: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">`
OFFICE :: `http://schemas.openxmlformats.org/officeDocument/2006/relationships/`

// A workbook with one sheet, called "Costs", of these rows and what is around them
workbook_file :: proc(head, rows: string, more: ..[2]string) -> ^Office_File {
	parts := make([dynamic][2]string, context.temp_allocator)
	append(&parts,
		[2]string{"[Content_Types].xml", `<Types/>`},
		[2]string{"_rels/.rels", RELATIONS + `<Relationship Id="rId1" Type="` + OFFICE + `officeDocument" Target="xl/workbook.xml"/></Relationships>`},
		[2]string{"xl/worksheets/sheet1.xml" if head != "" || rows != "" || len(more) == 0 else "none", fmt.tprintf(`<worksheet xmlns="x">%s<sheetData>%s</sheetData><pageMargins left="0.7"/></worksheet>`, head, rows)},
	)
	given: [3]bool
	names := [3]string{"xl/workbook.xml", "xl/_rels/workbook.xml.rels", "xl/styles.xml"}
	for m in more {
		append(&parts, m)
		for name, i in names {
			given[i] |= m[0] == name
		}
	}
	defaults := [3]string{
		`<workbook xmlns:r="x"><sheets><sheet name="Costs" sheetId="1" r:id="rId1"/></sheets></workbook>`,
		RELATIONS + `<Relationship Id="rId1" Type="` + OFFICE + `worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="` + OFFICE +
			`styles" Target="/xl/styles.xml"/><Relationship Id="rId3" Type="` + OFFICE + `sharedStrings" Target="sharedStrings.xml"/></Relationships>`,
		`<styleSheet><numFmts count="3"><numFmt numFmtId="164" formatCode="&quot;$&quot;#,##0.00"/><numFmt numFmtId="165" formatCode="[$-409]d\ mmm\ yyyy;@"/>` +
			`<numFmt numFmtId="166" formatCode="00000"/></numFmts><cellStyleXfs><xf numFmtId="9"/></cellStyleXfs>` +
			`<cellXfs count="8"><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="14"/><xf numFmtId="165"/><xf numFmtId="9"/><xf numFmtId="20"/><xf numFmtId="22"/><xf numFmtId="166"/><xf numFmtId="49"/></cellXfs></styleSheet>`,
	}
	for text, i in defaults {
		if !given[i] {
			append(&parts, [2]string{names[i], text})
		}
	}
	has_strings := false
	for p in parts {
		has_strings |= p[0] == "xl/sharedStrings.xml"
	}
	if !has_strings {
		append(&parts, [2]string{"xl/sharedStrings.xml", `<sst/>`})
	}
	return office_file(..parts[:])
}

import_make :: proc(t: ^testing.T, f: ^Office_File, s: ^Sheet_Test, wanted := office.Error.None, loc := #caller_location) -> ^sheet.Import {
	m := new(sheet.Import)
	error := sheet.import_open(m, u64(len(f.bytes)), office_read, f, s.memory)
	if error == .None {
		error, _, _ = sheet.import_read(m, 0, s)
	}
	testing.expectf(t, error == wanted, "%v, not %v", error, wanted, loc = loc)
	return m
}

// Tags that say nothing, about so many bytes of them
office_nothing :: proc(bytes: int) -> string {
	tag := fmt.tprintf("<b %s/>", strings.repeat(" ", 1020, context.temp_allocator))
	return strings.repeat(tag, bytes >> 10, context.temp_allocator)
}

import_free :: proc(m: ^sheet.Import) {
	sheet.import_close(m)
	free(m)
}

@(test)
xlsx_has_values_as_they_are :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	f := workbook_file(
		`<sheetViews><sheetView><pane xSplit="1" ySplit="1" topLeftCell="B2" state="frozen"/></sheetView></sheetViews><cols><col min="1" max="1" width="24.7109375" customWidth="1"/><col min="3" max="4" width="6.2"/></cols>`,
		`<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c t="inlineStr"><is><r><rPr><b/></rPr><t>in</t></r><r><t xml:space="preserve"> line</t></r><rPh sb="0" eb="1"><t>not this</t></rPh></is></c></row>
		<row r="2"><c r="A2" s="1"><v>1234.5</v></c><c r="B2" s="2"><v>46380</v></c><c r="C2" s="3"><v>46380</v></c><c r="D2" s="5"><v>0.60416666666666663</v></c><c r="E2" s="6"><v>46380.604166666664</v></c></row>
		<row><c><v>0.30000000000000004</v></c><c s="4"><v>0.125</v></c><c t="b"><v>1</v></c><c t="e"><v>#N/A</v></c><c t="d"><v>1976-11-22T08:30:00.000</v></c></row>
		<row r="10" hidden="1"><c r="B10" t="s"><v>2</v></c><c r="C10" t="s"><v>3</v></c><c r="D10" s="7"><v>420</v></c><c r="E10" t="str"><v>plain</v></c><c r="F10" s="3"/><c r="G10"><v>1E+20</v></c></row>`,
		{"xl/sharedStrings.xml", "<sst count=\"4\"><si><t>Rent &amp; more</t></si><si><t xml:space=\"preserve\">two\r\nlines_x000D__x005F_x</t></si><si><t>=1+1</t></si><si><t>007.50</t></si></sst>"},
	)
	m := import_make(t, f, s)
	defer import_free(m)
	cells_expect(t, s, {"A1", "Rent & more"}, {"B1", "two\nlines_x"}, {"C1", "in line"}, {"A2", "$1,234.50"}, {"B2", "2026-12-24"}, {"C2", "24 Dec 2026"}, {"D2", "14:30"},
		{"E2", "2026-12-24 14:30"}, {"A3", "0.3"}, {"B3", "13%"}, {"C3", "TRUE"}, {"D3", "#N/A"}, {"E3", "1976-11-22 08:30"}, {"B10", "=1+1"}, {"C10", "007.50"}, {"D10", "420"}, {"E10", "plain"}, {"G10", "1e20"})
	sources_expect(t, s, {"B2", "2026-12-24"}, {"B10", "'=1+1"}, {"D3", "=#N/A"}, {"A3", "0.3"}, {"D2", "14:30"})
	testing.expect_value(t, s.widths[0], 24) // characters, and 5 pixels of margin
	testing.expect_value(t, s.widths[3], 6)
	testing.expect_value(t, s.frozen, calc.Cell{1, 1})
	testing.expect_value(t, m.extras[.Hidden_Rows], 1)
	testing.expect_value(t, m.losses, sheet.Losses{looks = 1})
	testing.expect(t, !sheet.is_modified(s))
	// The same without a sheet of ours, for whoever only looks
	Shown :: struct {
		m:     ^sheet.Import,
		text:  [512]u8,
		count: int,
	}
	shown := Shown{m = m}
	office.workbook_read(m, 0, &shown, proc "contextless" (user_ptr: rawptr, c: ^office.Cell) -> bool {
		s := (^Shown)(user_ptr)
		buffer: [sheet.SHOW_BYTES]u8
		s.count += copy(s.text[s.count:], sheet.import_show(s.m, c, true, &buffer))
		s.count += copy(s.text[s.count:], "|")
		return true
	})
	testing.expect_value(t, string(shown.text[:shown.count]), "Rent & more|two\nlines_x|in line|$1,234.50|2026-12-24|24 Dec 2026|14:30|2026-12-24 14:30|0.3|13%|TRUE|#N/A|1976-11-22T08:30:00.000|=1+1|007.50|420|plain|1e20|")
}

@(test)
xlsx_formulas_are_the_same_here :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	f := workbook_file("", `
		<row r="1"><c r="A1"><v>2</v></c><c r="B1"><f>A1*2</f><v>4</v></c><c r="C1"><f t="shared" ref="C1:C3" si="0">SUM($A$1:A1)*Rate</f><v>1</v></c></row>
		<row r="2"><c r="A2"><v>3</v></c><c r="B2"><f>Costs!A2+'Costs'!$A$1</f><v>5</v></c><c r="C2"><f t="shared" si="0"/><v>2.5</v></c></row>
		<row r="3"><c r="A3"><v>5</v></c><c r="B3"><f>SUM(A1:A1048576)</f><v>10</v></c><c r="C3"><f t="shared" si="0"></f><v>5</v></c></row>
		<row r="4"><c r="B4"><f>SUM(1:1)</f><v>7</v></c><c r="C4" t="str"><f>CONCATENATE("a ""b"" ",A1,"^-2^2")</f><v>a "b" 2^-2^2</v></c><c r="D4"><f>_xlfn.STDEV.S(All)</f><v>1.5275252316519468</v></c></row>
		<row r="5"><c r="B5"><f>XLOOKUP(A1,A:A,B:B)</f><v>4</v></c><c r="C5"><f>-A1^2</f><v>4</v></c><c r="D5"><f>A1^2^2</f><v>16</v></c><c r="E5"><f>Other!B2</f><v>8</v></c><c r="F5"><f>[1]Other!B2</f><v>9</v></c></row>
		<row r="6"><c r="B6"><f t="array" ref="B6:B7">A1:A2*2</f><v>4</v></c><c r="C6"><f>Table1[Price]</f></c><c r="D6"><f>2^(-A1)-A1^2</f><v>-3.75</v></c><c r="E6"><f>B5+1</f><v>5</v></c><c r="F6" t="e"><f>1/0</f><v>#DIV/0!</v></c></row>
		<row r="7"><c r="B7"><v>6</v></c><c r="C7"><f>Twice+1</f><v>7</v></c><c r="D7"><f>AAA1</f><v>0</v></c><c r="E7"><f>LOG10(100)</f><v>2</v></c><c r="F7"><f>TODAY()</f><v>40000</v></c><c r="G7"><f>F7+1</f><v>40001</v></c></row>`,
		{"xl/workbook.xml", `<workbook xmlns:rel="x"><sheets><sheet name="Costs" sheetId="1" rel:id="rId1"/></sheets><definedNames><definedName name="Rate">0.5</definedName>` +
			`<definedName name="All" localSheetId="0">Costs!$A$1:$A$3</definedName><definedName name="Twice">Costs!$A$2*2</definedName></definedNames></workbook>`},
	)
	m := import_make(t, f, s)
	defer import_free(m)
	sources_expect(t, s, {"B1", "=A1*2"}, {"C1", "=SUM($A$1:A1)*0.5"}, {"C2", "=SUM($A$1:A2)*0.5"}, {"C3", "=SUM($A$1:A3)*0.5"}, {"B2", "=A2+$A$1"}, {"B3", "=SUM(A1:A262144)"},
		{"B4", "=SUM($A1:$ZZ1)"}, {"D4", "=STDEV($A$1:$A$3)"}, {"B5", "4"}, {"C5", "4"}, {"D5", "16"}, {"E5", "8"}, {"F5", "9"}, {"B6", "4"}, {"C6", "'=Table1[Price]"},
		{"D6", "=2^(-A1)-A1^2"}, {"E6", "=B5+1"}, {"C7", "=($A$2*2)+1"}, {"D7", "0"}, {"E7", "=LOG10(100)"})
	cells_expect(t, s, {"C3", "5"}, {"C4", `a "b" 2^-2^2`}, {"E6", "5"}, {"F6", "#DIV/0!"})
	testing.expect_value(t, m.losses.unknown, 7)
	testing.expect_value(t, m.losses.unknown_text, 1)
	testing.expect_value(t, m.losses.first, cell_named("B5"))
	testing.expect_value(t, string(m.losses.name[:m.losses.name_count]), "XLOOKUP")
	sheet.kept_compare(m, s)
	testing.expect_value(t, m.losses.differs, 0)
}

// What was read before that is not taken for all of it.
@(test)
xlsx_reading_can_be_stopped :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	f := workbook_file("", fmt.tprintf(`<row r="1"><c r="A1"><v>7</v></c></row>%s`, strings.repeat("<b/>", office.WATCH_BYTES / 16, context.temp_allocator)))
	m := new(sheet.Import)
	defer import_free(m)
	testing.expect_value(t, sheet.import_open(m, u64(len(f.bytes)), office_read, f, s.memory, office_watch), office.Error.None)
	f.most = f.watched + 1
	error, refusal, _ := sheet.import_read(m, 0, s)
	testing.expect_value(t, error, office.Error.Stopped)
	testing.expect_value(t, refusal, sheet.Refusal.None)
	testing.expect_value(t, s.cells.count, 0)
	f.most = 0
	error, _, _ = sheet.import_read(m, 0, s)
	testing.expect_value(t, error, office.Error.None)
	cells_expect(t, s, {"A1", "7"})
}
@(test)
xlsx_says_what_differs :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	rows := `<row r="1"><c r="A1"><v>2</v></c><c r="B1"><f>A1*2</f><v>5</v></c><c r="C1"><f>B1</f><v>4</v></c><c r="D1" t="str"><f>"a"</f><v>b</v></c></row>`
	m := import_make(t, workbook_file("", rows), s)
	sheet.kept_compare(m, s)
	testing.expect_value(t, m.losses.differs, 2)
	testing.expect_value(t, m.losses.differs_first, cell_named("B1"))
	import_free(m)
	// The file says that nobody has computed it
	m = import_make(t, workbook_file("", rows, {"xl/workbook.xml", `<workbook xmlns:r="x"><sheets><sheet name="A" r:id="rId1"/></sheets><calcPr fullCalcOnLoad="1"/></workbook>`}), s)
	sheet.kept_compare(m, s)
	testing.expect_value(t, m.losses.differs, 0)
	import_free(m)
}

@(test)
xlsx_sheets_read_each_other :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	other :: proc(rows: string) -> string {
		return fmt.tprintf(`<worksheet xmlns="x">%s<sheetData>%s</sheetData></worksheet>`, `<cols><col min="2" max="2" width="20"/></cols>`, rows)
	}
	target :: proc(i: int) -> string {
		return fmt.tprintf(`<Relationship Id="rId%d" Type="%sworksheet" Target="worksheets/sheet%d.xml"/>`, i, OFFICE, i)
	}
	f := workbook_file(`<sheetViews><sheetView><pane ySplit="1" topLeftCell="A2" state="frozen"/></sheetView></sheetViews>`,
		`<row r="1"><c r="A1"><f>'Year 2026'!B2*2</f><v>14</v></c><c r="B1"><f>SUM(HISTORY!$A$1:A2)</f><v>3</v></c><c r="C1"><f t="shared" ref="C1:C2" si="0">'It''s: Ä'!A1</f><v>5</v></c><c r="D1"><f>Gone!A1</f><v>1</v></c><c r="E1"><f>Rate+1</f><v>8</v></c></row>
		<row r="2"><c r="C2"><f t="shared" si="0"/><v>6</v></c><c r="D2"><f>'Year 2026'!XFD1</f><v>1</v></c><c r="E2"><f>History!A2</f><v>99</v></c></row><row r="3"><c r="A3"><f>SUM(History:Costs!A1)</f><v>1</v></c><c r="B3"><f>SUM('Costs:Year 2026'!A1:B2)</f><v>1</v></c></row>`,
		{"xl/worksheets/sheet2.xml", other(`<row r="1"><c r="A1"><v>1</v></c></row><row r="2"><c r="A2"><v>2</v></c></row>`)},
		{"xl/worksheets/sheet3.xml", other(`<row r="1"><c r="A1"><v>5</v></c></row><row r="2"><c r="A2"><v>6</v></c></row>`)},
		{"xl/worksheets/sheet4.xml", other(`<row r="1"><c r="C1"><f t="shared" ref="C1:C1" si="0">A1+1</f><v>1</v></c></row><row r="2"><c r="B2"><f>Costs!E1-1</f><v>7</v></c></row>`)},
		{"xl/workbook.xml", `<workbook xmlns:r="x"><sheets><sheet name="History" state="hidden" r:id="rId2"/><sheet name="Costs" r:id="rId1"/><sheet name="It's: Ä" r:id="rId3"/><sheet name="Year 2026" r:id="rId4"/></sheets>` +
			`<definedNames><definedName name="Rate">'It''s: Ä'!$A$1+2</definedName></definedNames></workbook>`},
		{"xl/_rels/workbook.xml.rels", strings.concatenate({RELATIONS, target(1), target(2), target(3), target(4), `</Relationships>`}, context.temp_allocator)})
	m := new(sheet.Import)
	defer import_free(m)
	testing.expect_value(t, sheet.import_open(m, u64(len(f.bytes)), office_read, f, s.memory), office.Error.None)
	error, refusal, _ := sheet.import_read(m, -1, s)
	testing.expect(t, error == .None && refusal == .None)
	testing.expect_value(t, s.list.count, 4)
	for name, i in ([4]string{"History 2", "Costs", "It's_ Ä", "Year 2026"}) {
		testing.expect_value(t, sheet.tab_name(sheet.tab_at(s, i)), name)
	}
	testing.expect_value(t, sheet.tab_name(s.tab), "Costs") // as the one before is hidden
	testing.expect_value(t, s.frozen, calc.Cell{0, 1})
	sources_expect(t, s, {"A1", "='Year 2026'!B2*2"}, {"B1", "=SUM('History 2'!$A$1:A2)"}, {"C1", "='It''s_ Ä'!A1"}, {"C2", "='It''s_ Ä'!A2"}, {"D1", "1"}, {"D2", "1"}, {"E1", "=('It''s_ Ä'!$A$1+2)+1"})
	cells_expect(t, s, {"A1", "14"}, {"B1", "3"}, {"C2", "6"}, {"E1", "8"}, {"E2", "2"})
	l := &m.losses
	testing.expect(t, l.unknown == 4 && l.why == .Other_Sheet && l.first == cell_named("D1") && l.first_tab == 1 && l.renamed == 2 && l.renamed_first == 0 && l.hidden == 1)
	sheet.kept_compare(m, s)
	testing.expect_value(t, l.differs, 1)
	testing.expect_value(t, l.differs_first, cell_named("E2"))
	testing.expect_value(t, l.differs_tab, 1)
	tab_named(s, "Year 2026")
	sources_expect(t, s, {"C1", "=A1+1"}, {"B2", "=Costs!E1-1"})
	testing.expect_value(t, s.widths[1], 20)
	// One of them alone
	error, refusal, _ = sheet.import_read(m, 1, s)
	testing.expect(t, error == .None && refusal == .None && s.list.count == 1 && sheet.tab_name(s.tab) == "Costs")
	sources_expect(t, s, {"A1", "14"}, {"C2", "6"})
	testing.expect_value(t, m.losses.unknown, 10)
	free_all(context.temp_allocator)
}

@(test)
xlsx_keeps_results_without_text :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	m := import_make(t, workbook_file("", `<row r="1"><c r="A1" t="str"><f>NOBODY(1)</f><v></v></c><c r="B1" t="str"><f>NOBODY(2)</f></c><c r="C1"><v>3</v></c></row>`), s)
	testing.expect_value(t, m.losses.unknown, 2)
	cells_expect(t, s, {"C1", "3"})
	import_free(m)
	free_all(context.temp_allocator)
}

@(test)
xlsx_counts_from_1904 :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	m := import_make(t, workbook_file("", `<row r="1"><c r="A1" s="2"><v>44918</v></c><c r="B1"><v>44918</v></c><c r="C1" s="2"><f>A1+1</f><v>44919</v></c><c r="D1" s="5"><v>0.5</v></c></row>`,
		{"xl/workbook.xml", `<workbook xmlns:r="x"><workbookPr date1904="1"/><sheets><sheet name="A" r:id="rId1"/></sheets></workbook>`}), s)
	defer import_free(m)
	cells_expect(t, s, {"A1", "2026-12-24"}, {"B1", "44918"}, {"C1", "2026-12-25"}, {"D1", "12:00"})
	sheet.kept_compare(m, s)
	testing.expect_value(t, m.losses.differs, 0)
}

@(test)
format_codes_mean_the_same_here :: proc(t: ^testing.T) {
	Case :: struct {
		code:    string,
		format:  sheet.Format,
		is_near: bool,
	}
	for c in ([]Case{
		{"General", {}, false}, {"0", {.Number, 0}, false}, {"0.00", {.Number, 2}, false}, {"#,##0.000", {.Grouped, 3}, false}, {"0.0%", {.Percent, 1}, false},
		{"0.00E+00", {.Scientific, 2}, false}, {"@", {.Text, 0}, false}, {"mm-dd-yy", {.Date, 0}, false}, {"d-mmm-yy", {.Date_Long, 0}, false},
		{"h:mm AM/PM", {.Time, 0}, false}, {"[h]:mm:ss", {.Time, 0}, false}, {"mm:ss", {.Time, 0}, false}, {"yyyy\\-mm\\-dd\\ hh:mm", {.Moment, 0}, false},
		{`_("$"* #,##0.00_);_("$"* \(#,##0.00\);_("$"* "-"??_);_(@_)`, {.Dollar, 2}, false}, {`#,##0.00\ [$€-407]`, {.Euro, 2}, false}, {"£#,##0", {.Pound, 0}, false}, {"€ 0.00", {.Euro, 2}, false},
		{`#,##0.00 "kr"`, {.Grouped, 2}, true}, {"0.0,,", {.Number, 1}, true}, {"00000", {.Number, 0}, true}, {"# ?/?", {.Number, 0}, true}, {"[Red][<0]0;0", {.Number, 0}, true},
		{"[Blue]0.0", {.Number, 1}, false}, {";;;", {}, true}, {"yyyy", {.Date, 0}, false}, {`[$-F800]dddd\,\ mmmm\ dd\,\ yyyy`, {.Date_Long, 0}, false}, {"\"", {}, true}, {"[", {}, true}, {"\\", {}, true}, {"\xE2", {}, true},
	}) {
		format, is_near := sheet.format_of_code(c.code)
		testing.expectf(t, format == c.format && is_near == c.is_near, "%s is %v, %v", c.code, format, is_near)
	}
}

@(test)
xlsx_from_elsewhere_is_refused_with_a_reason :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	refused :: proc(t: ^testing.T, f: ^Office_File, s: ^Sheet_Test, error: office.Error, loc := #caller_location) {
		m := import_make(t, f, s, error, loc)
		testing.expect(t, office.error_text(m, error) != "", loc = loc)
		testing.expect_value(t, s.filled, 0, loc = loc)
		import_free(m)
	}
	old := new(Office_File, context.temp_allocator)
	old.bytes = make([dynamic]u8, context.temp_allocator)
	append(&old.bytes, "\xD0\xCF\x11\xE0\xA1\xB1\x1A\xE1 and more")
	refused(t, old, s, .Old)
	refused(t, office_file({"a.txt", "hello"}), s, .Not_Office)
	refused(t, office_file({"_rels/.rels", RELATIONS + `<Relationship Id="1" Type="` + OFFICE + `officeDocument" Target="word/document.xml"/></Relationships>`}, {"word/document.xml", "<w:document/>"}), s, .Not_Workbook)
	refused(t, office_file({"_rels/.rels", RELATIONS + `<Relationship Id="1" Type="` + OFFICE + `officeDocument" Target="xl/workbook.bin"/></Relationships>`}), s, .Binary)
	refused(t, office_file({"_rels/.rels", RELATIONS + `<Relationship Id="1" Type="` + OFFICE + `officeDocument" TargetMode="External" Target="http://example.com/a.xlsx"/></Relationships>`}), s, .Not_Office)
	refused(t, office_file({"_rels/.rels", RELATIONS + `<Relationship Id="1" Type="` + OFFICE + `officeDocument" Target="../../a.xml"/></Relationships>`}), s, .Not_Office)
	refused(t, workbook_file("", `<row r="1"><c r="A1" t="s"><v>7</v></c></row>`), s, .Damaged)
	refused(t, workbook_file("", `<row r="1"><c r="A0"><v>7</v></c></row>`), s, .Damaged)
	refused(t, workbook_file("", `<row r="1"><c r="XFE1"><v>7</v></c></row>`), s, .Damaged)
	refused(t, workbook_file("", `<row r="1"><c r="A1"><v>seven</v></c></row>`), s, .Damaged)
	refused(t, workbook_file("", ``, {"xl/workbook.xml", `<workbook><sheets/></workbook>`}), s, .No_Sheets)
	// A tag that never ends
	refused(t, workbook_file("", fmt.tprintf(`<row %s`, strings.repeat("a", 2 << 20, context.temp_allocator))), s, .Damaged)
	// 5 MiB of nothing in a few KiB, where 3 MiB have room. It takes no time then, and the real limit is only another number
	bomb := workbook_file("", office_nothing(5 << 20))
	testing.expect(t, len(bomb.bytes) < 64 << 10)
	m := new(sheet.Import)
	testing.expect_value(t, sheet.import_open(m, u64(len(bomb.bytes)), office_read, bomb, s.memory), office.Error.None)
	testing.expect(t, m.left <= office.UNPACKED_MOST && m.left > office.UNPACKED_MOST - 64 << 10)
	m.left = 3 * office.WINDOW_BYTES
	error, _, _ := sheet.import_read(m, 0, s)
	testing.expect_value(t, error, office.Error.Too_Long)
	testing.expect_value(t, s.filled, 0)
	import_free(m)
	free_all(context.temp_allocator)
}

@(test)
xlsx_survives_damage :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	head := `<cols><col min="1" max="3" width="9"/></cols>`
	rows := `<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" s="2"><f t="shared" si="1" ref="B1:B2">A1&amp;"x"</f><v>4</v></c></row><row r="2"><c r="B2"><f t="shared" si="1"/><v>1</v></c><c r="C2"><f>IF(A1&lt;3,-B1^2,'Costs'!A$1)+SUM(1:2)</f></c></row>`
	names := [?]string{"xl/worksheets/sheet1.xml", "xl/sharedStrings.xml", "xl/workbook.xml"}
	texts := [?]string{
		strings.concatenate({`<worksheet>`, head, `<sheetData>`, rows, `</sheetData></worksheet>`}, context.temp_allocator),
		`<sst><si><t>a_x0041_b</t></si><si><r><t>c</t></r></si></sst>`,
		`<workbook xmlns:r="x"><sheets><sheet name="Costs" r:id="rId1"/></sheets><definedNames><definedName name="A">B</definedName><definedName name="B">A+1</definedName></definedNames></workbook>`,
	}
	dice: Dice
	kept := make([][]u8, len(texts))
	defer delete(kept)
	for round in 0 ..< 1500 {
		for text, i in texts {
			kept[i] = make([]u8, len(text), context.temp_allocator)
			copy(kept[i], text)
		}
		which := round % len(texts)
		for _ in 0 ..= round % 3 {
			bad := kept[which]
			if at := roll(&dice, len(bad)); round % 2 == 0 {
				bad[at] = u8(roll(&dice, 256))
			} else { // a piece of it moves
				from := roll(&dice, len(bad))
				copy(bad[at:], bad[from:min(from + roll(&dice, 40), len(bad))])
			}
		}
		f := workbook_file("", "", {names[0], string(kept[0])}, {names[1], string(kept[1])}, {names[2], string(kept[2])})
		m := new(sheet.Import)
		if error := sheet.import_open(m, u64(len(f.bytes)), office_read, f, s.memory); error == .None {
			for i in -1 ..< m.sheet_count {
				if error, _, _ = sheet.import_read(m, i, s); error == .None {
					sheet.kept_compare(m, s)
				}
			}
		}
		import_free(m)
		free_all(context.temp_allocator)
	}
}

@(test)
xlsx_with_many_rows :: proc(t: ^testing.T) {
	s := sheet_make()
	defer sheet_free(s)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for row in 1 ..= 100_000 {
		fmt.sbprintf(&b, `<row r="%d"><c r="A%d"><v>%d</v></c><c r="B%d"><f>A%d*2</f><v>%d</v></c></row>`, row, row, row, row, row, 2 * row)
	}
	m := import_make(t, workbook_file("", strings.to_string(b)), s)
	cells_expect(t, s, {"B100000", "200000"})
	testing.expect_value(t, s.filled, 200_000)
	sheet.kept_compare(m, s)
	testing.expect_value(t, m.losses.differs, 0)
	import_free(m)
	// More cells than a sheet has
	for row in 100_001 ..= 140_000 {
		fmt.sbprintf(&b, `<row r="%d"><c r="A%d"><v>1</v></c><c r="B%d"><v>2</v></c></row>`, row, row, row)
	}
	m = new(sheet.Import)
	f := workbook_file("", strings.to_string(b))
	testing.expect_value(t, sheet.import_open(m, u64(len(f.bytes)), office_read, f, s.memory), office.Error.None)
	error, refusal, row := sheet.import_read(m, 0, s)
	testing.expect(t, error == .None && refusal == .Cells && row == 131_073 && s.filled == 0)
	import_free(m)
	free_all(context.temp_allocator)
}

// -- Workbooks that we write --

@(private="file")
workbook_make :: proc(s: ^Sheet_Test) -> ^Office_File {
	sheet.compute_all(s)
	f := new(Office_File, context.temp_allocator)
	f.bytes = make([dynamic]u8, context.temp_allocator)
	Sink :: struct {
		file:     ^Office_File,
		context_: runtime.Context,
	}
	sink := Sink{f, context}
	e := new(sheet.Export)
	defer free(e)
	ok := sheet.workbook_write(s, e, true, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		s := (^Sink)(user_ptr)
		context = s.context_
		append(&s.file.bytes, ..bytes)
		return true
	}, &sink)
	assert(ok)
	return f
}

// What all cells of all sheets show, and what is in them
@(private="file")
all_shown :: proc(s: ^Sheet_Test, sources: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	open := s.tab
	for i in 0 ..< s.list.count {
		s.tab = sheet.tab_at(s, i)
		fmt.sbprintf(&b, "[%s] %v\n", sheet.tab_name(s.tab), s.frozen)
		for row in 0 ..< s.row_end {
			for column in 0 ..< s.column_end {
				c := sheet.cell_find(s, {i32(column), i32(row)})
				if c == nil {
					continue
				}
				buffer: [sheet.SHOW_BYTES]u8
				fmt.sbprintf(&b, "%d,%d %v %s", column, row, c.kind, sheet.cell_show(s, c, 60, true, &buffer))
				if sources && c.is_formula {
					fmt.sbprintf(&b, " %s", sheet.source_of(s, {i32(column), i32(row)}))
				}
				strings.write_byte(&b, '\n')
			}
		}
	}
	s.tab = open
	return strings.to_string(b)
}

WORKBOOK_TEXT :: `sheet 2
show Costs & <more>
tab Year 2026
A1 7
A2 =A1*'Costs & <more>'!B2
tab Costs & <more>
freeze 1 2
width A 24
format B2:B4 dollar 2
format C1:C3 percent 1
format D1:D2 date
format E1 moment
format G1:G6 text
A1 <a> & "b" 'c' é ᚱ
A2 '=SUM(1)
A3 '007
A4 _x0041_ stays
A5 two\nlines
A6 ' blanks at both ends 
B2 12.5
B3 -3
B4 =SUM(B2:B3)
C1 0.125
C2 =C1*2
D1 2026-12-25
D2 =D1+30
E1 2026-12-25 14:30
F1 =-2^2
F2 =2^3^2
F3 =(1+2)*3-4/5&"x"
F4 =IF(B2>=12,"yes","no ""quotes"" & <signs>")
F5 =VLOOKUP(7,'Year 2026'!A1:A2,1,FALSE)
F6 =1/0
F7 =IFERROR(F6,#N/A)
F8 =SUM(B:B)
F9 =TRUE
F10 =$B$2+B$3+$B4
F11 =50%
F12 =-B2^2
F13 =1<>2
F14 =ROUND(1.005,2)
G1 1.50
G2 FALSE
G3 1e300
G4 1e-7
G5 2026-12-25
G6 12
`

@(test)
xlsx_is_the_same_when_read_again :: proc(t: ^testing.T) {
	s, again := sheet_make(), sheet_make()
	defer sheet_free(s)
	defer sheet_free(again)
	error, line := sheet.file_read(s, transmute([]u8)string(WORKBOOK_TEXT))
	testing.expect_value(t, error, sheet.Read_Error.None)
	testing.expect_value(t, line, 0)
	f := workbook_make(s)
	testing.expect_value(t, sheet.workbook_loss(s), sheet.Workbook_Loss{})
	first := all_shown(s, false)
	for round in 0 ..< 2 { // the second time from what was read
		m := new(sheet.Import)
		testing.expect_value(t, sheet.import_open(m, u64(len(f.bytes)), office_read, f, again.memory), office.Error.None)
		wrong, refusal, _ := sheet.import_read(m, -1, again)
		testing.expect(t, wrong == .None && refusal == .None)
		sheet.compute_all(again)
		sheet.kept_compare(m, again)
		testing.expect_value(t, m.losses, sheet.Losses{})
		testing.expect_value(t, all_shown(again, false), first)
		testing.expect_value(t, sheet.tab_name(again.tab), "Costs & <more>")
		testing.expect_value(t, again.widths[0], 24)
		import_free(m)
		if round == 0 {
			first_sources := all_shown(again, true)
			f = workbook_make(again)
			testing.expect(t, strings.contains(first_sources, "=SUM(B2:B3)"))
		}
	}
	sources_expect(t, again, {"F10", "=$B$2+B$3+$B4"}, {"F8", "=SUM(B:B)"})
	free_all(context.temp_allocator)
}

// What a workbook cannot say is counted before, and its result stands there.
@(test)
xlsx_says_what_it_loses :: proc(t: ^testing.T) {
	s, again := sheet_make(), sheet_make()
	defer sheet_free(s)
	defer sheet_free(again)
	long := strings.repeat("x", sheet.LITERAL_MOST + 1, context.temp_allocator)
	text := fmt.tprintf("sheet 2\ntab One\nchart bars A1:A2\nformat C1 date\nA1 1\nA2 2\nB1 =LEN(\"%s\")\nB2 =Gone!A1\nC1 =5\n", long)
	error, _ := sheet.file_read(s, transmute([]u8)text)
	testing.expect_value(t, error, sheet.Read_Error.None)
	sheet.compute_all(s)
	loss := sheet.workbook_loss(s)
	testing.expect_value(t, loss.results, 2)
	testing.expect_value(t, loss.texts, 0)
	testing.expect_value(t, loss.first, cell_named("B1"))
	testing.expect_value(t, loss.why, sheet.Untold.Long)
	testing.expect_value(t, loss.charts, 1)
	testing.expect_value(t, loss.early, 1)
	import_free(import_make(t, workbook_make(s), again))
	sources_expect(t, again, {"A2", "2"}, {"B1", "256"})
	free_all(context.temp_allocator)
}
