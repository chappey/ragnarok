// The source of tcpip_field_ref.pdf:
//   typst compile --ignore-system-fonts --creation-timestamp 0 tcpip_field_ref.typ ../../base/samples/tcpip_field_ref.pdf
// All of it follows RFC 791 and RFC 793 as they were published in September 1981. Later RFCs have changed some of it.
#set document(title: "TCP/IP Field Reference: RFC 791 and RFC 793", author: "Ragnarök, from RFC 791 and RFC 793", date: none)
#set page(paper: "a5", margin: (x: 14mm, top: 17mm, bottom: 16mm), numbering: "1", header: context {
  if counter(page).get().first() > 1 { text(8pt, fill: rgb("#6a6f78"))[TCP/IP Field Reference #h(1fr) RFC 791, RFC 793] }
})
#set text(font: "New Computer Modern", size: 9.2pt, fill: rgb("#1d2026"))
#set par(leading: .58em, spacing: .95em)
#set heading(numbering: "1.1")
#let teal = rgb("#0f6e6e")
#let gray = rgb("#6a6f78")
#let ink = rgb("#1d2026")
#let tints = (rgb("#d8ecea"), rgb("#fbe8c8"), rgb("#e2e4f3"), rgb("#f6dcd5"), rgb("#e6eed6"), rgb("#ece6df"))
#show heading.where(level: 1): it => { pagebreak(weak: true); block(above: 0pt, below: 1em, text(16pt, fill: teal, it)) }
#show heading.where(level: 2): it => block(above: 1.4em, below: .7em, text(11pt, it))
#show link: set text(fill: teal)
#show ref: set text(fill: teal)
#show raw: set text(font: "DejaVu Sans Mono", size: 7.4pt)
#show raw.where(block: true): it => block(fill: rgb("#f1f3f3"), inset: 7pt, radius: 3pt, width: 100%, it)
#set table(stroke: .5pt + rgb("#c9d3d3"), inset: (x: 4pt, y: 3.1pt), fill: (_, y) => if y == 0 { tints.at(0) })
#show figure.caption: set text(8.3pt, fill: gray)

