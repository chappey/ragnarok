// The source of rfc1149_avian_ip.pdf:
//   typst compile --ignore-system-fonts --creation-timestamp 0 rfc1149_avian_ip.typ ../../base/samples/rfc1149_avian_ip.pdf
// The two RFCs are word for word as the IETF has them. What is ours says so.
#set document(title: "IP over Avian Carriers: RFC 1149 and RFC 2549", author: "D. Waitzman", date: none)
#set page(paper: "a5", margin: (x: 15mm, top: 17mm, bottom: 16mm), numbering: "1", header: context {
  if counter(page).get().first() > 1 { text(8pt, fill: rgb("#7a746a"))[IP over Avian Carriers #h(1fr) RFC 1149, RFC 2549] }
})
#set text(font: "Libertinus Serif", size: 10pt, fill: rgb("#22201d"))
#set par(justify: true, leading: .62em, spacing: .95em)
#let rust = rgb("#a63d1c")
#let sky = rgb("#2f6f8f")
#let sand = rgb("#f3ecdd")
#let gray = rgb("#7a746a")
#show heading.where(level: 1): it => { pagebreak(weak: true); block(below: 1em, text(19pt, fill: rust, it.body)) }
#show heading.where(level: 2): it => block(above: 1.4em, below: .7em, text(12pt, it.body))
#show link: set text(fill: sky)
// The name of the part that is meant
#show ref: it => if it.element != none and it.element.func() == heading { link(it.target, it.element.body) } else { it }
#show raw: set text(font: "DejaVu Sans Mono", size: 6.9pt)
#show raw.where(block: true): it => block(fill: sand, inset: 7pt, radius: 3pt, width: 100%, breakable: true, { set par(justify: false, leading: .45em); it })
#set table(stroke: .5pt + rgb("#d3c8b2"), inset: 4.5pt)
#show figure.caption: set text(8.5pt, fill: gray)

// An arrow along a curve, with the tip at its end
#let arrow(from, by1, by2, to, color: gray, width: 1.1pt, dash: none) = {
  let a = calc.atan2((to.at(0) - by2.at(0)).pt(), (to.at(1) - by2.at(1)).pt())
  let back = (to.at(0) - 6pt * calc.cos(a), to.at(1) - 6pt * calc.sin(a))
  place(curve(stroke: (paint: color, thickness: width, dash: dash), curve.move(from), curve.cubic(by1, by2, back)))
  let side = (3pt * calc.sin(a), -3pt * calc.cos(a))
  place(polygon(fill: color, to, (back.at(0) + side.at(0), back.at(1) + side.at(1)), (back.at(0) - side.at(0), back.at(1) - side.at(1))))
}
// A pigeon in flight to the right, 60 x 40 at size 1, with a datagram on its leg
#let pigeon(x, y, size: 1, body: rgb("#8fa3b3"), wing: rgb("#5f7688")) = place(dx: x, dy: y, scale(size * 100%, origin: top + left, box(width: 60pt, height: 44pt, {
  place(curve(fill: body, curve.move((2pt, 25pt)), curve.cubic((10pt, 19pt), (18pt, 15pt), (30pt, 15pt)), curve.cubic((38pt, 15pt), (41pt, 8pt), (47pt, 8pt)), curve.cubic((52pt, 8pt), (54pt, 12pt), (53pt, 16pt)), curve.cubic((52pt, 26pt), (40pt, 32pt), (29pt, 31pt)), curve.cubic((19pt, 30pt), (12pt, 27pt), (2pt, 32pt)), curve.close()))
  place(curve(fill: rgb("#7d9a86"), curve.move((39pt, 14pt)), curve.cubic((42pt, 17pt), (47pt, 20pt), (52.4pt, 19pt)), curve.cubic((51pt, 23pt), (48pt, 25.5pt), (45pt, 27.5pt)), curve.cubic((41pt, 24pt), (38pt, 19pt), (39pt, 14pt)), curve.close()))
  place(curve(fill: wing, curve.move((36pt, 19pt)), curve.cubic((28pt, 14pt), (20pt, 3pt), (8pt, 0pt)), curve.cubic((10pt, 10pt), (15pt, 22pt), (28pt, 25pt)), curve.cubic((32pt, 25.5pt), (36pt, 23pt), (36pt, 19pt)), curve.close()))
  place(curve(stroke: .7pt + white, curve.move((13pt, 5pt)), curve.cubic((18pt, 12pt), (22pt, 17pt), (30pt, 21pt))))
  place(polygon(fill: rgb("#d9902f"), (53pt, 12pt), (59pt, 14.5pt), (53pt, 16pt)))
  place(dx: 47.5pt, dy: 11pt, circle(radius: 1.3pt, fill: rgb("#22201d")))
  place(line(start: (31pt, 31pt), end: (28pt, 38pt), stroke: 1pt + rgb("#c2552f")))
  place(dx: 22pt, dy: 36pt, rect(width: 13pt, height: 5.5pt, radius: 1.5pt, fill: white, stroke: .7pt + rust))
  place(line(start: (28.5pt, 36pt), end: (28.5pt, 41.5pt), stroke: 1.6pt + rgb("#9aa0a6")))
})))
#let station(x, y, w, title, below, color: sky) = place(dx: x, dy: y, rect(width: w, height: 34pt, radius: 5pt, fill: white, stroke: 1.2pt + color, inset: 3pt, align(center + horizon, { set par(leading: .4em, justify: false); text(8.5pt, weight: "bold", title); linebreak(); text(7pt, fill: gray, below) })))

