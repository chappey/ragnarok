// The source of voluspa_edda.pdf:
//   typst compile --ignore-system-fonts --font-path ../../userspace/lib/draw/font --font-path <folder> --creation-timestamp 0 --no-pdf-tags voluspa_edda.typ ../../base/samples/voluspa_edda.pdf
// No font of ours or of typst has runes, so <folder> holds NotoSansRunic-Regular.ttf, version 2.002, hinted, from
// https://github.com/notofonts/runic (SIL Open Font License 1.1). Tags would make the file 60 KiB larger, and nothing
// here reads them. rackham_norns.jpg and rackham_ravens.jpg stand beside this file.
// The Old Norse is that of Sophus Bugge, Norrœn fornkvæði, 1867, pages 1 to 11, with its spelling and its numbers. The
// English is that of Henry Adams Bellows, The Poetic Edda, 1923. The first number of a stanza is Bugge's.
#set document(title: "Völuspá: The Prophecy of the Seeress", author: "Sophus Bugge, 1867; Henry Adams Bellows, 1923", date: none)
#let night = rgb("#0b0c0f")
#let panel = rgb("#1a1c21")
#let fire = rgb("#ffbe46")
#let embers = rgb("#f55f2d")
#let ice = rgb("#6ecdf5")
#let deep-fire = rgb("#a8661c")
#let deep-embers = rgb("#94260f")
#let deep-ice = rgb("#24628f")
#let ink = rgb("#23252b")
#let gray = rgb("#6b6f79")
#set page(paper: "a5", margin: (x: 11mm, top: 16mm, bottom: 15mm), numbering: "1", header: context {
  if here().page() > 1 { text(7.5pt, fill: gray)[#smallcaps[Völuspá] #h(1fr) #smallcaps[The Prophecy of the Seeress]] }
}, footer: context {
  if here().page() > 1 { align(center, text(8pt, fill: gray, counter(page).display())) }
})
#set text(font: "Libertinus Serif", size: 9.2pt, fill: ink, lang: "en")
#set par(leading: .58em, spacing: .85em)
#show heading.where(level: 1): it => block(above: 1.5em, below: .85em, sticky: true, {
  text(14.5pt, weight: "regular", fill: deep-embers, it.body)
  v(-.55em)
  line(length: 100%, stroke: .5pt + deep-fire)
})
// Stanzas are in the outline of the file, but have no heading that is seen
#show heading.where(level: 2): it => none
#show link: set text(fill: deep-ice)
#show ref: set text(fill: deep-ice)

#let valknut(width) = {
  let u = width / 516.4
  let shape(from, to, ..parts) = {
    let steps = ()
    for points in parts.pos() {
      let at = points.map(p => ((p.at(0) - 694.39) * u, (p.at(1) - 301.32) * u))
      steps.push(curve.move(at.first()))
      steps += at.slice(1).map(p => curve.line(p))
      steps.push(curve.close(mode: "straight"))
    }
    place(curve(fill: gradient.linear(from, to, angle: 90deg), ..steps))
  }
  box(width: width, height: 477.36 * u, {
    shape(fire, deep-fire,
      ((1026.5, 658.08), (798.83, 658.08), (912.67, 460.92), (929.99, 490.92), (850.79, 628.08), (1009.18, 628.08)),
      ((940.38, 412.92), (1004.81, 301.32), (1210.79, 658.08), (1081.93, 658.08), (1064.61, 628.08), (1158.83, 628.08), (1004.81, 361.32), (957.7, 442.92)))
    shape(embers, deep-embers,
      ((1146.36, 667.08), (1210.79, 778.68), (798.83, 778.68), (863.27, 667.08), (897.91, 667.08), (850.79, 748.68), (1158.83, 748.68), (1111.72, 667.08)),
      ((890.98, 619.08), (1004.81, 421.92), (1118.65, 619.08), (1084.01, 619.08), (1004.81, 481.92), (925.62, 619.08)))
    shape(ice, deep-ice,
      ((992.52, 521.22), (1106.35, 718.38), (878.68, 718.38), (896, 688.38), (1054.39, 688.38), (975.2, 551.22)),
      ((823.26, 718.38), (694.39, 718.38), (900.37, 361.62), (964.8, 473.22), (947.48, 503.22), (900.37, 421.62), (746.35, 688.38), (840.58, 688.38)))
  })
}