// A header as rows of 32 bits. Each field has its name, its bits, and which tint
#let bit = 10.3pt
#let header(..rows) = {
  let rows = rows.pos()
  box(width: 32 * bit, height: 17pt + rows.len() * 25pt, {
    for i in range(32) {
      place(dx: i * bit, dy: 0pt, box(width: bit, align(center, text(5.6pt, fill: gray, str(i)))))
      place(line(start: (i * bit, 9pt), end: (i * bit, if calc.rem(i, 8) == 0 { 15pt } else { 12pt }), stroke: .4pt + gray))
    }
    place(line(start: (32 * bit, 9pt), end: (32 * bit, 15pt), stroke: .4pt + gray))
    for (r, row) in rows.enumerate() {
      let at = 0
      for f in row {
        place(dx: at * bit, dy: 16pt + r * 25pt, rect(width: f.at(1) * bit, height: 25pt, inset: 1pt, stroke: .7pt + ink, fill: tints.at(f.at(2)),
          align(center + horizon, if f.at(1) == 1 { text(5.6pt, rotate(-90deg, reflow: true, f.at(0))) } else { set par(leading: .3em); text(8pt, f.at(0)); if f.at(1) > 3 { linebreak(); text(5.8pt, fill: gray)[#f.at(1) bits] } })))
        at += f.at(1)
      }
    }
  })
}
#let tip(to, a, color) = place(polygon(fill: color, to, (to.at(0) - 5.5pt * calc.cos(a) + 2.4pt * calc.sin(a), to.at(1) - 5.5pt * calc.sin(a) - 2.4pt * calc.cos(a)), (to.at(0) - 5.5pt * calc.cos(a) - 2.4pt * calc.sin(a), to.at(1) - 5.5pt * calc.sin(a) + 2.4pt * calc.cos(a))))
#let arrow(from, to, color: ink, by: none, dash: none) = {
  let last = if by == none { from } else { by }
  let a = calc.atan2((to.at(0) - last.at(0)).pt(), (to.at(1) - last.at(1)).pt())
  let end = (to.at(0) - 4pt * calc.cos(a), to.at(1) - 4pt * calc.sin(a))
  place(curve(stroke: (paint: color, thickness: .9pt, dash: dash), curve.move(from), if by == none { curve.line(end) } else { curve.quad(by, end) }))
  tip(to, a, color)
}

#v(8mm)
#text(24pt, fill: teal)[TCP/IP Field Reference]
#v(-3mm)
#text(11.5pt)[The two headers, the connection, and one packet taken apart]
#v(-1mm)
#text(9pt, fill: gray)[After RFC 791, _Internet Protocol_, and RFC 793, _Transmission Control Protocol_, September 1981. Edited by Jon Postel, Information Sciences Institute, for the Defense Advanced Research Projects Agency.]
#v(3mm)
#outline(title: none, indent: 1.2em)
#v(5mm)
#align(center, box(width: 330pt, height: 118pt)[
  #for (i, l) in (("Application", 0, "data"), ("TCP", 1, "segment"), ("IP", 2, "datagram"), ("Network", 3, "frame")).enumerate() {
    let y = i * 29pt
    place(dx: 0pt, dy: y, rect(width: 78pt, height: 24pt, radius: 3pt, fill: tints.at(l.at(1)), stroke: .7pt + ink, align(center + horizon, text(9pt, l.at(0)))))
    place(dx: 92pt + (3 - i) * 36pt, dy: y, rect(width: 130pt, height: 24pt, fill: tints.at(0), stroke: .7pt + ink, align(center + horizon, text(8pt)[data])))
    for h in range(1, i + 1) { place(dx: 92pt + (3 - h) * 36pt, dy: y, rect(width: 36pt, height: 24pt, fill: tints.at(h), stroke: .7pt + ink, align(center + horizon, text(7pt, ("", "TCP", "IP", "frame").at(h))))) }
  }
])
#v(1fr)
#text(8.3pt, fill: gray)[The originals: #link("https://www.rfc-editor.org/rfc/rfc791.html") and #link("https://www.rfc-editor.org/rfc/rfc793.html"). TCP has since been written anew as RFC 9293. This sheet shows it as it was.]

= The IPv4 header <ip>
Twenty octets, and up to forty more for options. Bit 0 is the one of the most weight, and goes first.
#figure(caption: [RFC 791, section 3.1, figure 4])[
  #header(
    (("Version", 4, 1), ("IHL", 4, 1), ("Type of Service", 8, 4), ("Total Length", 16, 2)),
    (("Identification", 16, 0), ("Flags", 3, 3), ("Fragment Offset", 13, 0)),
    (("Time to Live", 8, 4), ("Protocol", 8, 1), ("Header Checksum", 16, 2)),
    (("Source Address", 32, 0),),
    (("Destination Address", 32, 0),),
    (("Options", 24, 5), ("Padding", 8, 5)),
  )
]
#table(columns: (auto, auto, 1fr),
  [Field], [Bits], [What it says],
  [Version], [0--3], [4],
  [IHL], [4--7], [Length of the header, in words of 32 bits. At least 5],
  [Total Length], [16--31], [Octets, with the header. All hosts take 576],
  [Flags], [0--2], [Reserved, *DF* don't fragment, *MF* more fragments],
  [Fragment Offset], [13], [Where the fragment belongs, in units of 8 octets],
  [Time to Live], [8], [Less by at least one at each module. At zero it is destroyed],
  [Header Checksum], [16], [Of the header only. See @sum],
)
== Type of service <tos>
#figure(caption: [Bits 0 to 2 are the precedence, 6 and 7 are reserved])[
  #box(width: 208pt, height: 40pt)[
    #for (i, f) in ((("Precedence"), 3, 1), ("D", 1, 0), ("T", 1, 2), ("R", 1, 4), ("0", 1, 5), ("0", 1, 5)).enumerate() {
      let at = if i == 0 { 0 } else { i + 2 }
      place(dx: at * 26pt, dy: 0pt, rect(width: f.at(1) * 26pt, height: 20pt, fill: tints.at(f.at(2)), stroke: .7pt + ink, align(center + horizon, text(8pt, f.at(0)))))
    }
    #for (i, n) in ("low delay", "throughput", "reliability").enumerate() { place(dx: 78pt + i * 26pt - 12pt, dy: 24pt + calc.rem(i, 2) * 8pt, box(width: 50pt, align(center, text(6.3pt, fill: gray, n)))) }
  ]
]
== Protocol numbers <protocols>
#table(columns: (auto, auto, 1fr, auto, auto, 1fr),
  [Decimal], [Hex], [Protocol], [Decimal], [Hex], [Protocol],
  [1], [`01`], [ICMP], [6], [`06`], [TCP],
  [3], [`03`], [Gateway-to-Gateway], [17], [`11`], [UDP],
)