#align(center)[
  #box(width: 330pt, height: 118pt)[
    #place(rect(width: 330pt, height: 118pt, radius: 6pt, fill: gradient.linear(rgb("#dcebf2"), rgb("#fbf6ea"), angle: 90deg)))
    #place(curve(fill: rgb("#cfdcc9"), curve.move((0pt, 104pt)), curve.cubic((70pt, 78pt), (110pt, 108pt), (170pt, 94pt)), curve.cubic((230pt, 80pt), (280pt, 104pt), (330pt, 90pt)), curve.line((330pt, 112pt)), curve.cubic((330pt, 115.3pt), (327.3pt, 118pt), (324pt, 118pt)), curve.line((6pt, 118pt)), curve.cubic((2.7pt, 118pt), (0pt, 115.3pt), (0pt, 112pt)), curve.close(mode: "straight")))
    #pigeon(108pt, 18pt, size: 1.7)
    #pigeon(38pt, 52pt, size: .7, body: rgb("#b3c0ca"), wing: rgb("#8b9dab"))
    #pigeon(252pt, 16pt, size: .6, body: rgb("#b3c0ca"), wing: rgb("#8b9dab"))
  ]
  #v(6mm)
  #text(25pt, fill: rust)[IP over Avian Carriers]
  #v(-2mm)
  #text(11.5pt, fill: gray)[RFC 1149, and RFC 2549 with Quality of Service]
  #v(1mm)
  #text(10pt)[David Waitzman, 1 April 1990 and 1 April 1999]
]
#v(5mm)
#block(height: 62mm, columns(2, gutter: 9mm, { set text(9pt); set par(spacing: .7em, justify: false); outline(title: none, indent: 1em, depth: 2) }))
#v(1fr)
#text(8.5pt, fill: gray)[Both memos are complete and in their own words. The @notes and their figures were made for Ragnarök. Originals: #link("https://www.rfc-editor.org/rfc/rfc1149.txt") and #link("https://www.rfc-editor.org/rfc/rfc2549.txt").]

= RFC 1149 <a>
#text(12pt)[A Standard for the Transmission of IP Datagrams on Avian Carriers]

#text(9pt, fill: gray)[Network Working Group, Request for Comments: 1149. D. Waitzman, BBN STC. 1 April 1990]
== Status of this Memo <a-status-of-this-memo>
This memo describes an experimental method for the encapsulation of IP datagrams in avian carriers.  This specification is primarily useful in Metropolitan Area Networks.  This is an experimental, not recommended standard.  Distribution of this memo is unlimited.

== Overview and Rational <a-overview-and-rational>
Avian carriers can provide high delay, low throughput, and low altitude service.  The connection topology is limited to a single point-to-point path for each carrier, used with standard carriers, but many carriers can be used without significant interference with each other, outside of early spring.  This is because of the 3D ether space available to the carriers, in contrast to the 1D ether used by IEEE802.3.  The carriers have an intrinsic collision avoidance system, which increases availability.  Unlike some network technologies, such as packet radio, communication is not limited to line-of-sight distance.  Connection oriented service is available in some cities, usually based upon a central hub topology.

