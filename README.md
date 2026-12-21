# Ragnarök

![Ragnarök — Twilight of the Gods](meta/ragnarok.gif)

A Ring-0 x86_64 operating system written in freestanding Odin, booting directly via UEFI (OVMF) with a custom shell language.

## Building

Ragnarök builds on Windows with [Odin](https://odin-lang.org/docs/install/) alone and runs in QEMU (`winget install SoftwareFreedomConservancy.QEMU`).

```
odin run tools             # build the kernel and disk images
odin run tools -- run      # boot it in QEMU
odin run tools -- test     # boot headless and check it over COM1
```

## Architecture
- **Boot**: Direct UEFI (`freestanding_amd64_win64` + `lld-link /subsystem:efi_application`)
- **Execution & Interrupts**: Ring-0 single identity-mapped 64-bit address space, custom 64-bit GDT, 256-entry IDT with `#BP` trap and panic register dump (including active `.prg` base/offset), remapped 8259 PIC (`32..47`), `1000 Hz` PIT IRQ0 timer, and ACPI FADT/DSDT `_S5_` bare-metal poweroff
- **Diagnostics & Timing**: 16 KiB `dmesg` ring-buffer kernel logger, PIT-calibrated RDTSC microsecond profiling (`uptime`, `time`), and `selftest`
- **Memory**: UEFI memory-map 4 KiB page-frame bitmap PMM (contiguous DMA allocations) + growable 64 KiB PMM-backed Arena allocator (`context.allocator`)
- **Graphics**: Logical `640×480` 16-color indexed canvas with mutable LUT, integer-scaled to UEFI GOP
