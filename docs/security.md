# Security

What is trusted, what is isolated, and where the gaps still are. Code cites sections directly (`// Security 3.3`). Syscalls are in [abi.md](abi.md); services are in [services.md](services.md).

Security is a set of concrete boundaries and trade-offs, not a perfection claim. Section 5 lists what this model explicitly does not protect against.

## 1 Threat Model

- **1.1 Assume programs get compromised.** Any program parsing untrusted input (web pages, PNGs, fonts, disk structures, network packets) can be taken over. The goal is limiting what that compromised program can reach afterward.
- **1.2 Containment:** A program cannot read or modify files, clipboard data, keyboard/mouse input, network, audio, display, or another task's memory unless explicitly granted a handle or connection to it. It cannot kill other programs, services, or the machine. To keep a wedged filesystem from hanging `init`, `init` kills any filesystem service that fails to reply within 2 minutes.
- **1.3 Untrusted devices:** Device data is treated as hostile. Where an AMD IOMMU is present, DMA is restricted to each device's allowed buffers (Drivers 12).
- **1.4 Out of scope:** Physical attackers or anyone who can modify the boot disk; firmware/UEFI bugs; CPU microarchitectural side channels and timing attacks; and a program burning CPU time or memory within the quota it was already given.
- **1.5 Single user:** There are no user accounts, file owners, or passwords. Authority is determined strictly by which handles and connections a program holds.

## 2 Trusted Computing Base (TCB)

- **2.1 Kernel and `init`:** A bug in either breaks isolation across the machine, so keeping both small and readable matters. The kernel currently exposes 11 syscalls; `init` only spawns tasks and wires up connections.
- **2.2 Kernel scope:** The kernel isolates tasks, enforces memory quotas, and checks handle rights. It knows nothing about files, windows, or names (Kernel ABI 1.2).
- **2.3 `init` scope:** Only `init` may call `task_new`. It has no window, no network access, and parses only IPC requests and the signed system manifest. It reads files strictly through filesystem services, and only loads signed binaries from the system volume (5.1).
- **2.4 Service isolation:** Each service holds only the resources it manages: `exfat` can corrupt its own volume, `net` can spoof network responses, and `wm` sees all window pixels and input. None of them can reach the others' resources.
- **2.5 In-kernel drivers (explicit trade-off):** Device drivers run in Ring 0, as in Linux and Windows. This is simpler and faster than userspace driver IPC, and it is also the biggest hole in our TCB: every driver validates hardware inputs (Drivers), but a memory bug in a driver owns the kernel.

## 3 Capability Model (Authority)

- **3.1 Possession equals permission.** Access depends solely on the handles a task holds in the kernel and the connections `init` gave it, never on its binary name, disk location, or parent (with one narrow exception for the clipboard right of `edit` and `view` in 3.9). There is no root or superuser role.
- **3.2 Empty start:** Every new task starts with only its own memory quota, the clock, and its `init` request channel. Everything else must be granted at launch before its first instruction runs (Services 2.3).
- **3.3 Confined file handles:** Files are addressed as `(connection_id, relative_path)`. Connection IDs are local to the process. Relative paths forbid empty components, `.`, and `..`, and are prefixed with the connection's root inside the filesystem service, eliminating path traversal and path-canonicalization mismatches. The connection both names the subtree and grants access to it.
- **3.4 Attenuation on `Launch`:** A program holding `Launch` can delegate any subset of what it already holds (files/subfolders, network, audio, telemetry, clipboard, or `Launch` itself), never more. Read-only stays read-only, a single-file handle never widens to its parent folder, and setting `Read_Only` on a launch request downgrades writable folders to read-only for the child and all its descendants. A request can also do that to one file or folder alone, so that a tool reads one and writes another.
- **3.5 Handle attenuation:** `task_grant` can only strip rights (Kernel ABI 2.3). `Task` handles cannot be delegated, so only a program's spawner can stop it.
- **3.6 Fail closed:** If any grant or setup step fails during launch, the task does not start. Errors are never silently ignored, and handle `0` is never forwarded as valid.
- **3.7 Terminals:** An interactive terminal holds all volumes, network, sound, telemetry, clipboard, `Launch`, and `Wallpaper` because it is the user's command interface (still held as normal explicit connections). Only `init` (for `wm` or `bridge`, 3.11) and another interactive terminal can spawn one. A headless pipeline terminal (`Services 9.13`) receives only the resources explicitly named for that command line.
- **3.8 Window manager privileges:** `wm` has no ambient rights. It can only adjust master volume (via its audio connection), ask `init` to launch an entry from a fixed table (`terminal`, `files`, `launcher`, `monitor`, `settings`, `doom`, `mines`, `tetris`, `solitaire`, `chess`, `calendar`, `calc`, `clock`, `notes`, `glyphs`, `maps`, `storage`, `paint`, `view`, `record`, `guide`, `read`, `browse`, one sample in `read`, wallpaper picker, `screenshot`), have a picture from a `/wallpapers/` folder put behind the windows, kill the program owning a window, reboot, or power off. It reads one file, `settings.ini` on the first writable volume, and cannot write it (Services 39). A file with hostile contents can at worst choose other settings within their ranges. What each launched app receives is hardcoded in `init`'s table, not chosen by `wm`:

| Program | Granted beyond a window |
|---|---|
| `terminal` | All volumes, network, sound, telemetry, clipboard, `Launch`, `Wallpaper` |
| `files` | All volumes, sound, `Launch` |
| `launcher` | `programs/` on each volume, the first writable volume to look for files and pass them on, and to write `settings.ini` and `launcher_recent.ini` there, audio to pass on, `Launch` |
| `monitor` | Telemetry |
| `settings` | `settings.ini` on one volume, read-only `wallpapers/` on each, sound with the volume of all, telemetry, `Power`, a network connection that only tells its status |
| `launcher` (wallpapers) | `wallpapers/` on each volume, `Launch`, `Wallpaper` |
| `screenshot` | No window; `screenshots/` on one volume + one screen capture buffer |
| `wallpaper` | No window; one read-only image file + one pixel buffer to fill |
| `edit` (from `files`) | That single file (read/write) + clipboard |
| `inspect` (from `files`) | That single file (read/write), without the clipboard |
| `view` | `pictures/` on one volume + clipboard (from `files`: that single file and the folder it is in, writable if the volume is, as copies are saved there) |
| `browse` | network + `downloads/`, `bookmarks.ini`, `cookies.ini`, `history.ini` and `settings.ini` on one volume + clipboard + starting programs (from a terminal: network + that single file, read-only; from `files`: only the file) |
| `read` | `documents/` and `read_state.ini` on one volume + clipboard (from `files`: that single file, read-only, and `read_state.ini`) |
| `read` (from the tour) | One sample document, read-only + clipboard |
| `guide` | `settings.ini` on one volume (3.27) |
| `doom` | The WAD + one save folder + audio (from launcher: `/doom` on one volume; from `files`: the WAD's folder) |
| `chess` | Clipboard, to copy a game, + audio |
| `tetris` | Audio + `scores.ini` on one volume |
| `mines`, `solitaire` | `scores.ini` on one volume |
| `calendar` | `calendar/` on one volume |
| `calc` | Clipboard |
| `clock` | Audio |
| `notes` | `notes/` on one volume, `Launch` |
| `glyphs` | `glyphs.ini` on one volume + clipboard |
| `maps` | `maps/` on one volume |
| `paint` | `pictures/` on one volume + clipboard (from `files`: that single file (read/write), and no clipboard) |
| `play` | One read-only file or folder (for a playlist, the folder it is in) + audio + `videos/` on one volume, for clips, if whoever starts it can write to all of that volume |
| `record` | Pictures of the screen, what is heard (3.18), `videos/` and `settings.ini` on one volume, `Launch` + audio to pass on to `play` |
| `compare` | The two files or folders that are typed, writable where the volume is, to save what was merged; what is dropped on it, read-only |
| `storage` | All volumes and `Launch`, to open `files` with a folder, or the one folder that it is started with |
| Any other | Only what the `run` command explicitly passed |

- **3.9 Clipboard:** The same rules hold for texts and for the picture (Services 5.22). Only programs granted `Clipboard` can read or write the clipboard, and only while focused (Services 5.9). `edit`, `view`, `read`, and `browse` always receive `Clipboard` (the sole privilege tied to a system binary name in `/PROGRAMS/`), as `files` starts them and does not hold it. A picture or a PDF that takes over `view` or `read` could thus see what was copied last while the window has the focus, but has nowhere to send it.
- **3.10 Isolated wallpaper decoding:** `wm` never parses picture files. A program with `Wallpaper` asks `init` to run `wallpaper` with strictly one read-only file and one screen-sized pixel buffer (no window, network, clipboard, or other rights). A malicious picture can at worst crash `wallpaper` or draw garbage pixels; `wm` validates dimensions and copies pixels (Services 17).
- **3.11 Host bridge:** `bridge` acts on behalf of whoever owns the QEMU host: it holds all volumes, network, sound, telemetry, and screenshots, but not clipboard, master volume, or power control. It only starts if a virtio console is attached by the host (guests cannot attach one), or if the machine was set up for it (3.24). With `input` it can do whatever a person at the keyboard can. Tools and apps launched by `bridge` get only what that request or the registry specifies; interactive terminals it opens follow 3.7. No guest program can send requests to `bridge` (Services 24).
- **3.12 Stream tools:** Pure stream tools receive only pipes, with no paths or filesystem connections. `patch` receives a confined connection to its one target file; `unzip` receives the archive, read-only, and one destination folder (3.3). What a tool only reads it cannot write (Services 22.8). A hostile zip can at worst fill that folder up to 1 GiB of new files and cannot overwrite existing files or escape the folder (Services 7.10). `files` reads only the list of files of an archive that is opened, by the same checks (`lib:zip`), and leaves the unpacking to `unzip`. Its small pictures and its preview do decode what is picked, though: pictures (`lib:image`, `lib:svg`) and the first page of a PDF (`lib:pdf`), in a program that holds all volumes and `Launch`. A hole in one of these could reach every file, though `files` has no network. Sizes, memory, and work are bounded, only the picked file is read for the preview, and `p` in `files` switches it off for good. *(Trade-off: a program of its own for each picture, as `wallpaper` is, would close this, at the cost of starting one with every step through a folder.)*
- **3.13 Media playback:** `play` parses arbitrary untrusted audio and video files, so it gets only its target file/folder (read-only), its own audio stream, and the folder `videos/` for clips (no network, clipboard, `Launch`, or master volume). `files` holds an audio stream solely to pass it to `play`. A bad file can at worst crash `play`, change what is in `videos/`, play noise, show garbage in its window, or spin scanning the file while the window stays open (Services 27.2–27.3).
- **3.14 Non-delegable system rights:** Three `Run_Flag` bits are granted only by `init` at startup and rejected in any `Run` request even from holders: `Stop_Windows` (`wm` and `bridge`), `Power` (`wm`, `settings`, and interactive terminals), and `Clock` (`net`). Once granted, `init` checks the right bit, not the caller's identity.
- **3.15 Telemetry scrubbing:** Telemetry exposes window dimensions, positions, and frame-timing counters (Services 5.14), omitting window titles because titles often contain file paths. Only `bridge` sees titles (3.11).
- **3.16 Uncapturable mouse escape:** Mouse capture requires focus plus an explicit user key/click inside the window, and `Super` (never forwarded to apps) always releases capture (Services 5.15). Capture reveals no extra information beyond normal pointer motion inside the window.
- **3.17 Fonts for anyone:** Any program can ask `init` for a font of the system (Services 2.8). That needs no right: the five files are public, signed (5.1), chosen by a number and not by a path, and shared as memory that nobody can write. Asking again gives the same memory.
- **3.18 Recording:** `record` sees the whole screen and hears all sound, so only `wm` can have it started, with keys, the launcher, or for a program that holds the right `Record`. That right lets a program only give orders (Services 54.8): start, stop, and save to `videos/`. Terminals and `bridge` hold it and pass it on to the tool `rec`. The bar shows a dot as long as anything is recorded, and neither `record` nor who gives orders can hide it. `record` has no network. What it writes is as private as `videos/` is.
- **3.19 Dropped files:** Dragging files to a window gives its program access to them, as opening them with it would. `init` does so only when `wm` asks, which is when the user has let the button go over that window. It looks the files up among what the program that they come from holds itself (3.3), so a program that lies about them can only offer its own. The other side gets no more than it said it needs: only to read, unless it changes files as `edit` does. A window that takes files is marked before the button goes up. It keeps them until it ends or gives them back.
- **3.20 Pages and other connections:** `Net` is the right to fetch pages, with `net` putting each request together. `Tcp` is the right to open a connection to any port and say anything, for programs such as `ssh`; it includes the other. Terminals and `bridge` hold both, and pass on what a tool is registered to need, so `http` cannot talk to a mail server. Neither keeps a program from the machines of the local network.
- **3.21 The key of `ssh`:** `1:/.ssh/id_ed25519` has no passphrase. Of the tools, only `ssh`, `scp` and `ssh-keygen` are handed that folder, but whatever holds the whole volume can read it: the terminal, `files`, and what is run with `--dir 1:/`. `ssh` itself has one connection to the network, that folder, and the files among its words, so a server that finds a hole in it gets no further than that.
- **3.22 The web:** All that a page can do is look bad. `browse` runs no scripts (4.1), and reads HTML, sheets and pictures itself, in a program that has the network, one folder and four files, and can read one page that came with the system. A hole in it would give away the cookies of all sites, as one program has all tabs, where the user was, and what is in `downloads/`, and could change the settings within their ranges, but reach no other file. *(Trade-off: browsers keep each site in a process of its own.)* Cookies go only to the site that is open: pictures and sheets from elsewhere get none and set none, a form that another site sends gets only those marked `SameSite=None`, and `Referer` never leaves its server. On a page that came safely, parts are only fetched safely; plain `http` says `not safe` beside the address. `1:/cookies.ini` is a file like others, so whatever holds the whole volume can read it, as with the key of `ssh` (3.21), and so is `1:/history.ini`. That never has the user and password of an address, what follows a `#`, answers to forms sent by POST or where those lead, addresses from forms with a password, or errors; other queries are in it, and can be secrets. Only our own pages can forget entries or list them, no page from the web. A saved file gets a harmless name that is not taken, and nothing opens by itself.
- **3.23 Modules of WebAssembly:** `wasm` runs what anybody has compiled, so there are two walls around it. The interpreter checks a module before it runs, and each address while it does (Services 66.5), and makes no machine code (4.1). Should that fail, the program around it still has only its pipes, the file of the module and the one it watches, both only to read, and the folders that were typed with `--dir`, and those with the right to write. It has no network, no window, and no other right. A module can use up its memory and keep one core busy until it is stopped, and it can fill its folders with files.
- **3.24 The key for the network:** Whoever has `1:/.ragnarok/puppet.key` and is on the same link can do all that 3.11 says. The key never goes over the network, a wrong one ends the connection before a request is read, and somebody who learns it later cannot read what was said before. It is not encrypted on the disk, so whatever holds the whole first volume can read it, or put one there for the next start: programs that the user hands `1:/` as a whole are trusted that far. Delete the file and start again to close the door.
- **3.25 Replacing the system:** Only a bridge can ask for it, and what it brings has to be signed with the key of the system that runs. `update` checks that itself and writes what it has checked, and it alone gets to write the partition that the machine started from, which the kernel finds by its GUID (Drivers 13.5). A key holder could bring an older system that was signed once and is known to be weak: nothing counts versions.
- **3.26 Wireless networks:** `net` can read and write `1:/wifi.ini` and no other file. The passphrase in it is not encrypted, so whatever holds the whole first volume can read it, as with the key of 3.24. Which network the machine is in can be changed from the terminal and `wm` only. Beacons and other frames come from anybody nearby: they are read in Ring 3 with every length checked, and until the keys are there nothing but the steps of joining is taken. The firmware is code that we cannot read; the IOMMU, where there is one that we drive, keeps it to the memory of its queues (Drivers 12).
- **3.27 The guide:** `guide` stands above the windows all the time, so it gets little: it never has the keys, and `wm` tells it only the name of the program that has them and how often a few things were done, never a title. It can ask `wm` for one of seven things that a key does as well, once for each click in its corner, so it cannot act by itself. The name comes from the file of a program, and one that takes the name of another gets the wrong tips and nothing else. A hole in it could change the settings within their ranges.
- **3.28 What was read:** `read` gets `1:/read_state.ini` whoever starts it by its name, also a program that cannot reach that volume itself; that program gets nothing back from it. A hole in `read` could see and change the list of the last 100 documents, with where in them the user was, but not open them, and it has no network. Whatever holds the whole volume can read the file too.
- **3.29 What was typed:** `1:/history.shell` holds the last 2000 lines typed in terminal windows, as plain text. Commands can hold secrets, and whatever holds the whole first volume can read it. A line that begins with a space is not kept, nor one with an argument that the registry calls `passphrase`; other secrets are, so a tool that takes one has to use that name. Delete in the list of `Ctrl+R` takes a line out, and removing the file forgets all.

## 4 Memory Protections

- **4.1 Strict W^X:** Writable memory can never execute. Executable code comes exclusively from validated PE sections mapped by `task_new`, with no handle pointing to code pages (Kernel ABI 3.3). There is no opt-out for JIT compilers.
- **4.2 TOCTOU defense:** Shared memory is read once into a private local and validated before use (Services 1.2), assuming the peer can mutate it concurrently.
- **4.3 Zeroing and TLB hygiene:** Every page is zeroed before handover and shot down from all cores' TLBs before reuse.
- **4.4 Quotas and bulk reclaim:** Every task runs under an explicit page limit; all memory returns to the kernel automatically when the task exits.
- **4.5 What the processor enforces:** NX, SMEP, and SMAP are needed to boot. UMIP is switched on where it exists: it keeps a program from reading where the kernel's descriptor tables are, and processors that do well otherwise came without it until about 2019. *(Trade-off: on those a program can learn these addresses, which it can do nothing with, as no page of the kernel is mapped for it to use.)*

## 5 Known Limits and Gaps

- **5.1 No Secure Boot:** System files are LMS-signed and verified by `init` using a public key embedded in the kernel (Services 21), but nothing verifies `/EFI/BOOT/BOOTX64.EFI` itself. Anyone who can write the boot partition can swap the kernel and key. With a persistent signing key (`build/lms.key`), older signed system images remain valid (no rollback protection).
- **5.2 Unencrypted storage:** Disk volumes are plaintext; holding a volume connection grants full access to its contents.
- **5.3 Timing side channels:** Any program can observe CPU load via the clock or telemetry, and telemetry reveals when other windows redraw (indicating activity/typing cadence, though not key values).
- **5.4 UI spoofing:** Any windowed program can draw arbitrary pixels inside its tile and choose its own title bar text.
- **5.5 Exfiltration:** A program granted both a file and `--net` can send that file over the network. The model prevents accidental combined grants, not intentional ones.
- **5.6 Unauthenticated SNTP:** Network time is plain SNTP without cryptographic authentication. An on-path attacker can shift the clock within `net`'s 1-day bound, potentially making a recently expired TLS certificate appear valid (Services 4.10).
- **5.7 Localhost `--rpc`:** When QEMU runs with `--rpc`, any local process on the host can connect to `127.0.0.1:<port>` with full `bridge` capabilities (no auth, since anyone on the host already owns the disk images). Never expose that port externally, and omit `--rpc` when unneeded. This is only about QEMU: a machine on the network asks for a key (3.24).
- **5.8 Post-quantum TLS gap:** Key exchange uses X25519MLKEM768 when supported (protecting confidentiality against store-now-decrypt-later), but server authentication still relies on classical ECDSA or RSA (Services 10.6–10.7).

## 6 Lineage

The security architecture applies Saltzer and Schroeder's *The Protection of Information in Computer Systems* (1975) alongside several later systems:

| Source | Adopted | Left out |
|---|---|---|
| Saltzer & Schroeder (1975) | Small TCB (2.1), fail-safe defaults (3.2, 3.6), complete mediation (3.3), least privilege (3.8), least common mechanism (2.4) | ACLs, multilevel security labels |
| Hardy, *The Confused Deputy* (1988) | Designation and authority bound into one connection (3.3); `init` never acts with ambient privilege | |
| Watson et al., *Capsicum* (2010), 2.1–2.2 | Capability-relative paths with `..` rejected everywhere (3.3) | Dual ambient/capability modes (nothing runs in ambient mode here) |
| OpenBSD `pledge(2)` / `unveil(2)` | Assume compromise (1.1), strict W^X (4.1) | Self-sandboxing after startup (tasks start empty instead) |
| seL4 manual 17.0.0, 3.1.4 | Monotonic right attenuation (3.5), capability-gated operations (3.14) | Capability revocation trees, untyped-memory capabilities |
| Liedtke, *On Micro-Kernel Construction* (1995), 2 | Minimal kernel abstractions (2.2) | Userspace drivers (2.5), synchronous kernel-copied IPC |
| Plan 9 from Bell Labs | Per-process private resource view assembled by launcher (3.2) | Everything-is-a-file, single universal protocol (9P) |
