package css

// How elements look if the page does not say. After https://html.spec.whatwg.org/multipage/rendering.html
// Our choice: text without a font is in Liberation Sans, and form controls are as large as the text around them.
// What stands over a text is half as large: https://www.w3.org/TR/css-ruby-1/#default-stylesheet
// With dir=auto, each paragraph of an element says for itself which way it runs, and not the first one for all.
@(private)
DEFAULTS :: `
area, base, basefont, datalist, head, link, meta, noembed, noframes, param, rp, script, style, template, title, dialog,
source, track, audio, [hidden], input[type=hidden i] { display: none }
[popover]:not(:popover-open):not(dialog[open]) { display: none }
dialog:popover-open { display: block }
[popover] { position: fixed; inset: 0; width: fit-content; height: fit-content; margin: auto; border: solid; padding: 0.25em;
overflow: auto; color: CanvasText; background-color: Canvas }
html, body, address, blockquote, center, div, figure, figcaption, footer, form, header, hr, legend, listing, main, p,
plaintext, pre, xmp, article, aside, h1, h2, h3, h4, h5, h6, hgroup, nav, section, search, dir, dd, dl, dt, menu, ol, ul,
details, summary, fieldset, optgroup, frameset, frame { display: block }
slot { display: contents }
body { margin: 8px }
p, dl, blockquote, figure, listing, plaintext, pre, xmp, dir, menu, ol, ul { margin-block: 1em }
blockquote, figure { margin-inline: 40px }
address, cite, dfn, em, i, var { font-style: italic }
b, strong, th, h1, h2, h3, h4, h5, h6 { font-weight: bold }
h1 { font-size: 2em; margin-block: 0.67em }
h2 { font-size: 1.5em; margin-block: 0.83em }
h3 { font-size: 1.17em; margin-block: 1em }
h4 { margin-block: 1.33em }
h5 { font-size: 0.83em; margin-block: 1.67em }
h6 { font-size: 0.67em; margin-block: 2.33em }
dir, menu, ol, ul { padding-inline-start: 40px }
dir dir, dir menu, dir ul, menu dir, menu menu, menu ul, ol dir, ol menu, ol ul, ul dir, ul menu, ul ul, ol ol, ul ol,
dl dl, dl ol, dl ul, ol dl, ul dl { margin-block: 0 }
li { display: list-item }
summary { display: block }
details > summary { display: list-item; list-style: disclosure-closed inside }
details[open] > summary { list-style-type: disclosure-open }
ol { list-style-type: decimal }
dir, menu, ul { list-style-type: disc }
ol ul, ul ul, menu ul { list-style-type: circle }
ol ol ul, ol ul ul, ul ol ul, ul ul ul { list-style-type: square }
dd { margin-inline-start: 40px }
code, kbd, listing, plaintext, pre, samp, tt, xmp { font-family: monospace; text-autospace: no-autospace }
code, kbd, samp, tt, pre, listing, plaintext, xmp { font-size: 0.875em }
pre code, pre kbd, pre samp, pre tt { font-size: 1em }
listing, plaintext, pre, xmp { white-space: pre }
big { font-size: larger }
small, sub, sup { font-size: smaller }
ruby { display: ruby }
rb { display: ruby-base }
rt { display: ruby-text }
rtc { display: ruby-text-container }
rt, rtc { font-size: 50%; text-emphasis: none; text-indent: 0 }
rtc > rt { font-size: inherit }
sub { vertical-align: sub }
sup { vertical-align: super }
mark { background: yellow; color: black }
q::before { content: open-quote }
q::after { content: close-quote }
s, strike, del { text-decoration: line-through }
u, ins { text-decoration: underline }
abbr[title], acronym[title] { text-decoration: underline }
:link { color: #0000ee; text-decoration: underline }
:visited { color: #551a8b; text-decoration: underline }
nobr, td[nowrap], th[nowrap] { white-space: nowrap }
center { text-align: center }
hr { color: gray; border: 1px inset; margin-block: 0.5em; margin-inline: auto; overflow: hidden }
table { display: table; box-sizing: border-box; border-spacing: 2px; text-indent: 0 }
caption { display: table-caption; text-align: center }
colgroup { display: table-column-group }
col { display: table-column }
tr { display: table-row; vertical-align: inherit }
thead { display: table-header-group; vertical-align: middle }
tbody { display: table-row-group; vertical-align: middle }
tfoot { display: table-footer-group; vertical-align: middle }
td, th { display: table-cell; padding: 1px; vertical-align: inherit }
th { text-align: center }
fieldset { margin-inline: 2px; border: 2px groove #c0c0c0; padding-block: 0.35em 0.625em; padding-inline: 0.75em }
legend { padding-inline: 2px }
img, video, canvas, svg, object, embed, iframe, math { display: inline-block }
math { writing-mode: horizontal-tb !important }
video { object-fit: contain }
input, select, button, textarea { display: inline-block; font-size: 13px; color: black; text-indent: 0; line-height: normal;
text-align: start; font-weight: normal; font-style: normal; margin: 0 1px }
input, select, textarea { background: white; border: 1px solid #767676; padding: 2px 3px }
input[type=submit i], input[type=reset i], input[type=button i], input[type=file i], button { background: #efefef; border: 1px solid #767676;
padding: 2px 8px; text-align: center; border-radius: 3px }
input[type=checkbox i], input[type=radio i] { margin: 3px 4px; padding: 0; box-sizing: border-box; width: 13px; height: 13px }
input[type=radio i] { border-radius: 7px }
input[type=image i] { border: 0; padding: 0; background: none }
textarea { font-family: monospace; white-space: pre-wrap }
input:disabled, select:disabled, button:disabled, textarea:disabled { color: #808080 }
optgroup, option { display: block }
address, blockquote, center, dialog, div, figure, figcaption, footer, form, header, hr, legend, listing, main, p, plaintext, pre,
search, summary, xmp, article, aside, h1, h2, h3, h4, h5, h6, hgroup, nav, section, table, caption, colgroup, col, thead,
tbody, tfoot, tr, td, th, dir, dd, dl, dt, menu, ol, ul, li, output, input, select, button, textarea { unicode-bidi: isolate }
bdi, [dir=auto i] { unicode-bidi: plaintext }
[dir=ltr i] { direction: ltr; unicode-bidi: isolate }
[dir=rtl i] { direction: rtl; unicode-bidi: isolate }
bdo, bdo[dir] { unicode-bidi: isolate-override }
`

// https://html.spec.whatwg.org/multipage/rendering.html#tables-2 and what else is only for old pages
@(private)
DEFAULTS_QUIRKS :: `
table { font-weight: initial; font-style: initial; font-size: initial; line-height: initial; white-space: initial; text-align: initial }
`
