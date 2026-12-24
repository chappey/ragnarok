// The source of ragnarok_guide.pdf:
//   typst compile --ignore-system-fonts --font-path userspace/lib/font --creation-timestamp 0 ragnarok_guide.typ
#set document(title: "The Ragnarök Guide", author: "Ragnarök", date: none)
#set page(paper: "a5", margin: (x: 16mm, y: 17mm), numbering: "1")
#set text(font: "Liberation Sans", size: 9.5pt, fill: rgb("#24262b"))
#set par(leading: 0.68em, spacing: 1em)
#set heading(numbering: "1.1")
#show heading.where(level: 1): it => block(above: 0pt, below: 1em)[#text(17pt, fill: rgb("#b8431c"), it)]
#show heading.where(level: 2): it => block(above: 1.3em, below: .7em)[#text(11.5pt, it)]
#show link: set text(fill: rgb("#1a5fb4"))
#show ref: set text(fill: rgb("#1a5fb4"))
#show raw: set text(font: "JetBrains Mono", size: 8.5pt)
#let key(body) = box(fill: rgb("#efe9dc"), inset: (x: 3pt), outset: (y: 2.5pt), radius: 2pt, raw(body))

#let triangle(x, y, color) = place(top + left, dx: x, dy: y, polygon(stroke: 5pt + color, (52pt, 0pt), (104pt, 90pt), (0pt, 90pt)))
#align(center)[
  #v(12mm)
  #box(width: 170pt, height: 150pt)[
    #triangle(48pt, 0pt, rgb("#ffbe46"))
    #triangle(48pt, 50pt, rgb("#f55f2d"))
    #triangle(4pt, 25pt, rgb("#6ecdf5"))
  ]
  #v(4mm)
  #text(26pt, weight: "regular")[The Ragnarök Guide]
  #v(1mm)
  #text(11pt, fill: rgb("#6f737a"))[The desktop, its keys, and its tools]
]
#v(8mm)
#outline(title: none, indent: 1.2em)
#v(1fr)
#text(8.5pt, fill: rgb("#6f737a"))[You are reading this in `read`. #key("Tab") shows the contents at the side, #key("/") finds words, and #key("i") turns dark and light around. Every blue word leads somewhere, and #key("Backspace") leads back.]
#pagebreak()

= The desktop <desktop>
New windows share the screen, so that none of them hides another. Each new one takes half of the place of the window that has the keys. There are ten workspaces, with their numbers at the left of the bar.

#figure(caption: [Three windows, and one that floats above them])[
  #box(width: 200pt, height: 118pt)[
    #place(rect(width: 200pt, height: 118pt, fill: rgb("#1e1f22"), radius: 3pt))
    #let window(x, y, w, h, name, edge) = place(dx: x, dy: y, rect(width: w, height: h, fill: rgb("#2b2d30"), stroke: 1pt + edge, radius: 2pt, inset: 4pt, text(7pt, fill: white, name)))
    #window(5pt, 5pt, 93pt, 96pt, "terminal", rgb("#4b5059"))
    #window(102pt, 5pt, 93pt, 46pt, "edit", rgb("#4b5059"))
    #window(102pt, 55pt, 93pt, 46pt, "read", rgb("#4b5059"))
    #window(62pt, 34pt, 70pt, 40pt, "calc", rgb("#57aaf7"))
    #for i in range(5) { place(dx: 6pt + i * 9pt, dy: 106pt, rect(width: 7pt, height: 7pt, radius: 1.5pt, fill: if i == 0 { rgb("#57aaf7") } else { rgb("#4b5059") })) }
  ]
]

== Four states of a window
A window can be large in two ways, and it can be away. These are easy to mix up:

#table(
  columns: (auto, 1fr),
  stroke: .5pt + rgb("#cfc8b8"),
  inset: 5pt,
  fill: (_, y) => if y == 0 { rgb("#efe9dc") },
  [Key], [What becomes of the window],
  key("Super+M"), [_Minimized_: it is away, but it runs on. #key("Super+Shift+M") shows those.],
  key("Super+Shift+F"), [_Maximized_: all of the screen but the bar.],
  key("Super+F"), [_Full screen_: the bar goes as well.],
  key("Super+V"), [_Floating_: above the others. Drag it with #key("Super") and the left button, and change its size with the right one.],
)
The same key once more takes each of them back. All the other keys are in @keys.
#pagebreak()

= Keys <keys>
#table(
  columns: (auto, 1fr),
  stroke: (x, y) => (bottom: .5pt + rgb("#cfc8b8")),
  inset: (x: 5pt, y: 4.5pt),
  key("Super+R"), [The launcher: apps, files that begin with `/`, sums that begin with `=`],
  key("Super+Q"), [A terminal],
  key("Super+E"), [The files],
  key("Super+C"), [Closes the window],
  key("Super+H J K L"), [The focus goes left, down, up, right],
  key("Super+1 .. 0"), [To a workspace, and with #key("Shift") the window goes there],
  key("Alt+Tab"), [From window to window, the last one first],
  key("Super+S"), [Saves a picture of the screen, and with #key("Shift") of a part of it],
  key("Super+N"), [What programs had to say],
  key("Super+/"), [All of the keys],
)

== In most apps
#key("j") and #key("k") go down and up, #key("g") and #key("G") to the start and the end, #key("/") finds, and #key("q") closes.
#pagebreak()

= Tools <tools>
In a terminal, `help` lists everything, and `help grep` tells about one of them. A line can have up to four tools with `|` between them:

#block(fill: rgb("#1e1f22"), inset: 9pt, radius: 3pt, width: 100%)[
  #set text(fill: rgb("#ced0d6"))
  #raw("splash\npdf toc 1:/samples/ragnarok_guide.pdf\nwasm 1:/samples/mandel.wasm\ngrep -n water 1:/samples/before.txt | wc\nunzip 1:/samples/samples.zip 1:/out")
]

== Where a program gets its rights
No program can look around by itself. Somebody has to hand it each file, and that somebody must have held it before.

#align(center)[
  #box(width: 260pt, height: 82pt)[
    #let node(x, y, name, color) = place(dx: x, dy: y, rect(width: 62pt, height: 22pt, radius: 4pt, stroke: 1.2pt + color, fill: white, align(center + horizon, text(8.5pt, name))))
    #let arrow(x, y, dx, dy) = place(dx: x, dy: y, line(end: (dx, dy), stroke: 1pt + rgb("#6f737a")))
    #arrow(62pt, 41pt, 38pt, 0pt)
    #arrow(162pt, 41pt, 36pt, -26pt)
    #arrow(162pt, 41pt, 36pt, 26pt)
    #node(0pt, 30pt, "init", rgb("#f55f2d"))
    #node(100pt, 30pt, "terminal", rgb("#ffbe46"))
    #node(198pt, 3pt, "read", rgb("#6ecdf5"))
    #node(198pt, 57pt, "grep", rgb("#6ecdf5"))
  ]
]
`init` gives the terminal the disks. The terminal gives `read` one book, and `grep` one stream of text. Neither of the two can reach anything else.

Back to @desktop, or to the #link("https://typst.app")[program that set this book].
