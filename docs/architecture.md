# Architecture

This document fixes the goal and the shape of the kernel. A change of shape changes this document first.

## Goal

A kernel solid enough to run a serious desktop: isolated programs, every core in use, and drivers that wait for interrupts instead of polling.

Three rules follow from it.

1. **Modern hardware only.** The baseline is a modern x86-64 desktop. Older machines may be supported later, by a port, never by a slower path in the main one.
2. **Standards before devices.** A driver is written for NVMe, xHCI or HD Audio, not for one vendor's part, wherever a standard exists.
3. **No borrowed code in the kernel.** It imports `base:runtime` and `base:intrinsics` and nothing else. The host program in `meta/` may use Odin's `core` library.

**QEMU first, real machines later.** While this is a prototype it is built for QEMU and tried nowhere else, and the only network card it can drive is virtio. The goal is to be useful on real hardware. So nothing relies on QEMU where a standard exists, and a driver for a real card can take the place of the virtio one without a change to the programs above it.

Not goals: POSIX compatibility, a scripting language, BIOS boot, 32-bit code, and running on everything.

## Today

| Area | State |
|---|---|
| Boot | A UEFI application that leaves boot services and never returns |
| Memory | Our own page tables over all RAM; no page is both writable and executable, and every stack has a guard page. One boot arena in the longest free run, never freed |
| Devices | Behind an AMD IOMMU each reaches only its own buffers |
| Cores | All of them, sharing one queue of ready threads; preemption after 10 ms among equals |
| Interrupts | The local APIC in x2APIC mode, with its timer as an alarm and not a tick; MSI-X or MSI for devices, the IOAPIC for COM1 |
| Time | The TSC, calibrated once against the ACPI timer |
| Storage | NVMe with a queue pair for each core, and USB disks, GPT partitions; services in Ring 3 read FAT32 and exFAT, and write files to exFAT |
| Input | USB keyboards and mice, read as their report descriptors say, or else by the boot protocol, on every xHCI controller, through hubs; COM1 |
| Screen | A tiling window manager in Ring 3, on a virtio graphics card whose size can change, or in the firmware's mode |
| Sound | One HD Audio output, 48 kHz 16-bit stereo, through the best analog pin of all codecs, mixed from any number of programs |
| Network | A virtio card, and a service with everything from ARP to HTTPS over IPv4 and IPv6, with TLS 1.3. It can open connections and accepts none |
| Host | Whoever runs the machine can attach a channel and drive it with lines of JSON: tools, windows, pictures of the screen. Without it nothing listens |
| Programs | Isolated, in Ring 3, loaded from `/PROGRAMS/` on the boot volume by `init`, which is in the kernel's image with the FAT32 reader. A service that crashes starts again and keeps its clients |

The boot order is in `efi_main` and `kernel_main` (`kernel/main.odin`) and ends by starting `init` and handling its requests (`kernel/hardware.odin`).

**The kernel writes only to partitions of its own type** (Drivers 13), which no other system makes.

**Time comes from the TSC, never from counting interrupts.** There is no steady tick: a core with nothing to do sleeps until a device or its own alarm wakes it.

**An interrupt of a device only wakes a thread.** The thread then looks at the device itself, so handlers share no data with it.

Accelerated graphics and Wi-Fi each need a very large driver and vendor firmware. They are left out on purpose, not forgotten.

## Addresses

Every address the kernel uses equals the physical one, so a device can be given a pointer as it is. RAM, the kernel image and mapped devices are reachable; page 0 and everything else fault.

The kernel keeps the low 64 TiB, for itself only. Programs live between there and 128 TiB, so an entry to the kernel need not switch page tables.

## Packages

The kernel is split into packages, so that one person or agent can take one package and its specification, and finish without reading the rest.

A package imports only packages above it in this table, by the name of the collection: `import "kernel:arch"`.

