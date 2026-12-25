package tests

import "core:slice"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:charset"
import "lib:css"
import "lib:html"
import "lib:layout"

// Pages and their styles

html_read :: proc(text: string, bytes := 1 << 14) -> ^html.Document {
	d := new(html.Document, context.temp_allocator)
	d.nodes = make([]html.Node, 512, context.temp_allocator)
	d.attrs = make([]html.Attr, 512, context.temp_allocator)
	d.bytes = make([]u8, bytes, context.temp_allocator)
	html.parse(new(html.Parser, context.temp_allocator), d, transmute([]u8)text)
	return d
}

// What is in a node, such as p("text" b("bold"))
html_tree :: proc(d: ^html.Document, top: html.Id) -> string {
	add :: proc(b: ^strings.Builder, d: ^html.Document, id: html.Id) {
		n := &d.nodes[id]
		if n.kind == .Text || n.kind == .Comment {
			quote := u8('"' if n.kind == .Text else '!')
			strings.write_byte(b, quote)
			strings.write_string(b, html.text_of(d, n.text))
			strings.write_byte(b, quote)
			return
		}
		if n.kind == .Fragment {
			strings.write_byte(b, '#')
		} else {
			strings.write_string(b, html.name_of(d, id))
		}
		n = &d.nodes[n.content] if n.kind == .Element && n.tag == .Template else n
		if n.first == 0 {
			return
		}
		strings.write_byte(b, '(')
		for child := n.first; child != 0; child = d.nodes[child].next {
			if child != n.first {
				strings.write_byte(b, ' ')
			}
			add(b, d, child)
		}
		strings.write_byte(b, ')')
	}
	b := strings.builder_make(context.temp_allocator)
	add(&b, d, top)
	return strings.to_string(b)
}

// https://html.spec.whatwg.org/multipage/parsing.html
@(test)
html_builds_the_tree :: proc(t: ^testing.T) {
	for c in ([][2]string{
		{"<p>a<p>b", `body(p("a") p("b"))`},
		{"<ul><li>a<li>b</ul>c", `body(ul(li("a") li("b")) "c")`},
		{"<b><i>x</b>y</i>", `body(b(i("x")) i("y"))`}, // the adoption agency
		{"<table>x<tr><td>y</table>", `body("x" table(tbody(tr(td("y")))))`}, // foster parents
		{"<p>&lt;b&gt; &eacute;&#x41;&#66;&amp", "body(p(\"<b> \u00E9AB&\"))"},
		{"a<!-- <b>no</b> -->b", `body("a" ! <b>no</b> ! "b")`},
		{"<!--a--><p><!--b--", `body(p(!b!))`},
		{"<p><template><td>x</template>y", `body(p(template(td("x")) "y"))`},
		{"<textarea><p>&amp;</textarea>", `body(textarea("<p>&"))`},
		{"<div></p><br></br>", `body(div(p br br))`},
	}) {
		d := html_read(c[0])
		testing.expectf(t, html_tree(d, d.body) == c[1], "%q: %s", c[0], html_tree(d, d.body))
	}
	testing.expect(t, html_read("<p>").quirks)
	testing.expect(t, !html_read("<!DOCTYPE html><p>").quirks)
}

@(test)
html_reads_attributes :: proc(t: ^testing.T) {
	d := html_read(`<p ID=one title="a &amp; b" title=second class='x y' hidden>`)
	p := d.nodes[d.body].first
	for c in ([][2]string{{"id", "one"}, {"title", "a & b"}, {"class", "x y"}, {"hidden", ""}}) {
		value, ok := html.attr(d, p, c[0])
		testing.expectf(t, ok && value == c[1], "%s: %q", c[0], value)
	}
	_, ok := html.attr(d, p, "none")
	testing.expect(t, !ok)
}

// A page that fills all of the memory for its text must still have what stands with a reference in it.
// https://html.spec.whatwg.org/multipage/parsing.html#character-reference-state
@(test)
html_needs_no_room_for_references :: proc(t: ^testing.T) {
	PARTS := [?]string{
		"&amp;", "&lt;", "&#x41;", "&#8364;", "&#128512;", "&eacute", "&notit;", "&", "&#", "&#x", "&q=1", "&copy=2", "x", "é", " y", "&nLt;", "&nGt;", "\x00", "&#0;", "&zwnj;",
	}
	dice: Dice
	for round in 0 ..< 3000 {
		long := round % 2 == 0 // with those that become longer
		b := strings.builder_make(context.temp_allocator)
		some :: proc(dice: ^Dice, b: ^strings.Builder, parts: []string) {
			for _ in 0 ..< roll(dice, 6) {
				strings.write_string(b, parts[roll(dice, len(parts))])
			}
		}
		parts := PARTS[:] if long else PARTS[:15]
		for _ in 0 ..< 3 {
			strings.write_string(&b, "<p title='")
			some(&dice, &b, parts)
			strings.write_string(&b, "' lang=")
			some(&dice, &b, parts)
			strings.write_string(&b, "z>")
			some(&dice, &b, parts)
			strings.write_string(&b, "<!--")
			some(&dice, &b, parts)
			strings.write_string(&b, "--></p>")
		}
		text := strings.to_string(b)
		wide, tight := html_read(text), html_read(text, len(text) + (300 if long else 0))
		testing.expect(t, !wide.cut && !tight.cut)
		same := html_tree(wide, wide.body) == html_tree(tight, tight.body)
		for id := html.ROOT; id != 0; id = html.following(wide, id) {
			for name in ([?]string{"title", "lang"}) {
				one, _ := html.attr(wide, id, name)
				other, _ := html.attr(tight, id, name)
				same &&= one == other
			}
		}
		if !same {
			testing.expectf(t, false, "%q", text)
			return
		}
	}
	for c in ([][2]string{
		{"?a=1&b=2&copy=3&amp;d&lt;", "?a=1&b=2&copy=3&d<"}, {"&nGt;&nGt;x&nLt;", "\u226B\u20D2\u226B\u20D2x\u226A\u20D2"}, {"a\x00\x00b&amp;c", "a\uFFFD\uFFFDb&c"},
		{"&amp;&amp;&nGt;&amp;", "&&\u226B\u20D2&"}, {"&#128512;&#x80;&#0;", "\U0001F600\u20AC\uFFFD"},
	}) {
		d := html_read(fmt.tprintf("<p title='%s'>", c[0]))
		value, _ := html.attr(d, d.nodes[d.body].first, "title")
		testing.expect_value(t, value, c[1])
	}
}

// All nodes hang together, whatever the page is.
@(test)
html_survives_damage :: proc(t: ^testing.T) {
	PAGE :: `<!DOCTYPE html><html><head><title>t</title><style>p{}</style></head><body><p class="a">x<b>y<i>z</b></i><table><tr><td>1<td>2` +
	        `</table><svg><path d="M0"/><foreignObject><p>q</svg><select><option>o</select><template><td>u</template><!--c-->&amp;&#x1F600;</body>`
	dice: Dice
	for round in 0 ..< 3000 {
		bytes := slice.clone(transmute([]u8)string(PAGE), context.temp_allocator)
		if round < len(PAGE) {
			bytes = bytes[:round]
		} else {
			damage(&dice, bytes)
		}
		d := html_read(string(bytes))
		seen := 0
		for id := html.ROOT; id != 0; id = html.following(d, id) {
			seen += 1
			for child := d.nodes[id].first; child != 0; child = d.nodes[child].next {
				testing.expect(t, d.nodes[child].parent == id)
			}
		}
		testing.expect(t, seen <= d.node_count && d.html != 0 && d.body != 0)
		free_all(context.temp_allocator)
	}
	deep := strings.repeat("<div>", 5000, context.temp_allocator)
	testing.expect(t, html_read(deep).node_count <= 512)
}

