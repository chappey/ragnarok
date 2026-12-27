# Architecture

This document records the current shape of Ragnarök and the trade-offs behind it. If the structure of the system changes, update this file first.

## What We Are Trying to Build

A single-user 64-bit desktop operating system written from scratch in Odin: isolated processes, real SMP scheduling across all cores, and interrupt-driven drivers.

There is no "ideal" operating system hiding at the end of a checklist. Every decision below is a trade-off made for this specific problem and codebase. When a decision stops serving the actual programs running here, change the decision rather than contorting the programs around it.

Three working rules guide the kernel right now:

1. **Modern x86-64 hardware only.** No BIOS boot, no 32-bit compatibility, no legacy fallback paths in the main code. If older hardware ever matters, it belongs in a separate port rather than complicating the current path.
2. **Write to standards where standards exist.** NVMe, xHCI, HD Audio, UEFI, ACPI, and PCI Express cover real classes of hardware instead of one vendor's quirks. Specs are not enough on their own (real silicon routinely violates or stretches its own specs), only the sensible starting point.
3. **No external dependencies in the kernel.** The kernel imports `base:runtime` and `base:intrinsics` and nothing else. The host harness in `meta/` is an ordinary host program and uses Odin's `core:` library freely.

**The QEMU caveat.** So far, Ragnarök has only ever booted and run under QEMU (software emulation, TCG), and the drivers for a real wireless card and for the network chip of real laptops have never met one. Writing against hardware standards keeps us from baking QEMU assumptions in on purpose, but it proves nothing about real machines. Real firmware, real ACPI tables, Intel IOMMUs, and misbehaving NVMe/xHCI/HDA controllers will turn up bugs that QEMU simply does not model. Until this boots on actual x86-64 hardware, treat every driver as tested in emulation and unverified on silicon.

**Out of scope for now:** POSIX compatibility, a scripting language for the system itself (`lib:js` is only for web pages), multi-user accounts, BIOS boot, 32-bit code, and drivers for real graphics cards (huge, with vendor firmware blobs). `lib:gpu` draws 3D on the processor (Services 77), or on the card of the computer that runs the machine, by way of QEMU's virtio card (Services 96).

## Today

| Area | Current state |
|---|---|
| Boot | UEFI application; exits boot services and takes over the machine |
| Size | About 390,000 lines of Odin (December 2026): 18,000 in the kernel with its drivers, the rest in userspace, `meta/` and `tests/` |
| Memory | Custom x86-64 page tables covering RAM; W^X enforced, guard pages on stacks, one boot arena carved from the largest free memory run (never freed) |
| Devices | AMD IOMMU isolates DMA per device where present; Intel IOMMU not yet implemented |
| Cores | All cores run from one shared ready queue; 10 ms round-robin preemption at equal priority |
| Interrupts | Local APIC in x2APIC mode with one-shot timer alarms (no periodic tick); MSI-X/MSI for PCI devices, IOAPIC for COM1 |
| Time | TSC, calibrated once at boot against the ACPI PM timer |
| Storage | NVMe (per-core queue pairs) and USB mass storage; GPT and MBR parsing in kernel; Ring 3 services read FAT and read/write exFAT, tell their clients of changes, and change files where they are |
| Input | USB keyboards and mice via HID report descriptors (with boot-protocol fallback) across xHCI controllers and hubs; game pads; the PS/2 keyboards and pointing devices of laptops; COM1 serial |
| Screen | Ring 3 tiling window manager over `virtio_gpu` (with live resize, on up to two monitors) or direct UEFI framebuffer fallback |
| Sound | Single 48 kHz 16-bit stereo HD Audio output on the best analog pin; Ring 3 mixer combines streams from programs |
| Network | Frames of `virtio_net`, an Intel gigabit card, or an Intel wireless card (`iwm`, with WPA2 in Ring 3) handed to a Ring 3 stack (ARP through HTTPS over IPv4/IPv6 with TLS 1.3) that serves up to 16 requests at once; outbound connections only, unless the machine is set up to be driven from another one (Services 24.12) |
| Host bridge | Optional virtio-console channel speaking line-delimited JSON so host scripts/tests can inspect windows, capture screenshots, and run tools |
| Power | Power-off and reset through ACPI, with NVMe disks shut down first; no sleep. Temperature and the state of batteries where the hardware tells (Drivers 18) |
| Programs | 58 programs, each run as isolated Ring 3 tasks, loaded from `/PROGRAMS/` on the signed boot volume by `init` (`init` and `fat` are embedded in the kernel image). Crashed services restart automatically and keep existing client connections |

