// The source of apollo11_agc.pdf:
//   typst compile --ignore-system-fonts --font-path ../../userspace/lib/font --creation-timestamp 0 apollo11_agc.typ
// The times and heights are those of table 5-I and section 5 of the Apollo 11 Mission Report, MSC-00171. The heights
// between them are what the crew read out. The code, verbs, nouns and alarms are from the listing of Luminary 99.
#set document(title: "Apollo 11: The Guidance Computer and the Powered Descent", author: "Ragnarök, from documents of NASA", date: none)
#set page(paper: "a5", margin: (x: 15mm, top: 17mm, bottom: 16mm), numbering: "1", header: context {
  if counter(page).get().first() > 1 { text(7.5pt, fill: rgb("#6b7480"))[APOLLO 11 / LM-5 #h(1fr) FIELD REFERENCE] }
})
#set text(font: "Liberation Sans", size: 9.3pt, fill: rgb("#1f242b"))
#set par(leading: .65em, spacing: 1em)
#set heading(numbering: "1.1")
#let night = rgb("#101922")
#let gold = rgb("#c98a1b")
#let green = rgb("#5dff8f")
#let red = rgb("#c8402b")
#let blue = rgb("#1f5f99")
#let gray = rgb("#6b7480")
#show heading.where(level: 1): it => { (if it.body != [Program alarms] { pagebreak(weak: true) }) + block(above: 2em, below: 1em, text(16pt, fill: blue, it)) }
#show heading.where(level: 2): it => block(above: 1.4em, below: .7em, text(11pt, it))
#show link: set text(fill: blue)
#show ref: set text(fill: blue)
#show raw: set text(font: "JetBrains Mono", size: 7.2pt)
#show raw.where(block: true): it => block(fill: night, inset: 8pt, radius: 3pt, width: 100%, { set text(fill: rgb("#d7e2ea")); set par(leading: .5em); it })
#set table(stroke: (_, y) => (bottom: .5pt + rgb("#d0d7de")), inset: 4.3pt)
#show figure.caption: set text(8pt, fill: gray)
#let key(name, color: rgb("#3b4652"), w: 25pt) = box(width: w, height: 17pt, radius: 3pt, fill: color, align(center + horizon, text(6.5pt, fill: white, name)))

#grid(columns: (1fr, 1fr), column-gutter: 8mm,
  [
    #v(7mm)
    #text(9pt, fill: gold)[20 JULY 1969]
    #v(-1mm)
    #text(21pt, fill: blue)[Apollo 11]
    #v(-3mm)
    #text(12.5pt)[The Guidance Computer and the Powered Descent]
    #v(2mm)
    #text(9pt, fill: gray)[A field reference: what the crew typed, what the computer said, and the thirteen minutes in which both counted.]
  ],
  figure(image("eagle.jpg", width: 100%), numbering: none, caption: [_Eagle_ over the Moon, seen from _Columbia_. NASA, AS11-44-6581]),
)
#v(3mm)
#outline(title: none, indent: 1.2em)
#v(1fr)
#text(8pt, fill: gray)[Made from works of the United States government, which are in the public domain: the _Apollo 11 Mission Report_ (MSC-00171, November 1969), and the flown program _Luminary 99_ of 14 July 1969. Not a document of NASA.]

= The powered descent <descent>
At 102:33:05 hours of the mission the engine of _Eagle_ lit, 50 000 feet above the Moon. It burned until 102:45:40.