css_read :: proc(page, sheet: string) -> ^css.Sheets {
	c := new(css.Sheets, context.temp_allocator)
	c.bytes = make([]u8, 1 << 14, context.temp_allocator)
	c.selectors = make([]css.Selector, 1024, context.temp_allocator)
	c.parts = make([]css.Part, 1024, context.temp_allocator)
	c.decls = make([]css.Decl, 1024, context.temp_allocator)
	c.styles = make([]css.Style, 256, context.temp_allocator)
	c.rares = make([]css.Rare, 64, context.temp_allocator)
	c.scopes = make([]css.Scope, 64, context.temp_allocator)
	c.customs = make([]css.Custom, 64, context.temp_allocator)
	css.begin(c, html_read(page), 800, 600)
	css.sheet_add(c, sheet)
	css.styles_make(c)
	return c
}

css_style :: proc(c: ^css.Sheets, id: string) -> ^css.Style {
	for node := html.ROOT; node != 0; node = html.following(c.d, node) {
		if value, ok := html.attr(c.d, node, "id"); ok && value == id {
			return css.style_of(c, node)
		}
	}
	return nil
}

CSS_PAGE :: `<!DOCTYPE html><div id=box class="outer wide"><p id=one title=abc>1</p><p id=two class=x>2</p><span id=three>3</span></div><p id=four>4</p>`

// https://www.w3.org/TR/selectors-4/
@(test)
css_selects :: proc(t: ^testing.T) {
	all := []string{"box", "one", "two", "three", "four"}
	for c in ([][2]string{
		{"p", "one two four"}, {"#two", "two"}, {".outer.wide", "box"}, {".outer.none", ""}, {"div p", "one two"}, {"body > p", "four"},
		{"p + p", "two"}, {"p ~ span", "three"}, {"p:not(.x)", "one four"}, {"div > :nth-child(2)", "two"}, {"div > :nth-child(odd)", "one three"},
		{"div > :last-child", "three"}, {"[title^=ab]", "one"}, {"[title=ab]", ""}, {":is(span, .x)", "two three"}, {"div:has(> span)", "box"},
		{"p, span", "one two three four"}, {"p:first-of-type", "one four"}, {"p >", ""}, {"p, ..x", ""},
	}) {
		sheet := strings.concatenate({c[0], "{color:#010203}"}, context.temp_allocator)
		page := css_read(CSS_PAGE, sheet)
		found := strings.builder_make(context.temp_allocator)
		for id in all {
			if css_style(page, id).color[.Color] == 0xFF010203 && id != "" {
				if parent := id == "box"; parent || css_own(page, id) {
					strings.write_string(&found, " " if strings.builder_len(found) > 0 else "")
					strings.write_string(&found, id)
				}
			}
		}
		testing.expectf(t, strings.to_string(found) == c[1], "%s: %s", c[0], strings.to_string(found))
	}
}

// Not only because its parent has that color
css_own :: proc(c: ^css.Sheets, id: string) -> bool {
	return id == "four" || css_style(c, "box").color[.Color] != 0xFF010203
}

// https://www.w3.org/TR/css-cascade-5/#cascade-sort
@(test)
css_cascades :: proc(t: ^testing.T) {
	for c in ([]struct{sheet: string, color: u32}{
		{"p{color:#111111} p{color:#222222}", 0xFF222222},
		{".x{color:#111111} p{color:#222222}", 0xFF111111},
		{"#two{color:#111111} p.x{color:#222222}", 0xFF111111},
		{"p{color:#111111!important} #two{color:#222222}", 0xFF111111},
		{"div{color:#111111}", 0xFF111111}, // inherited
		{"@layer a{#two{color:#111111}} p{color:#222222}", 0xFF222222},
		{"@media (min-width:900px){p{color:#111111}} @media (min-width:700px){p{color:#222222}}", 0xFF222222},
		{"@media screen{p;p{color:#222222}}", 0xFF222222}, {"@media screen{p}p{color:#222222}", 0xFF222222}, {"p;p{color:#222222}p{color:#333333}", 0xFF333333}, // a rule that is broken
		{":root{--c:#123456} p{color:var(--c)}", 0xFF123456},
		{"p{color:var(--none,#654321)}", 0xFF654321},
		{":root{--a:var(--b);--b:#111111} p{--b:#222222;color:var(--a)}", 0xFF111111}, // --a is inherited as it came out there
		{":root{--b:#111111} p{--a:var(--b);--b:#222222;color:var(--a)}", 0xFF222222},
		{"p{color:#111111;color:nonsense}", 0xFF111111},
		{"p{color:#111111} x{y:z;;}} @bad; {} p{color:#222222}", 0xFF222222},
	}) {
		color := css_style(css_read(CSS_PAGE, c.sheet), "two").color[.Color]
		testing.expectf(t, color == c.color, "%s: 0x%x", c.sheet, color)
	}
}

// https://www.w3.org/TR/css-properties-values-api-1/#at-property-rule
@(test)
css_registers_variables :: proc(t: ^testing.T) {
	ONE :: "@property --c{syntax:'*';inherits:false;initial-value:#111111}"
	for c in ([]struct{sheet: string, color: u32}{
		{ONE + "p{color:var(--c)}", 0xFF111111}, {ONE + "p{--c:#222222;color:var(--c)}", 0xFF222222},
		{ONE + "div{--c:#222222} p{color:var(--c)}", 0xFF111111}, // not inherited
		{ONE + "div{--c:#222222} p{color:var(--none,var(--c))}", 0xFF111111},
		{ONE + "div{--c:#222222;--d:var(--c)} p{color:var(--d)}", 0xFF222222}, // but what was made of it is
		{ONE + "div{--c:#222222} p{--d:var(--c);color:var(--d)}", 0xFF111111},
		{ONE + "p{--c:initial;color:var(--c,red)}", 0xFF111111},
		{"@property --c{syntax:\"<color>\";inherits:true;initial-value:#111111} div{--c:#222222} p{color:var(--c)}", 0xFF222222},
		{"@property --c{syntax:\"*\";inherits:true} p{color:var(--c,#222222)}", 0xFF222222}, // has none
		{ONE + "@property --c{inherits:false;syntax:\"*\";initial-value:#333333;} p{color:var(--c)}", 0xFF333333}, // the last one counts
		{ONE + "@property --c{syntax:\"*\";initial-value:#333333} p{color:var(--c)}", 0xFF111111}, // is not valid, as these are not
		{ONE + "@property --c{inherits:false;initial-value:#333333} p{color:var(--c)}", 0xFF111111},
		{ONE + "@property --c{syntax:\"<color>\";inherits:false} p{color:var(--c)}", 0xFF111111},
		{ONE + "@property c{syntax:\"*\";inherits:false;initial-value:#333333} p{color:var(--c)}", 0xFF111111},
		{"@media (min-width:1px){" + ONE + "} p{color:var(--c)}", 0xFF111111}, {"@media (max-width:1px){" + ONE + "} p{color:var(--c,#222222)}", 0xFF222222},
	}) {
		color := css_style(css_read(CSS_PAGE, c.sheet), "two").color[.Color]
		testing.expectf(t, color == c.color, "%s: 0x%x", c.sheet, color)
	}
	// As Tailwind 4 writes a shadow and a border
	looks := css_style(css_read(CSS_PAGE, `@property --s{syntax:"*";inherits:false;initial-value:0 0 #0000} @property --b{syntax:"*";inherits:false;initial-value:solid}
		#two{--t:0 1px 3px 0 #0003;box-shadow:var(--s),var(--t);border-style:var(--b);border-width:1px}`), "two")
	testing.expect(t, looks.shadowed && looks.length[.Border_Top_Width].px == 1)
}