| Package | Holds | Follows |
|---|---|---|
| `dsa` | Arena, ring and reader, without any hardware | |
| `arch` | CPU instructions, descriptor tables, page table entries, interrupt entry, the TSC, the local APIC, locks between cores | AMD64 APM |
| `log` | The log, COM1, numbers as text, and waits that log when they end in vain | PC16550D |
| `uefi` | Boot services, the memory map, the framebuffer handover | UEFI |
| `acpi` | Table discovery and parsing, power-off | ACPI |
| `memory` | Physical pages, address spaces, DMA buffers, the format of programs | AMD64 APM vol. 2, chapter 5; PE |
| `interrupt` | The list of cores, vector allocation and the IOAPIC | ACPI, 82093AA |
| `thread` | Starting cores, the scheduler, events and mutexes | AMD64 APM |
| `pci` | Configuration space, BARs, MSI-X and MSI, the IOMMU | PCI Express, AMD IOMMU |
| `block` | The disk interface that drivers fill in, and GPT | UEFI, chapter 5 |
| `input` | Key and pointer events | HID Usage Tables |
| `audio` | The sound output and the ring of samples it plays | |
| `nvme` | The NVMe driver; registers with `block` | NVMe |
| `usb` | Descriptors, requests, hubs, HID and disks, over any controller | USB 2.0 and 3.2, HID |
| `xhci` | The xHCI driver; carries `usb` transfers | xHCI |
| `hda` | The HD Audio driver; plays what `audio` queues | HD Audio |
| `virtio` | What virtio devices share: finding and starting one, and its queues | Virtio 1.2 |
| `virtio_net` | The virtio network card; moves frames for the network service | Virtio 1.2 |
| `virtio_console` | The virtio console: a channel of bytes to the host, if it attached one | Virtio 1.2 |
| `virtio_gpu` | The virtio graphics card: pictures, their size, and the pointer | Virtio 1.2 |
| `display` | The framebuffer and plain text for a panic, and the clock | |
| `task` | Isolated programs: their handles, memory and system calls, after [abi.md](abi.md) | AMD64 APM, PE |
| `kernel` | Boot order, the hardware as programs see it, and the panic | |

Everything in Ring 3 is in `userspace/`, and imports nothing of the kernel:

- `userspace/programs/` holds one program in each folder.
- `userspace/lib/` holds what programs share, imported by the collection `lib:`. `sys` is the system calls, and `ipc` is what two sides of shared memory tell each other. The kernel imports the types and limits of these two, one procedure, `ipc.event_push`, and what the compiler expects of every image (`sys/compiler.odin`), and nothing else from here.