Boot sequence: `efi_main` (first clears what the firmware wrote on the screen) -> `kernel_main` (`kernel/main.odin`) -> start `init` and service its hardware requests (`kernel/hardware.odin`).

Three operational notes worth keeping in mind:

- **Disk safety:** The kernel only permits writes to GPT partitions bearing Ragnarök's own partition type GUID, and to the one that it started from when a signed system replaces it (Drivers 13). Anything else on a real machine stays read-only by construction.
- **Tickless time:** Time comes from the TSC, never from counting timer interrupts. Idle cores halt until an interrupt or deadline alarm wakes them.
- **Thin interrupt handlers:** Device ISRs only wake a kernel thread via an `Event`. All actual device work runs in thread context, avoiding shared state between ISRs and drivers.

## Address Space Layout

The kernel identity-maps physical RAM so kernel pointers equal physical addresses when handed to DMA engines. RAM, the kernel image, and mapped MMIO regions are accessible; page 0 and everything unmapped fault immediately.

- `0x0000_0000_0000` to `64 TiB`: kernel address space.
- `64 TiB` (`0x4000_0000_0000`) to `128 TiB`: Ring 3 user tasks.

Because the kernel lives in the low half and each task lives in the high half, entering the kernel on a syscall or interrupt does not require switching `CR3`.

## Package Layout

The kernel is split into packages ordered by dependency: a package may only import packages listed above it in the table below, using the `kernel:` collection (`import "kernel:arch"`).

The goal of package boundaries is to keep each subsystem understandable on its own, not to build an elaborate taxonomy. Several packages below are quite small (under 150 lines) and exist primarily to keep drivers decoupled from each other; if a boundary starts causing friction rather than preventing coupling, flatten it.

| Package | Responsibility | Primary reference |
|---|---|---|
| `dsa` | Arena, ring buffer, and bounds-checked byte reader; zero hardware knowledge | |
| `arch` | CPU instructions, GDT/IDT, page-table bits, interrupt/syscall entry, TSC, local APIC, ticket spinlocks | AMD64 APM |
| `log` | Kernel log buffer, COM1 output, integer formatting, bounded timeout waits | PC16550D |
| `uefi` | Boot services handover, memory map, firmware framebuffer | UEFI |
| `acpi` | Table discovery/parsing, power-off, reset, and batteries behind the embedded controller | ACPI |
| `memory` | Physical page bitmap, virtual address spaces, DMA buffers, PE loader | AMD64 APM vol. 2 ch. 5; PE |
| `interrupt` | Core list, interrupt vector allocation, IOAPIC | ACPI, 82093AA |
| `thread` | SMP bring-up, scheduler, events, mutexes, TLB shootdown | AMD64 APM |
| `pci` | Config space, BARs, MSI-X/MSI, AMD IOMMU | PCI Express, AMD IOMMU |
| `block` | Block device registry and GPT parser; `block/mbr` for disks without a GPT, which needs no other package | UEFI ch. 5 |
| `input` | Hardware-independent key and pointer event queue | HID Usage Tables |
| `audio` | Audio output registry and sample ring | |
| `nvme` | NVMe storage driver; registers disks with `block` | NVMe |
| `usb` | Descriptors, requests, hubs, HID, and USB mass storage over any host controller | USB 2.0/3.2, HID |
| `xhci` | xHCI host controller driver backing `usb` | xHCI |
| `ps2` | Keyboard and pointing device behind the PS/2 controller, feeding `input` | IBM PS/2 reference |
| `hda` | Intel HD Audio driver feeding `audio` | HD Audio |
| `virtio` | Common Virtio PCI transport and virtqueue mechanics | Virtio 1.2 |
| `card` | What a network card driver offers | |
| `virtio_net` | Virtio network card driver | Virtio 1.2 |
| `e1000e` | Intel gigabit network cards | 82574 and I217 datasheets |
| `iwm` | Intel wireless cards, with firmware that `meta` packs and never has in the repository | OpenBSD's `iwm` (no datasheet), IEEE 802.11-2020 |
| `virtio_console` | Virtio console channel to the host | Virtio 1.2 |
| `virtio_gpu` | Virtio display and cursor driver, and work in 3D for one program | Virtio 1.2, virglrenderer |
| `display` | Framebuffer console for panics, screen handover, and clock | |
| `task` | Ring 3 tasks, handle tables, memory limits, and syscall dispatch ([abi.md](abi.md)) | AMD64 APM, PE |
| `kernel` | Boot sequence, hardware-to-userspace glue, panic handler | |

