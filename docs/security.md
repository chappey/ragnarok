# Security

Who is trusted with what, and why it holds. Code cites this page like a specification: `// Security 3.3`. The calls behind it are in [abi.md](abi.md), the programs in [services.md](services.md).

## 1 What we defend against

- **1.1** Any program may be hostile, or be taken over by what it reads: a page, a picture, a font, a disk, a packet. We assume that this happens. What counts is what such a program can reach then.
- **1.2** It must not read or change files, the clipboard, keys, the network, sound, the screen or the memory of others, unless somebody who had that gave it to it. It must not stop other programs, the services or the machine. A service that never responds is one more way to do that, so `init` ends a file system that has left it waiting for two minutes.
- **1.3** Devices are hostile too, as far as they send data. What they can write to memory is limited by an IOMMU where there is one (Drivers 12).
- **1.4** Not defended against: whoever can change the kernel on the boot disk, or open the case; the firmware; flaws and timing of the processor; and a program that uses up what it was given, such as processor time.
- **1.5** There is one user, and so no accounts, no owners of files and no passwords. The question is never who runs a program, but what it was given.

## 2 What everything rests on

- **2.1** The kernel and `init`. A flaw in either breaks every rule here, so both stay small enough to read: the kernel has eleven calls, and `init` only starts programs and connects them.
- **2.2** The kernel keeps tasks apart and counts handles. It knows no files, windows or names (Kernel ABI 1.2).
- **2.3** `init` alone can make tasks, so everything that a program can reach came through it. It has no window, no network and no parser but those for requests and for the signed list, and reads files only through the services. From the volume of the system it takes only what is signed (5.1).
- **2.4** The services are trusted with what they serve and no more. `exfat` can spoil its volume, `net` can lie about a page, and `wm` sees every key and picture. None of them can reach what the others have.
- **2.5** The drivers are in the kernel, as most are in Linux and Windows. That is simpler and faster than a program for each, and the largest risk that we take. Each number from a device is checked (Drivers), but a flaw there is one in the kernel.

## 3 Authority

- **3.1** To hold is to be allowed. A program has handles in the kernel and connections in `init`, and no other fact about it counts: not its name, its place on the disk, or who started it. There is no class of programs that may do everything.
- **3.2** A program starts with nothing but its own memory, a clock and the way to ask `init`. All else is named when it is started, and is there before its first instruction (Services 2.3).
- **3.3** A file is named by a connection that the caller has, and a path below it. The number means nothing in the hands of another program. The path has only names in it, none of them empty, `.` or `..`, and is put behind the root of the connection. So it leads down or nowhere, and there are no two spellings of a path to be compared. The name says which file, and is the right to use it, in one.
- **3.4** A program with `Launch` can pass on what it has, or less: its files, or a part of them, and the network, sound, telemetry, the clipboard or `Launch` itself if it was given those. Nothing grows on the way: a file stays read-only, and one file never becomes its folder. With `Read_Only` in a request, files that the caller can change can only be read by the program that starts, and by whoever that one passes them on to.
- **3.5** Rights to a handle can only be taken away (Kernel ABI 2.3). A task cannot be passed on, and the right to stop a program is with whoever started it.
- **3.6** What fails is refused. If any step of giving a program something goes wrong, it does not start, and a service is tried again later. No error is dropped on the way, and no handle 0 is passed on as if it were one.
- **3.7** A terminal has all volumes, the network and sound, because it is how the user says what to do. It holds these like anybody else, connection by connection. Only `init`, for the window manager or the bridge (3.11), and another terminal can start one. Between pipes the same program is no such terminal: it has what was named for it (Services 9.13).
- **3.8** The window manager can do five things and no more: set the volume, for which it has a stream to the sound service like any program that plays, open a program from a fixed table in `init` (`terminal`, `files`, `launcher`, `sysmon`, `snake`, `doom`, the choice of a wallpaper, `screenshot`), end the program behind one of its windows, restart, and power off. What those get is in the table, not in the request.

| Program | Besides a window |
|---|---|
| `terminal` | All volumes, the network, sound, telemetry, the clipboard, `Launch`, `Wallpaper` |
| `files` | All volumes, sound, `Launch` |
| `launcher` | The folder `programs` of each volume, `Launch` |
| `sysmon` | Telemetry |
| `launcher` for wallpapers | The folder `wallpapers` of each volume, `Launch`, `Wallpaper` |
| `screenshot` | No window. The folder `screenshots` of one volume, one picture of the screen |
| `wallpaper` | No window. The one file, one picture to fill |
| `edit`, `imgview` from `files` | The one file: `edit` to change it, with the clipboard, `imgview` only to read it |
| `doom` | The WAD, one folder for saved games, and sound. From the launcher that is the folder `doom` of one volume, which has both; from `files` it is the folder of the WAD |
| `play` | The one file or folder, only to be read, and sound |
| Any other | What was named with `run` |