// https://www.w3.org/TR/css-animations-1/, and what is left when all have ended
@(test)
css_rests_animations :: proc(t: ^testing.T) {
	FRAMES :: "@keyframes in{from{opacity:0}40%{opacity:.4}to{opacity:1}} @keyframes out{0%{opacity:1}100%{opacity:0}} " +
		"@keyframes half{50%{opacity:.5}} @keyframes turn{0%,75%,100%{opacity:0}20%{opacity:.8;color:red}30%{opacity:.9}} "
	for c in ([]struct{sheet: string, opacity: f32}{
		{"p{opacity:.2;animation:in 1s}", 0.2}, {"p{opacity:0;animation:in 1s forwards}", 1}, {"p{opacity:0;animation:in 1s both}", 1},
		{"p{opacity:0;animation:in 1s backwards}", 0}, {"p{opacity:0;animation:in 1s 5s forwards}", 1}, {"p{animation:out 1s forwards}", 0},
		{"p{opacity:0;animation:in 0s forwards}", 1}, {"p{opacity:0;animation:in forwards}", 1}, {"p{opacity:.3;animation:half 1s forwards}", 0.3},
		{"p{opacity:0;animation:in 1s forwards reverse}", 0}, {"p{animation:out 1s reverse both}", 1},
		{"p{opacity:0;animation:in 1s 2 alternate forwards}", 0}, {"p{opacity:0;animation:in 1s 3 alternate forwards}", 1},
		{"p{opacity:0;animation:in 1s 2 alternate-reverse forwards}", 1}, {"p{opacity:.3;animation:in 1s 1.4 forwards}", 0.4},
		{"p{opacity:.3;animation:in 1s 0 forwards}", 0}, {"p{opacity:.3;animation:in 0s infinite alternate-reverse forwards}", 1},
		// One that never ends leaves the element as it is, but does not hide it for good.
		{"p{opacity:.3;animation:in 1s infinite}", 0.3}, {"p{opacity:.3;animation:out 1s infinite alternate both}", 0.3},
		{"p{opacity:0;animation:turn 8s infinite}", 0.8}, {"p{opacity:0;animation:turn 8s -4s infinite}", 0.8}, {"p{opacity:0;animation:turn 8s 4s infinite}", 0},
		{"p{opacity:0;animation:half 1s infinite,turn 2s infinite}", 0.5}, {"p{opacity:0;animation:none 1s infinite,turn 2s infinite}", 0.8},
		// It stands where it begins.
		{"p{opacity:.3;animation:in 1s forwards paused}", 0}, {"p{opacity:.3;animation:in 1s 1s forwards paused}", 0.3}, {"p{opacity:.3;animation:in 1s 1s both paused}", 0},
		{"p{opacity:.3;animation:in 10s -4s paused}", 0.4}, {"p{opacity:.3;animation:in 1s -4s paused both}", 1}, {"p{opacity:0;animation:turn 8s infinite paused}", 0},
		// Longhands, lists of them, and the other names
		{"p{opacity:0;animation-name:in;animation-duration:1s;animation-fill-mode:forwards}", 1}, {"p{opacity:0;animation:in 1s;animation-fill-mode:both}", 1},
		{"p{opacity:0;animation-fill-mode:both;animation:in 1s}", 0}, {"p{animation:in 1s both,out 1s both}", 0}, {"p{animation:out 1s both,in 1s both}", 1},
		{"p{animation:out 1s,in 1s,out 1s;animation-fill-mode:none,forwards}", 1}, {"p{animation:out 1s forwards,nothing 1s forwards}", 0},
		{"p{opacity:0;-webkit-animation:in 1s forwards}", 1}, {"p{opacity:0;-webkit-animation-name:in;-webkit-animation-fill-mode:forwards;-webkit-animation-iteration-count:1}", 1},
		{"@-webkit-keyframes old{to{opacity:.6}} p{animation:old 1s forwards}", 0.6}, {"@keyframes 'in x'{to{opacity:.6}} p{animation:1s forwards 'in x'}", 0.6},
		{"p{opacity:0;--a:in 1s ease-out .2s both;animation:var(--a)}", 1}, {"p{opacity:0;animation:in calc(1s * 2) cubic-bezier(.4,0,.2,1) steps(1) forwards}", 0},
		{"p{opacity:0;animation:in calc(1s * 2) cubic-bezier(.4,0,.2,1) forwards}", 1}, {"p{opacity:0;animation:both both 1s} @keyframes both{to{opacity:.7}}", 0.7},
		// Which declarations count, and which keyframes
		{"p{opacity:0!important;animation:in 1s forwards}", 0}, {"@keyframes in{to{opacity:.6!important}} p{opacity:.2;animation:in 1s forwards}", 0.2},
		{"@keyframes in{to{opacity:.6}} p{animation:in 1s forwards}", 0.6}, {"@layer x{@keyframes in{to{opacity:.6}}} p{opacity:0;animation:in 1s forwards}", 1},
		{"@keyframes a{to{opacity:.6}to{opacity:.7}} p{animation:a 1s forwards}", 0.7}, {"@keyframes a{to{opacity:.6}101%,to{opacity:.7}} p{animation:a 1s forwards}", 0.6},
		{"@keyframes a{to{opacity:.6}x{opacity:.7}} p{animation:a 1s forwards}", 0.6}, {"@keyframes none{to{opacity:.6}} p{animation:none 1s forwards}", 1},
		{"@keyframes a{to{--o:.6}} p{opacity:var(--o,.1);animation:a 1s forwards}", 0.6}, {"@keyframes a{to{opacity:var(--o)}} p{--o:.4;animation:a 1s forwards}", 0.4},
		{"@keyframes a{to{--o:.6}} p{--o:.3!important;opacity:var(--o);animation:a 1s forwards}", 0.3}, {"@keyframes a{to{animation:none;opacity:.6}} p{animation:a 1s forwards}", 0.6},
		// Pages that ask whether something should move
		{"p{opacity:.2;animation:in 1s forwards} @media(prefers-reduced-motion:reduce){p{animation:none}}", 0.2},
		{"p{opacity:0;animation:in 9s 9s forwards infinite} @media(prefers-reduced-motion){*{animation-duration:.01ms!important;animation-delay:-1ms!important;animation-iteration-count:1!important}}", 1},
		{"p{opacity:.2} @media(prefers-reduced-motion:no-preference){p{animation:in 1s forwards}}", 0.2},
		{"@media print{@keyframes in{to{opacity:.6}}} p{opacity:0;animation:in 1s forwards}", 1},
		{"@supports(animation:a 1s){p{opacity:.6}}", 0.6}, {"@supports(animation-timeline:view()){p{opacity:.6}}", 1}, {"p{opacity:.6;animation:in -1s forwards}", 0.6},
	}) {
		opacity := css_style(css_read(CSS_PAGE, strings.concatenate({FRAMES, c.sheet}, context.temp_allocator)), "two").opacity
		testing.expectf(t, abs(opacity - c.opacity) < 1e-3, "%s: %f", c.sheet, opacity)
		free_all(context.temp_allocator)
	}
	looks := css_style(css_read(CSS_PAGE, FRAMES + "p{animation:turn 8s infinite;opacity:0;color:blue}"), "two")
	testing.expect(t, looks.color[.Color] == 0xFFFF0000) // all of that keyframe
	looks = css_style(css_read(CSS_PAGE, "body{animation:-amp-start 8s steps(1,end) 0s 1 normal both} @keyframes -amp-start{from{visibility:hidden}to{visibility:visible}}"), "two")
	testing.expect(t, looks.word[.Visibility] == .Visible)
	looks = css_style(css_read(CSS_PAGE, "p{visibility:hidden;animation:a 1s infinite} @keyframes a{50%{visibility:visible}}"), "two")
	testing.expect(t, looks.word[.Visibility] == .Visible)
	// What a page of ill will can do: many of them, and lists without an end
	many := strings.concatenate({"p{opacity:0;animation:", strings.repeat("x,", 20, context.temp_allocator), "in 1s forwards}"}, context.temp_allocator)
	testing.expect(t, css_style(css_read(CSS_PAGE, strings.concatenate({FRAMES, many}, context.temp_allocator)), "two").opacity == 0)
	many = strings.concatenate({FRAMES, strings.repeat("@keyframes b{to{top:0}}", 300, context.temp_allocator)}, context.temp_allocator)
	testing.expect(t, css_read(CSS_PAGE, many).cut)
	long := strings.concatenate({"in 1s cubic-bezier(", strings.repeat("1,", 600, context.temp_allocator), "1) forwards"}, context.temp_allocator)
	for sheet in ([][2]string{{"p{opacity:0;animation:", "}"}, {"p{opacity:0;--a:", ";animation:var(--a)}"}}) {
		testing.expect(t, css_style(css_read(CSS_PAGE, strings.concatenate({FRAMES, sheet[0], long, sheet[1]}, context.temp_allocator)), "two").opacity == 0)
	}
	for steps in ([]int{100, 200}) { // of two places each, and too many of them are none
		many = strings.concatenate({"p{opacity:0;animation:b 1s forwards} @keyframes b{", strings.repeat("1%,to{opacity:1}", steps, context.temp_allocator), "}"}, context.temp_allocator)
		testing.expect(t, css_style(css_read(CSS_PAGE, many), "two").opacity == (1 if steps == 100 else 0))
	}
}