= The TCP header <tcp>
#figure(caption: [RFC 793, section 3.1, figure 3])[
  #header(
    (("Source Port", 16, 0), ("Destination Port", 16, 0)),
    (("Sequence Number", 32, 2),),
    (("Acknowledgment Number", 32, 4),),
    (("Offset", 4, 1), ("Reserved", 6, 5), ("URG", 1, 3), ("ACK", 1, 3), ("PSH", 1, 3), ("RST", 1, 3), ("SYN", 1, 3), ("FIN", 1, 3), ("Window", 16, 1)),
    (("Checksum", 16, 2), ("Urgent Pointer", 16, 0)),
    (("Options", 24, 5), ("Padding", 8, 5)),
  )
]
== Control bits <flags>
#table(columns: (auto, auto, 1fr),
  [Bit], [Hex], [Meaning],
  [URG], [`20`], [Urgent pointer field significant],
  [ACK], [`10`], [Acknowledgment field significant],
  [PSH], [`08`], [Push function],
  [RST], [`04`], [Reset the connection],
  [SYN], [`02`], [Synchronize sequence numbers],
  [FIN], [`01`], [No more data from sender],
)
== Options <options>
#table(columns: (auto, auto, 1fr),
  [Kind], [Length], [Meaning],
  [0], [--], [End of option list],
  [1], [--], [No-operation, to align what follows],
  [2], [4], [Maximum segment size, only in a segment with SYN],
)
== Well-known ports <ports>
#table(columns: (auto, 1fr, auto, 1fr, auto, 1fr),
  [Port], [Service], [Port], [Service], [Port], [Service],
  [7], [Echo], [21], [FTP control], [25], [SMTP],
  [13], [Daytime], [23], [Telnet], [53], [Domain names],
  [20], [FTP data], [37], [Time], [79], [Finger],
)
#text(8.3pt, fill: gray)[Ports and protocol numbers: _Assigned Numbers_, RFC 790 and those after it.]

= A connection <connection>
== Three-way handshake <handshake>
#figure(caption: [RFC 793, section 3.4, figure 7, with its numbers])[
  #box(width: 320pt, height: 140pt)[
    #place(dx: 60pt, dy: 0pt, text(9pt)[TCP A])
    #place(dx: 230pt, dy: 0pt, text(9pt)[TCP B])
    #place(line(start: (75pt, 14pt), end: (75pt, 138pt), stroke: 1pt + gray))
    #place(line(start: (245pt, 14pt), end: (245pt, 138pt), stroke: 1pt + gray))
    #let state(x, y, name, right: false) = place(dx: x, dy: y, box(width: 68pt, align(if right { left } else { std.right }, text(7pt, fill: teal, name))))
    #let send(y, there, body) = {
      if there { arrow((76pt, y), (244pt, y + 14pt)) } else { arrow((244pt, y), (76pt, y + 14pt)) }
      place(dx: 85pt, dy: y - 5pt, box(width: 150pt, align(center, box(fill: white, inset: 1.5pt, text(6.6pt, body)))))
    }
    #state(2pt, 17pt, "CLOSED")
    #state(250pt, 17pt, "LISTEN", right: true)
    #send(32pt, true, "SEQ=100, SYN")
    #state(2pt, 30pt, "SYN-SENT")
    #state(250pt, 44pt, "SYN-RECEIVED", right: true)
    #send(60pt, false, "SEQ=300, ACK=101, SYN ACK")
    #state(2pt, 72pt, "ESTABLISHED")
    #send(88pt, true, "SEQ=101, ACK=301, ACK")
    #state(250pt, 100pt, "ESTABLISHED", right: true)
    #send(116pt, true, "SEQ=101, ACK=301, ACK, data")
  ]
]
== The states <states>
#figure(caption: [RFC 793, section 3.2, figure 6. Teal: the usual way of a client. Red: of a server])[
  #box(width: 338pt, height: 272pt)[
    #let s(x, y, name, tint: 0) = place(dx: x - 35pt, dy: y, rect(width: 70pt, height: 19pt, radius: 9pt, fill: tints.at(tint), stroke: .8pt + ink, inset: 1pt, align(center + horizon, text(7pt, name))))
    #let t(x, y, body, w: 74pt) = place(dx: x, dy: y, box(width: w, { set par(leading: .3em); text(6.1pt, fill: gray, body) }))
    #let server = rgb("#b5442c")
    #arrow((160pt, 20pt), (160pt, 47pt), color: server)
    #arrow((178pt, 47pt), (178pt, 20pt))
    #arrow((205pt, 11pt), (290pt, 99pt), by: (285pt, 25pt), color: teal)
    #arrow((140pt, 67pt), (62pt, 99pt), color: server)
    #arrow((198pt, 67pt), (270pt, 99pt))
    #arrow((254pt, 109pt), (85pt, 109pt))
    #arrow((66pt, 119pt), (142pt, 147pt), color: server)
    #arrow((272pt, 119pt), (196pt, 147pt), color: teal)
    #arrow((140pt, 167pt), (66pt, 195pt), color: teal)
    #arrow((198pt, 167pt), (272pt, 195pt), color: server)
    #arrow((40pt, 119pt), (40pt, 195pt))
    #arrow((50pt, 215pt), (50pt, 247pt), color: teal)
    #arrow((85pt, 205pt), (134pt, 205pt))
    #arrow((169pt, 215pt), (169pt, 247pt))
    #arrow((85pt, 257pt), (134pt, 257pt), color: teal)
    #arrow((289pt, 215pt), (289pt, 247pt), color: server)
    #arrow((204pt, 257pt), (230pt, 257pt), color: teal)
    #s(169pt, 0pt, "CLOSED", tint: 5)
    #s(169pt, 48pt, "LISTEN", tint: 1)
    #s(50pt, 100pt, "SYN-RECEIVED", tint: 1)
    #s(289pt, 100pt, "SYN-SENT", tint: 1)
    #s(169pt, 148pt, "ESTABLISHED", tint: 4)
    #s(50pt, 196pt, "FIN-WAIT-1", tint: 3)
    #s(169pt, 196pt, "CLOSING", tint: 3)
    #s(289pt, 196pt, "CLOSE-WAIT", tint: 2)
    #s(50pt, 248pt, "FIN-WAIT-2", tint: 3)
    #s(169pt, 248pt, "TIME-WAIT", tint: 3)
    #s(289pt, 248pt, "LAST-ACK", tint: 2)
    #place(dx: 208pt, dy: 260pt, text(6.1pt, fill: gray)[2 MSL])
    #t(112pt, 27pt, [passive OPEN], w: 46pt)
    #t(181pt, 27pt, [CLOSE])
    #t(290pt, 38pt, [active OPEN \ snd SYN])
    #t(48pt, 72pt, [rcv SYN \ snd SYN, ACK])
    #t(240pt, 74pt, [SEND \ snd SYN], w: 40pt)
    #t(140pt, 100pt, [rcv SYN, snd ACK])
    #t(66pt, 136pt, [rcv ACK of SYN], w: 60pt)
    #t(240pt, 136pt, [rcv SYN, ACK \ snd ACK])
    #t(4pt, 150pt, [CLOSE \ snd FIN], w: 34pt)
    #t(70pt, 172pt, [CLOSE \ snd FIN], w: 34pt)
    #t(240pt, 170pt, [rcv FIN \ snd ACK])
    #t(54pt, 226pt, [rcv ACK of FIN])
    #t(92pt, 191pt, [rcv FIN \ snd ACK], w: 40pt)
    #t(173pt, 226pt, [rcv ACK of FIN])
    #t(92pt, 262pt, [rcv FIN \ snd ACK], w: 40pt)
    #t(293pt, 226pt, [CLOSE, snd FIN], w: 46pt)
  ]
]
TIME-WAIT and LAST-ACK both end in CLOSED: the first after two maximum segment lifetimes, the second with the acknowledgment of its FIN.

