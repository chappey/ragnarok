# Ragnarök

An operating system for modern 64-bit desktops, written from scratch in [Odin](https://odin-lang.org).

Ragnarök targets current hardware through current standards: UEFI, ACPI, APIC, NVMe, xHCI and PCI Express. It has no legacy boot path, and of the old PC only COM1 and the clock in CMOS are left. The kernel uses no libraries beyond the compiler's own runtime.

**Status:** early. The kernel boots, finds its devices, and runs threads on every core. All else is done by isolated programs, of which all but the first two come from the disk: file systems, the network up to HTTPS, sound, a tiling window manager, terminals, a launcher, a file browser, a picture viewer, a player for FLAC and WAV, a system monitor, a text editor and tools for text. Each reaches only what it was given. See [what works today](docs/architecture.md#today).

![Ragnarök desktop running terminal, play, and imgview](docs/screenshot.png)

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
odin run meta -- run      # boot it in QEMU; with --rpc, programs on the host can drive it
odin run meta -- help     # list every command, and how to run many machines at once
```

In a terminal, `help` lists the commands. Files are kept on the disk that `run` makes in `build/files.img`, and sample media lives on `0:/`:

```
edit notes.txt
play 0:/music
imgview 0:/wallpapers/carina.png
wget https://example.com > page.html
grep -o '<[a-z0-9]+' page.html | sort -u > tags.txt
```

Super+Q opens another terminal, Super+R the launcher and Super+E the files. Super+W chooses a PNG picture from `/wallpapers` for the background, and Super+S saves one of the screen. Super+/ lists the other keys.

By default QEMU runs in software emulation, so no hypervisor or optional Windows feature is needed. Building on Linux type-checks cleanly, though `meta/` has not yet been run on a Linux machine.

## Documentation

- [Architecture](docs/architecture.md): what the kernel is and how it is put together
- [Kernel ABI](docs/abi.md): all that a program can ask of the kernel, on one page
- [Interfaces](docs/interfaces.md): what other systems offer to programs, and why this one offers less
- [Foundations](docs/foundations.md): how memory is used, and the data structures underneath
- [Drivers](docs/drivers.md): what disks, USB, input and the screen owe each other
- [Writing a program](docs/program.md): all it takes, on one page
- [Security](docs/security.md): who is trusted with what, and why it holds
- [Services](docs/services.md): the programs of the system, and how programs talk to each other
- [Style](docs/style.md): how code and commits are written
- Setup: [OLS](docs/setup/ols.md) and [Helix](docs/setup/helix.md)

## License

MIT — see [LICENSE](LICENSE). JetBrains Mono is licensed under the SIL Open Font License ([userspace/lib/font/LICENSE](userspace/lib/font/LICENSE)), and the bundled sample media credits are in [meta/samples/LICENSE](meta/samples/LICENSE).
