# Architecture

This document fixes the goal and the shape of the kernel. A change of shape changes this document first.

## Goal

A kernel solid enough to run a serious desktop: isolated programs, every core in use, and drivers that wait for interrupts instead of polling.

Three rules follow from it.

1. **Modern hardware only.** The baseline is an x86-64 desktop of the Zen 5 generation. Older machines may be supported later, by a port, never by a slower path in the main one.
2. **Standards before devices.** A driver is written for NVMe, xHCI or HD Audio, not for one vendor's part, wherever a standard exists.
3. **No borrowed code in the kernel.** It imports `base:runtime` and `base:intrinsics` and nothing else. The host program in `meta/` may use Odin's `core` library.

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
| Storage | NVMe with a queue pair for each core, and USB disks, GPT partitions; FAT32 and exFAT read by nuggets, and files written to exFAT on NVMe |
| Input | USB keyboards and mice, read as their report descriptors say, or else by the boot protocol, on every xHCI controller, through hubs; COM1 |
| Screen | A tiling desktop in a nugget, in the firmware's mode. The debug monitor is one of its windows |
| Sound | One HD Audio output, 48 kHz 16-bit stereo, through the best analog pin of all codecs; a test tone |
| Network | A virtio card, and a nugget with everything from ARP to HTTPS over IPv4 and IPv6, with TLS 1.3. It can open connections and accepts none |
| Programs | Nuggets: isolated programs in Ring 3, started at boot from the kernel's own image. One reads FAT32, one exFAT, one is the network, one the desktop, four are text editors, and four run whichever text tools a line in the monitor names |

The boot order is in `efi_main` (`kernel/main.odin`) and ends in the debug monitor (`kernel/monitor.odin`).

**The kernel writes only to partitions of its own type** (Drivers 13), which no other system makes.

**Time comes from the TSC, never from counting interrupts.** There is no steady tick: a core with nothing to do sleeps until a device or its own alarm wakes it.

**An interrupt only wakes a thread.** The thread then looks at the device itself, so handlers share no data with it.

## Roadmap

In order. Each step leaves a kernel that boots.

1. **Memory.** Done. Our own page tables: all of physical memory, no-execute and read-only mappings, write-combining for the framebuffer, a guard page under every stack. SMEP, SMAP and UMIP on.
2. **Interrupts.** Done. ACPI MADT and MCFG, x2APIC, IOAPIC, MSI-X, and PCI Express configuration space. The PIC, the PIT and port-based PCI access are gone.
3. **Cores.** Done. Start every core, per-core data, ranked locks, a preemptive scheduler.
4. **Isolation.** Done. Programs in Ring 3 with an address space each, eleven system calls, and handles instead of pointers across the boundary.
5. **Drivers on interrupts.** Done. NVMe with a queue per core, USB storage, HID reports, and USB devices that come and go.
6. **Desktop.** Done. A compositor with tiles, a text editor, a filesystem with writes.
7. **Beyond.** HD Audio, the network on a virtio card and the IOMMU are done.

Accelerated graphics and Wi-Fi each need a very large driver and vendor firmware. They are left out on purpose, not forgotten.

## Addresses

Every address the kernel uses equals the physical one, so a device can be given a pointer as it is. RAM, the kernel image and mapped devices are reachable; page 0 and everything else fault.

The kernel keeps the low 64 TiB, for itself only. Programs live between there and 128 TiB, so an entry to the kernel need not switch page tables.

## Packages

The kernel is being split into packages, so that one person or agent can take one package and its specification, and finish without reading the rest.

A package imports only packages above it in this table, by the name of the collection: `import "kernel:arch"`.

| Package | Holds | Follows |
|---|---|---|
| `arch` | CPU instructions, descriptor tables, page table entries, interrupt entry, the TSC, the local APIC | AMD64 APM |
| `klib` | The data structures, the log, COM1 | PC16550D |
| `uefi` | Boot services, the memory map, the framebuffer handover | UEFI |
| `acpi` | Table discovery and parsing, power-off | ACPI |
| `memory` | Physical pages, address spaces, DMA buffers | AMD64 APM vol. 2, chapter 5 |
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
| `virtio_net` | The virtio network card; moves frames for the network nugget | Virtio 1.2 |
| `display` | The framebuffer, the font, the text console | |
| `line` | Editing a line of text, and its history | |
| `task` | Isolated programs: their handles, memory and system calls, after [abi.md](abi.md) | AMD64 APM, PE |
| `kernel` | Boot order, the monitor with its files and pipes | |

Everything in Ring 3 is in `userspace/`, and imports nothing of the kernel:

- `userspace/programs/` holds one program in each folder.
- `userspace/lib/` holds what programs share, imported by the collection `lib:`. `sys` is the system calls, and `proto` is what two sides of shared memory tell each other: types and limits only. The kernel imports `proto` and `keys` and nothing else from here.

| Program or library | Does | Follows |
|---|---|---|
| `fat` | Reads FAT32, on one partition at a time | Microsoft FAT |
| `exfat` | Reads and changes exFAT, on one partition at a time | Microsoft exFAT |
| `net` | The network, from frames to pages | RFCs, cited where they are followed |
| `wm` | The desktop: tiles, the status line, keys and the mouse | HID Usage Tables |
| `edit` | A text editor | |
| `tools` | `grep`, `sed`, `sort` and others, from bytes to bytes | POSIX, loosely |
| `lib:pattern` | Regular expressions | POSIX |
| `lib:crypto` | Hashes, ciphers, public keys and certificates, for `net` | FIPS and RFCs |
| `lib:font` | TrueType outlines to pixels | OpenType |

What drivers and the packages above them owe each other is in [drivers.md](drivers.md).

Rules that keep a package independent:

- Drivers never import each other. They meet in `block`, `input`, `usb` or `audio`, which own the shared types.
- The first file of a package states its specification, what it owns, and the procedures others may call. Everything else is `@(private)`.
- Structures and registers that a specification lays out go in `spec.odin`, with their citations and `#assert`s and no logic.
- Only `memory` hands out memory, and only `arch` and `userspace/lib/sys` hold assembly.

## The kernel library

The kernel uses neither `core` nor `vendor`, so `klib` holds the few data structures it needs. Their rules, and how the kernel uses memory, are in [foundations.md](foundations.md).

## The host program

`meta/` is the only harness; there are no scripts. On Windows it assembles and links with the NASM and LLD that ship with Odin, writes the GPT and FAT32 image itself, and drives QEMU.

What differs between build hosts lives in `host_windows.odin` and `host_linux.odin`. The Linux file compiles but has not been tried on a machine.
