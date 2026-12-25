package tests

import "core:strings"
import "core:testing"
import "lib:feed"

// What the page has for the entries, or for all of it, without the looks in front
@(private = "file")
page_of :: proc(t: ^testing.T, data: string, loc := #caller_location) -> string {
	into := make([]u8, 8 * len(data) + 2000, context.temp_allocator)
	count, ok := feed.page_make(transmute([]u8)data, into)
	testing.expect(t, ok && feed.is_feed(transmute([]u8)data), loc = loc)
	page := string(into[:count])
	return page[strings.index(page, "<h1>"):]
}

// The example of RFC 4287, 1.1, with an author in front of the entry whose name is not one of the feed
@(test)
feed_of_atom :: proc(t: ^testing.T) {
	testing.expect_value(t, page_of(t, `<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">

  <title>Example Feed</title>
  <link href="http://example.org/"/>
  <updated>2003-12-13T18:30:02Z</updated>
  <author>
    <name>John Doe</name>
  </author>
  <id>urn:uuid:60a76c80-d399-11d9-b93C-0003939e0af6</id>

  <entry>
    <title>Atom-Powered Robots Run Amok</title>
    <link href="http://example.org/2003/12/13/atom03"/>
    <id>urn:uuid:1225c695-cfb8-4ebb-aaaa-80da344efa6a</id>
    <updated>2003-12-13T18:30:02Z</updated>
    <summary>Some text.</summary>
  </entry>

</feed>`), `<h1>Example Feed</h1><article><h2><a href="http://example.org/2003/12/13/atom03">Atom-Powered Robots Run Amok</a></h2><p class=when>2003-12-13T18:30:02Z</p><div>Some text.</div></article>`)

	// RFC 4287, 3.1.1 to 3.1.1.3: how a text is meant. Without a type, it is one without any HTML.
	Case :: struct {
		title, wanted: string,
	}
	for c in ([]Case {
		{`<title type="text">Less: &lt;</title>`, `Less: &lt;`},
		{`<title type="html">Less: &lt;em> &amp;lt; &lt;/em></title>`, `Less:  &lt; `},
		{`<title type="xhtml"><div>Less: <em> &lt; </em></div></title>`, `Less:  &lt; `},
		{`<title>The &lt;table&gt; element &amp;amp; more</title>`, `The &lt;table> element &amp;amp; more`},
		{`<title type="text"><![CDATA[a <b> & c]]></title>`, `a &lt;b> &amp; c`},
	}) {
		page := page_of(t, strings.concatenate({`<feed><entry>`, c.title, `</entry></feed>`}, context.temp_allocator))
		testing.expect_value(t, page, strings.concatenate({`<h1></h1><article><h2>`, c.wanted, `</h2><div></div></article>`}, context.temp_allocator))
	}

	// The longer text wins, and the link that is no `self` or `enclosure`. RFC 4287, 4.1.3, 4.2.7.2
	testing.expect_value(t, page_of(t, `<feed><subtitle type="html">A &lt;em&gt;lot&lt;/em&gt;</subtitle><entry><link rel="self" href="s"/><link rel='enclosure' href='e'/>
<link rel="alternate" type="text/html" href='http://a/?b=1&amp;c="2"'/><link href="late"/><summary>x &lt; y</summary>
<content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>1 &lt; 2 <a href="q">w</a></p></div></content>
<source><title>Another feed</title></source></entry></feed>`),
		`<h1></h1><p>A <em>lot</em><article><h2><a href="http://a/?b=1&amp;c=2">Untitled</a></h2><div><div xmlns="http://www.w3.org/1999/xhtml"><p>1 &lt; 2 <a href="q">w</a></p></div></div></article>`)
	testing.expect(t, strings.contains(page_of(t, `<feed><entry><summary>x &lt;b> &amp;amp;</summary></entry></feed>`), `<div>x &lt;b> &amp;amp;</div>`))
	testing.expect(t, strings.contains(page_of(t, `<feed><entry><summary type="html">&lt;a href&#x3D;&#34;q&#x22;&#062;w&#233;&eacute;</summary></entry></feed>`), `<div><a href="q">w&#233;&eacute;</div>`)) // any number can stand for ASCII
	testing.expect(t, strings.contains(page_of(t, `<feed><entry><summary>x</summary><content type="xhtml"><div><img src="p"/></div></content></entry></feed>`), `<div><div><img src="p"/></div></div>`))
	testing.expect(t, strings.contains(page_of(t, `<feed><entry><summary>x</summary><content><p>y</p></content></entry></feed>`), `<div>x</div>`))
	// Elements are Atom by their namespace, so a prefix can stand in front of all of them. RFC 4287, 1.2
	testing.expect_value(t, page_of(t, `<a:feed xmlns:a="http://www.w3.org/2005/Atom"><a:title>All</a:title><a:entry><a:title>One &lt;</a:title><a:link href="http://a/"/><m:title>no</m:title>
<a:author><a:name>x</a:name></a:author><a:content type="html">&lt;p&gt;y&#38;#160;&#160;&lt;/p&gt;</a:content></a:entry></a:feed>`),
		`<h1>All</h1><article><h2><a href="http://a/">One &lt;</a></h2><div><p>y&#160;&#160;</p></div></article>`)
}