#let events = ((0, 50000), (345, 30000), (405, 21000), (462, 16000), (507, 7129), (554, 2500), (596, 750), (611, 540), (628, 350), (690, 100), (755, 0))
#let px(s) = 34pt + s / 755 * 284pt
#let py(f) = 182pt - f / 50000 * 160pt
#figure(caption: [Height over time. The dots are the heights in the report and in the talk of the crew])[
  #box(width: 334pt, height: 214pt)[
    #place(rect(width: 334pt, height: 214pt, radius: 4pt, fill: gradient.linear(rgb("#0b1118"), rgb("#1b2a38"), angle: 90deg)))
    #for f in (0, 10000, 20000, 30000, 40000, 50000) {
      place(line(start: (34pt, py(f)), end: (322pt, py(f)), stroke: .4pt + rgb("#33475a")))
      place(dx: 4pt, dy: py(f) - 3pt, box(width: 26pt, align(right, text(6.3pt, fill: rgb("#8fa3b5"))[#if f == 0 { "0 ft" } else { str(calc.quo(f, 1000)) + " 000" }])))
    }
    #for m in (0, 2, 4, 6, 8, 10, 12) {
      place(line(start: (px(m * 60), 182pt), end: (px(m * 60), 185pt), stroke: .6pt + rgb("#8fa3b5")))
      place(dx: px(m * 60) - 12pt, dy: 188pt, box(width: 24pt, align(center, text(6.3pt, fill: rgb("#8fa3b5"))[#m min])))
    }
    #place(curve(fill: rgb("#8d8a84"), curve.move((0pt, 214pt)), curve.line((0pt, 203pt)), curve.cubic((60pt, 196pt), (100pt, 206pt), (160pt, 201pt)), curve.cubic((220pt, 197pt), (270pt, 205pt), (334pt, 199pt)), curve.line((334pt, 214pt)), curve.close(mode: "straight")))
    #place(curve(stroke: 1.8pt + rgb("#6ecdf5"),
      curve.move((px(0), py(50000))),
      curve.cubic((px(130), py(49000)), (px(250), py(40000)), (px(345), py(30000))),
      curve.cubic((px(385), py(24500)), (px(430), py(19500)), (px(462), py(16000))),
      curve.cubic((px(485), py(12500)), (px(495), py(8600)), (px(507), py(7129))),
      curve.cubic((px(530), py(4300)), (px(560), py(1900)), (px(596), py(750))),
      curve.cubic((px(640), py(250)), (px(690), py(80)), (px(755), py(0)))))
    #for e in events { place(dx: px(e.at(0)) - 1.7pt, dy: py(e.at(1)) - 1.7pt, circle(radius: 1.7pt, fill: white)) }
    #let mark(s, f, dx, dy, name, more, color) = {
      place(line(start: (px(s), py(f)), end: (px(s) + dx, py(f) + dy), stroke: .7pt + color))
      place(dx: px(s) - 3.2pt, dy: py(f) - 3.2pt, circle(radius: 3.2pt, fill: color))
      place(dx: px(s) + dx + (if dy > 0pt { 2pt } else { -1pt }), dy: py(f) + dy - (if dy > 0pt { 6pt } else { 15pt }), box(width: 100pt, { set par(leading: .35em); text(7.5pt, fill: color, name); linebreak(); text(6.2pt, fill: rgb("#c5d2dc"), more) }))
    }
    #mark(0, 50000, 9pt, 26pt, "PDI", "102:33:05, 50 000 ft", rgb("#ffbe46"))
    #mark(317, 33700, 10pt, -22pt, "1202 alarm", "102:38:22, about 33 500 ft", rgb("#ff7a5c"))
    #mark(507, 7129, 10pt, -52pt, "High gate", "102:41:32, 7129 ft, P64", rgb("#ffbe46"))
    #mark(611, 540, 6pt, -32pt, "Low gate", "102:43:16, 540 ft", rgb("#ffbe46"))
    #place(dx: px(755) - 3.2pt, dy: py(0) - 3.2pt, circle(radius: 3.2pt, fill: green))
    #place(dx: 222pt, dy: 202.5pt, box(width: 104pt, align(right, text(7pt, fill: night)[Touchdown, 102:45:40])))
  ]
]

#table(columns: (auto, auto, 1fr),
  fill: (_, y) => if y == 0 { rgb("#e9eff4") },
  [Time], [Height, ft], [Event],
  [102:33:05], [50 000], [The engine lights: powered descent initiation],
  [102:38:22], [33 500], [The first 1202. See @alarms],
  [102:41:32], [7 129], [High gate: P63 ends, P64 turns the windows to the ground],
  [102:42:18], [below 3 000], [A 1201],
  [102:43:22], [below 500], [P66: Armstrong flies on, past a crater full of boulders],
  [102:44:28], [about 100], [The light for low propellant],
  [102:45:40], [0], [Touchdown. The engine is off],
)

