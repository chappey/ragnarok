# Nuggets

What each isolated program does and what it promises. Code cites this page like a specification: `// Nuggets 5.2`. A nugget is a program, and what it can ask of the kernel is in [abi.md](abi.md).

## 1 Every nugget

- **1.1** One folder in `userspace/programs/`. What it says to the kernel or another program is a package in `userspace/lib/proto`, with types and limits only.
- **1.2** A part that knows nothing of nuggets, such as a cipher or a font reader, is a package without global state. Whoever calls it owns all memory. It never allocates: what it needs is in a struct of fixed size, on the stack, or passed in.
- **1.3** Everything from outside is hostile: disks, packets, certificates, fonts. Every offset, count and length is checked before use, no loop runs without a limit, and wrong input ends in `false`, never in a fault.
- **1.4** Every global is zero or constant at the start, as a restart puts the image back.

## 2 Files

- **2.1** `fat` and `exfat` answer the same questions, in `userspace/lib/proto/fs`: open a path, list, read. The kernel asks `fat` first, and `exfat` if that finds no volume it knows.
- **2.2** Each asks the kernel for blocks of one partition and gets no others. Drivers 10
- **2.3** `exfat` also writes: one whole file at a time, in pieces of 64 KiB, in place of a file of that name if there is one. It removes files and empty directories, makes directories, and changes a name within a directory. A directory grows when it has to, by a cluster at a time.
- **2.4** A power cut leaves a name with all of its old contents or all of the new. The new contents go to free clusters, then the entries change in one sector, then the old clusters are freed, with a flush between. A cut can lose track of free clusters, never of a file. While a name changes, the old and the new are both there for a moment, and a cut can leave both; removing one then keeps what the other has. The exception is a file whose first two entries another system put in different sectors.
- **2.5** Three run: `fat`, `exfat`, and a second `exfat` that alone may write. So one file can be read while the next is written.
- **2.6** It writes nothing if the main boot region is damaged, the directory has a damaged entry, or the volume has two allocation tables.

## 3 Hashes: `userspace/lib/crypto/hash`

- **3.1** SHA-256 and SHA-384, fed piece by piece. A running hash may be copied to get its value so far.
- **3.2** HMAC and HKDF over SHA-256.

```
Sha256 :: struct {...}
sha256_begin :: proc(h: ^Sha256)
sha256_add   :: proc(h: ^Sha256, data: []u8)
sha256_end   :: proc(h: ^Sha256) -> [32]u8
Sha384, sha384_begin, sha384_add, sha384_end -> [48]u8
hmac_sha256  :: proc(key: []u8, data: []u8) -> [32]u8
hkdf_extract :: proc(salt, secret: []u8) -> [32]u8
hkdf_expand  :: proc(key: [32]u8, info: []u8, out: []u8) -> bool
```

## 4 Ciphers: `userspace/lib/crypto/cipher`

- **4.1** AES-128-GCM and ChaCha20-Poly1305, in place, with a 16 byte tag.
- **4.2** AES and GCM use the instructions the processor has for them. No table is indexed by a secret and no branch depends on one, here and in 5.1.
- **4.3** `open` changes nothing and returns false if the tag is wrong. Tags are compared in constant time.

```
Kind :: enum u8 {Aes_128_Gcm, Chacha20_Poly1305}
Key  :: struct {...}
key_set :: proc(k: ^Key, kind: Kind, secret: []u8) -> bool
seal    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8)
open    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8, tag: [16]u8) -> bool
```

## 5 Public keys: `userspace/lib/crypto/curve`

- **5.1** X25519, in constant time. An answer of all zeroes is refused.
- **5.2** Checking signatures of ECDSA on P-256 and P-384, and of RSA with PKCS #1 v1.5 and PSS, 2048 to 4096 bits. These handle nothing secret. The salt of PSS is as long as the hash.

```
x25519        :: proc(scalar, point: [32]u8) -> (shared: [32]u8, ok: bool)
x25519_public :: proc(scalar: [32]u8) -> [32]u8
Curve :: enum u8 {P256, P384}
ecdsa_verify  :: proc(curve: Curve, public, digest, r, s: []u8) -> bool // public: the point uncompressed, 0x04 first
Digest :: enum u8 {Sha256, Sha384}
rsa_verify    :: proc(modulus, exponent: []u8, digest: Digest, value, signature: []u8, pss: bool) -> bool
```

## 6 Certificates: `userspace/lib/crypto/certificate`