== Frame Format <a-frame-format>
The IP datagram is printed, on a small scroll of paper, in hexadecimal, with each octet separated by whitestuff and blackstuff. The scroll of paper is wrapped around one leg of the avian carrier. A band of duct tape is used to secure the datagram's edges.  The bandwidth is limited to the leg length.  The MTU is variable, and paradoxically, generally increases with increased carrier age.  A typical MTU is 256 milligrams.  Some datagram padding may be needed.

Upon receipt, the duct tape is removed and the paper copy of the datagram is optically scanned into a electronically transmittable form.

== Discussion <a-discussion>
Multiple types of service can be provided with a prioritized pecking order.  An additional property is built-in worm detection and eradication.  Because IP only guarantees best effort delivery, loss of a carrier can be tolerated.  With time, the carriers are self-regenerating.  While broadcasting is not specified, storms can cause data loss.  There is persistent delivery retry, until the carrier drops.  Audit trails are automatically generated, and can often be found on logs and cable trays.

== Security Considerations <a-security-considerations>
Security is not generally a problem in normal operation, but special measures must be taken (such as data encryption) when avian carriers are used in a tactical environment.

== Author's Address <a-author-s-address>
```text
David Waitzman
BBN Systems and Technologies Corporation
BBN Labs Division
10 Moulton Street
Cambridge, MA 02238

Phone: (617) 873-4323

EMail: dwaitzman@BBN.COM
```

= RFC 2549 <b>
#text(12pt)[IP over Avian Carriers with Quality of Service]

#text(9pt, fill: gray)[Network Working Group, Request for Comments: 2549. Updates: 1149. Category: Experimental. D. Waitzman, IronBridge Networks. 1 April 1999]
== Status of this Memo <b-status-of-this-memo>
This memo defines an Experimental Protocol for the Internet community.  It does not specify an Internet standard of any kind. Discussion and suggestions for improvement are requested. Distribution of this memo is unlimited.

== Copyright Notice <b-copyright-notice>
Copyright (C) The Internet Society (1999).  All Rights Reserved.

== Abstract <b-abstract>
This memo amends RFC 1149, "A Standard for the Transmission of IP Datagrams on Avian Carriers", with Quality of Service information. This is an experimental, not recommended standard.

== Overview and Rational <b-overview-and-rational>
The following quality of service levels are available: Concorde, First, Business, and Coach.  Concorde class offers expedited data delivery.  One major benefit to using Avian Carriers is that this is the only networking technology that earns frequent flyer miles, plus the Concorde and First classes of service earn 50% bonus miles per packet.  Ostriches are an alternate carrier that have much greater bulk transfer capability but provide slower delivery, and require the use of bridges between domains.

The service level is indicated on a per-carrier basis by bar-code markings on the wing.  One implementation strategy is for a bar-code reader to scan each carrier as it enters the router and then enqueue it in the proper queue, gated to prevent exit until the proper time. The carriers may sleep while enqueued.

For secure networks, carriers may have classes Prime or Choice. Prime carriers are self-keying when using public key encryption. Some distributors have been known to falsely classify Choice carriers as Prime.

Packets MAY be marked for deletion using RED paint while enqueued.

Weighted fair queueing (WFQ) MAY be implemented using scales, as shown:

```text
                                   __
                   _____/-----\   / o\
                  <____   _____\_/    >--
  +-----+              \ /    /______/
  | 10g |               /|:||/
  +-----+              /____/|
  | 10g |                    |
  +-----+          ..        X
===============================
               ^
               |
           =========
```

Carriers in the queue too long may leave log entries, as shown on the scale.

The following is a plot of traffic shaping, from coop-erative host sites.

```text
Alt |       Plot of Traffic Shaping showing carriers in flight
    |
 2k |           ....................
    |          .                    .
    |         .                      .
 1k |        .                        .
    |   +---+                          +---+
    |   | A |                          | B |
    |   +---+                          +---+
    |_____________________________________________
```

Avian carriers normally bypass bridges and tunnels but will seek out worm hole tunnels.  When carrying web traffic, the carriers may digest the spiders, leaving behind a more compact representation. The carriers may be confused by mirrors.

Round-robin queueing is not recommended.  Robins make for well-tuned networks but do not support the necessary auto-homing feature.

A BOF was held at the last IETF but only Avian Carriers were allowed entry, so we don't know the results other than we're sure they think MPLS is great.  Our attempts at attaching labels to the carriers have been met with resistance.