= The DSKY <dsky>
The display and keyboard, "diskey", has two digits for the program, two for a verb, two for a noun, and three registers with a sign and five digits. A _verb_ says what to do, and a _noun_ with what.

#figure(caption: [During the landing: monitor noun 68 while program 63 runs])[
  #box(width: 210pt, height: 192pt)[
    #place(rect(width: 210pt, height: 192pt, radius: 7pt, fill: rgb("#8b9298"), stroke: 1pt + rgb("#5c646b")))
    #let lamp(i, name, on: false) = place(dx: 10pt + calc.rem(i, 2) * 39pt, dy: 10pt + calc.quo(i, 2) * 15.5pt, rect(width: 36pt, height: 13pt, radius: 1.5pt, fill: if on { rgb("#ffd35c") } else { rgb("#d9d6cc") }, inset: 0pt, align(center + horizon, text(4.6pt, fill: night, name))))
    #for (i, n) in ("UPLINK ACTY", "TEMP", "NO ATT", "GIMBAL LOCK", "STBY", "PROG", "KEY REL", "RESTART", "OPR ERR", "TRACKER", "PRIO DISP", "ALT", "NO DAP", "VEL").enumerate() { lamp(i, n, on: n == "PROG") }
    #place(dx: 96pt, dy: 8pt, rect(width: 104pt, height: 112pt, radius: 3pt, fill: night))
    #let digits(x, y, body, size: 15pt) = place(dx: x, dy: y, text(font: "JetBrains Mono", size: size, fill: green, body))
    #let label(x, y, name) = place(dx: x, dy: y, box(fill: green, inset: (x: 3pt, y: 1.2pt), text(5pt, fill: night, name)))
    #label(103pt, 14pt, "COMP ACTY")
    #label(165pt, 14pt, "PROG")
    #digits(165pt, 22pt, "63")
    #label(103pt, 40pt, "VERB")
    #digits(103pt, 48pt, "16")
    #label(165pt, 40pt, "NOUN")
    #digits(165pt, 48pt, "68")
    #for (i, r) in ("+01483", "-00231", "-02900").enumerate() {
      place(line(start: (103pt, 67pt + i * 17pt), end: (193pt, 67pt + i * 17pt), stroke: .8pt + rgb("#2f8f55")))
      digits(119pt, 70pt + i * 17pt, r, size: 13pt)
    }
    #let keys(i, y, names) = place(dx: 10pt + i * 27.5pt, dy: y, stack(dir: ttb, spacing: 3pt, ..names.map(n => key(n))))
    #for (i, names) in (("VERB", "NOUN"), ("+", "-", "0"), ("7", "4", "1"), ("8", "5", "2"), ("9", "6", "3"), ("CLR", "PRO", "KEY REL"), ("ENTR", "RSET")).enumerate() {
      keys(i, if names.len() == 2 { 136pt } else { 126pt }, names)
    }
  ]
]
`V16 N68 ENTR` is typed as VERB 1 6 NOUN 6 8 ENTR, and shows the way to the landing site, the time to go, and how far the radar and the computer disagree about the height. Eagle's crew read out 2900 feet for that last one, seconds before the first alarm; the other two numbers in the picture are only examples.

== Verbs <verbs>
#table(columns: (auto, 1fr, auto, 1fr), fill: (_, y) => if y == 0 { rgb("#e9eff4") },
  [Verb], [What it does], [Verb], [What it does],
  [`05`], [Display octal, all three], [`35`], [Test the lights],
  [`06`], [Display decimal], [`37`], [Change the program],
  [`16`], [Monitor decimal, once a second], [`57`], [Permit landing radar updates],
  [`21`], [Load the first component], [`58`], [Inhibit landing radar updates],
  [`25`], [Load all three components], [`69`], [Cause a restart],
  [`32`], [Recycle the program], [`82`], [Request the orbit display],
  [`34`], [Terminate the function], [`99`], [Please enable the engine],
)

