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

**Nothing in the kernel can write to a disk.** That stays true until there is a filesystem with tests of its own, and a way to choose the disk explicitly.

**Time comes from the TSC, never from counting ticks.** An emulator may deliver a 1000 Hz timer only every 16 ms, and the missing ticks are lost.

## Roadmap

In order. Each step leaves a kernel that boots and passes its tests.

1. **Memory.** Our own page tables: all of physical memory, no-execute and read-only mappings, write-combining for the framebuffer, a guard page under every stack. SMEP, SMAP and UMIP on.
2. **Interrupts.** ACPI MADT and MCFG, x2APIC, IOAPIC, MSI-X, and PCI Express configuration space. The PIC, the PIT tick and port-based PCI access are deleted.
3. **Cores.** Start every core, per-core data, ranked locks, a preemptive scheduler.
4. **Isolation.** Programs in Ring 3 with an address space each, `syscall`, and handles instead of pointers across the boundary.
5. **Drivers on interrupts.** NVMe with a queue per core; every xHCI controller, with hubs, keyboards, mice and storage.
6. **Desktop.** The framebuffer at its native resolution, a compositor, a filesystem with writes.
7. **Beyond.** Ethernet, HD Audio, and IOMMU protection against devices.

Accelerated graphics and Wi-Fi each need a very large driver and vendor firmware. They are left out on purpose, not forgotten.

## Packages

The kernel is one package today. It is split as the roadmap reaches each part, and a package may then import only those above it:

| Package | Holds |
|---|---|
| `base` | Fixed pools, rings, locks, number formatting, the log, panic |
| `arch` | CPU instructions, descriptor tables, page tables, interrupt entry |
| `firmware` | UEFI and ACPI |
| `memory` | Physical pages and address spaces |
| `bus` | PCI Express and MSI-X |
| `drivers` | NVMe, xHCI, the framebuffer |
| `kernel` | Scheduling, system calls, the monitor, and boot |

## Tools

`tools/` is the only harness; there are no scripts. It assembles and links with the NASM and LLD that ship with Odin, writes the GPT and FAT32 image itself, and drives QEMU.

`odin run tools -- test` boots the image with COM1 on a loopback socket, types commands into the monitor and checks what comes back. It also checks that the commands leave no page of memory allocated.