NATs are not recommended either \-\- as with many protocols, modifying the brain-embedded IP addresses is difficult, plus Avian Carriers MAY eat the NATs.

Encapsulation may be done with saran wrappers.  Unintentional encapsulation in hawks has been known to occur, with decapsulation being messy and the packets mangled.

Loose source routes are a viable evolutionary alternative enhanced standards-based MSWindows-compliant technology, but strict source routes MUST NOT be used, as they are a choke-point.

The ITU has offered the IETF formal alignment with its corresponding technology, Penguins, but that won't fly.

Multicasting is supported, but requires the implementation of a clone device.  Carriers may be lost if they are based on a tree as it is being pruned.  The carriers propagate via an inheritance tree.  The carriers have an average TTL of 15 years, so their use in expanding ring searches is limited.

Additional quality of service discussion can be found in a Michelin's guide.

== MIB and Management issues <b-mib-and-management-issues>
```text
AvCarrier2 OBJECT-TYPE
  SYNTAX     SEQUENCE OF DNA
  MAX-ACCESS can't-read
  STATUS     living
  DESCRIPTION "Definition of an avian carrier"
  ::= { life eukaryotes mitochondrial_eukaryotes crown_eukaryotes
        metazoa chordata craniata vertebrata gnathostomata
        sarcopterygii terrestrial_vertebrates amniota diapsida
        archosauromorpha archosauria dinosauria aves neornithes
        columbiformes columbidae columba livia }

AvCarrier OBJECT-TYPE
  SYNTAX     SET OF Cells
  MAX-ACCESS not-accessible
  STATUS     obsolete
  DESCRIPTION "Definition of an avian carrier"
  ::= { life animalia chordata vertebrata aves
        columbiformes columbidae columba livia }

PulseRate OBJECT-TYPE
  SYNTAX     Gauge(0..300)
  MAX-ACCESS read-only
  STATUS     current
  DESCRIPTION "Pulse rate of carrier, as measured in neck.
               Frequent sampling is disruptive to operations."
  ::= { AvCarrier 1}
```

The carriers will not line up in lexigraphic order but will naturally order in a large V shape.  Bulk retrieval is possible using the Powerful Get-Net operator.

== Specification of Requirements <b-specification-of-requirements>
In this document, several words are used to signify the requirements of the specification.  These words are often capitalized.

```text
MUST      Usually.

MUST NOT  Usually not.

SHOULD    Only when Marketing insists.

MAY       Only if it doesn't cost extra.
```

== Security Considerations <b-security-considerations>
There are privacy issues with stool pigeons.

Agoraphobic carriers are very insecure in operation.

== Patent Considerations <b-patent-considerations>
There is ongoing litigation about which is the prior art: carrier or egg.

== References <b-references>
Waitzman, D., "A Standard for the Transmission of IP Datagrams on Avian Carriers", RFC 1149, 1 April 1990.

== ACKnowledgments <b-acknowledgments>
```text
Jim.Carlson.Ibnets.com > Jon.Saperia . ack 32 win 123 (DF)
Ross Callon, Scott Bradner, Charlie Lynn ...
```

== Author's Address <b-author-s-address>
```text
David Waitzman
IronBridge Networks
55 Hayden Ave
Lexington, MA 02421
Phone: (781) 372-8161

EMail: djw@vineyard.net
```

== Full Copyright Statement <b-full-copyright-statement>
Copyright (C) The Internet Society (1999).  All Rights Reserved.

This document and translations of it may be copied and furnished to others, and derivative works that comment on or otherwise explain it or assist in its implementation may be prepared, copied, published and distributed, in whole or in part, without restriction of any kind, provided that the above copyright notice and this paragraph are included on all such copies and derivative works.  However, this document itself may not be modified in any way, such as by removing the copyright notice or references to the Internet Society or other Internet organizations, except as needed for the purpose of developing Internet standards in which case the procedures for copyrights defined in the Internet Standards process must be followed, or as required to translate it into languages other than English.

The limited permissions granted above are perpetual and will not be revoked by the Internet Society or its successors or assigns.