- **6.1** Reads DER with one small reader, and rejects lengths that are not in their shortest form.
- **6.2** A chain counts if every link is signed by the next, the last by a root we have, all are valid now, all but the first may sign others, the path length holds, and the first names the server.
- **6.3** A critical extension that we do not know fails the chain, and so does any name constraint. Revocation is not checked.
- **6.4** A server is named by its host name, never by an address. A certificate that is not valid yet counts as expired.
- **6.5** The key that comes back is a slice of the first certificate, and lasts as long as that does.

```
Public_Key :: struct {kind: enum {Rsa, P256, P384}, modulus, exponent, point: []u8} // slices of the certificate
Root  :: struct {subject, key: []u8} // DER of the name and of SubjectPublicKeyInfo
Error :: enum u8 {None, Malformed, Expired, Wrong_Name, Untrusted, Bad_Signature, Unsupported}
chain_check :: proc(chain: [][]u8, server: string, now: i64, roots: []Root) -> (key: Public_Key, error: Error)
signature_verify :: proc(key: Public_Key, scheme: Scheme, data, signature: []u8) -> bool
```

## 7 Fonts: `userspace/lib/font`

- **7.1** TrueType outlines from an OpenType file, drawn as coverage from 0 to 255. No hinting, no layout tables, no color.
- **7.2** Whole and fixed point numbers only. The same glyph at the same size is always the same picture.
- **7.3** Composite glyphs have limits on depth and on parts.

- **7.4** `Text` draws characters of a font with one width for all into a picture, and keeps the last ones drawn. The font is Cascadia Mono, under the SIL Open Font License.

```
Font :: struct {...} // slices of the file
open       :: proc(file: []u8) -> (f: Font, ok: bool)
Metrics    :: struct {ascent, descent, line_gap: i32} // in 1/64 pixel, at the given size
metrics    :: proc(f: ^Font, size: i32) -> Metrics // size: pixels for one em
glyph_find :: proc(f: ^Font, character: rune) -> u16 // 0 if there is none
advance    :: proc(f: ^Font, glyph: u16, size: i32) -> i32 // 1/64 pixel
Picture    :: struct {pixels: []u8, stride, width, height: int, left, top: int} // from the pen on the baseline
draw       :: proc(f: ^Font, glyph: u16, size: i32, work: ^Work, into: []u8) -> (p: Picture, ok: bool)
```

## 8 Network: `userspace/programs/net`

- **8.1** The whole stack from Ethernet frames up, in one thread: ARP, IPv4, IPv6 with Neighbor Discovery, ICMP, UDP, DHCP, DNS, TCP, TLS (9) and HTTP. The kernel only passes frames (Drivers 11) and questions.
- **8.2** It opens connections and never accepts one. Nothing listens.
- **8.3** Fixed at the start: 4 connections with 256 KiB to receive and 32 KiB to send, 16 neighbors, one address of each kind.
- **8.4** It answers one question at a time. Whatever waits calls `pump`, which takes frames in and does what is due, so there are no callbacks and no second thread.
- **8.5** Left out: fragments, SACK, TCP timestamps, multicast groups, DHCPv6, and DNS over TCP.
- **8.6** A host that sends nothing for 20 seconds while we wait for it has gone silent, and the connection ends.
- **8.7** An answer comes in pieces of up to 64 KiB. The kernel asks for each, so a page that nobody wants any more stops there.

## 9 TLS: `userspace/programs/net/tls.odin`

- **9.1** TLS 1.3 only, as a client, for one connection at a time: X25519, with AES-128-GCM or ChaCha20-Poly1305. The processor must have AES, PCLMULQDQ and SSSE3, which the kernel checks at boot.
- **9.2** Nothing is sent or shown before the server has proven who it is. There is no way to go on in spite of a bad certificate.
- **9.3** The authorities we trust are in `roots.bin`, made from Mozilla's list by `odin run meta -- roots <bundle>`. The time comes from the machine's clock, so a wrong clock can fail a good certificate.
- **9.4** A connection that ends before the server says so is an error, unless the page was complete.
- **9.5** Left out: earlier versions, resuming a session, early data, a second try at the key exchange, and certificates of our own.

## 10 Desktop: `userspace/programs/wm`