All Ring 3 code lives in `userspace/` and never imports anything from `kernel:`:

- `userspace/programs/`: one directory per executable program.
- `userspace/lib/`: shared libraries imported via `lib:`. The kernel imports only the shared ABI/IPC definitions from `lib:sys` and `lib:ipc`, the single helper `ipc.event_push`, and compiler runtime stubs (`sys/compiler.odin`).

| Program or library | Responsibility | Primary reference |
|---|---|---|
| `init` | Launches every other program and grants all handles/connections | |
| `fat` | Read-only FAT12, FAT16 and FAT32 filesystem service | Microsoft FAT |
| `exfat` | Read/write exFAT filesystem service | Microsoft exFAT |
| `net` | Full userspace network stack from Ethernet frames to HTTPS | Cited RFCs |
| `audio` | Mixes per-program audio streams into the kernel sound ring | |
| `gpu` | Draws in 3D on the graphics card for all programs that may; only there if the card can | TGSI, virgl |
| `wm` | Tiling window manager, bar, clipboard, keyboard/mouse routing | HID Usage Tables |
| `terminal` | Interactive shell prompt, pipelines, network commands, launching | ECMA-48 |
| `edit` | Modal text editor | |
| `launcher`, `files`, `monitor`, `settings` | App launcher, file browser, system monitor, control center | |
| `view` | PNG, JPEG, GIF, WebP and ICO image viewer | PNG, ITU-T T.81, GIF89a, RFC 9649 |
| `play` | Media player for MP3, FLAC, WAV, MIDI, Matroska with MJPEG, and playlists | WAVE, RFC 9559 |
| `doom` | Clean-room DOOM 1 engine from WAD data | Unofficial DOOM Specs 1.666 |
| `mines` | Minesweeper | |
| `tetris` | Falling pieces, and the larger example of `lib:game` | Tetris Guideline |
| `solitaire` | Klondike, the card game | |
| `chess` | Chess against the computer or for two at one machine | FIDE Laws of Chess |
| `calendar` | Calendar with events in a text file | |
| `calc` | Calculator with units, a mode for programmers, and graphs | NIST SP 811, Handbook 44 (units) |
| `clock` | World clocks, alarms, stopwatch, timers | The time zones of `lib:time` |
| `notes` | Notes and tasks in plain text files | CommonMark, GitHub Flavored Markdown (tasks) |
| `guide` | The raven in the corner: a tour of the desktop, and tips for the program in use | |
| `glyphs` | All characters of the font by Unicode block, to look at and copy | Unicode Blocks.txt |
| `compare` | Two texts side by side, with what differs, to merge them; or two folders | |
| `inspect` | Hex editor with the numbers at the cursor and the parts of known formats | |
| `maps` | Map of the world, from OpenStreetMap or from tiles on the disk | Web Mercator, OSM tile usage policy |
| `storage` | Disk usage as a list or a treemap, and a window for `backup` | |
| `scene` | Viewer for 3D models in OBJ and GLB files, with three scenes of its own | Wavefront OBJ and MTL, glTF 2.0 |
| `synth` | An instrument to play on the keyboard, with loops | |
| `tracker` | Songs, written note by note into patterns | |
| `gift` | A gift, to be opened on Christmas | |
| `browse` | Web browser with tabs, scripts for the sites that the user allows, forms, bookmarks and downloads | HTML Living Standard, CSS, RFC 9110, RFC 6265 |
| `read` | Reader for PDF, Markdown, text, EPUB books, and office files, which follows changes of its file | ISO 32000-1, CommonMark 0.31.2, EPUB 3.3, XML 1.0, ECMA-376 |
| `paint` | Painting program with layers for PNG and JPEG pictures | PNG, JPEG |
| `sheet` | Spreadsheet with formulas and charts, for `.xlsx`, CSV and a format of its own, and saved as a PDF | ECMA-376-1, 18 (`.xlsx`), RFC 4180 (CSV) |
| `remind` | Tells of events, alarms and timers, without a window | |
| `wallpaper`, `screenshot` | Isolated wallpaper renderer and screen capture writer | |
| `bridge` | Host-to-guest JSON-RPC driver over virtio console, or over TCP for whoever has the key; this machine's part in a mesh | RFC 8259, 7748, 8439, 5869 |
| `update` | Puts a signed system in place of the running one | Microsoft FAT |
| `img` | Crop, resize, turn, annotate, and convert pictures | PNG, ITU-T T.81 |
| `record`, `rec` | Records the screen and its sound, and gives orders for that | RFC 9559, ITU-T T.81 |
| `vid` | Cut, join, resize, and assemble Matroska videos | RFC 9559 |
| `tools` | Single binary providing `grep`, `sed`, `diff`, `gzip`, `zip`, `tar`, etc. | POSIX (subset) |
| `pdf` | Prints the text, contents, and properties of a PDF, and draws its pages | ISO 32000-1 |
| `find` | Files below a folder by name, content, or kind | |
| `backup` | Copies of a folder on another disk, and files as they were | |
| `crash` | What programs were doing when the processor ended them | |
| `doc` | What these documents say, by section or by words | |
| `git` | The history of a git repository, what has changed in it, and new commits | gitformat-pack(5), gitformat-index(5) |
| `http` | HTTP client with method, headers, and body | RFC 9110 |
| `lib:vt` | Terminal emulation: escape sequences to a screen of cells | ECMA-48, xterm |
| `ssh` | SSH client: `ssh`, `scp`, `ssh-keygen` | RFC 4251 to 4254 |
| `lib:ssh` | The client side of SSH 2, without input or output | RFC 4251 to 4254, 8731, 8709 |
| `lib:h2` | HTTP/2 client and HPACK, without input or output | RFC 9113, RFC 7541 |
| `lib:websocket` | WebSocket frames and handshake values for a client, without input or output | RFC 6455 |
| `lib:url` | URL parsing, reference resolution, and names of sites in all languages | RFC 3986, UTS #46, RFC 3492 |
| `lib:xml` | XML tokenizer | XML 1.0 |
| `lib:charset` | Texts in older encodings and UTF-16: finding out which, and their characters | WHATWG Encoding Standard |
| `lib:html` | HTML parser, DOM tree, and form submission | HTML Living Standard |
| `lib:css` | CSS parser, selector matching, and cascade | CSS Syntax 3, Selectors 4, Cascade 4, Containment 3 |
| `lib:layout` | Layout: block, inline, float, table, flex, and grid | CSS 2.2, Flexible Box Layout 1 |
| `lib:page` | Web page rendering and hit testing | |
| `lib:unicode` | Characters of Unicode 17.0.0: their case and properties (`unicode.bin`, 30 KB), and the forms of a text, as normalization makes them (`forms.bin`, 33 KB). Pure steps on a slice of the caller; a program that needs only one of the two carries only that | UAX #15 and #44 |
| `lib:js` | JavaScript for web pages: compiler, interpreter, and garbage collector within memory of a fixed size. Numbers in an `ArrayBuffer` have their lowest byte first, unless a `DataView` is asked for the other order, and of a NaN only that it is one is kept. A `Proxy` of an object of the host is not that object to the host, as in browsers. A BigInt has 2^20 bits at most, as the time to multiply or print one grows with the square of its size: that takes up to 2 seconds. Temporal has the calendar of ISO 8601, and the time zones of `lib:time`. `Temporal.Now` has the clock and the zone of `Date`. Intl speaks American English only: another language gets `en-US`, as the specification has it, and `resolvedOptions()` says so. It has `Collator`, `DateTimeFormat`, `DisplayNames`, `DurationFormat`, `ListFormat`, `Locale`, `NumberFormat`, `PluralRules`, `RelativeTimeFormat`, `Segmenter` and `getCanonicalLocales`, but not `supportedValuesOf`. `DateTimeFormat` writes dates of the calendars `gregory` and `iso8601`, and finds the name of a time zone as it is today: one that the zone had before is not known. `Locale` takes tags of any language. What is likely or usual for one is only known if it has two letters, old names of languages and regions stay as they are, and there is no `getTimeZones`. `DisplayNames` has all regions, the languages with two letters and few others, the scripts of those, and currencies that are in use. `Segmenter` follows UAX #29 without a dictionary, so each Chinese, Hiragana or Thai character is a word. `Collator`, and `localeCompare` with it, has the order of the Unicode Collation Algorithm for Latin, Greek and Cyrillic letters, digits and punctuation; other scripts follow in the order of their code points, and other symbols come in that order between punctuation and currencies. The host finds and fetches modules, and gives them to the VM by number: a small one takes 2.7 KiB, and none runs if one of those that it needs is missing or has no export of that name | ECMA-262, 11th edition, and later ones for the parts of classes and some of the library; ECMA-402, 12th edition, and CLDR 48; URL, Encoding and Web Cryptography (random bytes) Standards; UTS #51. *(Trade-off: a function is compiled when it is first called. Libraries load in 3.6 to 11 times the size of their source instead of 14 to 37 times, but those that call many functions at once take 17 to 48 % longer: vue 11.5 ms instead of 8.6.)* |
| `lib:dom` | What scripts see of a page: nodes, events, timers and the window, between `lib:js` and `lib:page` | DOM, HTML, and DOM Parsing Standards |
| `lib:cite` | Sections of these documents, and what cites them | |
| `lib:cookie` | Cookie storage and matching | RFC 6265, draft-ietf-httpbis-rfc6265bis-22 |
| `lib:csp` | Which scripts the policy of a page allows, and whom they may ask | CSP Level 3 |
| `lib:cors` | What a page may send to other servers, and see of their answers | Fetch Standard |
| `lib:wrap` | What a server sent as a page for `browse`, and whether that may have scripts | |
| `lib:feed` | Converts RSS and Atom feeds to a page | RSS 2.0, Atom (RFC 4287) |
| `lib:wasm` | WebAssembly validator and interpreter | WebAssembly Core 2.0 |
| `lib:wasm/wasi` | WASI host functions: files, clocks, arguments | WASI preview 1 |
| `wasm` | Runs a WebAssembly program, once or each time a file changes | WASI preview 1 |
| `splash` | System information next to a logo | |
| `lib:walk` | Recursive directory traversal | |
| `lib:calc` | Expression evaluation and number formatting; with cells, the formulas of a spreadsheet | |
| `lib:sheet` | Sheets of cells: what depends on what, changes that can be undone, their files, and their pages on paper | RFC 4180 |
| `lib:opener` | File type associations and launching | |
| `lib:pattern` | Linear-time regular expressions | POSIX.1-2024 ERE |
| `lib:crypto` | Hashes, AEAD ciphers, X25519/ECDSA/RSA, ML-KEM-768, X.509, LMS | FIPS / RFCs |
| `lib:fat` | FAT structures, reading along chains of clusters, also for exFAT, and replacing whole folders of a FAT32 volume at once | Microsoft FAT |
| `lib:mesh` | Encrypted links between machines, streams over them, and passing them on through a hub; also used by `meta` | RFC 7748, 8032, 8439, 5869, 10024, FIPS 203 |
| `lib:wifi` | Joining a Wi-Fi network, its keys, and frames to and from Ethernet | IEEE 802.11-2020, RFC 1042 |
| `lib:machine` | The report on the hardware that `hw` prints | |
| `lib:manifest` | Signed manifest verification for what `init` loads | |
| `lib:image` | PNG and JPEG, decoders (also progressive) and encoders (baseline), and decoders for GIF, WebP and ICO | PNG, ITU-T T.81, JFIF, GIF89a, RFC 9649, RFC 6386 |
| `lib:svg` | Draws SVG at any size: shapes, groups, gradients, patterns, and text | SVG 2, CSS Transforms 1 |
| `lib:flac` | FLAC decoder and encoder, and 48 kHz sinc resampler | RFC 9639 |
| `lib:mp3` | MP3 decoder with tags | RFC 5219, ID3v2 (Services 81.2) |
| `lib:midi` | Standard MIDI Files, and playing them with `lib:synth` | (Services 84.1) |
| `lib:beat` | A drum machine: patterns of steps, when each begins, and playing them | (Services 95) |
| `lib:song` | Songs of patterns on 16 tracks, as text and as sound | (Services 88) |
| `lib:studio` | What the programs that make music share: when a sound is heard, letter keys as a piano, sliders for a sound, writing WAV and FLAC files | (Services 85) |
| `lib:symbols` | Names of procedures by their addresses, and the crashes in a log | LEB128 |
| `lib:synth` | Instruments, from notes to samples | (Services 82) |
| `lib:wave` | WAV reader, and the head of such a file | RIFF, WAVEFORMATEXTENSIBLE |
| `lib:mkv` | Streaming Matroska demuxer and muxer | RFC 8794, RFC 9559 |
| `lib:ini` | Settings as text: strict reader and writer | |
| `lib:keep` | Changing such a file that other programs write too | |
| `lib:json` | Zero-allocation JSON reader and streaming writer | RFC 8259 |
| `lib:inflate` | DEFLATE, zlib, and gzip decompression/compression | RFC 1950, 1951, 1952 |
| `lib:brotli` | Brotli decompression | RFC 7932 |
| `lib:zstd` | Zstandard decompression, without dictionaries, for `tar`. `net` does not use it, as servers that have it nearly always have Brotli too, which is smaller | RFC 8878 |
| `lib:zip` | ZIP archive reader | PKWARE APPNOTE.TXT |
| `lib:tar` | tar archives, reading and writing | POSIX.1-2017, pax |
| `lib:office` | Files of office programs: the cells of a workbook with their formulas and formats, and the paragraphs, lists, tables, notes, and pictures of a text | ECMA-376 |
| `lib:parts` | Archives whose parts name each other, such as EPUB books: finding, loading, and taking them apart as XML | EPUB 3.3 |
| `lib:pdf` | PDF reader: pages as pictures, text with places, outline, links; and a writer of new documents | ISO 32000-1 |
| `lib:diff` | Myers O(ND) diff and streaming unified patch applier | Myers 1986, POSIX |
| `lib:git` | Reads repositories of git: objects, packs, refs, history, the index, and the state of the working files | gitformat-pack(5), gitformat-loose(5), gitformat-index(5), gitignore(5) |
| `lib:draw` | Software 2D rasterizer with linear-light blending, and antialiased paths, strokes, and clips | sRGB, ISO 32000 |
| `lib:canvas` | Drawing on transparent ground for `<canvas>`: ways to mix colors, pictures, patterns, text | Compositing 1, HTML (Services 97) |
| `lib:gpu` | 3D pictures from lists of commands, drawn in software in tiles or by the service `gpu`; shadows, light, and models from OBJ and GLB files | glTF 2.0, Wavefront OBJ and MTL |
| `lib:font` | TrueType outline rasterizer, monospace cell grid, TrueType, CFF, and Type 1 outlines as paths, fonts of only some glyphs, and unpacking WOFF2 | OpenType, WOFF2, Adobe #5176, #5177, Adobe Type 1 Font Format |
| `lib:ui` | Immediate-mode widgets (panels, lists, buttons, sliders, dialogs) | |
| `lib:shown` | What a picture shows as text, for the bridge | |
| `lib:app` | Common event loop and window boilerplate for GUI apps | |
| `lib:paper` | Saving a text as a PDF: which paper, where to, and writing it | |
| `lib:game` | Fixed-timestep loop, scaled canvas, input snapshots, and audio mixing | Fix Your Timestep |
| `lib:theme` | Shared UI palettes and spacing constants | |
| `lib:settings` | User preferences, from `1:/settings.ini` | |
| `lib:tool` | Static registry of all tools and apps | |
| `lib:shell` | Shell language, for the prompt and scripts | |
| `lib:line` | Line editor and command history | |
| `lib:keys` | HID usage codes to characters/modifiers | HID Usage Tables |
| `lib:fmt` | Buffer formatting (`bprintf`), integer/UTF-8 conversion, case-folding | Unicode ch. 3 |
| `lib:time` | Unix timestamps and calendar dates, weekdays, UTC offsets, cities, and the time zones of the world by their names with what their clocks have shown since 1970, in 36 KB (`zones.bin`) | IANA tz database |
| `lib:events` | The text of a calendar: its lines, on which days they are, and changes that leave the rest of it as it was | (Services 41.3) |
| `lib:alarms` | Alarms and timers as text, when they are due, and their bells | (Services 91) |
| `lib:math` | Transcendentals, vectors, matrices, quaternions, shapes, PRNG, noise | NIST DLMF, 3D Math Primer |
| `lib:dsa` | Shared userspace heapsort, insertion sort, `Arena`, and generational `Pool` | NIST DADS |