This document and the information contained herein is provided on an "AS IS" basis and THE INTERNET SOCIETY AND THE INTERNET ENGINEERING TASK FORCE DISCLAIMS ALL WARRANTIES, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTY THAT THE USE OF THE INFORMATION HEREIN WILL NOT INFRINGE ANY RIGHTS OR ANY IMPLIED WARRANTIES OF MERCHANTABILITY OR FITNESS FOR A PARTICULAR PURPOSE.

= Field notes <notes>
#text(9pt, fill: gray)[Not a part of the RFCs. Made for Ragnarök, to go with them.]

== The way of a datagram <way>
What @a-frame-format and @b-overview-and-rational describe, from end to end:

#figure(caption: [Delivery on the left, and the four queues of a loft router on the right])[
  #box(width: 334pt, height: 206pt)[
    #place(rect(width: 334pt, height: 206pt, radius: 5pt, fill: rgb("#fbf8f1"), stroke: .6pt + rgb("#e0d7c3")))
    #station(10pt, 14pt, 74pt, "Host A", "prints in hex")
    #station(10pt, 86pt, 74pt, "Leg", "scroll, duct tape", color: rust)
    #station(10pt, 158pt, 74pt, "Loft router", "reads the wing", color: rust)
    #arrow((47pt, 49pt), (47pt, 60pt), (47pt, 70pt), (47pt, 85pt))
    #arrow((47pt, 121pt), (47pt, 132pt), (47pt, 142pt), (47pt, 157pt))
    #for (i, q) in (("Concorde", rust, 100%), ("First", rgb("#c98a1b"), 75%), ("Business", sky, 50%), ("Coach", gray, 30%)).enumerate() {
      let y = 14pt + i * 48pt
      arrow((85pt, 175pt), (112pt, 172pt), (104pt, y + 17pt), (130pt, y + 17pt), color: q.at(1))
      place(dx: 131pt, dy: y, rect(width: 78pt, height: 34pt, radius: 5pt, fill: white, stroke: 1.2pt + q.at(1)))
      place(dx: 137pt, dy: y + 5pt, text(8.5pt, q.at(0)))
      for n in range(5) { place(dx: 137pt + n * 13pt, dy: y + 19pt, rect(width: 10pt, height: 9pt, radius: 2pt, fill: if n * 20% < q.at(2) { q.at(1) } else { rgb("#eee7d8") })) }
      arrow((210pt, y + 17pt), (232pt, y + 17pt), (232pt, 103pt), (252pt, 103pt), color: q.at(1))
    }
    #station(253pt, 86pt, 72pt, "Host B", "scans, unrolls")
    #pigeon(256pt, 30pt, size: 1.05)
    #arrow((289pt, 121pt), (300pt, 196pt), (240pt, 200pt), (85pt, 188pt), dash: "dashed")
    #place(dx: 262pt, dy: 191pt, text(7.5pt, fill: gray)[the carrier homes])
  ]
]

== Classes of carrier <classes>
#figure(caption: [Our reading of @b-overview-and-rational. No carrier has signed it])[
  #set text(8.5pt)
  #set par(justify: false, leading: .5em)
  #table(columns: (auto, auto, auto, auto, 1fr), align: left, fill: (_, y) => if y == 0 { sand },
    [*Class*], [*MTU*], [*Latency*], [*Loss*], [*Wind and hawks*],
    [Concorde], [256 mg], [lowest], [low], [Flies above most hawks. Miles: +50%],
    [First], [256 mg], [low], [low], [Waits for a tailwind. Miles: +50%],
    [Business], [256 mg], [medium], [medium], [Goes around storms, and arrives cross],
    [Coach], [by leg], [high], [high], [Sees every hawk. May sleep while enqueued],
    [Ostrich], [bulk], [very high], [very low], [Immune to both. Needs bridges between domains],
  )
]
It has been tried. On 28 April 2001 the Bergen Linux User Group sent nine pings by pigeon over about five kilometres. Four came back, after 53 to 106 minutes: a loss of 55%.

== A frame, unrolled <frame>
A whole ping, 28 octets, as it stands on the paper of @a-frame-format:

```text
 +----------------------- one scroll, 256 mg ----------------------+
 |                                                                 |
 |   45 00 00 1C   00 01 00 00   40 01 64 DC   0A 01 01 01         |
 |   0A 01 01 02   08 00 F7 FE   00 00 00 01                       |
 |                                                                 |
 +--||---------------------------------------------------------||--+
    ||  duct tape                                    duct tape ||
```
Back to @a, @b, or @classes.