// Two long lines of the poem beside each other, with a gap where the verse has its pause
#let verse(body) = {
  set par(leading: .5em)
  body.text.split("\n").map(l => l.trim()).filter(l => l != "").map(l => box(l.split("|").map(half => half.trim()).join(h(.68em)))).join(linebreak())
}
#let number(n) = text(7pt, fill: deep-fire, str(n))
#let stanza(bugge, bellows, norse, english, note: none) = {
  let first = norse.text.trim().split("|").first().trim().trim("„").trim(",")
  block(breakable: false, above: 1em, below: 1em, {
    place(dy: -14pt)[#heading(level: 2, outlined: false, bookmarked: true, [#bugge. #first])#label("s" + str(bugge))]
    set text(8.3pt)
    grid(columns: (11pt, 151.5pt, 11pt, 1fr), number(bugge), verse(norse), number(bellows), text(style: "italic", verse(english)))
    if note != none { block(above: .6em, inset: (left: 11pt), text(7.5pt, fill: gray, note)) }
  })
}
#let see(n) = link(label("s" + str(n)))[stanza #n]

// -- The cover --
#page(margin: 0pt, fill: night)[
  #place(image("rackham_norns.jpg", width: 100%, height: 408pt, fit: "cover"))
  #place(rect(width: 100%, height: 408.5pt, stroke: none, fill: gradient.linear((night.transparentize(100%), 0%), (night.transparentize(100%), 62%), (night, 100%), angle: 90deg)))
  #place(dx: 32pt, dy: 398pt, text(46pt, fill: fire, tracking: 1.5pt)[Völuspá])
  #place(dx: 34pt, dy: 452pt, text(14pt, fill: rgb("#e9e4d8"), style: "italic")[The Prophecy of the Seeress])
  #place(dx: 34pt, dy: 482pt, line(length: 352pt, stroke: .5pt + deep-fire))
  #place(dx: 34pt, dy: 497pt, text(9pt, fill: rgb("#b9bcc4"))[Seventeen stanzas from the Poetic Edda \ in Old Norse and in English])
  #place(dx: 34pt, dy: 541pt, text(7.3pt, fill: rgb("#7f838d"))[Picture: Arthur Rackham, _The Norns vanish_, 1911])
  #place(dx: 330pt, dy: 497pt, valknut(56pt))
]

#heading(outlined: false)[Contents] <contents>
#show outline.entry: it => link(it.element.location(), block(above: .75em, text(fill: ink, it.body()) + box(width: 1fr, inset: (x: 5pt), repeat(gap: 3pt, text(fill: gray)[.])) + text(fill: ink, it.page())))
#outline(title: none)

#v(.6em)
#figure(image("rackham_ravens.jpg", width: 74%))
#v(-.4em)
#align(center, text(7.8pt, fill: gray)[Arthur Rackham, _The ravens of Wotan_, 1911 (a part of the plate)])

#heading(outlined: true)[About this text] <about>
A seeress, a _völva_, speaks to Odin. She tells how the world began, how it will end, and what comes after. The poem is about a thousand years old, and nobody knows who made it. It opens the _Codex Regius_, a book written in Iceland in about 1270.

On the left is the Old Norse, as Sophus Bugge printed it in 1867, and on the right the English of Henry Adams Bellows, from 1923. Each keeps its own numbers, which differ by one around #see(31). Bugge gives each half of a line a line of its own; here they stand side by side, as in Bellows, with a gap at the pause.

= The beginning <beginning>
#stanza(1, 1, ```
	„Hljóðs bið ek allar | helgar kindir,
	meiri ok minni | mögu Heimdallar;
	viltu, at ek, Valföðr! | vel framtelja
	forn spjöll fíra, | þau er fremst um man.
```, ```
	Hearing I ask | from the holy races,
	From Heimdall’s sons, | both high and low;
	Thou wilt, Valfather, | that well I relate
	Old tales I remember | of men long ago.
```)
#stanza(3, 3, ```
	Ár var alda | þar er Ýmir bygði,
	vara sandr né sær | né svalar unnir,
	jörð fannsk æva | né upphiminn,
	gap var ginnunga, | en gras hvergi.
