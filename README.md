# Ragnarök

An operating system kernel for modern 64-bit desktops, written from scratch in [Odin](https://odin-lang.org).

Ragnarök targets current hardware through current standards: UEFI, ACPI, APIC, NVMe, xHCI and PCI Express. It has no legacy boot path, and support for legacy devices is being removed rather than added. The kernel uses no libraries beyond the compiler's own runtime.

**Status:** early. The kernel boots, finds its devices, reads NVMe disks, takes input from a USB keyboard or serial port, and drops into a debug monitor. It runs on one core and does not run programs yet. See the [roadmap](docs/architecture.md#roadmap).

## Building

You need Windows, the [Odin compiler](https://odin-lang.org/docs/install/), and QEMU to run it:

```
winget install SoftwareFreedomConservancy.QEMU
```

Everything goes through one program, run from the repository root:

```
odin run tools             # build the kernel and a bootable disk image
odin run tools -- run      # boot it in QEMU
odin run tools -- test     # boot it headless and check it over the serial port
odin run tools -- help     # list every command
```

QEMU runs in software emulation, so no hypervisor or optional Windows feature is needed.

## Documentation

- [Architecture](docs/architecture.md): what the kernel is, how it is put together, and where it is going
- [Style](docs/style.md): how code and commits are written