= One packet, taken apart <packet>
The SYN that opens a connection from 10.0.2.15 to a web server at 192.0.2.80, 44 octets:
```text
 0000  45 00 00 2C  1A 2B 00 00  40 06 92 42  0A 00 02 0F
 0010  C0 00 02 50  C0 01 00 50  00 00 00 64  00 00 00 00
 0020  60 02 10 00  F9 11 00 00  02 04 05 B4
```
#table(columns: (auto, auto, 1fr),
  [At], [Octets], [Meaning],
  [`00`], [`45`], [Version 4, a header of 5 words: 20 octets],
  [`02`], [`00 2C`], [Total length 44],
  [`04`], [`1A 2B 00 00`], [Identification, and neither flags nor an offset],
  [`08`], [`40 06`], [Time to live 64. The next protocol is 6: TCP (@protocols)],
  [`0A`], [`92 42`], [Header checksum],
  [`0C`], [`0A 00 02 0F`], [From 10.0.2.15],
  [`10`], [`C0 00 02 50`], [To 192.0.2.80],
  [`14`], [`C0 01 00 50`], [From port 49153 to port 80],
  [`18`], [`00 00 00 64`], [Sequence number 100, as in @handshake],
  [`20`], [`60 02`], [Data offset 6 words, and only SYN is set (@flags)],
  [`22`], [`10 00`], [Window 4096],
  [`24`], [`F9 11`], [Checksum, over a pseudo header with both addresses as well],
  [`28`], [`02 04 05 B4`], [Option 2: segments of up to 1460 octets (@options)],
)
== The checksum <sum>
The one's complement of the one's complement sum of all 16 bit words. What is carried out at the left comes back in at the right:
$ "sum" = sum_(i=0)^(9) w_i, quad "check" = not ("sum" mod 2^16 + floor("sum" / 2^16)) $
```text
 4500 + 002C + 1A2B + 0000 + 4006 + 0A00 + 020F + C000 + 0250  =  16DBC
 6DBC + 1 = 6DBD                                      ~6DBD  =  9242
```
Whoever receives it adds up all ten words, with the checksum among them, and gets FFFF. Back to @ip, @tcp, or @states.