```, ```
	Of old was the age | when Ymir lived;
	Sea nor cool waves | nor sand there were;
	Earth had not been, | nor heaven above,
	But a yawning gap, | and grass nowhere.
```, note: [The grass that is missing here grows back in #see(59).])
#stanza(19, 19, ```
	Ask veit ek standa, | heitir Yggdrasill
	hár baðmr, ausinn | hvíta auri;
	þaðan koma döggvar | þærs í dala falla;
	stendr æ yfir grœnn | Urðar brunni.
```, ```
	An ash I know, | Yggdrasil its name,
	With water white | is the great tree wet;
	Thence come the dews | that fall in the dales,
	Green by Urth’s well | does it ever grow.
```, note: [A picture of the ash: #link(<worlds>)[Yggdrasil and the nine worlds].])
#stanza(20, 20, ```
	Þaðan koma meyjar | margs vitandi
	þrjár, ór þeim sal | er und þolli stendr;
	Urð hétu eina, | aðra Verðandi,
	skáru á skíði, | Skuld ina þriðju;
	þær lög lögðu, | þær líf kuru
	alda börnum, | örlög seggja.
```, ```
	Thence come the maidens | mighty in wisdom,
	Three from the dwelling | down ’neath the tree;
	Urth is one named, | Verthandi the next,—
	On the wood they scored,— | and Skuld the third.
	Laws they made there, | and life allotted
	To the sons of men, | and set their fates.
```)
= Baldr and Loki <baldr>
#stanza(31, 32, ```
	Ek sá Baldri, | blóðgum tívur,
	Óðins barni | örlög fólgin:
	stóð um vaxinn | völlum hæri
	mjór ok mjök fagr | mistilteinn.
```, ```
	I saw for Baldr, | the bleeding god,
	The son of Othin, | his destiny set:
	Famous and fair | in the lofty fields,
	Full grown in strength | the mistletoe stood.
```, note: [Baldr comes back in #see(62).])
#stanza(32, 33, ```
	Varð af þeim meiði, | er mér sýndisk,
	harmflaug hættlig, | Höðr nam skjóta.
	Baldrs bróðir | var of borinn snemma,
	sá nam Óðins sonr | einnættr vega.
```, ```
	From the branch which seemed | so slender and fair
	Came a harmful shaft | that Hoth should hurl;
	But the brother of Baldr | was born ere long,
	And one night old | fought Othin’s son.
```, note: [Hoth, Old Norse Höðr, is the blind brother of Baldr. Both are at peace in #see(62).])
#stanza(33, 34, ```
	Þó hann æva hendr | né höfuð kembði,
	áðr á bál um bar | Baldrs andskota.
	En Frigg um grét | í Fensölum
	vá Valhallar. | Vituð ér enn eða hvat?
```, ```
	His hands he washed not, | his hair he combed not,
	Till he bore to the bale-blaze | Baldr’s foe.
	But in Fensalir | did Frigg weep sore
	For Valhall’s need: | would you know yet more?
```)
#stanza(35, 35, ```
	Hapt sá hon liggja | undir hvera lundi
	lægjarnlíki | Loka áþekkjan;
	þar sitr Sigyn | þeygi um sínum
	ver vel glýjuð. | Vituð ér enn eða hvat?
```, ```
	One did I see | in the wet woods bound,
	A lover of ill, | and to Loki like;
	By his side does Sigyn | sit, nor is glad
	To see her mate: | would you know yet more?
```, note: [Loki lies bound until the end. His son is the wolf of #see(44).])
= The wolf and the end <end>
#stanza(40, 40, ```
	Austr sat in aldna | i Járnviði
	ok fœddi þar | Fenris kindir;
	verðr af þeim öllum | einna nökkurr
	tungls tjúgari | í trolls hami.
```, ```
	The giantess old | in Ironwood sat,
	In the east, and bore | the brood of Fenrir;
	Among these one | in monster’s guise
	Was soon to steal | the sun from the sky.
```)
#stanza(44, 44, ```
	Geyr Garmr mjök | fyr Gnípahelli;
	festr man slitna, | en freki renna.
	Fjölð veit hon frœða, | fram sé ek lengra,
	um ragnarök | römm sigtíva.
```, ```
	Now Garm howls loud | before Gnipahellir,
	The fetters will burst, | and the wolf run free;
	Much do I know, | and more can see
	Of the fate of the gods, | the mighty in fight.
