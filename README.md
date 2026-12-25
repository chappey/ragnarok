# Ragnarök

> [!NOTE]
> Most of the code and documentation in this repository is written by AI coding
> agents under my direction. I set the design constraints, steer the architecture,
> and verify changes in QEMU, but I have not hand-written or line-by-line audited
> every file. Treat this as a personal experiment, not production software.

A single-user x86-64 desktop operating system written from scratch in [Odin](https://odin-lang.org).

The kernel has 11 syscalls and about 15,000 lines of code, including its device drivers, which run in Ring 0. Filesystems, networking, audio mixing, and the window manager are separate Ring 3 programs. A program starts with no access to anything and can only use the files, devices, and windows it was explicitly given.

The kernel interface is small; the project is not. As of December 2026 the repository has about 390,000 lines of Odin, most of it in 58 programs and the libraries they share. The web browser and its HTML, CSS, and layout libraries alone are larger than the kernel.

It already boots to a working desktop with a tiling and floating window manager, terminal, text editor, file browser, PDF and Markdown reader, web browser (JavaScript is off until you allow it for a site), screen recorder, image and media tools, music and video player, HTTPS and SSH networking, a sandboxed WebAssembly runner, classic games (including DOOM and chess), a raven that shows you around, and Unix-style text and archive utilities. See [what works today](docs/architecture.md#today) for the full breakdown.

Ragnarök has only been run inside QEMU, never on physical hardware. The drivers follow the published hardware specifications, but until they have met real devices, treat them as untested. Most libraries have automated tests, and a set of scenarios starts the system in QEMU and uses some of its programs. The kernel and its drivers have few tests of their own, and many programs are only tested by hand.

![Ragnarök desktop: splash in terminal on the left, Hacker News in browse top-right, and live OpenStreetMap tiles in maps bottom-right](docs/screenshot.png)

## Building and Running

You can build and run Ragnarök on Windows or Linux. Everything is tested inside a virtual machine so you can try it without touching a real disk.

1. **Install [Odin](https://odin-lang.org/docs/install/).** The OS and its build tool are both written in Odin. The build also needs the assembler `nasm` and the linker `lld`, which Odin ships with on Windows.
2. **Install QEMU** to boot the finished disk image in a virtual machine (plus `nasm`, `lld`, and `ovmf` UEFI firmware on Linux):

```
# Windows
winget install SoftwareFreedomConservancy.QEMU

# Debian / Ubuntu
sudo apt install nasm lld qemu-system-x86 ovmf

# Fedora
sudo dnf install nasm lld qemu-system-x86 edk2-ovmf
```

The build tool is an Odin program in `meta/`. Run it from the repository root to compile the kernel and userspace programs, pack and sign a bootable disk image, and start QEMU. The first build takes about 20 seconds on a fast computer, with up to 8 compilers at once. After that only what has changed is built:

```
odin run meta             # compile everything and build the bootable disk image
odin run meta -- run      # build if needed and boot the desktop in QEMU
odin run meta -- test     # run the tests of the libraries; with --vm, start the system and try it
odin run meta -- conform js   # run test262 in the JavaScript engine, if that suite is on this computer
odin run meta -- doctor   # see whether anything is missing on this computer
odin run meta -- help     # see all commands (debugging, headless VMs, host RPC)
```

QEMU uses software emulation by default, so you do not need to enable Hyper-V, KVM, or any other hypervisor first. *(The Linux host path in `meta/` compiles cleanly, though it has not been tested on a Linux machine yet.)*

## Trying It Out

Inside the terminal, run `help` to see all available tools and apps. Your own files are saved on a persistent disk image (`build/files.img`, created automatically on the first run), bundled sample media lives on `0:/`, and there is something for every app in `1:/samples/`. Each build adds new samples to that disk and leaves your own files alone. `odin run meta -- --reset-files` replaces it with a fresh disk, deleting everything on the old one.

```
splash
edit notes.txt
doc services 22.13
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

MIT. See [LICENSE](LICENSE). JetBrains Mono ([license](userspace/lib/font/LICENSE)) and Liberation Sans and Serif ([license](userspace/lib/font/LICENSE-Liberation)) are bundled under the SIL Open Font License, and sample media credits are in [meta/samples/LICENSE](meta/samples/LICENSE). `lib:pdf` contains glyph names and font metrics from Adobe ([notice](userspace/lib/pdf/NOTICE.txt)), `lib:brotli` the dictionary of RFC 7932, and `net` a list of certificate authorities derived from Mozilla's (MPL 2.0).