// As many pages do: a hundred variables for each element, of which some set others. The tables here have room for 64 entries.
@(test)
css_shares_variables :: proc(t: ^testing.T) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "*,::before{")
	for i in 0 ..< 100 {
		fmt.sbprintf(&b, "--v%i:%ipx;", i, i)
	}
	strings.write_string(&b, "color:red}")
	strings.write_string(&b, "#one{--v7:1px}#two{--v7:2px!important;--v7:3px}p{--v7:4px;width:var(--v7)}#four{--v8:var(--v7)}#three{height:var(--v99)}#two>b{width:var(--v7)}")
	page := strings.concatenate({CSS_PAGE, strings.repeat("<div><p id=four>1<b id=three>2</b></p></div>", 40, context.temp_allocator)}, context.temp_allocator)
	c := css_read(page, strings.to_string(b))
	testing.expect(t, !c.cut)
	testing.expect(t, css_style(c, "one").length[.Width].px == 1 && css_style(c, "two").length[.Width].px == 2 && css_style(c, "four").length[.Width].px == 4)
	testing.expect(t, css_style(c, "three").length[.Height].px == 99)
	c = css_read("<!DOCTYPE html><p id=a><b id=b><i id=c style=--x:6px>", "*{--x:5px;--y:var(--x);width:var(--y)}#b{--x:7px}")
	testing.expect(t, css_style(c, "a").length[.Width].px == 5 && css_style(c, "b").length[.Width].px == 7 && css_style(c, "c").length[.Width].px == 6)
	c = css_read("<!DOCTYPE html><p id=a><b id=b><i id=c>", "@property --x{syntax:'*';inherits:false;initial-value:1px}*{--y:2px}p{--x:5px}*{width:var(--x)}i{--x:5px}")
	testing.expect(t, css_style(c, "a").length[.Width].px == 5 && css_style(c, "b").length[.Width].px == 1 && css_style(c, "c").length[.Width].px == 5)
}

// https://www.w3.org/TR/css-values-4/#calc-notation
@(test)
css_calculates :: proc(t: ^testing.T) {
	for c in ([]struct{text: string, px: f32, part: i16}{
		{"10px", 10, 0}, {"2em", 32, 0}, {"50%", 0, 5000}, {"calc(50% - 2*10px)", -20, 5000}, {"calc(1em + 2rem)", 48, 0},
		{"calc((1px + 2px) * 3)", 9, 0}, {"calc(100px / 4)", 25, 0}, {"calc(10vw - 1vh)", 74, 0}, {"min(10px, 5px)", 5, 0},
		{"max(1em, 5px)", 16, 0}, {"clamp(10px, 5px, 20px)", 10, 0}, {"calc(-1 * (2px + 3px))", -5, 0},
		{"clamp(none, 5px, 2px)", 2, 0}, {"clamp(10px, 5px, none)", 10, 0}, {"round(15px, 10px)", 20, 0}, {"round(down, 19px, 10px)", 10, 0},
		{"round(up, 11px, 10px)", 20, 0}, {"round(to-zero, -19px, 10px)", -10, 0}, {"round(up, 1px, infinity * 1px)", 1e9, 0},
		{"mod(18px, 5px)", 3, 0}, {"mod(-18px, 5px)", 2, 0}, {"rem(-18px, 5px)", -3, 0}, {"mod(1px, 0px)", 0, 0}, {"mod(-1px, infinity * 1px)", 0, 0},
		{"rem(-1px, infinity * 1px)", -1, 0}, {"calc(sin(30deg) * 10px)", 5, 0}, {"calc(cos(pi) * 1px)", -1, 0}, {"calc(tan(atan(2)) * 1px)", 2, 0},
		{"calc(sin(atan2(1px, 1px)) * sqrt(2) * 8px)", 8, 0}, {"calc(pow(2, 3) * 1px)", 8, 0}, {"hypot(30px, 40px)", 50, 0}, {"hypot(-5px)", 5, 0},
		{"calc(log(8, 2) * 1px)", 3, 0}, {"calc(log(exp(4)) * 1px)", 4, 0}, {"abs(-7px)", 7, 0}, {"calc(sign(-7px) * 1px)", -1, 0},
		{"abs(-7%)", 0, 700}, {"calc(infinity * 1px)", 1e9, 0}, {"calc(-infinity * 1px)", -1e9, 0}, {"calc(1px / 0)", 1e9, 0}, {"calc(NaN * 1px)", 0, 0},
		{"calc(0 * infinity * 1px)", 0, 0}, {"calc(1px / infinity)", 0, 0}, {"max(1px, NaN * 1px, 2px)", 0, 0}, {"calc(100vw / 1px * 1px)", 800, 0},
	}) {
		sheet := strings.concatenate({"#two{margin-left:", c.text, "}"}, context.temp_allocator)
		got := css_style(css_read(CSS_PAGE, sheet), "two").length[.Margin_Left]
		testing.expectf(t, abs(got.px - c.px) < 1e-4 && got == css.Len{px = got.px, part = c.part}, "%s: %v", c.text, got)
	}
	for text in ([]string{"calc(1px +2px)", "calc(1px * 2px)", "calc(1px / 0px)", "calc(1px", "5", "calc()", "calc(1px * 1deg)", "calc(1px + 1)", "sin(30deg)",
	                       "calc(sin(1px) * 1px)", "sqrt(4px)", "round(1px)", "round(1px, 1)", "mod(1px)", "calc(45deg)", "clamp(1px, none, 2px)", "min(none, 1px)"}) {
		if text == "calc(1px" {
			continue // the end of the sheet closes it
		}
		sheet := strings.concatenate({"#two{margin-left:7px;margin-left:", text, "}"}, context.temp_allocator)
		got := css_style(css_read(CSS_PAGE, sheet), "two").length[.Margin_Left]
		testing.expectf(t, got == css.Len{px = 7}, "%s: %v", text, got)
	}
	turned := css_read(CSS_PAGE, "#two{rotate:calc(-45deg * -2)}")
	m := css.moved(turned, css_style(turned, "two"), 0, 0)
	testing.expectf(t, abs(m[0]) < 1e-6 && abs(m[1] - 1) < 1e-6, "%v", m)
}