```)
#stanza(45, 45, ```
	Brœðr munu berjask | ok at bönum verðask,
	munu systrungar | sifjum spilla;
	hart er í heimi, | hórdómr mikill,
	skeggjöld, skálmöld, | skildir ’ru klofnir,
	vindöld, vargöld, | áðr veröld steypisk;
	man engi maðr | öðrum þyrma.
```, ```
	Brothers shall fight | and fell each other,
	And sisters’ sons | shall kinship stain;
	Hard is it on earth, | with mighty whoredom;
	Axe-time, sword-time, | shields are sundered,
	Wind-time, wolf-time, | ere the world falls;
	Nor ever shall men | each other spare.
```)
#stanza(52, 52, ```
	Surtr ferr sunnan | með sviga lævi,
	skínn af sverði | sól valtíva.
	Grjótbjörg gnata, | en gífr hrata;
	troða halir helveg, | en himinn klofnar.
```, ```
	Surt fares from the south | with the scourge of branches,
	The sun of the battle-gods | shone from his sword;
	The crags are sundered, | the giant-women sink,
	The dead throng Hel-way, | and heaven is cloven.
```)
#stanza(53, 53, ```
	Þá kemr Hlínar | harmr annarr fram,
	er Óðinn ferr | við úlf vega,
	en bani Belja | bjartr at Surti;
	þar man Friggjar | falla angan.
```, ```
	Now comes to Hlin | yet another hurt,
	When Othin fares | to fight with the wolf,
	And Beli’s fair slayer | seeks out Surt,
	For there must fall | the joy of Frigg.
```, note: [Hlin is Frigg, the wife of Odin. The slayer of Beli is Freyr, and Surt is the one of #see(52).])
#stanza(57, 57, ```
	Sól tér sortna, | sígr fold í mar,
	hverfa af himni | heiðar stjörnur;
	geisar eimi | ok aldrnari,
	leikr hár hiti | við himin sjálfan.
```, ```
	The sun turns black, | earth sinks in the sea,
	The hot stars down | from heaven are whirled;
	Fierce grows the steam | and the life-feeding flame,
	Till fire leaps high | about heaven itself.
```)
= The new world <new>
#stanza(59, 59, ```
	Sér hon upp koma | öðru sinni
	jörð ór œgi | iðjagrœna;
	falla forsar, | flýgr örn yfir,
	sá er á fjalli | fiska veiðir.
```, ```
	Now do I see | the earth anew
	Rise all green | from the waves again;
	The cataracts fall, | and the eagle flies,
	And fish he catches | beneath the cliffs.
```)
#stanza(62, 62, ```
	Munu ósánir | akrar vaxa,
	böls man alls batna, | Baldr man koma;
	búa þeir Höðr ok Baldr | Hropts sigtoptir
	vel valtívar. | Vituð ér enn eða hvat?
```, ```
	Then fields unsowed | bear ripened fruit,
	All ills grow better, | and Baldr comes back;
	Baldr and Hoth dwell | in Hropt’s battle-hall,
	And the mighty gods: | would you know yet more?
```)
#stanza(66, 66, ```
	Þar kemr inn dimmi | dreki fljúgandi,
	naðr fránn neðan | frá Niðafjöllum;
	berr sér í fjöðrum | — flýgr völl yfir —
	Níðhöggr nái. | Nú man hon sökkvask.“
```, ```
	From below the dragon | dark comes forth,
	Nithhogg flying | from Nithafjoll;
	The bodies of men | on his wings he bears,
	The serpent bright: | but now must I sink.
