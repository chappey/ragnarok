# Services

What the programs of the system do, and how programs talk to each other. Code cites this page like a specification: `// Services 3.2`. What a program can ask of the kernel is in [abi.md](abi.md).

## 1 Shared memory: `userspace/lib/ipc`

- **1.1** Two programs that work together share one region, and each has the event that wakes the other. What lies in the region is a struct in `ipc`, with types, limits and the few procedures that keep both sides honest.
- **1.2** Everything from outside is hostile: the other side, disks, packets, certificates, fonts. A value in shared memory is read once and checked, every offset, count and length before its use. No loop runs without a limit, and wrong input ends in an error, never in a fault.
- **1.3** A program has one event of its own and waits for nothing else, except for hardware. So whenever it wakes, it looks at everything.
- **1.4** Where two sides take turns, a `Turn` says whose it is. Where one side writes and the other reads, each has a count that only rises, and an item lies at its count modulo the size.
- **1.5** Every global is zero or constant at the start, and a service gets its memory again when it starts again. It goes on from the counts that it finds there.
- **1.6** What several programs work out alike is in a library as well: `lib:fmt` puts text together from a pattern and values (`bprintf`, after Micro-fmt), turns numbers and UTF-8 into bytes and back and compares names without regard to case, and `lib:time` turns seconds since 1970 into a date and back.

## 2 The first program: `init`

- **2.1** It is in the kernel's image, together with `fat`, and starts all other programs of the system from `/PROGRAMS/` on the volume that is signed for this kernel (section 21). It is the only program that can.
- **2.2** The first region of every program is its `Start`: its own event, its arguments, the clock, a queue of messages from `init`, and one request to it. `Connect` brings a region and the event of the other side, `Disconnect` takes that back, and `Ended` tells the fate of a program that this one has started: whether it failed, its last word, and a code. That is 0 unless the program left another one in its `Start`, and never 0 if it failed.
- **2.3** A program can reach what it was started with and nothing else: a window and the font, or two pipes. A file, a folder, the network, sound, telemetry, the clipboard, `Launch` and what is behind the windows have to be named in `Run`. Only a program that was given `Launch` can ask for `Run`, and it can pass on only what it has itself (Security 3). A terminal in a window has all of that. The window manager has none of it: it asks `init` for an `App`, one of a few programs that get what a table says.
- **2.4** Each partition gets a service of its own, `fat` or else `exfat`. Disks can come and go.
- **2.5** A service that ends starts again, at once or half a second later if it had only just begun. `init` made all connections and still has them, so the new one gets them all and its clients notice nothing. A request that was open fails, as it may have been the reason.
- **2.6** The window manager is also ended if it takes no event for some seconds, and a file system if it does not respond to `init` for two minutes.
- **2.7** If `init` ends, the kernel stops: nobody else could start a program.

## 3 Files: `fat` and `exfat`

- **3.1** Both handle the same requests, one after another, for up to 32 clients: open, list and read, and for `exfat` also create, write, remove, rename and make a folder. Each client has one file or folder open.
- **3.2** With the connection, `init` tells the service what the client is confined to: a volume, a folder or one file. The service puts that in front of every path and refuses `..`.
- **3.3** One file is written at a time, whole and in chunks of 64 KiB. It gets its name with `Keep`, in place of a file of that name if there is one. Whoever had the old one open can read no more of it.
- **3.4** A power cut leaves a name with all of its old contents or all of the new. The new contents go to free clusters, then the entries change in one sector, then the old clusters are freed, with a flush between. A cut can lose track of free clusters, never of a file. While a name changes, the old and the new are both there for a moment, and a cut can leave both; removing one then keeps what the other has. The exception is a file whose first two entries another system put in different sectors.
- **3.5** Nothing is written if the main boot region is damaged, the directory has a damaged entry, or the volume has two allocation tables. `fat` never writes.
- **3.6** Of each file and folder they also tell when it was last changed, in seconds since 1970 in UTC; 0 if the volume does not say or says nonsense. FAT does not know the zone of its times, so they are taken as UTC.

## 4 Network: `userspace/programs/net`

- **4.1** The whole stack from Ethernet frames up, in one thread: ARP, IPv4, IPv6 with Neighbor Discovery, ICMP, UDP, DHCP, DNS, SNTP, TCP, TLS (10) and HTTP. The kernel only passes frames (Drivers 11).
- **4.2** It opens connections and never accepts one. Nothing listens.
- **4.3** Fixed at the start: 4 connections with 256 KiB to receive and 32 KiB to send, 16 neighbors, one address of each kind.
- **4.4** It handles one request at a time, for up to 32 clients in turn. Whatever waits calls `pump`, which takes frames in and does what is due, so there are no callbacks and no second thread.
- **4.5** Left out: fragments, SACK, TCP timestamps, multicast groups, DHCPv6, and DNS over TCP.
- **4.6** A host that sends nothing for 20 seconds while we wait for it has gone silent, and the connection ends.
- **4.7** A response comes in chunks of up to 64 KiB. The client asks for each, so a page that nobody wants any more stops there.
- **4.8** A client that leaves a chunk unread for ten seconds gets no more.
- **4.9** It sets the clock by SNTP (RFC 4330): as soon as there is an address, about every four and a half hours after that, and at `net sync [host]`. It asks the server that DHCP names, or else `time.cloudflare.com`. After a failure it waits for 64 seconds, and twice as long each time. A server that refuses is not asked again. Without an answer the clock is the one of the machine, as read at the boot.
- **4.10** An answer counts only if it returns the random 64 bits of the question, comes from the right host and port, and is from a server that knows the time (stratum 1 to 15). By itself `net` moves the clock by no more than a day from where it was at its start; `net sync` may go further.
- **4.11** `net` tells `init` when the machine was started, in seconds since 1970, with the request `Clock`, which `init` takes from nobody else (Security 3.14) and only between 2026 and 2099. `init` writes it to the `Start` of every program that runs, in one piece, and gives it to those that start later. Nobody has to be told: `now_unix` reads it each time. The clock that counts microseconds never jumps, and all deadlines use that one.
- **4.12** It asks for pages packed with gzip and unpacks them, so nobody else notices. A page may have 1 GiB, and that counts once it is unpacked, so a small response cannot become more than a large one could. If it breaks off or its CRC-32 or length is wrong, the page has failed, as with a connection that ends too early. A server that packs a page in another way, or twice, is refused.

## 5 Windows: `wm`

- **5.1** A program like any other that has the screen and all keys and mouse events. The kernel knows nothing of tiles or focus.
- **5.2** Each program shares a `Window` with it, with a picture behind. The program draws at the size it was told, says which rows are new and wakes it. The window manager writes events into it. Sizes are cut to what there is. `Focus` and `Blur` say when the keys come and go, also while a menu has them. After a `Blur` no key is down, and after a `Focus` come the modifiers that are.
- **5.3** Tiles after Hyprland. A new window takes half of the focused one, split along its longer side; the split stays as it is until it is turned. Ten workspaces, each a tree. The focus follows the mouse.
- **5.4** All keys are with Super:

| Key | Does | With Shift | With Control |
|---|---|---|---|
| `Q` | opens a terminal | | |
| `E`, `R` | open `files` and `launcher` | | |
| `W`, `S` | chooses a wallpaper, and saves a picture of the screen | | |
| `C` | closes the window | ends its program | |
| `M` | minimizes the window, or brings it back | shows the minimized ones | |
| `` ` `` | shows the scratchpad | sends the window there | |
| `F` | fills the screen | fills all but the bar | |
| `O` | turns the split | | |
| `H J K L` | move the focus | swap windows | resize |
| `1` to `9`, `0` | show a workspace | send the window there | |
| `Tab`, `[`, `]` | show the workspace before, or the next to a side | | |
| `V` | | shows the clipboard | |
| `Escape`, `/` | show the power menu and this list | | |

- **5.5** The scratchpad and the minimized windows are two more workspaces, which come up above the one on show and have no number. While one of them is up it has the keys, and new windows go there. An empty scratchpad gets a terminal. Whichever loses its last window goes away.
- **5.6** The bar at the bottom shows the workspaces, the load of all cores, the memory in use, the title of the window, the address of the machine, the volume and the time in UTC. For five seconds the title makes room for what a program that it opened said at its end. A click on the volume mutes it and brings it back, and the wheel changes it by 5 %. A part for which there is no room is left out. In the menus the mouse works as in any list of `lib:ui`, and a click beside a menu closes it.
- **5.7** Every row of the screen is put together in memory and then copied, so nothing flickers. What lies in one tile, or on its border, is copied or filled at once. What changes while a picture is on its way to a graphics card waits for the next one. The card draws the pointer; without one it is part of the rows.
- **5.8** When the screen gets another size, `init` first gives the windows that need it larger memory, which comes as another `Connect` with the same number, and then tells the window manager. That works out the bar and the tiles anew, and the size of the text. A window for which there was no memory stays empty where it would be too large.
- **5.9** The clipboard belongs to the window manager, which keeps the last eight texts. It gives one only to the window with the keys, and only when the user picks it from the list. A program that was given `Clipboard` can also put a text there, one for each key or button that it got, and ask for the newest one while it has the keys, as the editor does on Space and `p`. No other program can do either.
- **5.10** The launcher has the folder `/programs` of each volume, and starts what is in there with a window and nothing else. It gets the windows as arguments. For everything else its status says what the user chose when it ends: `open terminal`, `files`, `sysmon`, `snake` or `doom`, `window <number>`, `restart` or `poweroff`. The window manager then does that, if it is one of these. With the argument `wallpapers` it lists the PNG files in `/wallpapers` instead, and stays open, so that one can try them.
- **5.11** What was on which workspace is lost when it starts again.
- **5.12** Colors and distances are in `userspace/lib/theme`, and nowhere else.
- **5.13** Left out: animation, transparency, windows that float, settings.
- **5.14** It counts what its work costs: the frames, their pixels, how long it took to put the last one together and the longest one, and how long the card took. Each program counts its own pictures in its `Window`, in the same way for all as `lib:app` does it, and that is the word of the program. `perf` prints all of this, with the time the cores were idle and the interrupts, as plain rows for people and scripts alike. What a key costs is the difference between two of these, if `frames` rose by one in between: the clock in the bar draws one each second. The counters are memory that whoever has the telemetry can read (Security 3.15). They wake nobody, so looking does not change what is seen.
- **5.15** A program can ask to hold the mouse, by `captures` in its `Window`. That is a wish and not a request: it stays until the program takes it back, and gets no response. While it holds, no pointer is seen, its place stays as it was, and motion comes as `Motion_Relative`, by how much and not where to, also past the edges of the screen. It holds only in the window with the keys, and only once the user has pressed a key or a button there, so that a pointer on its way elsewhere is not caught. Super ends it, and so does all that takes the keys away. Then the next key or click in the window begins it again. How other systems do this is in [interfaces.md](interfaces.md), 3.

## 6 Sound: `audio`

- **6.1** Every program that plays has a stream of its own: 48 kHz, 16 bit, two channels, 1.4 s of room, so that a program can meanwhile draw a large window. The service adds them up into the ring of the sound card (Drivers 9) and cuts what is too loud.
- **6.2** One volume for everything, which only terminals and the window manager can set. Each stream also says how much softer it wants to be itself.
- **6.3** It stays at most 85 ms ahead of the card, so a new sound starts soon, and a change of a volume is heard as soon.
- **6.4** A program can take back what the service has not taken yet (`audio_take_back`). What may be on its way at that moment fades away within 5 ms, and what is written next follows after 85 ms. So a pause or another place in a track does not wait until the stream is empty.

## 7 Tools: `userspace/programs/tools`

- **7.1** `grep`, `sed`, `head`, `tail`, `cut`, `wc`, `sort`, `hex`, `sha256`, `diff`, `patch`, `gzip`, `gunzip`, `zip` and `unzip`, after the Unix ones, with the options that see use. A stream tool turns bytes into bytes. It has no path, no disk and no other tool; the terminal feeds it the files that a line names. Only `patch` and `unzip` get a connection as well, to the one file or folder that they are about (22.8).
- **7.2** All are one image. Each stage of a line is a program of its own, started for that line.
- **7.3** Two neighbours share one pipe: 64 KiB, a count from each side, and the name of the file that is in it. Files go one after another, so each tool can treat them apart. A reader can leave a file early, or want nothing more at all, and the writer then stops.
- **7.4** The terminal keeps its own counts for the first and the last pipe. A tool that miscounts, crashes or never ends costs its line and nothing else: Control-C stops it, and the file behind `>` stays as it was. A stream only counts as complete if whoever writes it says so, and one that failed or was cut off never does. The next tool then waits for the rest until it is stopped with the line, so `patch` never takes a part of a patch for all of it.
- **7.5** What differs from Unix: every file has line numbers of its own in `sed`, which also says when an `s` never matched. As in GNU `sed`, an empty match right behind another one does not count. There is one kind of pattern (16). Text is compared by its bytes.
- **7.6** Limits: a line of text has at most 1 MiB, and `sort` and `tail` hold 7 MiB. All say so when they are reached. `diff` takes 32 MiB and a million lines in both files together, and what one `gunzip` or `unzip` puts out is at most 1 GiB.
- **7.7** Left out: `uniq` is `sort -u`, `tr` is `sed`, `find` is `ls -r | grep`. `awk` and `xargs` would be a language, which this is not.
- **7.8** `diff <old> <new>` prints a unified diff (26), or nothing if the files are the same. Its code is 1 if they differ and 0 if not, and a difference is no failure, so `diff a b > p` and `diff a b | patch c` work. `patch <file> [patch]` changes one file by one diff. Every place has to be where the diff says and just as it says. If one is not, the message has the line of both, and the file stays as it was. It also stays if the patch breaks off, has something else behind it, or is for several files. The names in the patch mean nothing: the file is the one that was named, and a new one if it is not there and the patch begins with nothing.
- **7.9** `gzip` and `gunzip` go from bytes to bytes, so the result needs a `>`. Several files become the members of one, which `gunzip` puts together again. The CRC-32 and the length of each are checked. What was printed before an error is no good, and nothing behind `>` is saved then.
- **7.10** `zip [-r] <path...>` puts an archive out, with the paths as they were typed but without a volume or anything that leads up. A file is stored if packing does not make it smaller. All have the date 1980-01-01, as a tool is told no other. `unzip <file> [folder]` looks at everything before it writes anything: that no name leads out of the folder or could not be one, that none is there twice or already in the folder, that both headers of a file agree, and that its data has the size and the CRC-32 it should have. Only then it writes, each file whole or not at all, and never in place of another. If the volume is full in the middle, the files before that stay. `-l` only lists, and needs no folder.
- **7.11** Left out of archives: encryption, Zip64 and so files of 4 GiB, several parts, other methods, and times, rights and links, which come out as files with a path in them.

## 8 Editor: `userspace/programs/edit`

- **8.1** `edit <path>` in a terminal opens a text file of up to 4 MiB.
- **8.2** Its connection to the volume is confined to that one file, so an editor can only ever write the file it was opened for.
- **8.3** After Helix: select, then act. Normal: `h j k l`, `w b e`, `x` lines, `%` all, `;` one character, `v` select mode, `gg ge gh gl gs`, `G`, `f t F T` and a character of the line, `i a I A o O`, `d c y p P`, `u U`, `/ n N`, Control-U and Control-D. A number before a key that moves, or before `u` and `U`, does it as often; `10G` goes to line 10. Space and `y`, `p` or `P` use the clipboard of the system.
- **8.4** `:w`, `:q`, `:q!`, `:wq` and `:<line>`; `ZZ` is `:wq` and `ZQ` is `:q!`. Closing the window is `:q`, which refuses while there are changes.
- **8.5** The mouse places the cursor, selects and scrolls.
- **8.6** Line numbers count from the line of the cursor. The cursor is a block, in insert mode a bar, in select mode a line below. The text is one row of bytes, moved on every edit. Edits are kept in one log of 8 MiB; when it is full it starts anew, and what was before cannot be undone. The last row has the mode, the file, `[+]` if it has changes, what there is to say, the keys that wait for more, and the line and column.
- **8.7** Any bytes can be opened and are kept as they are. What is no UTF-8 is shown as one sign for each byte.
- **8.8** `/` takes a pattern as `grep` does (`lib:pattern`), and without a capital letter in it all letters are alike. Matches are marked while it is typed, until Escape. A match is within one line. A search that takes longer than a second gives up.
- **8.9** The bracket that belongs to the one at the cursor is marked. A new line gets the indentation of the one before, and one level more behind an opening bracket; a closing bracket that begins a line goes below the line of its opening one. None of this knows strings or comments.
- **8.10** `.odin` and `.md` files have colors. A lexer goes through what is on show and keeps nothing but the state at every 4 KiB of text, such as how many comments are open, so it needs no memory beyond a fixed table. It knows words, not meaning. Of a line it looks at the first 4 KiB.
- **8.11** Left out: several cursors, colors for other languages, and text that does not come from a US keyboard.

## 9 Terminal: `terminal`

- **9.1** Each window is a program of its own. One more, without a window, talks through COM1, so the machine can be used without a screen.
- **9.2** `help` lists all tools and apps, and `help <name>` tells what the registry knows of one (22). An app opens by its name with the files or the folder behind it. `run [options] <program> [args...]` starts a program in a window. It gets what the options name ([program.md](program.md) 1.3) and nothing else. A program is a name in `/PROGRAMS/`, or a path.
- **9.3** Up to four parts with `|` between them, of which the first can be any command and any can be a program that reads and writes streams, given by its path, and `> path` at the end. Some tools need files by name, such as `diff`, and can only come first. Quotes of both kinds keep spaces and signs together. There are no variables, conditions or scripts.
- **9.4** A path is `name`, `folder/name`, `/name` from the top of the partition, or `1:/name` from the top of partition 1. `*` and `?` in its last part stand for names that are there. `cd` changes where the first two begin.
- **9.5** `cp` and `>` replace a file only once the new one is complete, so `sort a > a` works. `mv` replaces nothing. Into another folder it copies and then removes, as exFAT has no single step for that; it does so for files only.
- **9.6** `rm` removes files and empty folders, and never a folder with something in it.
- **9.7** A selection with the mouse goes to the clipboard once the button is let go. Text that is pasted never ends a line, so nothing runs by itself.
- **9.8** The prompt is the volume and the current folder, such as `1:/notes> `. Of a path that would take more than half a row only the last folders are shown, behind `../`.
- **9.9** Tab finishes the word before the cursor, or lists what it could become: a tool or app, an option, or a file or folder of any volume, whichever the registry says can stand there (22). Behind `|` those are the stream tools that read from it, and the files that such a tool is given. A name with a space gets quotes. Names that a US keyboard cannot type are left out.
- **9.10** The keys in a line are those of readline. The last 256 lines are kept until the terminal closes. Control-R looks back through them for what is typed then, and once more goes further back; Enter runs what was found, Control-G or Escape gives up, Backspace takes back a character, and any other key edits it. Control-L clears the screen.
- **9.11** At least 2000 lines can be looked at again, with Shift and Page Up or Page Down and with the wheel, also those from before Control-L. The view stays where it is while more is printed, and any key that types goes back to the end.
- **9.12** In a window, folders and what `grep` found have a color of their own. The terminal adds it as it draws, by looking for the pattern of the line once more, so no tool knows of it and nothing but plain text gets into a pipe, a file or COM1.
- **9.13** A program with `Launch` can start `terminal` between two pipes. It then holds what was named for it like any other program, and does one line without a prompt. Its arguments are the files and folders that it was given, `=` in front of each word of the line, `|` between tools, `>` in front of a path to save to, and `<` if the first tool may read what comes through the pipe. What the line prints comes back as the first file of the other pipe, and what a person would be told as the second. A path without a volume begins in the first folder that was given. Tools of the kind `Prompt` and apps are refused.

## 10 TLS: `userspace/programs/net/tls.odin`

- **10.1** TLS 1.3 only, as a client, for one connection at a time. The secret comes from X25519MLKEM768 (25.2) if the server has that, or else from X25519. The data is under AES-256-GCM and SHA-384 if the server has it, or else AES-128-GCM or ChaCha20-Poly1305 with SHA-256. The processor must have AES, PCLMULQDQ and SSSE3, which the kernel checks at boot.
- **10.2** Nothing is sent or shown before the server has proven who it is. There is no way to go on in spite of a bad certificate.
- **10.3** The authorities we trust are in `roots.bin`, made from Mozilla's list by `odin run meta -- roots <bundle>`. The time is that of 4.9. If it is wrong, a good certificate can fail.
- **10.4** A connection that ends before the server says so is an error, unless the page was complete.
- **10.5** Left out: earlier versions, resuming a session, early data, and certificates of our own.
- **10.6** Only the share for X25519MLKEM768 is sent at once, as it is large and most servers want it. One that has only X25519 asks for that, which costs one more round trip. It may ask once, for something that we offered and did not send, and may have a cookie of up to 4 KiB sent back. Both hellos count for the check at the end, so nobody on the way can talk the two sides into the weaker one.
- **10.7** `net` in the terminal shows the key exchange and the suite of the last connection that was secure.

## 11 Hashes: `userspace/lib/crypto/hash`

- **11.1** SHA-256 and SHA-384, fed chunk by chunk. A running hash may be copied to get its value so far.
- **11.2** HMAC and HKDF over either. What comes back has room for the longer one, and only the first `digest_bytes` count.

```
Sha256 :: struct {...}
sha256_begin :: proc(h: ^Sha256)
sha256_add   :: proc(h: ^Sha256, data: []u8)
sha256_end   :: proc(h: ^Sha256) -> [32]u8
Sha384, sha384_begin, sha384_add, sha384_end -> [48]u8
Kind :: enum u8 {Sha256, Sha384}
digest_bytes :: proc(kind: Kind) -> int
digest_of    :: proc(kind: Kind, parts: ..[]u8) -> [48]u8 // of all parts, one after another
hmac         :: proc(kind: Kind, key, data: []u8) -> [48]u8
hkdf_extract :: proc(kind: Kind, salt, secret: []u8) -> [48]u8
hkdf_expand  :: proc(kind: Kind, key, info, out: []u8) -> bool
```

## 12 Ciphers: `userspace/lib/crypto/cipher`

- **12.1** AES-128-GCM, AES-256-GCM and ChaCha20-Poly1305, in place, with a 16 byte tag.
- **12.2** AES and GCM use the instructions the processor has for them. No table is indexed by a secret and no branch depends on one, here and in 13.1.
- **12.3** `open` changes nothing and returns false if the tag is wrong. Tags are compared in constant time.

```
Kind :: enum u8 {Aes_128_Gcm, Chacha20_Poly1305, Aes_256_Gcm}
Key  :: struct {...}
secret_bytes :: proc(kind: Kind) -> int
key_set :: proc(k: ^Key, kind: Kind, secret: []u8) -> bool
seal    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8)
open    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8, tag: [16]u8) -> bool
```

## 13 Public keys: `userspace/lib/crypto/curve`

- **13.1** X25519, in constant time. A result of all zeroes is refused.
- **13.2** Checking signatures of ECDSA on P-256 and P-384, and of RSA with PKCS #1 v1.5 and PSS, 2048 to 4096 bits. These handle nothing secret. The salt of PSS is as long as the hash.

```
x25519        :: proc(scalar, point: [32]u8) -> (shared: [32]u8, ok: bool)
x25519_public :: proc(scalar: [32]u8) -> [32]u8
Curve :: enum u8 {P256, P384}
ecdsa_verify  :: proc(curve: Curve, public, digest, r, s: []u8) -> bool // public: the point uncompressed, 0x04 first
rsa_verify    :: proc(modulus, exponent: []u8, digest: hash.Kind, value, signature: []u8, pss: bool) -> bool
```

## 14 Certificates: `userspace/lib/crypto/certificate`

- **14.1** Reads DER with one small reader, and rejects lengths that are not in their shortest form.
- **14.2** A chain counts if every link is signed by the next, the last by a root we have, all are valid now, all but the first may sign others, the path length holds, and the first names the server.
- **14.3** A critical extension that we do not know fails the chain, and so does any name constraint. Revocation is not checked.
- **14.4** A server is named by its host name, never by an address. A certificate that is not valid yet counts as expired.
- **14.5** The key that comes back is a slice of the first certificate, and lasts as long as that does.

```
Public_Key :: struct {kind: enum {Rsa, P256, P384}, modulus, exponent, point: []u8} // slices of the certificate
Root  :: struct {subject, key: []u8} // DER of the name and of SubjectPublicKeyInfo
Error :: enum u8 {None, Malformed, Expired, Wrong_Name, Untrusted, Bad_Signature, Unsupported}
chain_check :: proc(chain: [][]u8, server: string, now: i64, roots: []Root) -> (key: Public_Key, error: Error)
signature_verify :: proc(key: Public_Key, scheme: Scheme, data, signature: []u8) -> bool
```

## 15 Fonts: `userspace/lib/font`

- **15.1** TrueType outlines from an OpenType file, drawn as coverage from 0 to 255. No layout tables, no color.
- **15.2** Whole and fixed point numbers only. The same glyph at the same size is always the same picture.
- **15.3** Glyphs are fitted to the rows of pixels: the baseline, the tops of small and of capital letters, what hangs below and level strokes move to whole rows, and the rest follows in proportion. The heights are measured from the letters; the programs inside the font are not run. Widths stay as they are.
- **15.4** A color is mixed with its background by light (18.3), so thin strokes keep their weight.
- **15.5** Composite glyphs have limits on depth and on parts.
- **15.6** `Renderer` draws characters of a font with one width for all into a picture, and keeps the last ones drawn. A character may reach half a cell into the ones beside it. `Grid` is a window full of them. The font is JetBrains Mono, under the SIL Open Font License.

```
Font :: struct {...} // slices of the file
open       :: proc(file: []u8) -> (f: Font, ok: bool)
Metrics    :: struct {ascent, descent, line_gap: i32} // in 1/64 pixel, at the given size
metrics    :: proc(f: ^Font, size: i32) -> Metrics // size: pixels for one em
glyph_find :: proc(f: ^Font, character: rune) -> u16 // 0 if there is none
advance    :: proc(f: ^Font, glyph: u16, size: i32) -> i32 // 1/64 pixel
Bitmap     :: struct {pixels: []u8, width, height: int, left, top: int} // from the pen on the baseline
hints_make :: proc(f: ^Font, size: i32, scratch: ^Scratch) -> Hints
glyph_draw :: proc(f: ^Font, glyph: u16, size: i32, hints: ^Hints, scratch: ^Scratch, into: []u8) -> (p: Bitmap, ok: bool)
```

## 16 Patterns: `userspace/lib/pattern`

- **16.1** Extended regular expressions of POSIX.1-2024, and `\w \d \s \b`. The leftmost match counts, and of those the longest.
- **16.2** All ways to match are followed at once, so the time is at most the text times the pattern. No pattern can hang whoever uses it.
- **16.3** Text is UTF-8. Case is ignored for ASCII only, and every other character counts as part of a word.
- **16.4** A pattern has at most 1024 instructions after repeats are written out. No reference back to a group within it: that cannot be done in 16.2.

## 17 Pictures: `userspace/lib/image`, `wallpaper` and `screenshot`

- **17.1** PNG and nothing else, but all of it: every color type and depth, interlaced or not, transparency, and the CRC of every chunk that is used. Up to 32 MiB in the file, 24 million pixels and 16384 on a side. Colors are taken as sRGB; gamma and color profiles are ignored.
- **17.2** It is written as 8 bit RGB without filters, in one block with the fixed codes of RFC 1951, 3.2.6. Of earlier text only the last place with the same three bytes is tried, which is quick and does well with a screen, that has few colors.
- **17.3** `wallpaper` scales the picture so that it covers the screen, and cuts what is left over at two sides. It averages if the picture is larger and mixes neighbors if it is smaller, and dithers what comes out, so that a slow gradient shows no steps. A damaged picture is not shown. Then it ends, and only the pixels stay.
- **17.4** `init` remembers which file that was, and starts `wallpaper` again when the screen has another size or the window manager has started again. Until it is done the old picture stays, with a plain color where it does not reach. Until somebody chooses another it is `/WALLPAPERS/DEFAULT.PNG` beside `/PROGRAMS/`, also after a restart of the machine. `meta` draws that one when it builds the image, and signs it.
- **17.5** For Super+S the window manager puts the screen together once more, without the pointer, for `screenshot`. That saves it in `/screenshots` of the first volume that can be written, under the date and time in UTC. The folder is made if it is not there. Between two pipes it writes the picture to the pipe instead (24.6).

## 18 Drawing: `userspace/lib/draw`

- **18.1** A `Surface` is memory with 32-bit pixels, `0x00RRGGBB`, and a clip. Everything takes places in the whole surface and draws only what is in the clip. With a pitch of 0 a surface is one row that stands for any: so the window manager puts the screen together row by row with the same calls.
- **18.2** `fill`, `stroke`, `hline`, `rounded_rect`, `line`, `circle` and `triangle`, the last two filled. `blit` copies a part of a picture, `stretch` puts it on a rectangle of any size by the nearest pixel, and `sprite` leaves out one color and can mirror it. Edges are not smooth, except for round corners. No turning, and no other curves.
- **18.3** Colors are mixed by their light and not by their sRGB numbers. The corners are worked out once for each radius up to 16, from 64 samples of each pixel.
- **18.4** A `Rect` is cut up by `split_top`, `split_bottom`, `split_left` and `split_right`, which take a part off and leave the rest. A part is never larger than what there is.

## 19 Parts of windows: `userspace/lib/ui`

- **19.1** Immediate mode: a program draws its whole window for each picture, and each call both draws a part and returns what the user did with it. There is no tree of widgets, no callback and nothing to keep in step.
- **19.2** The program owns the `Context` and whatever lasts, such as which row of a list is picked. Nothing allocates.
- **19.3** A click counts when the button goes up over the place where it went down, but in a list at once. A program draws after each event of a button, so that two quick clicks are two.
- **19.4** The `Context` remembers up to 64 places that look different under the pointer. Motion asks for a new picture only when the pointer comes to another of them, or to another row.
- **19.5** `lib:app` draws these pictures in memory, compares them with what is shown, and copies only rows that differ.
- **19.6** `terminal` and `edit` use the grid of `lib:font` instead: they are all text, and it draws only cells that changed.
- **19.7** A dialog lies on top of the window and asks one question with two answers. Until it has one, no click and no wheel gets to what is behind it. It answers to `y`, `n` and Escape and to its buttons, and to nothing else: Enter could have been typed ahead.
- **19.8** A slider is a meter that the pointer sets, by a click or by pulling. While it is held, every motion asks for a new picture, and the program sees whether it still moves or was let go.
- **19.9** Left out: focus that moves between parts by Tab, text of different sizes, icons, menus.

## 20 Signatures: `userspace/lib/crypto/lms`

- **20.1** Leighton-Micali signatures (RFC 8554) with all sets of parameters of NIST SP 800-208, 4.1. They need nothing but SHA-256, so there is no new mathematics to trust, and a quantum computer does not break them.
- **20.2** Only checking is in the system. Each key can sign a fixed number of times, and each of its leaves only once: whoever sees two messages signed with one leaf can sign a third. So the signer is in `meta/`, and has to remember which leaves are used up.

```
verify          :: proc(key: ^Public_Key, message, signature: []u8) -> bool
signature_bytes :: proc(key: ^Public_Key) -> (bytes: int, ok: bool)
```

## 21 The signed system: `userspace/lib/manifest`

- **21.1** `/PROGRAMS/MANIFEST` is one signature, and behind it an entry of 96 bytes for each file of the system: its SHA-256, and its path from the top of the volume. `meta` writes it for all files in `/PROGRAMS/`, `/WALLPAPERS/` and `/MUSIC/`. The key that it is checked with is in `init`, and so in the kernel's image.
- **21.2** `init` looks at the FAT32 volumes one after another until it finds one whose list is signed for this kernel, and lets go of the others meanwhile. On COM1 it names each one whose list is not signed for this kernel. If no volume is good, it waits for a disk.
- **21.3** From that volume it loads only what is in the list, and only if the hash is right. It checks its own copy in memory, so a disk that answers differently the second time gains nothing. What was refused is named on COM1 as long as no terminal is there, and after that the terminal says it.
- **21.4** The picture is checked in the same way, but `wallpaper` reads it once more through its own connection. A disk that changes it in between can do no more than any other picture (Security 3.10).
- **21.5** Programs on other volumes are not signed. They get only what they were started with, like all others (Security 3).
- **21.6** Each build makes a key of its own (`LMS_SHA256_M32_H5`, `LMOTS_SHA256_N32_W4`), signs once and forgets it. So a kernel takes only the files that were built with it.
- **21.7** `odin run meta -- keygen` makes a key that stays instead, `build/lms.key`, for 1024 builds (`LMS_SHA256_M32_H10`). Before each signature the number of the next leaf is on the disk. When all are used up `meta` refuses to sign. An older copy of that file must never be brought back.

## 22 Tools and apps: `userspace/lib/tool`

- **22.1** A tool has no window and asks nothing. It gets words, and files or bytes, and gives bytes and a word on how it went. An app has a window and a user (Architecture, "Tools and apps"). `tone` and `vol` are tools, for instance, and `play` is an app.
- **22.2** Each has one entry in the registry: its name, one line on what it does, its arguments with their types and how many there may be, its options with their values, and what whoever runs it has to hold. All of it is constant data, so a program can read it without running anything.
- **22.3** A tool is one of three kinds. `Stream` is a program between two pipes (7), which works on whatever it is fed. `Builtin` is done by whoever runs the line, with the files, the network and the rest that it holds. `Prompt` changes the terminal it is typed in (`cd`, `help`, `run`, `exit`), and is no use to anybody else.
- **22.4** What a tool needs is a fact for whoever grants, and not a grant: the registry gives nobody anything. A line can only do what its terminal, or whoever else runs it, holds itself (Security 3.1). The volume of everything and the power switch cannot be passed on (Security 3.14), so only a terminal of the user can do those.
- **22.5** An option is one letter behind `-`, of which several can stand together, or a word behind `--`. A value follows as the next word, or joined to its letter. `--` ends the options. If a tool has none, a word with `-` in front is an argument.
- **22.6** Nothing else keeps a list of names. The terminal has a table from tools to procedures, which the compiler wants complete, and the launcher shows the apps that make sense by themselves.
- **22.7** What a tool prints is text and nothing else. Colors are the business of the window that shows it (9.12), and never get into a pipe, a file or COM1.
- **22.8** An argument of a stream tool is either fed or given. If it is fed, the tool sees the bytes and not the path. If it is given, the tool gets the path and a connection confined to that one file or folder, as an app does, and nothing else of the volume. The registry says which it is, and the terminal passes on the connection.
- **22.9** An app can take either a file or a folder, as `play` does. Whoever starts it looks which it is, and gives a connection to that one file or to all in that folder.

## 23 File browser: `userspace/programs/files`

- **23.1** It shows one folder at a time: folders first, then by name, with the size and when each was changed, in UTC. In a narrow window the time goes first, then the size. It holds up to 4096 entries and says if there are more.
- **23.2** Keys: `j k g G` and the page keys move, `l` or Enter opens, `h` goes up, `R` reads the folder again, `q` ends. `p` plays the file, or all in the folder. A file opens in `edit`, a `.png` in `imgview`, a `.flac` or `.wav` in `play`, a `.wad` in `doom`, and each gets that one file only; only `edit` can change it.
- **23.3** `/` filters the list while one types, without regard to case. Enter keeps the filter, Escape drops it.
- **23.4** `n` makes an empty file and `N` a folder, `r` renames and `d` deletes. Nothing that exists is replaced. `d` asks first (19.7), as there is no way back, and a folder must be empty.
- **23.5** Left out: copying, moving to another folder, choosing several, and other orders. The terminal has `cp` and `mv`.

## 24 Bridge: `userspace/programs/bridge` and `userspace/lib/json`

- **24.1** Programs on the host drive the machine through it: scripts, tests and agents. `init` starts it if whoever runs the machine attached a virtio console (Drivers 14), and never otherwise. `odin run meta -- run --rpc` attaches one, at port 47110 of the host itself, and `odin run meta -- rpc describe` asks. `--rpc=<port>` and `rpc --port=<port>` take another port, for more than one machine (24.10). QEMU listens before the machine has started, and what arrives before the bridge runs is lost: whoever connects asks for something harmless, such as `windows`, until there is an answer, as `meta` does.
- **24.2** A request is one line of JSON, `{"id":1,"method":"call","params":{...}}`, and gets one line back, with `result` or with `error` and the same `id`. An `id` is a number or a string and comes back as it was written. Requests are done one after another. A line has at most 1 MiB. A member that nobody knows, or that is there twice, is an error, so nothing that was asked for is ever left out without a word. Empty lines mean nothing between requests. `meta` makes one line of params that have several, but refuses a control character inside a string, which RFC 8259, 7 wants escaped. It tells of each response that it finds and did not ask for.
- **24.3** For each 32 KiB of a response the host sends an empty line, as QEMU drops what it cannot get rid of. If anything else comes instead, or nothing for ten seconds, the rest of that response is dropped, and its line ends there.
- **24.4** `describe` tells all of this: the methods, each with the names of its params and an example of them, every tool and app of the registry (22) with its options, arguments and needs, the volumes, and the version. The names and the examples stand in one table, which is also what a request is checked against, so none can be told of and refused, or taken and not told of.
- **24.5** `call` runs a line of one to four tools, as lists of words that nobody takes apart. It names what the line is given: `dir` and `file` with whole paths, `net`, `audio` and `telemetry`. A terminal without a window does the line (9.13), so all else is as at the prompt. `stdin` is for a first tool that names no file, and `save` is what `>` is. The result has `ok`, `status` (`done`, `failed`, `timeout` or `refused`), `code` (that of the last tool, such as 1 if `diff` found a difference, and 2 if the line is not `done`), `stdout` with at most 1 MiB, `truncated` if there was more, `stderr`, and `encoding`, which is `base64` if the output is not UTF-8. After `timeout_ms`, or else ten seconds, all programs of the line are stopped.
- **24.6** `windows` lists what the window manager tells of its windows, in memory that it only writes. `open` starts an app with its arguments, or a program with what is named as for `call`, and returns once it has a window or has ended, or after ten seconds. `stop` ends the program behind a window. `screenshot` is the whole screen as a PNG in base64, from the program behind Super+S.
- **24.7** Each program it starts is one that `init` starts for it, by the same requests as from a terminal. The bridge itself reads no file, no picture and no packet: it parses JSON and moves bytes.
- **24.8** `lib:json` follows RFC 8259. A text is checked as a whole before anything is read from it: strict UTF-8, no half of a surrogate pair, at most 32 levels. Values are read where they lie, and names that repeat are left to the caller. Numbers are only read if they are whole and below 2^53, which every implementation agrees on.
- **24.9** Left out: keys and the mouse, several requests at once, news without a request, and naming `Launch` or the clipboard for a program.
- **24.10** Any number of machines can run side by side: `odin run meta -- run --ephemeral --headless --rpc=<port>`, each with a port of its own. An ephemeral machine runs what `odin run meta` built last and never builds. What it writes is gone when it ends (Drivers 13.4). `--headless` has no window and no sound, and COM1 at its own input and output, where the line `halt` ends it. While a machine runs, Windows lets nobody replace the image that it runs from, so build before, or after.

```
odin run meta
odin build meta -out:build/rk.exe                                      # so that many can start at once
build/rk.exe run --ephemeral --headless --rpc=47201
build/rk.exe rpc --port=47201 call '{"tools":[["ls","1:/"]],"dir":["1:/"]}'
```

## 25 Secrets against quantum computers: `userspace/lib/crypto/kem`

- **25.1** SHA3-256, SHA3-512, SHAKE128 and SHAKE256, fed piece by piece, whole bytes only. FIPS 202.
- **25.2** ML-KEM-768. One side makes a pair of keys and sends the public one. The other gets a secret and a ciphertext out of it, and the first gets the same secret back out of that. FIPS 203. The random bytes come from the caller, who has the source of them.
- **25.3** No branch and no index depends on a secret, and nothing is divided. The working memory is one block that is wiped at the end, so a program does one of these at a time.
- **25.4** `encapsulate` refuses a public key that is no list of numbers below 3329, and `decapsulate` a ciphertext of another length and a key that was damaged. A ciphertext that somebody made up is not refused: it gives a secret that nobody else knows, so what follows fails, and tells the sender nothing about the key.

```
Sponge :: struct {...}
sha3_256_begin, sha3_512_begin, shake_128_begin, shake_256_begin :: proc(s: ^Sponge)
sponge_add  :: proc(s: ^Sponge, data: []u8)
sponge_take :: proc(s: ^Sponge, out: []u8) // the next bytes of the result
key_make    :: proc(d, z: [32]u8, public: ^[1184]u8, private: ^[2400]u8) // d and z: random bytes
encapsulate :: proc(public: []u8, m: [32]u8, ciphertext: ^[1088]u8) -> (shared: [32]u8, ok: bool) // m: random bytes
decapsulate :: proc(private: ^[2400]u8, ciphertext: []u8) -> (shared: [32]u8, ok: bool)
```

## 26 Differences: `userspace/lib/diff`

- **26.1** Two texts are compared line by line, and a line counts with its newline, so one without is another line. The result has as few lines as can be. It is found from both ends at once, in memory that grows with the lines and not with the differences (Myers, *An O(ND) Difference Algorithm and Its Variations*, 1986, 4b).
- **26.2** The time grows with the square of the differences, so the caller says how many steps there may be. Once they are used up, whatever is still open counts as changed. That is a correct difference too, and only longer.
- **26.3** It writes and reads unified diffs, with three equal lines around each place. A name with a space in it is followed by a tab.
- **26.4** `unified_apply` reads the text and the diff once, line by line, so neither has to fit into memory. Nothing is searched for, and no place is left out. Text in front of the first `---` is skipped, as other programs put some there. A diff whose last line has no newline is refused, as nobody can tell whether it is all.
- **26.5** All memory comes from the caller.

```
Line :: struct {...}
Text :: struct {bytes: []u8, lines: []Line, count: int}
text_split    :: proc(bytes: []u8, lines: []Line) -> (text: Text, ok: bool)
work_count    :: proc(a, b: ^Text) -> int
compare       :: proc(a, b: ^Text, work: []i32, steps: int) // marks the lines that differ
unified_write :: proc(a, b: ^Text, name_a, name_b: string, put: proc(bytes: []u8))
unified_apply :: proc(old, patch: proc() -> (line: []u8, whole, ok: bool), put: proc(bytes: []u8)) -> Report // problem is "" if all went well
```

## 27 FLAC: `userspace/lib/flac`

- **27.1** All of RFC 9639 that a file can have: 4 to 32 bits, one to eight channels, any rate, blocks of fixed or changing size, every kind of subframe and residual, and both sums of a frame. Of what is in front of the frames it reads the stream info, the seek table and the first title, artist and album; the rest is skipped. Whole numbers only.
- **27.2** The caller owns all memory and gives a procedure that reads the file. Nothing in the file is trusted. Every sample is checked against the size that it may have, every count against the block, and a run of zeroes against what fits in 32 bits (RFC 9639, 11).
- **27.3** A frame that is wrong anywhere is left out as a whole, and the next call looks for one behind it. A header only counts if its sum fits and it has the rate, depth and channels from the start of the file. `next` looks through 16 MiB at most and reads as much for the frame, so a program can always end one.
- **27.4** `seek` finds the block with a sample. A point of the seek table counts only if a frame with that number begins there. From it on, or without a table, the numbers in the headers lead there, by halving what is left.
- **27.5** `resample` makes 48 kHz of any rate, by sums of up to 512 samples around each new one, weighed by a sine under a Blackman-Harris window. The weights are worked out once for each rate. What has 48 kHz already comes out as it was, to the bit. Up to 0.8 of the highest note that the lower of both rates can hold, noise is 110 dB below a tone. Beyond 0.9 it lets a little through on the other side, above 20 kHz for music.
- **27.6** `stereo` mixes up to eight channels to two, at 24 bits. All but the two in front count for 0.71, the channel for the lowest notes is left out, and the whole is made smaller so that it always fits.
- **27.7** Left out: FLAC in Ogg, checking the MD5 of the whole file, pictures, cue sheets, and changes of rate or channels within a file, which RFC 9639 allows but advises against (9).

```
Read :: #type proc(offset: u64, into: []u8) -> int
open :: proc(d: ^Decoder, read: Read, size: u64, samples: []i64) -> (wrong: string) // samples: SAMPLES_MOST is enough
next :: proc(d: ^Decoder) -> (count: int, status: Status) // the next block
seek :: proc(d: ^Decoder, sample: u64) -> (at, count: int, status: Status) // the block with that sample
channel_samples :: proc(d: ^Decoder, channel: int) -> []i64
stereo          :: proc(samples: []i64, stride, at, channels, depth: int, to: [][2]i32)
resample_begin  :: proc(r: ^Resampler, rate: int)
resample        :: proc(r: ^Resampler, from, to: [][2]i32) -> (used, made: int)
resample_rest   :: proc(r: ^Resampler) -> int // frames of silence that have to follow the last one
```

## 28 Player: `userspace/programs/play`

- **28.1** `play <file|folder>` plays one file, or all `.flac` and `.wav` files in a folder and the folders in it, in the order of their paths, where 2 comes before 10. `files` opens it too (23.2). WAV files have PCM of 8 to 32 bits and up to eight channels.
- **28.2** What it holds is in Security 3.13. Without a sound card it still opens, and says so.
- **28.3** From the top: the stage with title, artist, album, format and level; the queue; and a bar with the place in the track, the buttons and the volume. The stage is a place that one procedure fills, which is where pictures of a video could go.
- **28.4** Keys: Space plays and pauses, `n` and `p` go to the next and the previous track, `h` and `l` move by five seconds, `+` and `-` change the volume of this program alone, `q` ends. `j k g G` move in the queue and Enter plays what is picked. A click on a row picks it and another one plays it. Both sliders can be clicked or pulled.
- **28.5** One track follows another without a gap. At the end of the queue it stops at the first one. A file that cannot be played is shown in red and passed over. What is damaged within a track is left out, and the bar says where it goes on.
- **28.6** The place shown is that of the sound that the service has taken, not of what was decoded. The level is the loudest sample of the next 50 ms, over 60 dB.
- **28.7** One thread does everything. It fills the stream between events, and also between the steps of a picture (`app.g_meanwhile`), as a window of 3840 by 2160 can take a second to get its memory in QEMU.
- **28.8** Left out: lists that are saved, shuffling and repeating, other formats, and pictures.

## 29 Numbers and shapes: `userspace/lib/math`

- **29.1** The place to look first for what everybody expects from a language and what games need: what `math.h` has in C, all that raymath has, and shapes, easing, random numbers and noise. `abs`, `min`, `max` and `clamp` are in Odin itself. A codec that needs a sine of its own, in whole numbers or to the bit, keeps that to itself.
- **29.2** Compared with 240 bits, `exp`, `exp2`, `log`, `log2`, `log10`, `log1p`, `pow`, `sin`, `cos`, `cbrt`, `hypot` and `sqrt` were less than one unit of the last place off for `f64`, and the others less than two. Rounding, `mod`, `frexp` and `ldexp` are exact.
- **29.3** An angle can have any size: `sin(1e300)` has all its bits too. Infinities, numbers that are none, and -0 give what they give in C.
- **29.4** Nothing is asked of the processor but the four operations and the square root, so a result has the same bits everywhere.
- **29.5** Vectors, matrices and quaternions are types of the language, which adds, scales and multiplies them. So there is no `Vector2Add`: it is `a + b`. In `a * b` it is b that happens first, for matrices and quaternions.
- **29.6** Angles are in radians and counterclockwise, with y up. On a screen, where y is down, the same numbers turn clockwise. A camera looks along -z, and sees from -1 to 1 on every axis, as in OpenGL.
- **29.7** Shapes are written once for the plane and for space, so a circle is a sphere and a rectangle a `Box`. `draw.Rect` is something else: whole pixels. What only touches from outside counts as touching. A ray tells its `t` in lengths of its direction, so with a move for a direction, `t <= 1` is within the move.
- **29.8** `Random` is for games and not for secrets. The same seed gives the same game everywhere.
- **29.9** An algorithm with a name has it in its comment, with a source that we have read, and with what we do otherwise.
- **29.10** Left out until something needs them: the inverses of the hyperbolic functions, `erf`, `gamma`, and colors, which belong to `lib:draw`.

| File | Has |
|---|---|
| `math.odin` | `trunc` `floor` `ceil` `round` (of arrays too) `modf` `mod` `wrap` `wrap_between` `frexp` `ldexp` `floor_div` `ceil_div` `gcd` `is_nan` `is_inf` `is_close` `sign` `sign_bit` `copy_sign` `fract` `snap` `lerp` `unlerp` `remap` `smoothstep` `damp` `ping_pong` `radians` `degrees` `angle_difference` `lerp_angle` |
| `trigonometry.odin` | `sin` `cos` `tan` `sincos` `asin` `acos` `atan` `atan2` |
| `exponent.odin` | `sqrt` `cbrt` `hypot` `exp` `exp2` `expm1` `log` `log2` `log10` `log1p` `pow` `sinh` `cosh` `tanh` |
| `vector.odin` | `dot` `cross` `length` `length_squared` `distance` `distance_squared` `normalize` `clamp_length` `min_each` `max_each` `clamp_each` `abs_each` `rotate` `angle_of` `from_angle` `angle_between` `perpendicular` `project` `reject` `reflect` `refract` `orthonormalize` `move_towards` |
| `matrix.odin` | `transpose` `trace` `determinant` `inverse` `translation` `scaling` `rotation` `rotation_x` `rotation_y` `rotation_z` `compose` `decompose` `transform` `look_at` `frustum` `perspective` `orthographic` `project_point` `unproject_point` |
| `quaternion.odin` | `quaternion_from_axis` `quaternion_to_axis` `quaternion_from_euler` `quaternion_to_euler` `quaternion_from_matrix` `quaternion_from_axes` `quaternion_between` `nlerp` `slerp` |
| `curve.odin` | `bezier` `hermite` `catmull_rom` `b_spline` `ease_in` `ease_out` `ease_in_out` |
| `shape.odin` | `box_around` `box_center` `box_size` `box_grow` `box_union` `box_intersection`, `nearest_in_box` `nearest_on_segment` `nearest_in_triangle` `nearest_of_segments` `barycentric` `plane_through` `plane_distance` `line_side`, `box_contains` `sphere_contains` `triangle_contains` `polygon_contains`, `box_touches_box` `box_touches_sphere` `box_touches_segment` `sphere_touches_sphere` `sphere_touches_segment` `sphere_touches_triangle` `lines_cross` `segments_cross`, `ray_plane` `ray_sphere` `ray_box` `ray_triangle` `ray_segment` `sweep_box`, `frustum_planes` `frustum_touches_box` `frustum_touches_sphere` |
| `random.odin` | `random_next` `random_int` `random_unit` `random_float` `random_chance` `random_normal` `random_direction_2` `random_direction_3` `random_pick` `random_shuffle` `noise` |

## 30 Data structures and algorithms: `userspace/lib/dsa`

- **30.1** What programs of any sort need, written once. Nothing in it allocates or knows what it is used for. The kernel has its own in `kernel/dsa` (Foundations 3, 5 and 8), as it imports nothing from here.
- **30.2** `sort` is a heapsort: no memory, and never slow. Those that are alike can change places, unless `before` decides by something else as well. `sort_few` is an insertion sort, which keeps their order, for a hundred or so.
- **30.3** `Pool` holds at most N things that come and go, in memory of its own. `pool_add` gives a `Handle`, and `pool_get` the item, or nil if it is gone, even if its slot has something new by now. An item does not move while it lives.
- **30.4** What only one program needs stays in that program until a second one needs it.

## 31 Games: `userspace/lib/game`

- **31.1** On top of `lib:app`, for what draws all the time and wants to know which keys are down. The program owns its loop: `next` sleeps, `tick` is true once for each tick that is due, and `draw_begin` gives the canvas if there is something to draw.
- **31.2** Ticks come at a fixed rate and are counted from a clock, so they do not drift. A machine that is too slow makes up for four at most, and then the game is slow. There is no picture between two ticks.
- **31.3** The canvas has the size that the game wants. Without an `aspect` each of its pixels becomes a square of whole pixels, as large as fits; with one the picture fills the window in that shape. What is left stays black. Only rows of the canvas that changed are drawn again.
- **31.4** What the keys and the mouse did is taken in at the start of a tick and stays the same during it. A press is seen by exactly one tick, and the key is down for that one at least, even if it went up before.
- **31.5** The game pauses while another window or a menu has the keys (5.2), unless `runs_unseen` is set. No key is down after that, and the time does not count.
- **31.6** `sound_play` mixes up to 16 sounds, each with a volume, a place between left and right, and a speed; for a 17th the oldest one stops. `music_play` takes a procedure that makes frames when they are needed. `next` mixes 100 ms ahead, and wakes up for that by itself. While the game pauses it is silent.
- **31.7** `mouse_capture` asks to hold the mouse (5.15), and `motion` is how far it moved in a tick. Call it with what is wanted now, in every tick if that is easiest: only a change is told.
- **31.8** Left out so far: gamepads.

## 32 DOOM: `userspace/programs/doom`

- **32.1** The WAD of the game is not a part of the system. From the launcher, `doom` uses the folder `/doom` of the first volume that can be written, which `init` makes if it is not there: it plays the first WAD by name in it, and saves games beside it. At the prompt it is `doom [path] [folder]`: a WAD or a folder with one, and a folder for saved games, each the one that the terminal is in if it is left out. The formats are those of the Unofficial DOOM Specs 1.666 by Matt Fell, https://www.gamers.org/dEngine/doom/spec/uds.1666.txt; the program is written from them, and not from the source of the original.
- **32.2** The whole file is in memory, at most 32 MiB of it, and a lump is a part of that. The directory is checked once, when it is opened, and a WAD that is damaged there ends the program with a reason. What a lump says of itself is checked where it is used: a damaged picture lacks some of its columns.
- **32.3** If two lumps have the same name, the last one counts. The lumps of a level are found by their place behind its name instead, as every level has the same ones.
- **32.4** All is drawn as numbers of colors, 320 by 200, and a palette turns them into light at the end. The window shows that at 4:3, so a pixel is taller than wide.
- **32.5** It plays all of DOOM 1: the shareware episode, the registered ones, the fourth, and Freedoom Phase 1. It behaves as the Specs describe the game, but not tick for tick as the original.
- **32.6** Walls are drawn from the BSP tree of the level, near ones first, and floors column by column between them. Whoever moves is checked against every line of the level, without the block map.
- **32.7** Keys: the arrows and `W A S D` move, Shift runs, Alt with the arrows steps aside, Control or the left button fires, Space or `E` opens and pushes, `1` to `7` pick a weapon, Tab shows the map, and Escape the menu. The mouse turns, by as much as it moves and as fast as the options say. The game holds it (5.15) while a level is played, and lets go of it for the menu.
- **32.8** A saved game, `doom1.sav` to `doom6.sav`, is what changes in a level as it is in memory, which works because none of it is a pointer. It has a sum of itself, of the WAD and of the shape of the data, and one that does not fit is refused.
- **32.9** Music is made by 18 voices of frequency modulation, as on an AdLib card, from the instruments in the WAD.
- **32.10** Left out: the levels of DOOM 2, WADs that change another one (`PWAD`), demos, playing together, par times, a smaller view, and walking with the mouse.