### Tools vs. Apps

Every user-facing program is either a tool or an app, never a hybrid:

- **Tools** (`ls`, `grep`, `wget`, `mem`, etc.) take arguments or byte streams, emit plain text with no escape sequences, and exit. Because output has no terminal formatting mixed into it, the same command works for a human, a pipe stage, or an external host script over the bridge.
- **Apps** (`terminal`, `edit`, `files`, `launcher`, `monitor`, `settings`, `view`, `play`, `doom`, `mines`, `tetris`, `solitaire`, `chess`, `calendar`, `calc`, `clock`, `notes`, `glyphs`, `guide`, `compare`, `inspect`, `maps`, `storage`, `read`, `browse`, `paint`, `sheet`, `record`, `scene`, `gift`, `synth`, `tracker`) own a window and interact with a person. They never participate in shell pipelines.

Both are registered in `lib:tool` with their name, description, options, arguments, and required capabilities. Help text, tab completion, argument validation, and the launcher all read that single table so documentation and dispatch cannot drift apart (Services 22).

### Boundaries Between Packages

- Drivers never import each other. They communicate through the shared registries (`block`, `input`, `usb`, `audio`) or get wired together in `kernel`.
- The primary file of a package states its public interface and what it owns. Internal helpers are either marked `@(private)` (when protecting real invariants or hiding backend glue) or prefixed with `_` to signal "internal, no stability contract." Don't lock down internals out of habit when nobody else owns the codebase.
- Spec-mandated wire formats and hardware register layouts go in `spec.odin` with spec citations and `#assert` size/offset checks, separate from logic.
- Only `memory` hands out physical/virtual memory, and only `arch` and `lib:sys` hold assembly, with two narrow exceptions for single CPU instructions: AES/PCLMUL in `lib:crypto/cipher`, and `RDRAND` in `lib:crypto/random`.