// https://www.rssboard.org/rss-specification
@(test)
feed_of_rss :: proc(t: ^testing.T) {
	testing.expect_value(t, page_of(t, `<!DOCTYPE rss [<!ENTITY a "<b><item></item>">]><!-- <item> --><rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/"><channel>
<image><title>Logo</title><url>l.png</url></image><title>News &amp;amp; more</title><atom:link href="http://a/feed" rel="self"/><link>http://a/</link><description>All &lt;b&gt;of&lt;/b&gt; it</description>
<item><media:title>no</media:title><title><![CDATA[One <b>bold</b> & 1 < 2]]></title><link> http://a/1?x=1&amp;y=2
</link><description>short</description><content:encoded><![CDATA[<p>long</p>]]></content:encoded><pubDate>Sat, 07 Sep 2002 09:42:31 GMT</pubDate></item>
<item><guid>http://a/2</guid><description>&lt;p&gt;two&lt;/p&gt; &amp;lt;</description></item>
<item><guid isPermaLink="false">http://a/3</guid><title>It&apos;s three</title></item>
</channel></rss>`), `<h1>News &amp; more</h1><p>All <b>of</b> it<article><h2><a href="http://a/1?x=1&amp;y=2">One bold & 1 &lt; 2</a></h2><p class=when>Sat, 07 Sep 2002 09:42:31 GMT</p><div><p>long</p></div></article>` +
		`<article><h2><a href="http://a/2">Untitled</a></h2><div><p>two</p> &lt;</div></article><article><h2>It's three</h2><div></div></article>`)

	// "]]>" within CDATA has to be written as two of them, and a comment can stand anywhere.
	// https://www.w3.org/TR/xml/#sec-cdata-sect
	testing.expect_value(t, page_of(t, `<rss><item><title>One <!-- not this -->&lt; <![CDATA[two]]> three</title><link><!-- x --><![CDATA[http://a/]]></link><description>
<![CDATA[if (a[b[0]]]]><![CDATA[>1) x;]]><b>child</b> end</description></item></rss>`),
		`<h1></h1><article><h2><a href="http://a/">One &lt; two three</a></h2><div>` + "\n" + `if (a[b[0]]>1) x; end</div></article>`)
}

// Cut anywhere, changed anywhere, and with too little room: whole entries or none, and never more than there is room for.
@(test)
feed_that_is_damaged :: proc(t: ^testing.T) {
	d: Dice
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "<?xml version='1.0'?><!DOCTYPE rss []><rss><channel><title>T</title>")
	for _ in 0 ..< 8 {
		strings.write_string(&b, "<item><title>A &lt; <![CDATA[b]]></title><link>http://a/</link><guid isPermaLink='true'>http://b</guid><!-- c --><description type='xhtml'><p>d</p></description></item>")
	}
	strings.write_string(&b, "</channel></rss>")
	clean := strings.to_string(b)
	whole := page_of(t, clean)
	testing.expect_value(t, strings.count(whole, "</article>"), 8)
	into := make([]u8, 4096, context.temp_allocator)
	for size in 0 ..= len(clean) {
		count, ok := feed.page_make(transmute([]u8)clean[:size], into)
		testing.expect(t, ok)
		// The last entry is ended where the file ends.
		testing.expect(t, strings.count(string(into[:count]), "<article>") == strings.count(clean[:size], "<item>"))
	}
	for room in 0 ..= 1200 {
		into[room] = 0xAA
		count, ok := feed.page_make(transmute([]u8)clean, into[:room])
		page := string(into[:count])
		testing.expect(t, count <= room && into[room] == 0xAA)
		testing.expect(t, strings.count(page, "<article>") == strings.count(page, "</article>"))
		testing.expect(t, !ok || strings.has_suffix(page, whole))
	}
	for _ in 0 ..< 5000 {
		bytes := transmute([]u8)strings.clone(clean, context.temp_allocator)
		damage(&d, bytes)
		feed.is_feed(bytes)
		feed.page_make(bytes, into)
	}
	for not in ([]string{"", "<", "<html><body>", "<!-- <rss> -->", "rss", "<?rss?>", "</rss>"}) {
		testing.expect(t, !feed.is_feed(transmute([]u8)not))
	}
}