| Program or library | Does | Follows |
|---|---|---|
| `init` | Starts all others, and decides what each can reach | |
| `fat` | Reads one FAT32 volume | Microsoft FAT |
| `exfat` | Reads and changes one exFAT volume | Microsoft exFAT |
| `net` | The network, from frames to pages | RFCs, cited where they are followed |
| `audio` | Mixes what programs play | |
| `wm` | Tiles, the bar, the clipboard, keys and the mouse | HID Usage Tables |
| `terminal` | The prompt: files, pipelines, the network, starting programs | ECMA-48 |
| `edit` | A text editor | |
| `launcher`, `files`, `sysmon` | Starting programs, browsing volumes, watching the machine | |
| `imgview` | Shows pictures | PNG |
| `play` | Plays FLAC and WAV files | WAVE |
| `snake` | A game, and the example of `lib:game` | |
| `doom` | Plays DOOM from the data in a WAD | DOOM Specs |
| `wallpaper`, `screenshot` | One picture behind the windows, or of the screen | |
| `bridge` | Drives the machine for its host, if there is a channel to it | RFC 8259 |
| `tools` | `grep`, `sed`, `diff`, `gzip`, `zip` and others, from bytes to bytes | POSIX, loosely |
| `lib:pattern` | Regular expressions | POSIX |
| `lib:crypto` | Hashes, ciphers, public keys, ML-KEM and certificates, most of them for `net`; signatures, for `init` | FIPS and RFCs |
| `lib:manifest` | The signed list of the files of the system | |
| `lib:image` | Pictures, read and written | PNG |
| `lib:flac` | FLAC, and sound of any rate to that of the card | RFC 9639 |
| `lib:json` | JSON, read where it lies and written piece by piece | RFC 8259 |
| `lib:inflate` | Decompression and compression | RFC 1950, RFC 1951, RFC 1952 |
| `lib:diff` | Differences between texts, written and applied | Myers 1986, POSIX |
| `lib:draw` | Rectangles, round corners and pictures in memory | sRGB |
| `lib:font` | TrueType outlines to pixels, and a grid of characters | OpenType |
| `lib:ui` | Panels, lists, buttons and other parts of windows | |
| `lib:app` | What each program with a window does the same way | |
| `lib:game` | What games do the same way: ticks, a canvas of a fixed size, keys that are down | Fix Your Timestep |
| `lib:theme` | Every color and distance on the screen | |
| `lib:tool` | The registry of all tools and apps | |
| `lib:line` | Editing a line of text, and its history | |
| `lib:keys` | Keys to text | HID Usage Tables |
| `lib:fmt` | Text from a pattern and values, numbers and UTF-8 to bytes and back, and names without regard to case | Unicode, chapter 3 |
| `lib:time` | Seconds since 1970 to a date and back | |
| `lib:math` | What `math.h` is to C and raymath to games: numbers, vectors, matrices, shapes, random numbers | NIST DLMF, 3D Math Primer |
| `lib:dsa` | Data structures and algorithms that programs share: sorting, and a pool with handles | NIST DADS |

### Tools and apps

What a user can start is one of two things, and never something in between.

- **A tool** does one job and ends: `ls`, `grep`, `wget`, `mem`. It has no window and asks no questions, and what it prints is plain text without any control codes, so the same words give the same result to a person, to the next tool in a line, and to a program that drives the system from outside.
- **An app** has a window and a person in front of it: `terminal`, `edit`, `files`, `launcher`, `sysmon`, `imgview`, `play`, `snake`, `doom`. Many are driven by keys and look like text, but they are never part of a line with `|` or `>`. A terminal opens one by its name, as in `edit notes.txt`, except for `launcher`, which belongs to the window manager.

Both are described in one place, `lib:tool`: name, summary, arguments, options, and what each has to be given. Help, completion, the check of what was typed and the launcher read that table, and so does whatever describes the system to others. A tool without an entry does not exist, and an entry without a tool does not compile. The rules are in [services.md](services.md), section 22.

What drivers and the packages above them owe each other is in [drivers.md](drivers.md), and what programs owe each other in [services.md](services.md).

Rules that keep a package independent:

- Drivers never import each other. They meet in `block`, `input`, `usb` or `audio`, which own the shared types, or `kernel` joins them.
- The first file of a package states its specification, what it owns, and the procedures others may call. Everything else is `@(private)`.
- Structures and registers that a specification lays out go in `spec.odin`, with their citations and `#assert`s and no logic.
- Only `memory` hands out memory, and only `arch` and `lib:sys` hold assembly. The exceptions are single instructions: AES and its multiplication in `lib:crypto/cipher`, and RDRAND in `net`.

## Data structures

The kernel uses neither `core` nor `vendor`, so `dsa` holds the few data structures it needs. It imports only `base:intrinsics`. Their rules, and how the kernel uses memory, are in [foundations.md](foundations.md).

## The host program

`meta/` is the only harness; there are no build scripts. On Windows it assembles and links with the NASM and LLD that ship with Odin. It signs the files of the system, writes the GPT, FAT32 and exFAT images itself, drives QEMU, and talks to the bridge.

What differs between build hosts lives in `host_windows.odin` and `host_linux.odin`. The Linux file compiles but has not been tried on a machine.