- **10.1** A nugget like any other, that has the framebuffer and all keys and mouse events. The kernel knows nothing of tiles or focus. Programs have neither.
- **10.2** Each program shares one block with it, a `Window` with a picture behind it (`userspace/lib/proto/window`). The program draws, says which rows are new and raises a signal. The desktop writes the size it wants and events into it. Neither believes the other: sizes are cut to what there is, and counts are only used modulo the queue.
- **10.3** Tiles after Hyprland. A new window takes half of the focused one, split along its longer side. Nine workspaces, each a tree. The focus follows the mouse.
- **10.4** Keys, with Super: arrows move the focus, with Shift they swap windows; `1` to `9` show a workspace, with Shift they send the window there; `F` fills the screen; `Q` asks the window to close, with Shift it ends the program. Alt works too, except for `F` and `Q` without Shift, which text needs.
- **10.5** Every row of the screen is put together in memory and then copied, pointer included, so nothing flickers.
- **10.6** Everything it must know is in shared memory: which windows are open, and their pictures. If it ends, or takes no event for two seconds, the kernel starts it again. Programs notice nothing. What was on which workspace is lost.
- **10.7** The debug monitor is window 0, drawn by the kernel. In a panic the kernel takes the whole screen.
- **10.8** Left out: animation, transparency, floating windows, settings, a clipboard between programs.

## 11 Editor: `userspace/programs/edit`

- **11.1** `edit <path>` in the monitor opens a text file of up to 4 MiB. Four can be open. Their memory is set aside at boot, where each waits for a text; closing one starts it anew.
- **11.2** The text is in memory shared with the kernel, not with the desktop. The kernel keeps the partition and the path itself, so an editor can only ever write the file it was opened for.
- **11.3** After Helix: select, then act. Normal: `h j k l`, `w b e`, `x` lines, `%` all, `;` one character, `v` select mode, `gg ge gh gl gs`, `i a I A o O`, `d c y p P`, `u U`, `/ n N`, Control-U and Control-D.
- **11.4** `:w`, `:q`, `:q!`, `:wq` and `:<line>`. Closing the window is `:q`, which refuses while there are changes.
- **11.5** The mouse places the cursor, selects and scrolls.
- **11.6** The text is one row of bytes, moved on every edit. Edits are kept in one log of 8 MiB; when it is full it starts anew, and what was before cannot be undone.
- **11.7** Any bytes can be opened and are kept as they are. What is no UTF-8 is shown as one sign for each byte.
- **11.8** Left out: several cursors, colors for syntax, regular expressions, counts before keys, text that does not come from a US keyboard.

## 12 Tools: `userspace/programs/tools`

- **12.1** `grep`, `sed`, `head`, `tail`, `cut`, `wc`, `sort`, `hex` and `sha256`, after the Unix ones, with the options that see use. A tool turns bytes into bytes. It has no path, no disk and no other tool; the kernel feeds it the files that a line names.
- **12.2** All are one image, in four slots that are set aside at boot. Each stage of a line is a nugget of its own, started from the beginning and stopped at the end of the line.
- **12.3** Two neighbours share one pipe: 64 KiB, a count from each side, and the name of the file that is in it. Files go one after another, so each tool can treat them apart. A reader can leave a file early, or want nothing more at all, and the writer then stops.
- **12.4** The kernel keeps its own counts for the first and the last pipe. A tool that miscounts, crashes or never ends costs its line and nothing else: Control-C stops it, and the file behind `>` stays as it was.
- **12.5** What differs from Unix: every file has line numbers of its own in `sed`, which also says when an `s` never matched. There is one kind of pattern (13). Text is compared by its bytes.
- **12.6** Limits: a line of text has at most 1 MiB, and `sort` holds 7 MiB. Both say so when they are reached.
- **12.7** Left out: `uniq` is `sort -u`, `tr` is `sed`, `find` is `ls -r | grep`. `awk` and `xargs` would be a language, which this is not.

### A line in the monitor

- **12.8** Up to four parts with `|` between them, of which the first can be any command, and `> path` at the end. Quotes of both kinds keep spaces and signs together. There are no variables, conditions or scripts.
- **12.9** A path is `name`, `folder/name`, `/name` from the top of the partition, or `1:/name` from the top of partition 1. `*` and `?` in its last part stand for names that are there. `cd` changes where the first two begin.
- **12.10** `cp` and `>` replace a file only once the new one is complete, so `sort a > a` works. `mv` replaces nothing. Into another folder it copies and then removes, as exFAT has no single step for that; it does so for files only.
- **12.11** `rm` removes files and empty folders, and never a folder with something in it.

## 13 Patterns: `userspace/lib/pattern`

- **13.1** Extended regular expressions of POSIX.1-2024, and `\w \d \s \b`. The leftmost match counts, and of those the longest.
- **13.2** All ways to match are followed at once, so the time is at most the text times the pattern. No pattern can hang whoever uses it.
- **13.3** Text is UTF-8. Case is ignored for ASCII only, and every other character counts as part of a word.
- **13.4** A pattern has at most 1024 steps after repeats are written out. No reference back to a group within it: that cannot be done in 13.2.