```, note: [The seeress ends, and sinks back to where she came from. Back to #see(1).])

#pagebreak(weak: true)
= Yggdrasil and the nine worlds <worlds>
#let W = 357.2pt
#let H = 360pt
#let bark = rgb("#8a6a45")
#let limb(width, ..points) = {
  let (a, b, c, d) = points.pos()
  place(curve(stroke: (paint: rgb("#3d3127"), thickness: width + 1.6pt, cap: "round"), curve.move(a), curve.cubic(b, c, d)))
  place(curve(stroke: (paint: bark, thickness: width, cap: "round"), curve.move(a), curve.cubic(b, c, d)))
}
#let world(x, y, name, more, light, deep) = {
  place(dx: x - 21pt, dy: y - 21pt, circle(radius: 21pt, fill: deep.transparentize(70%)))
  place(dx: x - 13pt, dy: y - 13pt, circle(radius: 13pt, fill: gradient.radial(light, deep, center: (38%, 32%), radius: 75%), stroke: .8pt + light))
  place(dx: x - 55pt, dy: y + 14.5pt, box(width: 110pt, align(center, {
    box(fill: night.transparentize(22%), radius: 3pt, inset: (x: 4pt, y: 2.5pt), {
      set par(leading: .3em)
      text(8.6pt, fill: light, name)
      linebreak()
      text(6.8pt, fill: rgb("#d3d6dc"), more)
    })
  })))
}
#box(width: W, height: H, clip: true, radius: 4pt, fill: gradient.radial(rgb("#262a33"), night, center: (50%, 42%), radius: 75%), inset: (left: 2.6pt))[
  // Roots
  #limb(7pt, (171pt, 222pt), (160pt, 262pt), (110pt, 250pt), (62pt, 288pt))
  #limb(7pt, (181pt, 222pt), (192pt, 262pt), (242pt, 250pt), (290pt, 288pt))
  #limb(7pt, (176pt, 222pt), (170pt, 252pt), (184pt, 280pt), (176pt, 312pt))
  // Limbs
  #limb(6pt, (174pt, 172pt), (160pt, 120pt), (110pt, 130pt), (62pt, 92pt))
  #limb(6pt, (178pt, 172pt), (192pt, 120pt), (242pt, 130pt), (290pt, 92pt))
  #limb(5pt, (173pt, 205pt), (140pt, 170pt), (100pt, 212pt), (62pt, 190pt))
  #limb(5pt, (179pt, 205pt), (212pt, 170pt), (252pt, 212pt), (290pt, 190pt))
  #limb(6pt, (176pt, 170pt), (168pt, 130pt), (184pt, 90pt), (176pt, 50pt))
  #limb(2.5pt, (172pt, 118pt), (160pt, 96pt), (140pt, 92pt), (126pt, 66pt))
  #limb(2.5pt, (180pt, 118pt), (192pt, 96pt), (212pt, 92pt), (226pt, 66pt))
  #limb(2pt, (118pt, 125pt), (108pt, 112pt), (110pt, 98pt), (100pt, 84pt))
  #limb(2pt, (234pt, 125pt), (244pt, 112pt), (242pt, 98pt), (252pt, 84pt))
  // The trunk
  #place(curve(fill: gradient.linear(rgb("#5a4530"), rgb("#a4804f"), rgb("#5a4530")),
    curve.move((173pt, 100pt)),
    curve.cubic((174pt, 150pt), (166pt, 200pt), (152pt, 246pt)),
    curve.cubic((166pt, 238pt), (170pt, 240pt), (176pt, 252pt)),
    curve.cubic((182pt, 240pt), (186pt, 238pt), (200pt, 246pt)),
    curve.cubic((186pt, 200pt), (178pt, 150pt), (179pt, 100pt)),
    curve.close(mode: "straight")))
  // Leaves
  #for (x, y) in ((126, 66), (133, 78), (118, 70), (226, 66), (219, 78), (234, 70), (100, 84), (106, 96), (93, 88), (252, 84), (246, 96), (259, 88), (146, 92), (206, 92), (92, 112), (260, 112), (150, 130), (202, 130), (111, 193), (241, 193), (168, 88), (185, 80)) {
    place(dx: x * 1pt - 3pt, dy: y * 1pt - 2pt, ellipse(width: 6pt, height: 4pt, fill: rgb("#6f9a5b")))
  }
  #world(176pt, 38pt, "Ásgarðr", "the gods", fire, deep-fire)
  #world(62pt, 86pt, "Vanaheimr", "the Vanir", fire, deep-fire)
  #world(290pt, 86pt, "Álfheimr", "the elves", fire, deep-fire)
  #world(62pt, 184pt, "Svartálfaheimr", "the dark elves, or dwarfs", embers, deep-embers)
  #world(176pt, 184pt, "Miðgarðr", "mankind", embers, deep-embers)
  #world(290pt, 184pt, "Múspellsheimr", "fire, and Surtr", embers, deep-embers)
  #world(62pt, 288pt, "Niflheimr", "mist and cold", ice, deep-ice)
  #world(176pt, 312pt, "Hel", "the dead", ice, deep-ice)
  #world(290pt, 288pt, "Jötunheimr", "the giants", ice, deep-ice)
]
#v(-.2em)
The seeress remembers nine worlds: _níu man ek heima_, "Nine worlds I knew, the nine in the tree" (stanza 2). *No old source ever lists the nine.* The picture is one common reading, put together from names in the Eddas; others count Niðavellir, or leave one of these out. That the ash stands over the well of Urðr is in #see(19). In _Grímnismál_, another poem of the Edda, it has three roots: Hel lives under one, the frost giants under another, and mankind under the third.

#pagebreak(weak: true)
= The elder runes <runes>
Odin took up the runes when he hung on the tree, says _Hávamál_ (stanzas 139 and 140 in Bellows). Until about the year 700 there were 24 of them: the elder _fuþark_, named after its first six. It has three rows of eight, each an _ætt_. The names are not written down from that time. They are worked out from those in later languages, so they have a star.
#let runes = (
  ("ᚠ", "fehu", "f", "cattle, wealth"), ("ᚢ", "ūruz", "u", "aurochs"), ("ᚦ", "þurisaz", "þ, as in thing", "giant"), ("ᚨ", "ansuz", "a", "a god"),
  ("ᚱ", "raidō", "r", "ride, journey"), ("ᚲ", "kaunan", "k", "sore, or torch"), ("ᚷ", "gebō", "g", "gift"), ("ᚹ", "wunjō", "w", "joy"),
  ("ᚺ", "hagalaz", "h", "hail"), ("ᚾ", "naudiz", "n", "need"), ("ᛁ", "īsaz", "i", "ice"), ("ᛃ", "jēra", "j, as in year", "year, harvest"),
  ("ᛇ", "īwaz", "ï, perhaps ei", "yew"), ("ᛈ", "perþō", "p", "not known"), ("ᛉ", "algiz", "z", "elk"), ("ᛊ", "sōwulō", "s", "sun"),
  ("ᛏ", "tīwaz", "t", "the god Týr"), ("ᛒ", "berkanan", "b", "birch"), ("ᛖ", "ehwaz", "e", "horse"), ("ᛗ", "mannaz", "m", "man"),
  ("ᛚ", "laguz", "l", "water, lake"), ("ᛜ", "ingwaz", "ŋ, as in ring", "the god Ing"), ("ᛞ", "dagaz", "d", "day"), ("ᛟ", "ōþalan", "o", "inherited land"),
)
#let rows = (("Freyr’s ætt", deep-fire), ("Hagall’s ætt", deep-ice), ("Týr’s ætt", deep-embers))
#{
  set text(8pt)
  let row(i) = {
    let r = runes.at(i)
    (align(center, text(font: "Noto Sans Runic", 11pt, fill: rows.at(calc.quo(i, 8)).at(1), r.at(0))), [\*#r.at(1)], r.at(2), r.at(3))
  }
  let head(name, color) = (table.cell(colspan: 4, inset: (x: 3pt, top: 4.5pt, bottom: 2pt), stroke: (bottom: .7pt + color), text(7.8pt, fill: color, smallcaps(name))),)
  table(columns: (30pt, 80pt, 100pt, 1fr), stroke: (_, y) => (bottom: .3pt + rgb("#d9d5cb")), inset: (x: 3pt, y: 1.75pt), align: horizon,
    ..("Rune", "Name", "Sound", "Meaning").map(name => text(7.5pt, fill: gray, name)),
    ..range(3).map(k => head(..rows.at(k)) + range(k * 8, k * 8 + 8).map(row).flatten()).flatten())
}
#heading(outlined: true)[Sources] <sources>
#set text(7.6pt)
Old Norse: Sophus Bugge (1833--1907), _Norrœn fornkvæði_, Christiania 1867, pages 1 to 11. English: Henry Adams Bellows (1885--1939), _The Poetic Edda_, New York 1923. Pictures: Arthur Rackham (1867--1939), from Richard Wagner, _Siegfried & The Twilight of the Gods_, London 1911. All are in the public domain. Back to the #link(<contents>)[contents].