## Host Tooling

`meta/` is the entire build, signing, disk-imaging, QEMU-launching, and RPC harness (`odin run meta -- <cmd>`). There are no Makefiles, shell scripts, or external package managers. On Windows it uses the NASM and LLD bundled with Odin.

- **Build layout:** `build/` keeps disk images (`ragnarok.img`, `files.img`, `usb.img`) and persistent keys/firmware at the top level, compiled program binaries in `build/programs/`, and stamps, object files, symbols, kernel intermediates, and ephemeral VM/test state in `build/cache/`. Deleting `build/cache/` forces a rebuild without deleting built images.
- **Only what changed is built** (`meta/deps.odin`). A target has a stamp, `build/cache/<name>.stamp`: a SHA-256 of every file it is made from, found by following `import` and `#load`, of the flags, and of the compiler and linker. File times do not count for sources. An import or `#load` that cannot be followed stops the build instead of being passed over. *(Trade-off: a file counts for a target even if a `when` or `#+build` leaves it out there, so sometimes one is built for nothing.)*
- **The same everywhere:** Release and fast programs name their sources from the repository on, and those of the compiler from `odin` on. So none says where it was built, and every worktree makes the same.
- **Worktrees share** (`meta/shared.odin`): What one has built, another with the same sources, commands and tools takes, and what `ready` saw pass is not run again there. So after a rebase only what is new to all is built. It lies in `ragnarok-built` in the folder of git, up to 512 MiB, those unused for longest go first, and it can be deleted at any time. `--rebuild` takes nothing from it, and the kernel and `init` are built everywhere, as each worktree has its own key. *(Trade-off: whoever can write to that folder could put a program into the system of another worktree, but they could change its sources as well.)*
- **A few at a time:** at most 8 compilers run at once (`-j<n>`), those that took longest the last time first.
- **Three profiles:** `--release` (`-o:speed`) is the default and what `usb` and `deploy` make. `--fast` (`-o:minimal`) takes a few seconds for everything, but its programs are slower and their stack frames somewhat larger. `--debug` is for a debugger. The release kernel has no line numbers, as the compiler makes other code with `-debug`; `addr` then names the procedure only.
- **Programs that are put away:** A program in `AWAY` instead of `PROGRAMS` (`meta/build.odin`) stays in the repository and is still checked, but no system has it. Moving its name from one list to the other is all there is to do: `meta` tells `lib:tool`, whose `app_next` and `app_find` leave it out, so the launcher, the terminal and the bridge do not know it either. `build --all` builds a system with those as well. *(This works for apps that the launcher starts by itself (Services 5.10). One that the window manager opens has a line there too, which nothing asks for then. `browse`, `edit`, `files`, `play` and `view` cannot be put away, as other programs open them by name.)*
- **Checks:** `check`, `test`, `test --vm` and `conform` ([Style](style.md#correctness-and-verification)); `doctor` says what a computer lacks.
- **All at once:** `ready` checks, tests and builds in one go, then starts four machines at once, and runs the suites of `conform` whose subject is another one than where the branch left `master`. What passed before with the same files (`build/cache/*.passed`) is not run again. A suite that is due but not there is named, and does not stop it. *(Trade-off: a build looks at the programs with the flags of `check`, so they are not checked once more, and an error that only another profile has goes unseen.)*
- **Machines that are tested:** `test --vm` starts one for each file in `tests/vm/`, or `--times=<n>`, as many at once as there are places, or `-j<n>`. Each belongs to a process of its own of `meta` and has its own disks and port, so a fault in one start of five is counted. The places are for all worktrees of this computer together: files beside the shared builds, one for each two threads of the processor, and whoever has one open has the place, so it is free when its process ends, whatever ended it. A machine also waits, up to two minutes, until there is memory for it. Neither counts against its limits. `run` and `cycle` never wait, but take a place if one is free, up to three fewer than there are. *(Trade-off: more places would still be faster for all together, but then builds and people wait for the machines.)* What a scenario waits for has 30 seconds, and a start 90. After that it depends on what the machine does: as long as the log grows, a processor of the machine runs a program in half of the looks, or its disks move something, it is only slow, and gets up to six times that; if it stands still for 10 seconds, though the disk of this computer is quick, or had the processor for as long as the limit, it failed, and the message says which it was (`meta/patience.odin`). *(Trade-off: long work in the kernel that neither moves a disk nor tells anything counts as standing still, and a desktop without work on a computer that is very busy can still pass for one that works, for a minute or so.)* What a machine said that failed, why it failed, what QEMU wrote to its error output, the state of its processors and a picture of its screen are in `build/failed-*`; if QEMU itself ended, the message has its exit code. The ports of a machine are taken from 20480 to 21503, and held by files like the places, as one that is free for a moment can be taken by any connection before QEMU listens there.
- **Conformance of `lib:js`:** `conform js` runs test262 from `../../thirdparty/test262`, or from `--suite=<folder>`; if it is not there, or at another commit than the baseline, the command says how to get it. `meta/conform_js` is a program that links `lib:js` and runs one test after the other, each run in a new VM. Four of them work at once (`-j<n>`), and one that crashes or needs over 10 s for a file is replaced. The run fails if a file does not pass that did before, and names it. `meta/conform_js/baseline.txt` has what passes, which `--update` writes anew, and `build/conform-js.txt` has every result. A part of a path runs only those tests. Tests for a feature that the engine lacks are skipped, and it is asked what it has, so nobody keeps a list. *(Trade-off: there are two rates. Skipped files count as failures in the second, which is the one to compare with other engines.)*

Host-specific code is isolated to `meta/host_windows.odin` and `meta/host_linux.odin`. The Linux file type-checks, though it has not yet been run on a real Linux host.