// Text runs from left to right. https://www.w3.org/TR/css-logical-1/#box
@(test)
css_knows_logical_sides :: proc(t: ^testing.T) {
	for c in ([][2]string{
		{"inset-block:1px 2px", "top:1px;bottom:2px"}, {"inset-inline:1px 2px", "left:1px;right:2px"}, {"inset-inline:3px", "left:3px;right:3px"},
		{"max-block-size:9px;min-block-size:8px", "max-height:9px;min-height:8px"}, {"border-block:1px solid red", "border-top:1px solid red;border-bottom:1px solid red"},
		{"border-inline:1px solid red", "border-left:1px solid red;border-right:1px solid red"},
		{"border-style:solid;border-inline-width:1px 2px", "border-style:solid;border-left-width:1px;border-right-width:2px"},
		{"border-block-style:solid dotted;border-block-color:red blue", "border-top:solid red;border-bottom:dotted blue"},
		{"border-inline-style:solid dotted;border-inline-color:red blue", "border-left:solid red;border-right:dotted blue"},
		{"border-inline-end-style:solid;border-inline-end-width:4px;border-inline-end-color:red", "border-right:4px solid red"},
		{"border-block-start-style:solid;border-block-start-width:4px;border-block-start-color:red", "border-top:4px solid red"},
		{"border-start-start-radius:1px;border-start-end-radius:2px;border-end-end-radius:3px;border-end-start-radius:4px", "border-radius:1px 2px 3px 4px"},
		{"--w:7px;border-inline:var(--w) solid;inset-block:var(--w)", "border-left:7px solid;border-right:7px solid;top:7px;bottom:7px"},
	}) {
		looks: [2]css.Style
		for text, i in c {
			looks[i] = css_style(css_read(CSS_PAGE, strings.concatenate({"#two{", text, "}"}, context.temp_allocator)), "two")^
			looks[i].scope = 0
		}
		testing.expectf(t, looks[0] == looks[1], "%s", c[0])
	}
	for text in ([]string{"inset-block:1px 2px 3px", "border-block-width:1%"}) {
		looks := css_style(css_read(CSS_PAGE, strings.concatenate({"#two{border-style:solid;", text, "}"}, context.temp_allocator)), "two")
		testing.expectf(t, looks.length[.Top].kind == .Auto && looks.length[.Border_Top_Width].px == 3, "%s", text)
	}
}

// https://www.w3.org/TR/css-grid-1/#track-sizing
@(test)
css_reads_tracks :: proc(t: ^testing.T) {
	for c in ([]struct{text: string, count: int}{
		{"100px 1fr", 2}, {"repeat(3, 1fr)", 3}, {"repeat(2, 10px 20px) 5px", 5}, {"repeat(auto-fill, 100px)", 3},
		{"50px repeat(auto-fill, 100px)", 3}, {"[a] 10px [b] minmax(10px, 2fr) [c]", 2},
	}) {
		page := css_read(CSS_PAGE, strings.concatenate({"#box{display:grid;grid-template-columns:", c.text, "}"}, context.temp_allocator))
		s := css_style(page, "box")
		tracks: [16]css.Track
		count, _ := css.tracks_read(page, s, css.rare_of(page, s).columns, 350, 10, tracks[:])
		testing.expectf(t, count == c.count, "%s: %d", c.text, count)
	}
	page := css_read(CSS_PAGE, "#box{display:grid;grid-template-columns:100px minmax(10px, 2fr)}")
	s := css_style(page, "box")
	tracks: [4]css.Track
	css.tracks_read(page, s, css.rare_of(page, s).columns, 350, 10, tracks[:])
	testing.expect(t, tracks[0].least.len.px == 100 && tracks[1].least.len.px == 10 && tracks[1].most.fr == 2)
}

