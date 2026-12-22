# Ragnarök

An operating system kernel for modern 64-bit desktops, written from scratch in [Odin](https://odin-lang.org).

Ragnarök targets current hardware through current standards: UEFI, ACPI, APIC, NVMe, xHCI and PCI Express. It has no legacy boot path, and support for legacy devices is being removed rather than added. The kernel uses no libraries beyond the compiler's own runtime.

**Status:** early. The kernel boots, finds its devices, reads NVMe and USB disks, plays sound, takes input from USB or a serial port, and shows a tiling desktop with a debug monitor and a text editor. It runs threads on every core, and its isolated programs read FAT32 and exFAT, fetch pages over HTTPS, and search and change text. See the [roadmap](docs/architecture.md#roadmap).

## Building

Build on Windows or Linux. Install the [Odin compiler](https://odin-lang.org/docs/install/), then:

```
# Windows
winget install SoftwareFreedomConservancy.QEMU

# Debian
sudo apt install nasm lld qemu-system-x86 ovmf

# Fedora
sudo dnf install nasm lld qemu-system-x86 edk2-ovmf
```

Everything goes through one program, run from the repository root on either system:

```
odin run meta             # build the kernel and a bootable disk image
odin run meta -- run      # boot it in QEMU
odin run meta -- help     # list every command
```

In the monitor, `help` lists the commands. Files are kept on the disk that `run` makes in `files.img`:

```
edit notes.txt
wget https://example.com > page.html
grep -o '<[a-z0-9]+' page.html | sort -u > tags.txt
```

Super and an arrow move between windows; [Nuggets](docs/nuggets.md#10-desktop-nuggetsdesktop) has the other keys.

By default QEMU runs in software emulation, so no hypervisor or optional Windows feature is needed.

## Documentation

- [Architecture](docs/architecture.md): what the kernel is, how it is put together, and where it is going
- [Kernel ABI](docs/abi.md): all that a program can ask of the kernel, on one page
- [Foundations](docs/foundations.md): how memory is used, and the data structures underneath
- [Drivers](docs/drivers.md): what disks, USB, input and the screen owe each other
- [Nuggets](docs/nuggets.md): the isolated programs and the parts they are made of
- [Style](docs/style.md): how code and commits are written
- Editors: [OLS](docs/editors/ols.md) and [Helix](docs/editors/helix.md)