- **3.9** Only a program that was given `Clipboard` can reach the clipboard by itself, and only while it has the keys (Services 5.9). `edit` always has it, which is the only right that comes with a name in `/PROGRAMS/`.
- **3.10** The window manager reads no picture file. A program with the right to `Wallpaper` can have another one started that gets exactly one file, only to be read, and memory for a picture as large as the screen, and no window, network, clipboard or further right: `init` refuses anything more. A bad file can at worst end that program or make it draw something wrong. The window manager checks the size it is told against the memory it has, and copies pixels (Services 17).
- **3.11** The bridge answers to whoever runs the machine, and holds what the user holds: all volumes, the network, sound, telemetry and pictures of the screen, but not the clipboard, the volume of everything or the power switch. It runs only if the machine has a virtio console, which nobody within the machine can add. A tool or a program that it starts gets what that one request names, by the rules of 3.3 and 3.4, so one that goes wrong can reach that and no more. An app that it opens gets what the registry says it needs, and `files` the first volume that can be written if none was named. A `terminal` that it opens is one like any other (3.7). Nobody else can ask the bridge for anything (Services 24).
- **3.12** A stream tool sees bytes and no path. `patch` also holds the one file that it changes, and `unzip` the archive and the one folder it unpacks to, by the rule of 3.3. A bad archive can at worst fill that folder and the volume with new files, up to 1 GiB, and can replace none: `unzip` checks each name, and so does the volume (Services 7.10).
- **3.13** `play` reads files that may come from anywhere, so it holds nothing worth taking: the file or folder it was started with, only to be read, and a stream of sound of its own. It has no network, no clipboard, no `Launch`, and cannot set the volume of everything. `files` holds a stream of sound for no other reason than to pass it on. A bad file can at worst end `play`, make a noise, or have it search that file for as long as the window is open (Services 27.2 and 27.3).
- **3.14** Three rights are for programs of the system alone: `Stop_Windows`, to end the program behind any window, which the window manager and the bridge have; `Power`, to restart and power off, which the window manager and the terminals of 3.7 have; and `Clock`, to say what time it is, which `net` has. `init` gives them with the rest when it starts one of those, and then asks for the right and not for who it is. Nobody can pass them on: a `Run` that names one is refused, even from a program that holds it.
- **3.15** With the telemetry come the counters of the window manager (Services 5.14), only to be read: how large each window is, its place, and what its pictures cost. The titles are left out there, as one can name a file. Only the bridge gets those (3.11).
- **3.16** No program can keep the mouse from the user. It can wish to hold it, but the window manager decides: only for the window with the keys, and only after a key or a click there. Super, which no program sees, always ends that (Services 5.15). A program that holds it learns nothing that it would not have learned with the pointer in its window.

## 4 Memory

- **4.1** What was written never runs. The only code is in the image of a program, whose sections are checked before anything is mapped, and no handle leads there (Kernel ABI 3.3). There is no way to ask for an exception, so no program can make code at run time.
- **4.2** Memory from outside is read once and checked before use (Services 1.2). Whoever shares it can still write there.
- **4.3** Pages are zeroed before anybody gets them, and taken from every core's TLB before anybody else does.
- **4.4** Each task has a limit on its memory, set when it is made. All it had comes back when it ends.

## 5 Known limits

- **5.1** The files of the system are signed, and `init` uses none that was changed or that comes from another disk (Services 21). But the chain starts at `/EFI/BOOT/BOOTX64.EFI`, which holds the key and is checked by nobody: there is no Secure Boot. Whoever can write to the boot disk can replace it. With a key that stays, an older system that was signed with it is still good.
- **5.2** Files are not encrypted, and all data on a volume is open to whoever has the volume.
- **5.3** A program can tell how busy the machine is, by a clock if not by telemetry. With the telemetry it can also tell when another window draws, and so when somebody types there, though not what.
- **5.4** A program with a window can draw what it likes there, also something that looks like another program. The title in the bar is its own as well.
- **5.5** A program that has both a file and the network can send that file away. Give it one of the two.
- **5.6** The time from the network is not signed. Whoever is on the way to the time server can move the clock, within limits. So a certificate that has just expired can look good (Services 4.10).
- **5.7** With `--rpc`, any program on the host that can open a connection to its own port 47110, or the one that was named, has what the bridge has. There is no password, as whoever can start QEMU there has the disks anyway. Other computers cannot reach that port. Leave the option out when nobody needs it.
- **5.8** What is sent over TLS today stays secret from a quantum computer of tomorrow only if the server has X25519MLKEM768, and `net` tells whether it did (Services 10.6 and 10.7). Servers still prove who they are with ECDSA or RSA. So whoever has such a computer at the time of a connection could pose as one.

## 6 Where this comes from

The design principles are those of Saltzer and Schroeder, *The Protection of Information in Computer Systems* (1975), I.A.3, and most rules above are one of them applied.

| Source | We took | We left out |
|---|---|---|
| Saltzer and Schroeder 1975 | A small mechanism (2.1), refusing by default (3.2, 3.6), checking every access (3.3), least privilege (3.8), little that is shared (2.4) | Lists of who may do what, levels of secrecy |
| Hardy, *The Confused Deputy* (1988) | One thing that both names a file and gives the right to it (3.3). `init` acts for others and never uses its own right to a file for them | |
| Watson and others, *Capsicum* (2010), 2.1 and 2.2 | A path counts from a folder that one holds, and `..` is refused everywhere, not only at the top (3.3) | Two modes: here nothing runs outside |
| OpenBSD, `pledge(2)` and `unveil(2)` | Programs are expected to fail (1.1), written memory never runs (4.1) | A program that gives up rights by itself: it never had them |
| seL4 manual 17.0.0, 3.1.4 | Handles with rights that only shrink (3.5), and what may be asked for hangs on a right (3.14) | Taking back what was passed on, memory as a right |
| Liedtke, *On Micro-Kernel Construction* (1995), 2 | Only what cannot be outside is in the kernel (2.2) | Drivers as programs (2.5), messages through the kernel |
| Pike and others, *Plan 9 from Bell Labs* | Each program sees a world of its own, put together by whoever started it (3.2) | Everything as a file, one protocol for all |