// https://www.w3.org/TR/css-color-4/
@(test)
css_reads_colors :: proc(t: ^testing.T) {
	for c in ([]struct{text: string, color: u32}{
		{"#abc", 0xFFAABBCC}, {"#01020380", 0x80010203}, {"red", 0xFFFF0000}, {"RED", 0xFFFF0000}, {"rgb(1, 2, 3)", 0xFF010203},
		{"rgb(1 2 3 / 0)", 0x00010203}, {"hsl(120 100% 50%)", 0xFF00FF00}, {"transparent", 0},
		{"hsl(0.5turn, 100%, 50%, 50%)", 0x8000FFFF}, {"hwb(150 20% 10%)", 0xFF33E68C}, {"hwb(90 80 80)", 0xFF808080},
		{"color(srgb 1 0.5 none / 0.5)", 0x80FF8000}, {"color(srgb-linear 0.5 0 0)", 0xFFBC0000}, {"color(xyz 0.3127 0.329 0.3583)", 0xFF9B9B9B},
		{"color(display-p3 1 1 1)", 0xFFFFFFFF}, {"color(a98-rgb 1 1 1)", 0xFFFFFFFF}, {"color(prophoto-rgb 1 1 1)", 0xFFFFFFFF},
		{"color(rec2020 1 1 1)", 0xFFFFFFFF}, {"lab(100 0 0)", 0xFFFFFFFF}, {"oklch(1 0 0)", 0xFFFFFFFF},
		// The example of https://www.w3.org/TR/css-color-5/#color-mix-percent-norm
		{"color-mix(in lch, purple, plum)", 0xFFAF5CAE}, {"color-mix(in lch, purple 30%, plum 30%)", 0x99AF5CAE},
		{"color-mix(in srgb, red, blue 25%)", 0xFFBF0040}, {"color-mix(in srgb, red 40%, transparent)", 0x66FF0000},
		{"color-mix(in hsl longer hue, red, lime)", 0xFF0000FF}, {"color-mix(in hsl, red, white)", 0xFFDF9F9F},
		{"color-mix(in srgb, red, lime, blue, black)", 0xFF404040}, {"color-mix(red, red)", 0xFFFF0000},
		{"rgb(from rebeccapurple r calc(g * 2) 0 / 50%)", 0x80666600}, {"hsl(from red calc(h + 120) s l)", 0xFF00FF00},
		{"oklch(from red l 0 h / calc(alpha / 2))", 0x80888888}, {"color(from #336699 srgb b g r)", 0xFF996633}, {"alpha(from teal / 0.5)", 0x80008080},
		{"contrast-color(navy)", 0xFFFFFFFF}, {"contrast-color(yellow)", 0xFF000000}, {"light-dark(red, blue)", 0xFFFF0000},
	}) {
		color, ok := css.color_parse(c.text)
		testing.expectf(t, ok && color == c.color, "%s: 0x%x", c.text, color)
	}
	for text in ([]string{"", "#", "#12", "#12345", "#xyz", "rgb(1,2", "nocolor", "rgb(1, 2 3)", "rgb(1 2 3 4)", "rgb(1, 2, 3 / 4)", "hsl(1px 2% 3%)", "hsl(10% 2% 3%)", "lab(1, 2, 3)",
		"color(1 2 3)", "color(lab 1 2 3)", "color(srgb 1 2)", "color-mix(in srgb, red)x", "color-mix(in nowhere, red, blue)", "color-mix(in srgb red, blue)",
		"color-mix(in srgb longer hue, red, blue)", "color-mix(in srgb, red -1%, blue)", "color-mix(in srgb, red blue)", "color-mix(in srgb, red,)",
		"rgb(r g b)", "rgb(from red, 1, 2, 3)", "rgb(from red l g b)", "alpha(from red)", "alpha(red / 1)", "contrast-color()"}) {
		_, ok := css.color_parse(text)
		testing.expectf(t, !ok, "%q", text)
	}
}

// Those that need the element, and those between the colors of a gradient
// https://www.w3.org/TR/css-color-4/#currentcolor-color https://www.w3.org/TR/css-images-4/#coloring-gradient-line
@(test)
css_makes_colors_of_others :: proc(t: ^testing.T) {
	c := css_read(CSS_PAGE, `#box{--c:#00f;color:red;background-color:color-mix(in srgb,currentcolor 50%,var(--c));border-left:1px solid rgb(from currentcolor 0 r 0);
		background-image:linear-gradient(in hsl,red,lime)}`)
	s := css_style(c, "box")
	testing.expect_value(t, s.color[.Background_Color], 0xFF800080)
	testing.expect_value(t, s.color[.Border_Left_Color], 0xFF00FF00)
	at_half :: proc(c: ^css.Sheets, s: ^css.Style, text: string) -> u32 {
		at := c.used
		c.used += copy(c.bytes[c.used:], text)
		g, _ := css.gradient_read(c, s, {u32(at), u32(len(text))}, {100, 100})
		return css.gradient_color(&g, 0.5)
	}
	near :: proc(a, b: u32) -> bool {
		off := 0
		for shift in ([]u32{0, 8, 16, 24}) {
			off = max(off, abs(int(a >> shift & 255) - int(b >> shift & 255)))
		}
		return off <= 3
	}
	for one in ([]struct{text: string, color: u32}{
		{"linear-gradient(red, lime)", 0xFF808000}, {"linear-gradient(in hsl, red, lime)", 0xFFFFFF00}, {"linear-gradient(to right in hsl longer hue, red, lime)", 0xFF0000FF},
		{"linear-gradient(in srgb-linear to right, red, lime)", 0xFFBCBC00}, {"linear-gradient(currentcolor, transparent)", 0x80FF0000},
		{"linear-gradient(color(srgb 1 0 0), blue)", 0xFF8C53A2}, {"linear-gradient(in oklab, red, blue)", 0xFF8C53A2},
		{"linear-gradient(in srgb, color(srgb 1 0 0), blue)", 0xFF800080}, {"radial-gradient(circle in hsl at center, red, lime)", 0xFFFFFF00},
	}) {
		color := at_half(c, s, one.text)
		testing.expectf(t, near(color, one.color), "%s: 0x%x", one.text, color)
	}
}

// https://www.w3.org/TR/css-text-decor-4/#line-decoration
@(test)
css_reads_lines_at_text :: proc(t: ^testing.T) {
	LINES :: css.Decoration
	for one in ([]struct{sheet: string, lines: bit_set[LINES; u8], look: css.Line_Look, under: f32}{
		{"#box{color:red;text-decoration:underline}", {.Underline}, {color = 0xFFFF0000, is_auto = {.Thick, .Offset}, offset = css.UNDER_AUTO, size = 16}, css.UNDER_AUTO},
		{"#box{text-decoration:3px wavy #00f overline line-through}", {.Overline, .Through}, {color = 0xFF0000FF, has_color = true, style = .Wavy, thick = 3, is_auto = {.Offset}, offset = css.UNDER_AUTO, size = 16}, css.UNDER_AUTO},
		{"body{text-underline-offset:4px}#box{font-size:20px;text-decoration-line:underline;text-decoration-thickness:10%}", {.Underline}, {color = 0xFF000000, thick = 2, offset = 4, size = 20}, 4},
		{"body{text-decoration:underline;font-size:30px}#box{display:inline;font-size:10px;vertical-align:super}", {.Underline}, {color = 0xFF000000, is_auto = {.Thick, .Offset}, offset = css.UNDER_AUTO, size = 30, up = 10}, css.UNDER_AUTO},
		{"body{color:red;text-decoration:underline dotted}#box{color:blue}", {.Underline}, {color = 0xFFFF0000, style = .Dotted, is_auto = {.Thick, .Offset}, offset = css.UNDER_AUTO, size = 16}, css.UNDER_AUTO},
		{"#box{text-decoration:underline;text-decoration:underline underlined;text-decoration-color:transparent;text-decoration-style:round}", {.Underline}, {color = 0, has_color = true, is_auto = {.Thick, .Offset}, offset = css.UNDER_AUTO, size = 16}, css.UNDER_AUTO},
	}) {
		s := css_style(css_read(CSS_PAGE, one.sheet), "box")
		testing.expectf(t, s.decoration == one.lines && s.look == one.look && s.under == one.under, "%s: %v %v %v", one.sheet, s.decoration, s.look, s.under)
	}
	c := css_read(CSS_PAGE, "body{text-shadow:1px 2px 3px red,-1px 0 currentcolor}#box{color:blue}")
	all: [css.SHADOWS_MOST]css.Shadow
	count := css.text_shadows_of(c, css_style(c, "box"), &all)
	testing.expect(t, count == 2 && all[0] == {color = 0xFFFF0000, x = 1, y = 2, blur = 3} && all[1] == {color = 0xFF0000FF, x = -1})
	c = css_read(CSS_PAGE, "body{text-shadow:1px 2px red}#box{text-shadow:none}")
	testing.expect(t, css.text_shadows_of(c, css_style(c, "box"), &all) == 0)
}

