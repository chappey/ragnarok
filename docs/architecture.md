# Architecture

This document fixes the goal and the shape of the kernel. A change of shape changes this document first.

## Goal

A kernel solid enough to run a serious desktop: isolated programs, every core in use, and drivers that wait for interrupts instead of polling.

Three rules follow from it.

1. **Modern hardware only.** The baseline is an x86-64 desktop of the Zen 5 generation. Older machines may be supported later, by a port, never by a slower path in the main one.
2. **Standards before devices.** A driver is written for NVMe, xHCI or HD Audio, not for one vendor's part, wherever a standard exists.
3. **No borrowed code in the kernel.** It imports `base:runtime` and `base:intrinsics` and nothing else. The host tools in `tools/` may use Odin's `core` library.

Not goals: POSIX compatibility, a scripting language, BIOS boot, 32-bit code, and running on everything.

## Today

| Area | State |
|---|---|
| Boot | A UEFI application that leaves boot services and never returns |
| Memory | A bitmap of 4 KiB pages covering at most 8 GiB, on the firmware's page tables |
| Interrupts | Exceptions, and a 1000 Hz tick through the 8259 PIC and the PIT |
| Time | The TSC, calibrated once against the PIT |
| Storage | NVMe, one queue, polled, read only |
| Input | One USB boot keyboard on the first xHCI controller, polled; COM1 |
| Screen | A 640x480 16-color canvas scaled onto the UEFI framebuffer |
| Programs | None |

The boot order is in `efi_main` (`kernel/main.odin`) and ends in the debug monitor (`kernel/monitor.odin`).

**Nothing in the kernel can write to a disk.** That stays true until there is a filesystem we trust, and a way to choose the disk explicitly.

**Time comes from the TSC, never from counting ticks.** An emulator may deliver a 1000 Hz timer only every 16 ms, and the missing ticks are lost.

## Roadmap

In order. Each step leaves a kernel that boots.

1. **Memory.** Our own page tables: all of physical memory, no-execute and read-only mappings, write-combining for the framebuffer, a guard page under every stack. SMEP, SMAP and UMIP on.
2. **Interrupts.** ACPI MADT and MCFG, x2APIC, IOAPIC, MSI-X, and PCI Express configuration space. The PIC, the PIT tick and port-based PCI access are deleted.
3. **Cores.** Start every core, per-core data, ranked locks, a preemptive scheduler.
4. **Isolation.** Programs in Ring 3 with an address space each, `syscall`, and handles instead of pointers across the boundary.
5. **Drivers on interrupts.** NVMe with a queue per core; every xHCI controller, with hubs, keyboards, mice and storage.
6. **Desktop.** The framebuffer at its native resolution, a compositor, a filesystem with writes.
7. **Beyond.** Ethernet, HD Audio, and IOMMU protection against devices.

Accelerated graphics and Wi-Fi each need a very large driver and vendor firmware. They are left out on purpose, not forgotten.

## Packages

The kernel is being split into packages, so that one person or agent can take one package and its specification, and finish without reading the rest.

A package imports only packages above it in this table. `arch` and `base` exist; the rest is still in `kernel`.

| Package | Holds | Follows |
|---|---|---|
| `arch` | CPU instructions, descriptor tables, page table entries, interrupt entry, the TSC, the local APIC | AMD64 APM |
| `base` | The library below, the log, COM1 | PC16550D |
| `uefi` | Boot services, the memory map, the framebuffer handover | UEFI |
| `acpi` | Table discovery and parsing, power-off | ACPI |
| `memory` | Physical pages, address spaces, DMA buffers | AMD64 APM vol. 2, chapter 5 |
| `interrupt` | Vector allocation and the IOAPIC | ACPI, 82093AA |
| `pci` | Configuration space, BARs, MSI-X | PCI Express |
| `block` | The disk interface that drivers fill in, and GPT | UEFI, chapter 5 |
| `input` | Key and pointer events | HID Usage Tables |
| `nvme` | The NVMe driver; registers with `block` | NVMe |
| `usb` | Descriptors, requests, hubs and HID, over any controller | USB 2.0 and 3.2, HID |
| `xhci` | The xHCI driver; carries `usb` transfers | xHCI |
| `screen` | The framebuffer, the font, the text console | |
| `kernel` | Boot order, scheduling, system calls, the monitor | |

Rules that keep a package independent:

- Drivers never import each other. They meet in `block`, `input` or `usb`, which own the shared types.
- The first file of a package states its specification, what it owns, and the procedures others may call. Everything else is `@(private)`.
- Structures and registers that a specification lays out go in `spec.odin`, with their citations and `#assert`s and no logic.
- Only `memory` hands out memory, and only `arch` holds assembly.

## The base library

The kernel uses neither `core` nor `vendor`, so it needs its own library. It stays small, because Odin already has slices, generics, tagged unions, bit fields, bit sets and byte-order types.

**Nothing in it allocates or grows.** The caller supplies the storage or fixes the capacity, and every insertion can report that it is full.

| Type | For |
|---|---|
| `Reader` | Bounds-checked reads through bytes we do not trust: ACPI tables, USB descriptors, GPT |
| `Pool` | Fixed rows named by index and generation: devices, threads, processes, handles |
| `Ring` | One producer, one consumer: key events, the log, work passed between cores |
| `Bitmap` | Find and claim free bits: interrupt vectors, controller slots, process IDs |
| `List` | Links stored in the items: run queues, wait queues, least-recently-used order |
| `Tree` | An ordered tree, links stored in the items: address ranges, timers by deadline |
| `Map` | A fixed hash table: the page cache, names |
| `Lock` | A ranked spinlock that keeps interrupts off while it is held |
| `print` | Formatting to the log, the screen or a buffer |

NVMe and xHCI queues are not `Ring`s. A phase or cycle bit tells their entries apart, and their specifications fix the details, so each stays with its driver.

A type is added with its first user, never ahead of one.

## Tools

`tools/` is the only harness; there are no scripts. On Windows it assembles and links with the NASM and LLD that ship with Odin, writes the GPT and FAT32 image itself, and drives QEMU.

What differs between build hosts lives in `host_windows.odin` and `host_linux.odin`. The Linux file compiles but has not been tried on a machine.
