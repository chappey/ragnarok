# Ragnarök

> [!NOTE]
> Most of the code and documentation in this repository is written by AI coding
> agents under my direction. I set the design constraints, steer the architecture,
> and verify changes in QEMU, but I have not hand-written or line-by-line audited
> every file. Treat this as a personal experiment, not production software.

A small, single-user 64-bit desktop operating system written from scratch in [Odin](https://odin-lang.org).

Ragnarök is built for modern 64-bit desktops without carrying decades of legacy baggage. The kernel stays small and hands almost everything else (filesystems, networking, sound, and the window manager) to isolated programs. Every program starts with nothing and can only touch the files, devices, or windows it was explicitly given.

It already boots to a working desktop with a tiling and floating window manager, terminal, text editor, file browser, PDF and Markdown reader, zero-JS web browser, screen recorder, image and media tools, music and video player, HTTPS and SSH networking, a sandboxed WebAssembly runner, classic games (including DOOM and chess), a raven that shows you around, and Unix-style text and archive utilities. See [what works today](docs/architecture.md#today) for the full breakdown.

Right now, Ragnarök is early and has only been run inside QEMU. The drivers are written against standard hardware specs rather than emulator shortcuts, but it has not been booted on real physical hardware yet.

![Ragnarök desktop: a bar of small pills above Hacker News in browse, DOOM, a PDF in read, and a picture in view, around three woven triangles](docs/screenshot.png)

## Building and Running

You can build and run Ragnarök on Windows or Linux. Everything is tested inside a virtual machine so you can try it without touching a real disk.

1. **Install [Odin](https://odin-lang.org/docs/install/).** The OS and its build tool are both written in Odin. On Windows, Odin already ships with the assembler (`nasm`) and linker (`lld`) you need.
2. **Install QEMU** to boot the finished disk image in a virtual machine (plus `nasm`, `lld`, and `ovmf` UEFI firmware on Linux):

```
# Windows
winget install SoftwareFreedomConservancy.QEMU

# Debian / Ubuntu
sudo apt install nasm lld qemu-system-x86 ovmf

# Fedora
sudo dnf install nasm lld qemu-system-x86 edk2-ovmf
```

Instead of Makefiles or shell scripts, the repository includes a small Odin harness in `meta/`. Run it from the repository root to compile the kernel and userspace programs, pack and sign a bootable disk image, and start QEMU:

```
odin run meta             # compile everything and build the bootable disk image
odin run meta -- run      # build if needed and boot the desktop in QEMU
odin run meta -- help     # see all commands (debugging, headless VMs, host RPC)
```

QEMU uses software emulation by default, so you do not need to enable Hyper-V, KVM, or any other hypervisor first. *(The Linux host path in `meta/` compiles cleanly, though it has not been tested on a Linux machine yet.)*

## Trying It Out

Inside the terminal, run `help` to see all available tools and apps. Your own files are saved on a persistent disk image (`build/files.img`, created automatically on the first run), bundled sample media lives on `0:/`, and there is something for every app in `1:/samples/`. New samples come to your disk with each build, and nothing of yours is changed. `odin run meta -- --reset-files` starts over with a fresh disk, and deletes all that was on the old one.

```
splash
edit notes.txt
play 0:/music
play 0:/videos/gotterdammerung.mkv
view 0:/wallpapers/aurora.png
read 1:/samples/voluspa_edda.pdf
read 1:/samples/rfc1149_avian_ip.pdf
compare 1:/samples/before.txt 1:/samples/after.txt
wget https://example.com > page.html
browse https://news.ycombinator.com
http -i -d "name=value" https://example.com/form
ssh user@host
wasm 1:/samples/mandel.wasm
shell 1:/samples/pictures.rk
for f in $(find 1:/samples -name "*.pdf") { pdf info $f }
wasm --watch notes.md --dir 1:/ make-pdf.wasm notes.md notes.pdf
grep -o '<[a-z0-9]+' page.html | sort -u > tags.txt
```

Window management uses the `Super` key: `Super+Q` opens a terminal, `Super+R` opens the launcher, `Super+E` opens the file browser, `Super+W` picks a wallpaper from `/wallpapers`, `Super+S` saves a screenshot, and `Super+/` lists every shortcut.

## Documentation

- [Architecture](docs/architecture.md): system layout, package boundaries, and what works today
- [Kernel ABI](docs/abi.md): kernel objects, syscalls, executable format, and hardware interfaces
- [Interfaces](docs/interfaces.md): how Ragnarök's interface compares to Windows, macOS, Linux, OpenBSD, and Wayland
- [Foundations](docs/foundations.md): memory lifetimes, fixed-capacity data structures, and scheduling
- [Drivers](docs/drivers.md): contracts between device drivers and kernel subsystems
- [Writing a program](docs/program.md): guide to building apps and tools for Ragnarök
- [Security](docs/security.md): threat model, capability grants, and known gaps
- [Services](docs/services.md): specifications for every userspace service, library, and built-in program
- [Style](docs/style.md): coding, naming, verification, and commit conventions
- Editor setup: [OLS](docs/setup/ols.md) and [Helix](docs/setup/helix.md)

## License

MIT. See [LICENSE](LICENSE). JetBrains Mono ([license](userspace/lib/font/LICENSE)) and Liberation Sans and Serif ([license](userspace/lib/font/LICENSE-Liberation)) are bundled under the SIL Open Font License, and sample media credits are in [meta/samples/LICENSE](meta/samples/LICENSE).