@(test)
css_survives_damage :: proc(t: ^testing.T) {
	SHEET :: `@media (min-width:1px){.x,p:not(#a):nth-child(2n+1){margin:calc(1px + 2%) auto;color:rgb(1 2 3)}} @layer a{div:has(>p){--v:1px;width:var(--v)}} ` +
	         `#box{display:grid;grid-template-columns:repeat(auto-fill,minmax(10px,1fr)) [a];background:url(x) linear-gradient(red,blue)} p::before{content:"\41"} @property --v{syntax:"*";inherits:false;initial-value:1px}`
	dice: Dice
	for round in 0 ..< 1000 {
		bytes := slice.clone(transmute([]u8)string(SHEET), context.temp_allocator)
		if round < len(SHEET) {
			bytes = bytes[:round]
		} else {
			damage(&dice, bytes)
		}
		c := css_read(CSS_PAGE, string(bytes))
		s := css_style(c, "box")
		tracks: [16]css.Track
		count, _ := css.tracks_read(c, s, css.rare_of(c, s).columns, 350, 10, tracks[:])
		testing.expect(t, count <= len(tracks) && c.style_count <= len(c.styles))
		free_all(context.temp_allocator)
	}
}

// Every letter is 8 pixels wide and 16 high.
layout_read :: proc(text: string, sheet := "") -> ^layout.Layout {
	allocator := context.temp_allocator
	l := new(layout.Layout, allocator)
	l.c = css_read(text, strings.concatenate({"p{margin:0;display:block} div,html,body{display:block} table{display:table} td{display:table-cell} ", sheet}, allocator))
	l.d = l.c.d
	l.measure = proc "contextless" (_: rawptr, _: ^css.Style, text: string) -> f32 {
		return f32(8 * len(text))
	}
	l.metrics = proc "contextless" (_: rawptr, _: ^css.Style) -> (ascent, descent: f32) {
		return 12, 4
	}
	l.picture_size = proc "contextless" (_: rawptr, _: html.Id) -> (w, h: f32, loose, ok: bool) {
		return
	}
	l.boxes = make([]layout.Box, 2048, allocator)
	l.items = make([]layout.Item, 2048, allocator)
	l.frags = make([]layout.Frag, 1 << 14, allocator)
	l.outs = make([]layout.Out, 1 << 14, allocator)
	l.floats = make([]layout.Float, 1024, allocator)
	l.columns = make([]f32, 1 << 18, allocator)
	l.waiting = make([]u32, 256, allocator)
	l.frames = make([]layout.Frame, 256, allocator)
	l.texts = make([]u8, 1 << 14, allocator)
	l.width, l.height = 800, 600
	layout.page_lay(l)
	return l
}

// Boxes in each other that each want to be laid out again: twice as much with each level, if nothing ends it. It is the
// work that is counted. 18 levels without an end still are done after a moment, and fail.
@(test)
layout_ends :: proc(t: ^testing.T) {
	Nest :: struct {
		open, close: string,
	}
	FLOATS :: `<i style="float:left;width:1px;height:5px"></i><i style="float:left;clear:left;width:3px;height:900px"></i>`
	for nest in ([]Nest{
		{FLOATS + `<div style="overflow:hidden">`, `</div>`},
		{FLOATS + `<div style="overflow:hidden"><div><div>`, `</div></div></div>`},
		{`<div style="display:flex;font-size:.95em"><p style="height:50em"></p>`, `</div>`},
		{`<div style="display:grid;grid-template-columns:auto auto;font-size:.95em"><p style="height:50em"></p>`, `</div>`},
		{`<div style="display:grid;height:100%">`, `</div>`},
		{`<div style="display:flex;flex-direction:column;flex-grow:1;min-height:900px">`, `</div>`},
		{`<div style="display:flex"><div style="display:flex;flex-direction:column;flex:1"><i style="height:100%"></i>`, `</div></div>`},
		{`<div style="display:flex;flex-flow:column wrap;max-height:900px;height:90%"><p style="height:50%"></p>`, `</div>`},
		{FLOATS + `<div style="overflow:hidden"><div style="display:grid;height:100%">`, `</div></div>`},
	}) {
		for depth in ([]int{4, 18}) {
			page := strings.concatenate({
				"<!DOCTYPE html>", strings.repeat(nest.open, depth, context.temp_allocator), "some words in the middle",
				strings.repeat(nest.close, depth, context.temp_allocator),
			}, context.temp_allocator)
			l := layout_read(page)
			once := l.box_count + l.item_count + l.text_used
			testing.expectf(t, !l.cut && l.laid >= depth, "%s: only %d of %d", nest.open, l.laid, l.box_count)
			testing.expectf(t, l.laid <= (layout.REPEATS_MOST + 2) * once, "%s, %d deep: %d for a page of %d", nest.open, depth, l.laid, once)
			free_all(context.temp_allocator)
		}
	}
}

// https://www.w3.org/TR/css-content-3/#quotes and https://drafts.csswg.org/css-lists-3/#inheriting-counters
@(test)
layout_writes_quotes_and_counters :: proc(t: ^testing.T) {
	SHEET :: `q{quotes:"<" ">" "(" ")"} q.auto{quotes:auto} q.none{quotes:none} i{counter-increment:c} i::before{content:counter(c)} u::before{content:counters(c,".")}`
	for c in ([][2]string{
		{"<q>a<q>b<q>c</q></q></q><q>d</q>", "<a(b(c))><d>"}, {"<q class=auto>a<q class=auto>b</q></q>", "\u201Ca\u2018b\u2019\u201D"}, {"<q class=none>a</q>", "a"},
		{"<p><i></i><i></i><i style=counter-reset:c></i><i></i></p><i></i>", "12121"}, {"<div style=counter-reset:c><div style=counter-reset:c><u></u></div><u></u></div>", "0.00.0"},
	}) {
		l := layout_read(c[0], SHEET)
		testing.expectf(t, string(l.texts[:l.text_used]) == c[1], "%s: %q", c[0], string(l.texts[:l.text_used]))
	}
}

// https://encoding.spec.whatwg.org/#names-and-labels
@(test)
html_reads_old_encodings :: proc(t: ^testing.T) {
	for c in ([]struct {label, bytes, text: string}{
		{"UTF-8", "a\r\n\u00E9\xFFb\r", "a\n\u00E9\uFFFDb\n"}, {"latin1", "\x80\xE9", "\u20AC\u00E9"}, {"windows-1251", "\xCF\xF0", "\u041F\u0440"},
		{"koi8-r", "\xF0\xD2", "\u041F\u0440"}, {" 'ISO-8859-2' ", "\xB1", "\u0105"}, {"iso-8859-7;", "\xE1", "\u03B1"},
		{"utf-16", "a\x00\r\x00\n\x00\x3D\xD8\x00\xDE\x00\xD8z", "a\n\U0001F600\uFFFD\uFFFD"}, {"utf-16be", "\x00a\x00\r\x00\n\x20\xAC", "a\n\u20AC"},
	}) {
		into: [64]u8
		count, cut := charset.decode(into[:], transmute([]u8)c.bytes, charset.find(c.label))
		testing.expectf(t, string(into[:count]) == c.text && !cut, "%s: %q", c.label, string(into[:count]))
		count, cut = charset.decode(into[:1], transmute([]u8)c.bytes, charset.find(c.label))
		testing.expectf(t, count <= 1 && cut, "%s: there is no room", c.label)
	}
}