== Nouns <nouns>
#table(columns: (auto, 1fr), fill: (_, y) => if y == 0 { rgb("#e9eff4") },
  [Noun], [What the registers show],
  [`09`], [Alarm codes],
  [`36`], [Time of the AGC clock: hours, minutes, seconds],
  [`43`], [Latitude, longitude, altitude],
  [`62`], [Velocity, time from ignition, velocity gained so far],
  [`63`], [Velocity, altitude rate, computed altitude],
  [`64`], [Time left to choose another site and the angle to look along, altitude rate, altitude],
  [`68`], [Range to the site, time to go in braking, radar altitude less computed altitude],
)

= Program alarms <alarms>
#table(columns: (auto, 1fr), fill: (_, y) => if y == 0 { rgb("#e9eff4") },
  [Code], [In the listing],
  [`01201`], [EXECUTIVE OVERFLOW - NO VAC AREAS],
  [`01202`], [EXECUTIVE OVERFLOW - NO CORE SETS],
)
Five of them came in four minutes: 1202 at 102:38:22 and 102:39:02, 1201 at 102:42:18, and 1202 again at 102:42:43 and 102:42:58.

Every job of the computer needs a set of memory to run in. More than a tenth of its time went to counting pulses from the rendezvous radar, whose electronics sent them for nothing. So jobs were not done before they were started again, until no set was free. The computer then threw all of them away and started the important ones anew. That is how it was built: guidance never stopped, and Houston said _go_.

#let slot(x, y, on) = place(dx: x, dy: y, rect(width: 16pt, height: 20pt, radius: 2.5pt, fill: if on { red } else { rgb("#e9eff4") }, stroke: .6pt + gray, []))
#figure(caption: [Why a restart helped: only the jobs that matter are begun again])[
  #box(width: 330pt, height: 46pt)[
    #for i in range(7) { slot(4pt + i * 19pt, 22pt, true) }
    #for i in range(7) { slot(194pt + i * 19pt, 22pt, i < 3) }
    #place(dx: 4pt, dy: 6pt, text(7.5pt)[Core sets, all taken: 1202])
    #place(dx: 194pt, dy: 6pt, text(7.5pt)[After the restart])
    #place(line(start: (149pt, 32pt), end: (182pt, 32pt), stroke: 1.2pt + blue))
    #place(polygon(fill: blue, (188pt, 32pt), (180pt, 28.5pt), (180pt, 35.5pt)))
  ]
]

= From the listing <listing>
The master ignition routine, which counts down to every burn of the lunar module, is called this:

```agc
# BURN, BABY, BURN -- MASTER IGNITION ROUTINE

BURNBABY  TC      PHASCHNG   # GROUP 4 RESTARTS HERE
          OCT     04024

          CAF     ZERO       # EXTIRPATE JUNK LEFT IN DVTOTAL
          TS      DVTOTAL
          TS      DVTOTAL +1

          TC      BANKCALL   # P40AUTO MUST BE BANKCALLED EVEN FROM ITS
          CADR    P40AUTO    # OWN BANK TO SET UP RETURN PROPERLY

B*RNB*B*  EXTEND
          DCA     TIG        # STORE NOMINAL TIG FOR OBLATENESS COMP.
          DXCH    GOBLTIME   # AND FOR P70 OR P71.
```
And the engine lights here:
```agc
IGNITION  CS      FLAGWRD5   # INSURE ENGONFLG IS SET.
          MASK    ENGONBIT
          ADS     FLAGWRD5
          CS      PRIO30     # TURN ON THE ENGINE.
          EXTEND
          RAND    DSALMOUT
          AD      BIT13
          EXTEND
          WRITE   DSALMOUT
```
The part that reads the keys of @dsky is named PINBALL GAME BUTTONS AND LIGHTS. This is what the VERB key does:
```agc
VERB      CAF     ZERO
          TS      VERBREG
          CAF     VD1
NVCOM     TS      DSPCOUNT
          TC      2BLANK
          CAF     ONE
          TS      DECBRNCH   # SET FOR DEC V/N CODE
```
Back to @descent, @dsky, or @alarms. The whole listing: #link("https://www.ibiblio.org/apollo/")