// https://www.w3.org/TR/css-overflow-3/#text-overflow and https://www.w3.org/TR/css-overflow-4/#webkit-line-clamp. The dots
// are 24 pixels wide here, as three letters, and a line has 80.
@(test)
layout_cuts_with_dots :: proc(t: ^testing.T) {
	SHEET :: "#box{width:80px;overflow:hidden;line-height:16px} .t{white-space:nowrap;text-overflow:ellipsis} .c{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2} i,b{display:inline-block;width:40px;height:16px;vertical-align:top}"
	for c in ([]struct{class, page, text: string, high: f32}{
		{"t", "0123456789", "0123456789", 16}, {"t", "0123456789a", "0123456\u2026", 16}, {"t", "012 <a>456 89</a> bc", "012456\u2026", 16},
		{"t", "\u00E9\u00E9\u00E9\u00E9\u00E9\u00E9", "\u00E9\u00E9\u00E9\u2026", 16}, {"t", "<i></i>0123456", "01\u2026", 16}, {"t", "01234<i></i>x", "01234\u2026", 16},
		{"t", "<img alt=''><i style=width:90px></i>x", "\u2026", 16}, {"t", "01234567<br>0123456789abc", "01234567|0123456\u2026", 32}, {"t", "<a>01234</a><a>56789</a><a>abc</a>", "0123456\u2026", 16},
		{"t' style='width:16px", "0123456789a", "0\u2026", 16}, {"t' style='overflow:visible", "0123456789a", "0123456789a", 16}, {"t' style='text-overflow:clip", "0123456789a", "0123456789a", 16},
		{"t", "<p>0123456789a</p>", "0123456789a", 16}, {"t' style='text-align:right", "0123456789a", "0123456\u2026", 16}, {"t' style='white-space:normal", "0123456789a bc", "0123456\u2026|bc", 32},
		{"t' style='display:flex", "0123456789a", "0123456789a", 16},
		{"c", "012345 012345", "012345|012345", 32}, {"c", "012345 012345 012345", "012345|012345\u2026|012345", 32}, {"c", "012345 0123456789 01", "012345|0123456\u2026|01", 32},
		{"c", "<p>012345<p>012345<p>012345<p>01", "012345|012345\u2026|012345|01", 32}, {"c", "<p style=margin:4px>012<p style=margin:4px>012<p>012", "012|012\u2026|012", 40},
		{"c' style='padding:5px", "012345 012345 012345", "012345|012345\u2026|012345", 42}, {"c' style='height:50px", "012345 012345 012345", "012345|012345\u2026|012345", 50},
		{"c", "012 <span style=display:inline-block>1<br>2<br>3</span>", "012|1|2|3", 48}, {"c' style='-webkit-line-clamp:none", "012345 012345 012345", "012345|012345|012345", 48},
		{"c' style='display:block", "012345 012345 012345", "012345|012345|012345", 48}, {"c' style='-webkit-line-clamp:1", "012345 012345", "012345\u2026|012345", 16},
		{"c' style='-webkit-box-orient:horizontal", "<p>01</p><p>01</p>", "0101", 16}, {"c' style='-webkit-line-clamp:none", "<p>01</p><p>01</p>", "01|01", 32},
		{"t c' style='-webkit-line-clamp:1", "0123456789a b", "0123456\u2026", 16}, {"c' style='-webkit-line-clamp:3", "012345 012345", "012345|012345", 32},
	}) {
		page := strings.concatenate({"<!DOCTYPE html><div id=box class='", c.class, "'>", c.page, "</div>"}, context.temp_allocator)
		l := layout_read(page, SHEET)
		found := strings.builder_make(context.temp_allocator)
		y, end := f32(-1), f32(0)
		for out in l.outs[:l.out_count] {
			if out.kind != .Text {
				continue
			}
			if y >= 0 && out.y != y && out.y + out.baseline != end {
				strings.write_string(&found, "|")
			}
			y, end = out.y, out.y + out.baseline
			strings.write_string(&found, out.text)
		}
		high := f32(0)
		for box in l.boxes[1:l.box_count] {
			if name, _ := html.attr(l.d, box.node, "id"); name == "box" {
				high = box.h
			}
		}
		testing.expectf(t, strings.to_string(found) == c.text && high == c.high, "%s: %q, %f high", page, strings.to_string(found), high)
		free_all(context.temp_allocator)
	}
	for wide in 0 ..< 100 { // Never more than there is room for, but for one letter
		l := layout_read(fmt.tprintf("<!DOCTYPE html><div id=box class=t style=width:%dpx>a\u00E9b\u20ACc\U0001F600def</div>", wide), SHEET)
		sum := 0
		for out in l.outs[:l.out_count] {
			sum += len(out.text) if out.kind == .Text else 0
		}
		testing.expectf(t, 8 * sum <= max(wide, 32), "%d: %d", wide, 8 * sum)
	}
}

// Rows without a table get one, with a style of its own. A page is laid out again for each picture that comes.
@(test)
layout_keeps_no_styles :: proc(t: ^testing.T) {
	l := layout_read("<!DOCTYPE html><div style=display:table-row>1</div>")
	count := l.c.style_count
	for _ in 0 ..< 3 {
		layout.page_lay(l)
	}
	testing.expectf(t, l.c.style_count == count && count > l.c.made_count, "%d, then %d", count, l.c.style_count)
}

// https://www.w3.org/TR/css-pseudo-4/#first-letter-pattern
@(test)
layout_finds_first_letters :: proc(t: ^testing.T) {
	for c in ([][2]string{
		{"word", "w"}, {"(w)ord", "(w)"}, {"-w-ord", "-w"}, {"\u00ABword", "\u00ABw"}, {"e\u0301t\u00E9", "e\u0301"}, {"<b>word</b>", "w"},
		{"\"<b>w</b>ord", "\"w"}, {"<br>word", ""}, {"<img alt=x>word", ""}, {"<i style=float:left>x</i>word", "w"}, {"<p>word</p>", "w"},
		{"<div style=display:inline-block>x</div>word", ""}, {"<p></p>word", "w"}, {"<table><td>word</table>", ""},
	}) {
		l := layout_read(strings.concatenate({"<!DOCTYPE html><div id=box>", c[0], "</div>"}, context.temp_allocator), "#box::first-letter{color:#123456}")
		found := strings.builder_make(context.temp_allocator)
		for out in l.outs[:l.out_count] {
			if out.kind == .Text && l.c.styles[out.style].color[.Color] == 0xFF123456 {
				strings.write_string(&found, out.text)
			}
		}
		testing.expectf(t, strings.to_string(found) == c[1], "%s: %q", c[0], strings.to_string(found))
	}
}

// https://www.w3.org/TR/CSS22/visuren.html#bfc-next-to-float
@(test)
layout_goes_beside_floats :: proc(t: ^testing.T) {
	// The second float is further down than the box begins, and is in its way all the same.
	l := layout_read(`<!DOCTYPE html><body style="margin:0"><i style="float:left;width:10px;height:5px"></i><i style="float:left;clear:left;width:30px;height:90px"></i><div id=box style="overflow:hidden;height:50px"></div>`)
	for b in l.boxes[1:l.box_count] {
		if value, ok := html.attr(l.d, b.node, "id"); ok && value == "box" {
			testing.expectf(t, b.x == 30 && b.y == 0 && b.w == 770, "%v %v %v", b.x, b.y, b.w)
		}
	}
}
