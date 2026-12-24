# Services

Specifications for Ragnarök's userspace services, libraries, and built-in programs. Source comments cite sections directly (`// Services 3.2`). Kernel syscalls are documented in [abi.md](abi.md).

## 1 Shared Memory IPC: `userspace/lib/ipc`

- **1.1 Channels:** Two communicating programs share one `Region` and hold each other's wake `Event`. Shared layouts, limits, and validation helpers live in `lib:ipc`.
- **1.2 Defensive parsing:** Every external peer, disk, packet, certificate, and font is untrusted. Read shared-memory fields once into locals and bounds-check every offset, count, and length before use. Bound all loops; return errors instead of faulting.
- **1.3 Single wake event:** Each program has one wake event (aside from hardware interfaces). On wakeup, it inspects all its active channels.
- **1.4 Coordination primitives:** Request/response channels alternate ownership with a `Turn` field. Streaming rings use monotonic producer/consumer counters indexed modulo ring capacity.
- **1.5 Restart resilience:** Globals start zero or constant; when a crashed service restarts, `init` re-attaches its existing shared regions and the new instance resumes from the counters already in memory.
- **1.6 Core helpers:** `lib:fmt` provides non-allocating `bprintf` (adapted from Micro-fmt), integer/UTF-8 conversion, and case-insensitive name matching; `lib:time` converts Unix timestamps to calendar dates and back, also at an offset from UTC, and knows weekdays and the lengths of months.

## 2 Process Manager: `init`

- **2.1 Bootstrapping:** `init` and `fat` are embedded in the kernel image. `init` loads every other system program from `/PROGRAMS/` on the signed boot volume (section 21) and is the only task allowed to call `task_new`.
- **2.2 `Start` page:** Every task receives one `Start` region containing its wake event, startup arguments, clock parameters, an incoming message queue from `init` (`Connect`, `Disconnect`, `Ended`), and one outgoing request slot. `Ended` reports failure status, status text, and exit code (`0` on normal exit unless set in `Start`, non-zero on failure).
- **2.3 Default isolation:** A program starts with only a window + font (or two pipes). Files, directories, network, audio, telemetry, clipboard, `Launch`, and wallpaper access must be requested in `Run` by a caller with `Launch` that already holds those rights (Security 3). Interactive terminals hold all of them; `wm` holds none and launches built-in apps via a fixed `App` enum table in `init`.
- **2.4 Volume services:** Each discovered partition gets its own `fat` or `exfat` service instance; hotplugged disks start and stop services dynamically.
- **2.5 Automatic service restart:** Crashed services restart immediately (or after 500 ms if they crashed right after starting). `init` retains all shared regions and re-attaches them so clients stay connected; any in-flight request on the crashed service fails. A service has at most 28 clients, so that the messages about all of them fit when it starts again. A program that would be one more is not started (`Full`).
- **2.6 Hang watchdogs:** `init` kills and restarts `wm` if it stops draining input events for several seconds, and kills any filesystem service that fails to answer `init` within 2 minutes.
- **2.7 Fatal exit:** If `init` exits, the kernel halts the machine.
- **2.8 Fonts on request:** Every window comes with JetBrains Mono. `ipc.font_request` has `init` hand out that one, or Liberation Sans or Serif, regular or bold, as shared read-only memory, to any program. The four are read from the disk when the first program wants them (0.3 s each in the emulator) and stay in memory from then on, once for all, so they cost nothing until then. A font that cannot be read is not tried again.
- **2.9 `boot.log`:** `init` adds what the kernel logs to `boot.log` at the top of the first writable volume, so that a machine without COM1 leaves something to read. It looks every two seconds in the first minute, every half a minute after that, and once more before the machine stops, and writes only if there is more. The file ends at 512 KiB, and `[...]` stands for what the kernel had already overwritten in its 16 KiB. The one of the boot before is kept as `boot.prev.log`: whoever starts a machine again because it hung finds what it said there. A panic is only on the screen: the disk drivers are not to be trusted then.

## 3 Filesystems: `fat` and `exfat`

- **3.1 Client model:** Both services handle requests serially for up to 28 clients (2.5): open, directory listing, and read (plus create, write, remove, rename, and mkdir in `exfat`). Each client keeps one file or directory open at a time.
- **3.2 Subtree confinement:** `init` passes each client's root prefix (volume, folder, or single file) on `Connect`. The service prepends that root to every request path and rejects `..`.
- **3.3 Atomic writes:** Up to 4 files can be written side by side, one per client, each in 64 KiB chunks. `Patch` writes over bytes that are already in the new file, for a header that is only known at the end. `Keep` atomically swaps the new file into place (invalidating open readers of any replaced file). From `Create` to `Keep` or `Forget` that name is `Busy` for all others, so a program can compare the old file with what it has read and be sure that nobody changes it in between.
- **3.4 Crash consistency:** Data clusters are written and flushed before directory entries update in a single sector, followed by another flush before old clusters are freed. A power cut can leak free clusters (reclaimable) but never leaves a half-written file. During a rename, both names briefly exist; deleting one preserves the other. During a move to another folder there are briefly both as well. *(Trade-off: after a power cut in that moment, deleting one takes the contents from the other too, as only the same folder is searched for a second name. A repair by another OS finds such pairs.)* *(Edge case: files whose first two directory entries were placed in different sectors by another OS do not get single-sector atomicity.)*
- **3.5 Write safety:** `exfat` refuses writes if the main boot region is corrupt, a directory has a corrupt entry, or the volume uses two FATs. `fat` is strictly read-only; only `update` ever writes such a volume (73).
- **3.6 Timestamps:** File/directory mtimes are reported as Unix seconds UTC (`0` if missing or invalid). FAT timestamps have no timezone and are interpreted as UTC.
- **3.7 Watching:** `generation` in the channel rises after each `Keep`, `Remove`, `Rename`, `Move`, and `Make_Directory` at or below a client's root, or above it. A client that called `fs_watch` is also woken by the event it already waits on, so there is no syscall for this and nothing to poll. It learns that something changed, not what: it opens the file again and looks. Changes elsewhere on the volume are not told, since the client could not see them either (Security 3.3). A change of the same size within the same second is still told, which size and mtime alone would miss.
- **3.8 Changes in place:** `Write_At` writes up to 64 KiB into a file that has its name already, from any byte to its end, where it grows, and `Truncate` makes one shorter. Neither copies the file, and whoever has it open reads what is new. *(Trade-off: a power cut can leave a part of such a write, so whatever has to be there as a whole still goes the way of 3.3. The volume stays sound at each step.)* Writing beyond the end is refused, since the service would have to fill the gap while others wait: `ipc` clients write the zeros themselves.

## 4 Network Stack: `userspace/programs/net`

- **4.1 Scope:** Single-threaded full stack from raw Ethernet frames up: ARP, IPv4, IPv6 + NDP, ICMP, UDP, DHCP, DNS, SNTP, TCP, TLS 1.3 (section 10), and HTTP. The kernel only passes Ethernet frames (Drivers 11).
- **4.2 Who can listen:** Only a program that `init` gave that right (4.17). None that the user starts can get it, and nothing listens on a machine that was not set up for it.
- **4.3 Capacities:** 32 TCP connections, of which up to 16 serve requests and the rest are streams (4.14) or stay for a minute after their end. Their buffers (256 KiB RX, 32 KiB TX each) come four at a time when they are first needed. 16 neighbor entries, one IPv4 and one IPv6 address.
- **4.4 Sixteen jobs at once:** Each request runs as a job with a stack of 64 KiB and all of its state (0.5 MiB, also only made when needed), in one thread. The code of a request reads from top to bottom as if it were alone; where it waits, `pump` changes to the next job, and nowhere else, so there are no locks. The main loop waits for the card, the timers of all, and new requests. *(Trade-off: a state machine for each protocol would need no stacks, but TLS and HTTP would be cut into dozens of steps. The work of one handshake, some milliseconds, does hold up the others.)* What comes when all are busy waits for its turn. A page that is never mapped lies in front of each stack, so running over it ends the program and no other job is changed.
- **4.5 Left out:** IP fragmentation, TCP SACK, TCP timestamps, multicast groups, DHCPv6, and DNS over TCP.
- **4.6 Idle timeout:** Connections abort after 20 seconds of silence while waiting for peer data.
- **4.7 Streaming responses:** HTTP bodies stream in chunks up to 64 KiB pulled by the client, so abandoning a transfer stops reading immediately. A long body for the server goes the other way in the same manner: the service says `Want` for each part.
- **4.8 Client stall timeout:** A client that leaves a response chunk unread for 10 seconds has its transfer terminated.
- **4.9 SNTP clock sync:** Queries DHCP's NTP server (or `time.cloudflare.com`) on link-up, roughly every 4.5 hours thereafter, and on `net sync [host]` (RFC 4330). Failures back off exponentially from 64 s; refused servers are not retried. Falls back to boot RTC time if unreachable.
- **4.10 SNTP validation:** Checks 64-bit nonce match, source IP/port, and stratum 1–15. Automatic sync clamps clock adjustments to ±1 day from boot; explicit `net sync` allows larger jumps.
- **4.11 System clock updates:** `net` sends `Clock` to `init` with boot Unix time (accepted only from `Clock` holders between 2026 and 2099; Security 3.14). `init` writes `unix_start` atomically into every task's `Start` page so `now_unix()` sees updates without notifications. Monotonic `now_us()` never jumps and backs all deadlines.
- **4.12 Transparent gzip and Brotli:** Requests `Accept-Encoding: gzip, br` and decompresses transparently up to a 1 GiB unpacked cap (preventing bombs). Truncation, bad CRC-32, wrong length, or unsupported/stacked encodings fail the request. Brotli has no checksum. Its window can take 16 MiB, so all jobs together share 48 MiB for that.
- **4.13 `Http`:** For programs: a method (GET, HEAD, POST, PUT), fields for the header, and a body. The first answer is a `Head` with the status, all fields as the server sent them, and the URL. A page that has moved is only followed if the client says so, since whoever keeps cookies has to see each step. Following turns POST into GET on 301, 302, and 303, and keeps `Authorization`, `Cookie`, `Referer`, and `Origin` from another origin (RFC 9110, 15.4). Fields that say how a message is put together, such as `Host` and `Content-Length`, are refused, so no client can smuggle a second request into one.
- **4.14 `Tcp_Open`:** One connection of any kind for each channel, for clients that were given that (Security 3.20). `Tcp_Send` takes what there is room for and `Tcp_Recv` gives what is there, both at once; `news` rises, with a wake, when a client that got nothing should ask again. So a client can wait for the network and the keyboard at the same time.
- **4.15 More channels:** A channel does one thing at a time. A program that has one can ask `init` for up to 7 more (`Init_Op.Net`), with the same rights and no others.
- **4.16 When the card is behind:** Connections keep what does not fit into the 64 slots and try again after 1 ms. It once counted as sent, which cost a second each time.
- **4.17 `Tcp_Listen`:** Takes connections at one port, and `Tcp_Accept` gives the channel the next of them as its one stream (4.14). Only hosts on the same link can connect, by the IPv4 mask or the IPv6 prefix, so a router that lets others in changes nothing. The one exception is the mesh, if its list says `routed` (76, Security 3.31); that one can also listen with several channels at one port, and each takes one connection. At most 4 wait for 10 seconds each, and more are ignored until there is room. *(Trade-off: without SYN cookies, somebody who can connect can keep those 4 places busy, but not the connections that we open.)*
- **4.18 Wi-Fi:** With a wireless card (Drivers 16) the service also joins networks, by `lib:wifi` (74); all above that is the same as with a cable. `1:/wifi.ini` has the network to join when the machine starts, and joining one writes it there. The service has that one file, and no other. If the network goes away it is looked for again after 2 seconds, then 4, and at most 60. Joining one that does not work goes back to the one before. A name or a passphrase that would not survive as a line of that file, such as one that ends with a space, is used but not kept, and both that ask for it say so, as they do if the file cannot be written. Only `init` gives the right to ask for this (`Net_Op.Wifi` and those behind it), to the terminal and `wm`, and they cannot pass it on. So a tool that `bridge` calls has no say in it, but what `bridge` types into a terminal has (24.12). *(Trade-off: the passphrase is readable in the file, as there is no secret on the machine to encrypt it with.)*
- **4.19 The command `wifi`:** `wifi scan`, `wifi connect <name> [passphrase]`, `wifi disconnect`, `wifi status`. Without a passphrase it asks for one and shows a `*` for each character, but not for an open network or the one that is known already. A line that has the passphrase in it is not kept among the lines from before. `disconnect` lasts until the machine starts again.
- **4.20 Connections that stay: `keep.odin`:** After an answer that was read to its end, a connection waits 20 s for the next request to the same host and port, and with TLS only for one that also wants it ([RFC 9112, 9.3](https://www.rfc-editor.org/rfc/rfc9112.html#section-9.3)). Up to 12 wait, and the one that would end first makes room. `net` in the terminal prints how many connections the requests took.

## 5 Window Manager: `wm`

- **5.1 Userspace compositor:** Runs as a normal Ring 3 service holding the display and input interfaces; the kernel knows nothing about windows or focus.
- **5.2 Window channels:** Each windowed app shares a `Window` struct and pixel buffer with `wm`, drawing at the assigned size, reporting dirty row ranges, and waking `wm`. `wm` delivers `Focus`/`Blur` on focus changes (including menus), clears held keys on `Blur`, and resends active modifiers on `Focus`. Steps of the mouse that a busy program has not read are merged and leave half of its queue of 256 events to keys, buttons and focus.
- **5.3 Layout:** Binary-tree tiling inspired by Hyprland. New windows split the focused tile along its longer axis and remember split orientation until toggled. Ten workspaces, focus follows mouse.
- **5.4 Keybindings (`Super` + key):**

| Key | Action | With `Shift` | With `Ctrl` |
|---|---|---|---|
| `Q` | Open `terminal` | | |
| `E`, `R` | Open `files`, `launcher` | | |
| `W`, `S` | Pick wallpaper, take screenshot | `S`: of a part (5.16) | |
| `R` with `Shift`, with `Alt` | Save a replay, start or stop recording (section 54) | | |
| `I` | Wireless networks, or the section Network of `settings` (5.25) | | |
| `C` | Close window | Kill owning task | |
| `M` | Minimize / restore window | Show minimized list | |
| `` ` `` | Toggle scratchpad | Move window to scratchpad | |
| `F` | Fullscreen | Maximize (keep bar) | |
| `O` | Toggle split orientation | | |
| `V` | Float, or back to the tiles (5.18) | Open clipboard history | |
| `H J K L` | Move focus | Swap windows, or move a floating one | Resize split, or a floating window |
| `1`–`9`, `0` | Switch workspace | Move window to workspace | |
| `Tab`, `[`, `]` | Previous / adjacent workspace | | |
| `N` | Open notification history (5.17) | Do not disturb | |
| `L` with `Alt` | Lock the screen (5.27) | | |
| `Escape`, `/` | Power menu, keybinding help | `/`: call the guide, or send it away (75) | |

- **5.5 Special workspaces:** Scratchpad and minimized windows act as unnumbered overlay workspaces (taking focus when visible; an empty scratchpad spawns a terminal; closing the last window dismisses the overlay).
- **5.6 Status bar:** A few pills at the top of the screen, or at the bottom (`bar_position`, section 39), with the desktop in the gaps and a little of it behind their ground. Left: the workspaces that have windows and the one on show (click to go there), and the load of the cores and the memory in use (click for `monitor`; under the pointer the temperature, if the processor tells it). Right: a dot while the screen is recorded (red) or the last seconds of it are kept (yellow), the network (struck through without an address; its address under the pointer, click for `settings`), the battery and its percent if there is one, the volume (click for the mixer, another button to mute, wheel ±5 %), and the clock with a bell. The mixer has the volume of all and one for each program that has played something (6.2). The clock opens the month, with buttons for `calendar` and `clock`; it has no events, as only `calendar` has their file. The clock is UTC with 12 hours unless the settings say otherwise. The bell has a dot for notices nobody has looked at and is struck through while they are kept quiet: a click shows the list, another button turns do-not-disturb on or off. In the middle stands what a window plays (click to go there), and else nothing. Only what there is has an icon: no sound card, no speaker. The icons are paths, drawn at the size of the text. In a narrow screen the load and the title are left out. Clicking outside any menu closes it.
- **5.7 Compositing:** Composes row-by-row into a scanline buffer before copying to display memory (no flicker). Updates arriving during an active GPU flush coalesce into the next frame. A change within one window is copied straight from its picture, all but the rows with its round corners. Cursor is composited into scanlines on direct-framebuffer displays and handled by the GPU queue on `virtio_gpu`.
- **5.8 Live resize:** On display resize, `init` reallocates larger window regions as needed (`Connect` with the same ID) and notifies `wm`, which recomputes tiles, bar, and font scale. Windows whose resize allocation fails leave the extra region blank.
- **5.9 Clipboard:** `wm` keeps the last 8 entries. Users can paste any entry to the focused window via `Super+Shift+V`. Only focused apps with `Clipboard` may push an entry (at most one per input event) or request the newest entry programmatically (e.g., `edit`).
- **5.10 Launcher integration:** `launcher` runs `/programs/*` directly with a bare window; for built-in actions (`open terminal`, `files`, `monitor`, `settings`, `doom`, `mines`, `tetris`, `solitaire`, `chess`, `calendar`, `calc`, `clock`, `notes`, `glyphs`, `maps`, `storage`, `paint`, `view`, `read`, `browse`, `record`, `guide`, `window <n>`, `wallpaper`, `wifi`, `setup`, `screenshot`, `snip`, `lock`, `restart`, `poweroff`), it exits with that status string and `wm` dispatches it. `launcher wallpapers` lists the PNG, JPEG, GIF, WebP, and SVG files in `/wallpapers` and stays open for live preview. It has three lists, `Apps`, `Windows`, and `Commands` (5.26), and `Tab` and `Shift+Tab` change them. While nothing is typed, apps stand below the title of their category (22.2), which the keys pass over, and `j`/`k` move as the arrows do; `Ctrl+J`/`Ctrl+K`, `Ctrl+N`/`Ctrl+P`, and Page Up/Down always do. Typing searches the names for the letters in that order, and those that fit stand out. First comes what begins with the text, then what has it anywhere, then what has it in the summary or the category, and last the names that only have the letters. With a sign in front it looks for something else (5.20).
- **5.11 Restart state:** Workspace assignments reset if `wm` restarts.
- **5.12 Theme:** All colors and spacing live exclusively in `userspace/lib/theme`, in three palettes: dark, light, and high contrast. `wm` writes the chosen one into each `Window` (39.4), and `lib:app` draws all again when it changes. Colors are variables, so no table that lasts may hold them.
- **5.13 Left out:** Animations, and windows that let through what is behind them. Only the ground of the bar does (`theme.GLASS`), as text over other text is hard to read.
- **5.14 Frame counters:** `wm` publishes frame count, flushed pixels, last/max compose time, and GPU flush wait in read-only telemetry memory, alongside each window's self-reported draw stats (Security 3.15). `perf` prints these alongside kernel CPU/IRQ stats without waking `wm`.
- **5.15 Mouse capture:** Clients set `captures` in their `Window` struct. `wm` honors it only while the window has focus and after a key/click inside it: hides cursor, locks position, and sends `Motion_Relative`. `Super` or focus loss revokes capture until the next in-window gesture (see [interfaces.md](interfaces.md) 3).
- **5.16 Choosing a part of the screen:** After `Super+Shift+S` everything outside of what the mouse pulls over is darker, with the size beside the pointer. Letting go saves that part; Escape, another button, a keybind, or a click that does not move ends it with nothing saved. Meanwhile no program gets keys or the mouse. The border and the darkness are drawn on the way to the display and are no part of the desktop, so no picture has them. What was saved is said as for any app that ends (5.17).
- **5.17 Notifications:** A program calls `window_note` for what its user should know wherever they are: `clock` when a timer is over, `calendar` for the events of today and when one begins, `record` and `files` when a file is ready. A started app that has ended is quoted with its last status, so `screenshot` tells the path. `wm` shows up to 4 toasts at the right, from the top of the windows' place down, for 5 s each, at most 2 of one window. A click goes to that window, another button only ends the toast. The last 24 are in a list, where Enter goes to the window and `c` clears all. *(Trade-off: any window may say anything, as its title is shown with it. The text is ASCII, and the limits keep one from covering the others. The list and do-not-disturb do not outlive `wm`.)*
- **5.18 Floating windows:** `Super+V` takes a window out of the tiles and back; its place is remembered meanwhile. With `Super` held, the left button moves a floating window and the right one pulls the sides or the corner that are nearest. A click, the keys, or `Alt+Tab` bring one above the others, the pointer alone does not. They belong to a workspace, keep at least 20 by 6 characters and 240 by 160 pixels, and 64 pixels of each stay in sight. The left button also pulls a border without `Super`. One that is dropped at the left or the right edge of the screen gets that half, and at the top all but the bar; it is marked before, and pulled away again the window has its old size. The pointer shows what a button would do there: arrows, a fist, or a cross for a part of the screen. The first time a window gets 65 % of the screen, in the middle. `calc`, `clock`, `glyphs`, and `settings` float from the start when the launcher opens them, at a size that `init` has for them, unless `small_float` in the settings is off (39).
- **5.19 `Alt+Tab`** shows small pictures of the windows of the workspace, the last used first, and goes on with each `Tab`, back with `Shift`. Letting go of `Alt` goes there, a click too, and Escape ends it. The pictures are taken when the list is drawn.
- **5.20 Sums, files, and notes in the launcher:** `= 3 * 4` works out a sum as `calc` does. It also turns units (`72 F to C`, `256 MiB to MB`) and bases (`0xFF`, `255 to bin`) into each other. Each result is a row, and Enter copies the picked one: the launcher exits with `copy <text>`, so it needs no right to the clipboard. `/name` looks through the first writable volume while the user types, near folders first (56.3), and opens the file in the app that `files` would use, or a folder in `files`. Up to 32,768 files and folders are known, and 512 are shown. `@text` finds notes by name or by what is in them, and opens `notes` there. No list of files is kept between two times: it would have to be kept up to date.
- **5.21 Files from one window to another:** A program that sees the button go down on a file, and the pointer leave it, puts the files into its `Window` as it would name them for a `Run` (`ipc.drag_begin`, `drag_give`, `drag_show`), up to 8. `wm` shows their name beside the pointer and marks the window below it if that takes files (`ipc.drop_accept`). Where the button goes up, `init` connects that program to just those files (`Init_Op.Drop`, Security 3.19), and a `Drop` event with the place follows. Escape ends it, and `Super` with a number takes it to another workspace. `files` is what they come from. `view`, `play`, `read` and `edit` open them in place of what they had, `edit` only without unsaved changes; `paint` does so with a picture, after a question if something would be lost; `compare` takes two, or one for the side it is dropped on; `files` copies them into its folder; `terminal` types their paths and gives the connections back. *(Trade-off: dropping never moves a file. That is `Ctrl+X` and `Ctrl+V` in `files`, which cannot happen by a slip of the hand.)*
- **5.22 Pictures on the clipboard:** Beside the 8 texts there is one picture of up to 8 MiB, which is 1920 x 1080. Each has its own keys, so copying one never loses the other. `init` makes memory for it only while a program copies or pastes (`Init_Op.Image`, `app.image_begin`, `app.image_paste`), as every window having room for one would cost too much. `wm` takes it by the same rule as text (5.9), keeps its own copy, and never decodes anything: these are plain pixels with transparency. `Ctrl+C` and `Ctrl+V` in `view` and `paint` use it, and a screenshot that the user takes goes there as well as to its file.
- **5.23 Four states of a window:**

  | Keys | State | What it does |
  |---|---|---|
  | `Super+M` | Minimized | Goes to a workspace of its own and runs on. `Super+Shift+M` shows that one, where `Super+M` brings a window back |
  | `Super+Shift+F` | Maximized | Has all but the bar, until the same keys again |
  | `Super+F` | Full screen | Has the bar's place too, until the same keys again |
  | `Super+V` | Floating | Stands above the tiles, where and as large as the user puts it (5.18) |

- **5.24 Two monitors:** Each shows a workspace and has a bar of its own, and the ten workspaces are shared. The one with the keys has the bright workspace number; menus, toasts, and the launcher come up there. The keys follow the pointer across, also to a monitor without windows. `Super+,` and `Super+.` go to the monitor at the left or right and take the pointer along, with `Shift` they take the window too, and a floating window can be dragged over. Going to a workspace that the other monitor shows goes to that monitor. When a monitor is unplugged its workspace stays, only out of sight. The wallpaper is made for the largest one, and the others show the middle of it. *(Trade-off: a picture of the screen, or a recording of all of it, has both side by side, and both have one size of text.)*
- **5.25 Choosing a wireless network:** The network icon has arcs for the strength of the signal, and a click opens a card below it: the networks nearby, the strongest first, with a lock on those that need a passphrase. Enter or a click joins one, `r` looks again, `d` disconnects. The one that is known needs no passphrase again unless it did not work. `n` takes the name of a network that is not in the list; one that hides its name cannot be found with it either (Drivers 16.7). What is wrong with a passphrase stands below it, and what the service refuses is a notification. `wm` asks the service (4.18) twice a second while the card is open and every 5 seconds otherwise, and never waits for it. `Super+I` and `> wifi` in the launcher open the card too. With a cable all three open the section Network of `settings` instead (40.8).
- **5.26 Commands and habits in the launcher:** `>` leads to the commands from any list: the three themes, the bar at the top or the bottom, the wallpaper, a picture of the screen or of a part of it, the tour of the guide, `settings`, `wifi`, `setup` (40.8), `lock`, `reboot`, and `poweroff`. Theme, bar, and tour are lines in `settings.ini`, which the launcher writes itself, as it holds that volume anyway (5.20), and after a theme or a bar it stays open. The rest is an exit status for `wm`. Up to 6 apps that are used most stand in a strip above the list while nothing is typed, if the window has room for it. How often and when each was opened is in `launcher_recent.ini` on the same volume; launches count for more if the last one was not long ago, and also decide between names that fit equally well. *(Trade-off: that is one small write for each app that is opened, and a record of what the user does. The file can be deleted at any time.)*
- **5.27 Lock:** `Super+Alt+L`, the first row of the power menu, or `>lock` in the launcher puts the time and the date over a dark wallpaper. Until it opens no key and no button gets to a window, no keybind works, and pictures of the screen show the lock. Enter, Space, or a click opens it, or the `passphrase` of the section `lock` in `settings.ini` (39.1); after a wrong one nothing is tried for a second. No program shows or changes that line, but whoever saves the file keeps it. *(Trade-off: it is for somebody who comes by. The disk is plain text (Security 5.2), a restart opens the desktop, and so does a crash of `wm`.)*

## 6 Sound Mixer: `audio`

- **6.1 Streams:** Each client gets a dedicated 48 kHz, 16-bit stereo ring buffer (~1.4 s capacity so large redraws don't underrun). `audio` sums active streams with saturation into the kernel audio ring (Drivers 9).
- **6.2 Volume:** One master volume (adjustable only by interactive terminals and `wm`) plus per-stream attenuation (`softer`), which is up to the program, and on top of it a volume for each stream that only those with the master volume can set. They also see which streams there are. A stream says by itself which window it belongs to, so a wrong name is all that a lie gets.
- **6.3 Latency:** Keeps at most 85 ms buffered ahead of hardware so playback start and volume changes respond quickly.
- **6.4 Flush on seek/pause:** `audio_take_back` discards unmixed samples and applies a 5 ms fade-out on audio already committed to hardware.
- **6.5 Listening:** `record` gets a read-only ring with what is sent to the card, after the volume. A sample has its place by when it is due on the kernel's clock, so silence need not be written, and a listener that was late still knows what belongs to which time. Nobody waits for a listener, which can only miss something.

## 7 Stream Tools: `userspace/programs/tools`

- **7.1 Included tools:** `grep`, `sed`, `head`, `tail`, `cut`, `wc`, `sort`, `hex`, `sha256`, `diff`, `patch`, `gzip`, `gunzip`, `zip`, `unzip`, `json`, `csv`. Pure byte filters receive no paths or filesystem handles; only `patch` and `unzip` receive a confined connection to their single target file or output directory (22.8).
- **7.2 Multi-call binary:** All tools compile into one executable; each pipeline stage spawns its own isolated task.
- **7.3 Pipes:** Adjacent stages share a 64 KiB ring carrying sequential named file streams. A downstream stage can skip the rest of a file or close early, signaling the upstream writer to stop.
- **7.4 Failure isolation:** The terminal owns the first and last pipe counters. `Ctrl+C` or a tool crash aborts only the pipeline and leaves any `> target` file untouched. Writers must mark explicit clean completion so downstream tools (`patch`, `>`) never act on truncated streams.
- **7.5 POSIX differences:** `grep` exits with `1` if nothing matched, as there. `sed` resets line numbers per input file, warns when an `s` command matches nothing, and skips zero-length matches immediately following a previous match (matching GNU `sed`). One regex flavor everywhere (`lib:pattern`, 16). Byte-wise collation.
- **7.6 Fixed limits:** 1 MiB max line length; 7 MiB memory cap for `sort`, `tail`, and the lines that `grep -C` keeps; 32 MiB and 1M combined lines for `diff`; 32 MiB for `json` and `csv`, which hold a file as a whole; 1 GiB unpacked output cap for `gunzip`/`unzip`. All fail cleanly with a message when exceeded.
- **7.7 Left out:** `uniq` (`sort -u`), `tr` (`sed`), and scripting languages like `awk`. What `xargs` is for, a loop does (70.7).
- **7.8 `diff` and `patch`:** `diff <old> <new>` emits unified diffs (section 26) and exits `0` (equal) or `1` (different, not treated as pipeline failure). `patch <file> [patch]` requires exact line matches with zero fuzz; any mismatch, malformed or half-finished hunk, trailing garbage, or multi-file patch aborts leaving `<file>` unchanged, and so does a file that cannot be read to its end. (A patch cut off exactly between two hunks looks complete: what is there applies.) Target file comes strictly from the command line, ignoring patch headers.
- **7.9 `gzip` and `gunzip`:** Pure stdin/stdout filters (use `>` to save). Multiple input files become concatenated gzip members, verified for CRC-32 and ISIZE; errors discard output before committing `>`.
- **7.10 `zip` and `unzip`:** `zip [-r] <path...>` strips volume prefixes, falls back to Store if DEFLATE expands a file, and stamps `1980-01-01`, as a pipe tells no dates. The writer is in `lib:zip` too, for `files`, which has the dates (23.8). `unzip <file> [folder]` runs a full pre-flight validation pass (path safety, no duplicates, no overwriting existing files, local/central header agreement, sizes, CRC-32s) before writing any file atomically. `-l` lists entries without needing a destination folder. Reading is in `lib:zip`, with typed errors, by a callback, and with no memory of its own: it hands out no entry whose name, method, or sizes have not been checked.
- **7.11 Archive omissions:** Encryption, Zip64 (>4 GiB), multi-disk archives, non-DEFLATE methods, timestamps, permissions, and symlinks.
- **7.12 `grep -C` and colors:** `grep -C 3` shows 3 lines before and after each match, with `-` instead of `:` behind their names and numbers, and `--` where lines between two groups are left out, as GNU `grep` does. `--color=always` makes `grep` and `diff` put out ECMA-48 colors, for a host that shows what `bridge` returns, or for a file. Without it, and with `--color=never`, they are plain. *(Trade-off: they never turn colors on by themselves. A tool with `colors` (22.13) is handed the keys by the terminal and not its files, so these two cannot be one. In a window the terminal colors the matches of `grep` itself (9.12), `diff` has no colors there, and `--color=always` shows its escapes as dots.)*
- **7.13 `json`:** `json [filter] [file]` picks values by a path in the words of `jq`: `.`, `.name`, `."any name"`, `.[0]`, `.[-1]` for the last, `.[]` for each, and chains such as `.users[].name`. What is missing is `null`. Values go out as they came in, numbers and escapes byte for byte, indented or with `--compact` on one line. `-r` prints a text without its quotes, `--len` how many values, or characters of a text, there are, and `--keys` the names in the order of the file, with `-r` one a line. The codes are those of `jq`: 2 if it is not JSON (RFC 8259), 3 for a wrong filter, 5 if the filter asks for something that a value cannot have. A single word is always the filter, so a file needs one: `json . a.json`. Left out are several values in one file, more than 32 within each other (24.8), where in the file a mistake is, and all of `jq` that computes.
- **7.14 `csv`:** `csv [--header] [--cols 1,3-5] [--sort 2] [--filter 2=pattern] [--table] [file]` reads CSV by [RFC 4180, 2](https://www.rfc-editor.org/rfc/rfc4180.html#section-2), also without the CR, and puts out CSV with quotes only where they are needed, or a table. A column is a number or a name; a name means that the first line has those, as `--header` does, which then stays on top. Sorting puts numbers first, by value, and then texts by their bytes; `-` in front of the column turns that around, and rows that are alike keep their order. The pattern is one of `lib:pattern` and may match anywhere in the cell. Rows may be of any length, an empty line is no row, and a quote that does not end, or has text behind it, is an error with its line. A table has numbers at the right, `¶` for a line break in a cell, and `…` behind 99 characters. Limits: a million lines, 4 million cells, and 256 columns that are picked or in a table.

## 8 Text Editor: `userspace/programs/edit`

- **8.1 Scope:** `edit <path...>` opens up to 8 files of up to 4 MiB, each in a tab.
- **8.2 Confinement:** Receives a filesystem connection for each file, restricted to it. A folder can be given too, and only below that can `Ctrl+T` open more. With nothing but a folder it begins with the list of its files (8.15). A file that is dropped on the window comes with a connection of its own, and gets a tab.
- **8.3 Modal editing:** Select, then act, as in Helix, with counts (`10G`). A colored pill in the status row says `NOR`, `INS`, or `SEL`.

  | Keys | What they do |
  |---|---|
  | `h j k l`, arrows, `w b e W B E`, `f t F T`, `Alt+.` | Move; find the same character again |
  | `x X % _ ;` `Alt+;` `Alt+:` | Select the line, up to the bounds of lines, all; trim, collapse, flip, face forward |
  | `v`, Escape | Select mode, normal mode |
  | `gg ge gh gl gs gt gc gb`, `g.`, `gn gp ga`, `G` | Go to a place, the last change, another tab |
  | `Ctrl+D`/`Ctrl+U`, `Ctrl+F`/`Ctrl+B`, `zz zc zt zb zj zk` | Half a page, a page, where the cursor stands in the window |
  | `Ctrl+O`, `Ctrl+I` | Back and forward through the jumps |
  | `i a I A o O`, `.` | Type; do the last insertion again |
  | `d c` (with `Alt` nothing is copied), `y p P R`, `r` and a character | Change |
  | `J > < ~ &`, `` ` ``, ``Alt+` ``, `Ctrl+C` | Join, indent, case, align, comment |
  | `u U` | Undo and redo, with what was selected |
  | `C Alt+C s S Alt+s K Alt+K` | Selections: one more below or above, matches within, split at matches or lines, keep or drop those that match |
  | `,` `Alt+,` `(` `)` `Alt+(` `Alt+)` | Only the primary one, all but that, the next one is primary, turn their texts around |
  | `/ n N *` | Search; for what is selected |
  | `mm`, `ms`, `md`, `mr`, `mi`, `ma` | The other bracket; put a pair around, take it away, replace it; select within or around `w W p f g m ( [ { < " '` and `` ` `` |
  | `[` or `]`, then `p f g Space` | Paragraph, function, change; an empty line |
  | `Space`, then `f b s / c y p P R` | Lists (8.15), comment, the clipboard of the system |
  | `Space w`, then `v s h j k l w q o` | Split the window, go to another part, close it or all others |
- **8.4 Commands:** `:w`, `:w!`, `:wa`, `:w <path>` (for a text without a file), `:o <path>`, `:e!`, `:reload`, `:q`, `:q!`, `:wq`, `:qa`, `:qa!`, `:n`, `:p`, `:bc`, `:bc!`, `:<line>`, `:goto <line>`, `:vs`, `:hs`, `:sort`, `:sort!`, `:reflow <columns>`, `ZZ`, `ZQ`, and `:set` with `wrap`, `numbers`, `relative`, `guides`, `classic`, `tabwidth=1..16`, or `indent=0..16` or `tab`. Tab completes them. What `:set` changes lasts until the editor ends. With `classic` one types at once, without modes. `:q` closes a part of a split window, then a tab, and the editor with the last one. Closing the window, or `Ctrl+Q`, is `:qa`, which refuses while any tab has changes.
- **8.5 Mouse:** Click to place the cursor, twice for a word, three times for a line; with Control or Alt it is one more cursor, or one less, and with Shift it selects up to there. Drag to select, and the wheel scrolls and leaves the cursor; click a tab to show it, or with the wheel or the right button to close it.
- **8.6 Internals:** Up to 4096 selections in each of up to 6 parts of the window. A command is one edit over all of them, and one undo. A plain flat byte buffer, moved on edit, with an undo log of up to 8 MiB, whose oldest entries go when it is full. Both grow as needed, to 72 MiB for all tabs together. The gutter has relative line numbers and shows since the last save what was added (green) or changed (yellow), up to 1 MiB. Block/bar/underline cursor by mode. Status row shows mode, path, `[+]`, messages, pending keys, and line/column. While a key such as `Space` waits for the next one, a box says which there are.
- **8.7 Binary safety:** Opens arbitrary byte sequences losslessly, displaying invalid UTF-8 bytes as individual placeholders.
- **8.8 Search:** `/` runs `lib:pattern` smart-case (case-insensitive unless uppercase appears), highlighting matches live per line. A search gives up after 1 second, checked between matches and lines.
- **8.9 Brackets and indentation:** Highlights matching bracket; auto-indents after opening brackets and dedents leading closing brackets (purely lexical, unaware of strings/comments).
- **8.10 Syntax highlighting:** By the ending of the name: Odin, C, Markdown, Typst, shell scripts (70), JSON, INI (38), CSS, and HTML, SVG, and XML, with the CSS in a `<style>`. It takes a text apart into words, strings, and comments, and understands nothing. Checkpoints lexer state every 4 KiB into a fixed table (scanning up to 4 KiB per line).
- **8.11 Left out:** Closing brackets by themselves, colors for the script in a page, and non-US keyboard input. Functions are found by how their first lines look, not by a parser.
- **8.12 Keys in every mode:** `Ctrl+T` open, `Ctrl+W` close, `Ctrl+Tab` and `Ctrl+Shift+Tab` go through the tabs, `Ctrl+S` save, `Ctrl+Q` quit, `Ctrl+Z` undo, `Ctrl+Y` or `Ctrl+Shift+Z` redo, `Ctrl+G` go to a line, `Ctrl+H` replace, `Ctrl+/` make the selected lines comments or no comments, `Ctrl+Shift+D` repeat them below, `Ctrl+V` paste. Undo takes back a word of what was typed at a time. *(`Ctrl+D` alone stays half a page down, as in Helix.)*
- **8.13 Replacing:** `Ctrl+H` asks for a pattern (16) and for what takes its place, in which `&` is the match and `\1` to `\9` are its groups, as in `sed`. Then it goes from match to match, beginning at the cursor and once around: `y` replaces, `n` does not, `a` replaces all that are left in one edit, and `Escape` ends it. One undo takes all of it back.
- **8.14 Files that others change:** The editor is told (6), and a text without changes of its own follows the file at once. Only the part that differs is edited, so the cursor stays where it was, and undo brings back what was there. If there are changes on both sides nothing happens to either: the status row says so, `:w` refuses, `:w!` overwrites the file, and `:e!` reads it. A file that is gone leaves its text, which counts as unsaved.
- **8.15 Lists:** `Space` and `f`, `b`, `s`, or `/` pick from the files of the folder, the open files, the symbols of this one, and the lines of all files, with a look at the place. Up to 16,384 files and 4096 lines, in files of up to 1 MiB. They work a few milliseconds at a time, so that keys do not wait. The files need a folder that the editor was given (8.2), as with `edit 1:/src`; a file that is opened from `files` comes alone.

## 9 Terminal: `terminal`

- **9.1 Modes:** Each terminal window is a separate process; one headless instance serves COM1 serial for screenless operation.
- **9.2 Commands and apps:** `help [name]` reads the static registry (22). Typing an app name launches it with its arguments; `run [options] <prog> [args...]` starts arbitrary binaries with explicit grants ([program.md](program.md) 1.3).
- **9.3 Lines and scripts:** Up to 4 programs joined by `|`, with `<`, `>`, `>>`, and `2>&1`, in a small language with variables, conditions, loops, and procedures (70). File-taking tools like `diff` must come first. A line that needs more behind it, such as one with an open `{`, goes on at a prompt of `...`; Ctrl+C forgets it.
- **9.4 Paths and globs:** Supports relative paths, `/abs`, and `<vol>:/abs` (`1:/notes`), with `*` and `?` wildcard matching in the final component.
- **9.5 Atomic `cp` and `>`:** Writes to a new file and swaps on completion, so `sort a > a` is safe. `mv` refuses to overwrite and moves cross-directory files by copy+remove (files only).
- **9.6 `rm`:** Deletes files and empty directories only (no recursive delete).
- **9.7 Mouse selection and paste:** Releasing a drag copies selection to clipboard; two clicks take a word and three a line, Shift goes on from what is selected, and a pointer held above or below the window scrolls; pasted text strips line breaks so pasting cannot auto-execute commands.
- **9.8 Prompt:** Shows `<vol>:/<cwd>> `, truncating leading segments with `../` if wider than half the window.
- **9.9 Tab completion:** Completes commands, options that are not there yet, and paths from the registry (22) with what each is about, also `$name` and procedures, and looks within names if none begins that way, restricting post-`|` completions to stream tools. Quotes paths containing spaces or signs of 70.2; skips names untypable on a US keyboard.
- **9.10 Line editing:** Readline-style editing, 256-line in-memory history, which begins with the newest lines of 9.19 in a window, `Ctrl+R` reverse search (at COM1; `Ctrl+G` cancels. In a window: 9.20), `Ctrl+L` clear, and `Ctrl+D` on an empty line closes a window (or forgets a `...` block; ignored at COM1). Input from COM1 is ASCII with the ECMA-48 sequences (5.4) of the keys above; other characters and sequences do nothing.
- **9.11 Scrollback:** At least 2000 lines (`Shift+PgUp`/`PgDn` or mouse wheel); stays anchored while scrolling back and snaps to bottom on typing.
- **9.12 Visual coloring:** Directory names and `grep` matches are colored client-side during redraw (re-running `grep`'s pattern on visible lines) so piped output, files, and COM1 stay pure plain text.
- **9.13 Headless pipeline execution:** A program with `Launch` can run `terminal` between two pipes to execute a single command line (`=` words, `|`, `>`, `<`) with explicitly granted files/folders, returning stdout as stream 1 and stderr as stream 2 (`Prompt` tools and GUI apps are refused).
- **9.14 Lending the screen:** A tool that `talks` (22.12), such as `ssh`, can have the whole screen and every key, Ctrl+C included, if it stands alone at a prompt in a window. It says so with `raw` in its output pipe, and the terminal then takes what comes as sequences of ECMA-48 (60) and sends keys as xterm does. The title shows the tool, as it could draw a prompt like ours. Rows that leave the screen, and what is on it at the end, go behind the terminal's own lines as plain text, so scrolling and selecting work as ever.
- **9.15 Pasting into it:** Ends of lines are only sent if the program asks for marks around pasted text; otherwise they become spaces, so nothing runs by itself. Control characters never are.
- **9.16 Colors of tools:** Output of a tool registered with `colors` (22.13) is read for ECMA-48 colors of letters, if the tool stands alone at a prompt in a window. They stay with the lines, and what is selected is still plain text. Any other tool's escapes show as dots, as before, so a file cannot color itself. *(Trade-off: 248 colors at once, after which the oldest changes in old lines too. No grounds, no bold.)*
- **9.17 Finding what was printed:** `Ctrl+Shift+F` looks through all lines that are still kept, in either case. While typing it shows the newest place; after `Enter`, `n` goes to older ones and `N` to newer ones, `/` changes the text, and `Escape` ends it.
- **9.18 Links:** An address (`https://...`) or a full path (`1:/...`) is underlined under the pointer, and a click opens it: addresses in `browse`, folders in `files`, and files in their app (23.2). A path ends at a space or a colon, so the ones of `grep` work too. While a line runs clicks do nothing.
- **9.19 History:** `history.shell` at the top of the first writable volume has the last 2000 lines that were typed in windows, each once. A line is written before it runs, under the lock of `Create`, so windows lose nothing to each other; if another one writes at that moment, it waits for the next. A line that begins with a space is not kept, nor one with an argument that the registry calls `passphrase` (Security 3.29). Terminals at COM1 and without a window neither read nor write it.
- **9.20 Looking through it:** `Ctrl+R` in a window lists the lines that have what is typed, in this order but with gaps. Enter runs one, `Tab` or a click puts it at the prompt, Delete takes it out of the file, and Escape leaves.
- **9.21 Selecting by keys:** `Ctrl+Shift+M`, or `v` while finding, gives a cursor in all that was printed. It moves as in Vim (`h j k l`, `w b`, `0 $`, `g G`), `[`/`]` go from prompt to prompt, `v` and `V` select characters and lines, `y` copies, and Escape leaves.

## 10 TLS 1.3: `userspace/programs/net/tls.odin`

- **10.1 Suites:** TLS 1.3 client only. Key exchange: X25519MLKEM768 (25.2) with fallback to X25519. Ciphers: AES-256-GCM-SHA384, AES-128-GCM-SHA256, ChaCha20-Poly1305-SHA256. Requires CPU AES-NI, PCLMULQDQ, SSSE3, and RDRAND (verified at boot).
- **10.2 Strict verification:** Never transmits application data or ignores bad certificates.
- **10.3 Root store:** `roots.bin`, generated from a Mozilla PEM bundle via `odin run meta -- roots <pem>`. Certificate validity uses the SNTP-synced clock (4.9).
- **10.4 Truncation:** Unexpected TCP close before `close_notify` fails unless the HTTP payload already reached its known end.
- **10.5 Left out:** TLS <= 1.2, 0-RTT early data, and client certificates.
- **10.6 HelloRetryRequest:** Sends only the large X25519MLKEM768 key share initially; servers wanting plain X25519 trigger one HelloRetryRequest round-trip (up to 4 KiB cookie). Both ClientHellos feed the transcript hash to prevent downgrade.
- **10.7 Inspection:** Running `net` in the terminal prints the key exchange and cipher suite of the last TLS connection.
- **10.8 Resumption:** Tickets of a server ([RFC 8446, 4.6.1](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.6.1)) let the next connection to exactly the same host and port begin without certificates, always with a new key exchange. Up to 32 are in memory and never on the disk, each for one use and at most an hour, and are wiped when they go. A server that does not take one gets a full handshake. *(Trade-off: a server can tell by its ticket that somebody comes back, as it can by a cookie.)*

## 11 Hashes: `userspace/lib/crypto/hash`

- **11.1 Primitives:** Streaming SHA-256 and SHA-384; intermediate state structs are plain values and can be copied safely.
- **11.2 Constructions:** HMAC and HKDF over either hash; outputs return a 48-byte array where the first `digest_bytes(kind)` bytes are active.
- **11.3 SHA-1:** Only for the keys of Wi-Fi (74), which WPA2 makes with HMAC, PBKDF2, and a PRF over it. That collisions are known does not weaken those. Nothing else may use it.

```
Sha256 :: struct {...}
sha256_begin :: proc(h: ^Sha256)
sha256_add   :: proc(h: ^Sha256, data: []u8)
sha256_end   :: proc(h: ^Sha256) -> [32]u8
Sha384, sha384_begin, sha384_add, sha384_end -> [48]u8
Kind :: enum u8 {Sha256, Sha384}
digest_bytes :: proc(kind: Kind) -> int
digest_of    :: proc(kind: Kind, parts: ..[]u8) -> [48]u8
hmac         :: proc(kind: Kind, key, data: []u8) -> [48]u8
hkdf_extract :: proc(kind: Kind, salt, secret: []u8) -> [48]u8
hkdf_expand  :: proc(kind: Kind, key, info, out: []u8) -> bool
sha1_begin, sha1_add, sha1_end -> [20]u8, hmac_sha1
pbkdf2_sha1  :: proc(password, salt: []u8, iterations: int, out: []u8)
prf_sha1     :: proc(key: []u8, label: string, data, out: []u8)
```

## 12 AEAD Ciphers: `userspace/lib/crypto/cipher`

- **12.1 Algorithms:** In-place AES-128-GCM, AES-256-GCM, and ChaCha20-Poly1305 with 16-byte authentication tags.
- **12.2 Side-channel discipline:** AES and GHASH use AES-NI / PCLMULQDQ instructions; no secret-dependent table lookups or branches here or in 13.1.
- **12.3 Atomic verification:** `open` compares tags in constant time and leaves the data as it was, still encrypted, on failure.
- **12.4 For Wi-Fi:** `ccm_seal` and `ccm_open` are AES-128-CCM with a tag of 8 bytes and lengths of 2, and `key_unwrap` is the AES key wrap. `ccm_open` has to decrypt before it can tell, so after a failure the data is worth nothing.
- **12.5 CBC:** `cbc_begin` and `cbc_open` decrypt AES-128 and AES-256 in CBC mode, for encrypted PDF files. CBC has no authentication, so nothing on the network uses it.
- **12.6 Random numbers: `userspace/lib/crypto/random`:** `fill` returns bytes of ChaCha20 under a key that every use replaces ([fast key erasure](https://blog.cr.yp.to/20170723-random.html)). The first call seeds the key with SHA-256 over 512 bits from `RDRAND` and the time stamp counter. `RDRAND` is tried 10 times; if it keeps failing, `fill` returns false, and the caller must stop rather than go on with weak keys. The kernel does not boot without `RDRAND`. `ssh`, `wasm`, `net`, `bridge` and `settings` use it.

```
Kind :: enum u8 {Aes_128_Gcm, Chacha20_Poly1305, Aes_256_Gcm}
Key  :: struct {...}
secret_bytes :: proc(kind: Kind) -> int
key_set :: proc(k: ^Key, kind: Kind, secret: []u8) -> bool
seal    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8) -> (tag: [16]u8)
open    :: proc(k: ^Key, nonce: [12]u8, extra, data: []u8, tag: [16]u8) -> bool
ccm_seal   :: proc(k: ^Key, nonce: [13]u8, extra, data: []u8) -> (tag: [8]u8)
ccm_open   :: proc(k: ^Key, nonce: [13]u8, extra, data: []u8, tag: [8]u8) -> bool
key_unwrap :: proc(k: ^Key, data: []u8) -> (key: []u8, ok: bool)
cbc_begin  :: proc(c: ^Cbc, secret_key, first: []u8)
cbc_open   :: proc(c: ^Cbc, from, into: []u8)
random.fill :: proc(into: []u8) -> bool
```

## 13 Public Key Crypto: `userspace/lib/crypto/curve`

- **13.1 Key agreement:** Constant-time X25519; rejects all-zero shared secrets.
- **13.2 Signature verification:** ECDSA (P-256, P-384) and RSA (PKCS #1 v1.5 and PSS, 2048–4096 bits, PSS salt length equal to digest length, odd public exponents from 3 to 2^32 - 1). Verification operates solely on public inputs.

```
x25519        :: proc(scalar, point: [32]u8) -> (shared: [32]u8, ok: bool)
x25519_public :: proc(scalar: [32]u8) -> [32]u8
Curve :: enum u8 {P256, P384}
ecdsa_verify  :: proc(curve: Curve, public, digest, r, s: []u8) -> bool // uncompressed 0x04-prefixed point
rsa_verify    :: proc(modulus, exponent: []u8, digest: hash.Kind, value, signature: []u8, pss: bool) -> bool
ed25519_public :: proc(secret: [32]u8) -> [32]u8
ed25519_sign   :: proc(secret: [32]u8, message: ..[]u8) -> [64]u8
ed25519_verify :: proc(public: [32]u8, signature: [64]u8, message: ..[]u8) -> bool
```

- **13.4 Ed25519:** RFC 8032, 5.1, for the keys of `ssh`. Signing does the same steps whatever the secret is. Points and numbers that are written in more than one way are refused, so a signature has one form. So are keys of small order, for which signatures can be made that fit any message.

## 14 X.509 Certificates: `userspace/lib/crypto/certificate`

- **14.1 DER parser:** Single bounds-checked reader rejecting non-minimal lengths.
- **14.2 Chain validation:** Verifies signatures up to a trusted root, validity window against `now`, CA basic constraints, path-length limits, and leaf hostname matching.
- **14.3 Strict extensions:** Unknown critical extensions and name constraints fail validation. CRL/OCSP revocation is not checked.
- **14.4 Hostname only:** Matches DNS names only (no IP SANs); not-yet-valid certificates return `.Expired`.
- **14.5 Zero-copy keys:** Returned `Public_Key` slices alias the input leaf certificate buffer.

```
Public_Key :: struct {kind: enum {Rsa, P256, P384}, modulus, exponent, point: []u8}
Root  :: struct {subject, key: []u8} // DER Subject and SubjectPublicKeyInfo
Error :: enum u8 {None, Malformed, Expired, Wrong_Name, Untrusted, Bad_Signature, Unsupported}
chain_check :: proc(chain: [][]u8, server: string, now: i64, roots: []Root) -> (key: Public_Key, error: Error)
signature_verify :: proc(key: Public_Key, scheme: Scheme, data, signature: []u8) -> bool
```

## 15 Fonts: `userspace/lib/font`

- **15.1 Rasterizer:** TrueType outline coverage (0–255) from OpenType files; no GSUB/GPOS shaping or color glyphs.
- **15.2 Determinism:** Integer and fixed-point arithmetic only.
- **15.3 Auto-hinting:** Aligns baseline, x-height, cap-height, descenders, and horizontal stems to pixel rows measured from Latin glyphs, without executing TrueType bytecode instructions. Advance widths remain unhinted.
- **15.4 Blending:** Blends glyph coverage in linear light (18.3) to preserve stroke weight.
- **15.5 Safety:** Composite glyphs cap recursion depth and component count.
- **15.6 Monospace grid:** `Renderer` caches recent glyphs for fixed-width terminals/editors (allowing half-cell overhang) in 512 KiB: 512 glyphs at usual sizes, at least 128 at the largest. `Grid` diffs cells per frame, in memory that the caller hands to `grid_open`; `lib:app` allocates it at the first `begin`, so programs that draw with `lib:ui` do without. Bundled font: JetBrains Mono (SIL Open Font License).
- **15.7 Proportional fonts:** Liberation Sans and Serif 2.1.5 (SIL Open Font License) are as wide, letter by letter, as Helvetica and Times, for documents that count on those (2.8). Regular and bold are here, italic is not. `glyph_draw` without `hints` leaves an outline as it is, for text at fractions of a pixel or as on paper.
- **15.8 Outlines as paths:** `face_open` takes TrueType, OpenType with CFF, and bare CFF as documents embed it, and `face_path` adds a glyph to a path of `lib:draw` (18.5) in font units, for text at any size, angle, and color. It is in floating point and not hinted; the desktop keeps 15.1. A font without a character map opens too, as a document may have its own; `cmap_open` finds a certain one. A part of a composite glyph that is placed by matching points is refused, and names of TrueType glyphs (`post`) are not read. `type1_open` is for the older Type 1 fonts, which many documents made with LaTeX have: it decrypts the file where it lies and wants memory for a list of its glyphs. *(Trade-off: they are PostScript programs, and nothing here runs PostScript. It looks for the few words that the Adobe Type 1 Font Format asks each font to write in the same way.)*
- **15.9 CFF:** Adobe Technical Notes #5176 and #5177: all operators of Type 2 charstrings, accented letters of two glyphs, and CID fonts with several dictionaries. Hints are skipped. Names, codes, and CIDs are searched for from the start each time, as that takes no memory: keep a table when there are many. The nesting, the stack, and the steps of one glyph have limits.
- **15.10 WOFF2:** `woff2_unpack` makes the TrueType file again that a [WOFF2](https://www.w3.org/TR/WOFF2/) file was made of, with its transformed `glyf`, `loca` and `hmtx` tables, in memory of the caller. Collections are refused.

```
Font :: struct {...} // slices into the font file
open       :: proc(file: []u8) -> (f: Font, ok: bool)
Metrics    :: struct {ascent, descent, line_gap: i32} // 1/64 px
metrics    :: proc(f: ^Font, size: i32) -> Metrics
glyph_find :: proc(f: ^Font, character: rune) -> u16 // 0 if missing
advance    :: proc(f: ^Font, glyph: u16, size: i32) -> i32 // 1/64 px
Bitmap     :: struct {pixels: []u8, width, height: int, left, top: int}
hints_make :: proc(f: ^Font, size: i32, scratch: ^Scratch) -> Hints
glyph_draw :: proc(f: ^Font, glyph: u16, size: i32, hints: ^Hints, scratch: ^Scratch, into: []u8) -> (p: Bitmap, ok: bool)
Face        :: struct {kind: Face_Kind, glyphs: u32, ...} // slices into the font file
face_open   :: proc(file: []u8) -> (f: Face, error: Outline_Error)
face_matrix :: proc(f: ^Face, glyph: u32) -> draw.Mat2D // font units to a size of 1
face_path   :: proc(f: ^Face, glyph: u32, path: ^draw.Path) -> (width: f64, error: Outline_Error)
```

## 16 Regular Expressions: `userspace/lib/pattern`

- **16.1 Syntax:** POSIX.1-2024 Extended Regular Expressions plus `\w`, `\d`, `\s`, `\b`, `\<` and `\>` (start and end of a word). Leftmost-longest match semantics. `\` escapes inside brackets too, unlike POSIX. Groups follow the first alternative that gives the longest match, not the POSIX rule for submatches.
- **16.2 Linear-time NFA:** Thompson-style lockstep simulation guarantees $O(\text{text} \times \text{pattern})$ worst-case time, avoiding catastrophic backtracking. The bound is for one search: finding all matches of a line can take the square of its length.
- **16.3 UTF-8:** Decodes UTF-8 code points; ASCII-only case folding; all non-ASCII bytes count as word characters for `\b`/`\w`.
- **16.4 Limits:** Up to 1024 compiled instructions after expanding bounded repeats, 512 character ranges in all sets together, 255 repeats in `{ }`, groups `\1` to `\9` (more are matched but not kept), and 32 groups or choices within each other; backreferences are omitted because they break linear-time guarantees. Shortest matches (`*?`), collating symbols (`[.a.]`) and equivalence classes (`[=a=]`) are refused.

## 17 Images: `userspace/lib/image`, `wallpaper`, and `screenshot`

- **17.1 PNG decoder:** Supports all standard PNG color types, bit depths, Adam7 interlacing, transparency, and per-chunk CRC checks. A palette index outside the palette is black (PNG 3rd edition, 13.1). Assumes sRGB (ignores gamma/ICC chunks).
- **17.2 PNG encoder:** Writes 8-bit RGB, or RGBA if there is transparency to keep, unfiltered, using a single fixed-Huffman DEFLATE block (RFC 1951, 3.2.6) with a simple 3-byte hash match, which is fast and compact on desktop UI screenshots.
- **17.3 `wallpaper`:** Scales to cover (center-crop), box-averaging on downscale and bilinear-filtering on upscale with dithering to avoid banding. An SVG is drawn at just the size of the screen instead (69). Then it exits leaving only the shared pixel buffer.
- **17.4 Default wallpaper:** `init` remembers the active wallpaper path and re-runs `wallpaper` on display resize or `wm` restart. Defaults to `/WALLPAPERS/VALKNUT.SVG`, the emblem of `splash` (68) as a drawing, also when the chosen one cannot be shown. One chosen in the settings is there again after a restart (39.5); one from `Super+W` is not. `DEFAULT.PNG`, the waves that `meta` draws, was the default before, and keeps its name for whoever has chosen it.
- **17.5 `screenshot`:** `Super+S` triggers a cursor-free composited capture saved as UTC-timestamped PNG in `/screenshots` on the first writable volume (or written to stdout pipe when invoked via `bridge`, 24.6). It writes the part it wants into the shared `Picture`, and `wm` cuts that to the screen and draws only it, so the program never has the rest.
- **17.6 JPEG decoder:** Baseline and progressive DCT (ITU-T T.81, `SOF0` and `SOF2`, 8 bit, in one scan or up to 100) in gray or YCbCr with any whole power-of-two chroma subsampling (4:4:4, 4:2:2, 4:2:0, 4:4:0, 4:1:1), and restart intervals. `APPn` and `COM` are skipped. A file without Huffman tables, as MJPEG frames may be, means the typical ones (T.81, K.3.3). Integer IDCT, full-range JFIF colors, and each chroma sample is repeated over the pixels it stands for, not interpolated. Each scan of a file with several has its own place in the file, and all of them advance together, a row of blocks at a time, so nobody has to hold the coefficients of the whole picture. *(Trade-off: `Jpeg_Decoder` has room for the widest such row, 808 KiB, whose pages a file with one scan never touches. A 4:4:0 picture with several scans that is wider than 12288 pixels does not fit and is refused.)* A damaged scan ends by itself, and the picture is only less sharp.
- **17.7 Loading:** `load` tells PNG, JPEG, GIF, WebP and ICO apart by the first bytes and not by the name, and `load_bytes` does the same for a file that is in memory. It returns the first thing found wrong as a typed error, and the rows before the damage if there are any: `view` shows both, `wallpaper` refuses such a file. Limits: 32 MiB file, 24M pixels, 16384 px per side. Transparency is blended over a ground color or, for whoever saves the picture again, kept apart in a byte per pixel. The largest files have no room for that, and `blended` says so.
- **17.8 Frames of a video:** `jpeg_decode_bgra` writes `0x00RRGGBB` right into pixels of the caller, without any memory but its `Jpeg_Decoder` (17.6). `jpeg_open` and `jpeg_band` give a few rows at a time, for a picture that is larger than the place it is shown in.
- **17.9 `view`:** Shows one picture, or goes through all in a folder with `n`/`p`, in the order of `files` and around the ends. From the launcher that folder is `/pictures/`, where `paint` saves. Only one picture is in memory at a time. The status line has the place, the color, and a swatch of the pixel below the pointer; `c` copies the color as `#RRGGBB`. The color is that in the file, also where a smaller picture on the screen shows the mean of several pixels, but with the light that is set below. `x` cuts to what the mouse drags over (Enter does it, Esc does not), `r`/`R` turn by a quarter right and left, `H`/`V` mirror (capitals, as `h` pans), and `s` saves a copy beside the picture as `<name>_edit`, `_edit2` and so on, a JPEG as a JPEG and all others as PNG, never over a file that is there. Leaving with a change that was not saved does not ask, as the original is safe. `Ctrl+C` copies the picture as it is shown, and `Ctrl+V` shows the one on the clipboard (5.22). `Space` goes on by itself every 2 to 60 seconds, which `<` and `>` choose. `i` shows the size, kind and date with a histogram of red, green and blue. `[`/`]` change the brightness and `{`/`}` the contrast, `I` makes a negative, `\` shows the picture without them, and Backspace takes them back; the file stays as it is, and a copy that is saved has them. `u` undoes up to 64 steps, and `U` does them again.
- **17.10 Left out:** Extended, lossless and arithmetic JPEG, RGB and CMYK JPEG, a height that only follows the scan (`DNL`), going on after damage at the next restart marker, and the orientation in EXIF.
- **17.11 JPEG encoder:** Baseline JFIF in YCbCr, at a quality from 1 to 100 that scales the typical tables (T.81, K.1; 50 is those themselves). `Half` (4:2:0) is the default; `Full` (4:4:4) keeps thin colored lines, for files 15 to 25 % larger. The Huffman tables are always the typical ones: one pass and no picture in memory, for files somewhat larger than need be. Its `Jpeg_Encoder` has 1 MiB, for 16 rows of the widest picture.
- **17.12 Three ways in:** `jpeg_begin`, `jpeg_row` and `jpeg_end` take the same rows as `png_begin` and its two. `jpeg_encode` takes a `Picture`. `jpeg_encode_bgra` takes a frame of `0x00RRGGBB` where it is, copies none of it, and writes into memory of the caller; `ok` is false if it did not fit.
- **17.13 `Shape`:** Cutting, turning by quarters, and mirroring only change where in the pixels a picture begins and the steps to the next pixel and row. So they need no second picture in memory, which the largest would not have room for, and undoing them loses nothing.
- **17.14 GIF decoder:** GIF87a and GIF89a, with transparency and interlacing. `gif_decode` gives the first frame, at its place in the whole picture. `gif_open` and `gif_next` go through all of them, each drawn over what is left of those before it, and tell its delay and which part has changed. All programs here use the first way so far, so a GIF does not move, and is saved as PNG.
- **17.15 WebP decoder:** Both kinds of still picture, lossless ([RFC 9649](https://www.rfc-editor.org/rfc/rfc9649.html)) and lossy ([RFC 6386](https://www.rfc-editor.org/rfc/rfc6386.html)), and transparency for either. All samples are exactly those of the reference decoder. Of an animation the first frame is shown. *(Trade-off: while it is read, a lossy one wants 1.5 bytes more for each pixel, and a lossless one some 6, so one that has no room is refused before it begins.)*
- **17.16 Icons:** An `.ico` has one picture in several sizes, each a PNG or a bitmap with 1, 4, 8, 24 or 32 bits. `browse` takes the one for a tab, and all others the largest.

```
load             :: proc(files: ^ipc.Files, ground: u32, check: Check, user_ptr: rawptr) -> (picture: Picture, error: Load_Error)
png_header       :: proc(data: []u8) -> (picture: Picture, error: Error)
png_decode       :: proc(d: ^Decoder, picture: ^Picture, data: []u8, ground: u32, check: Check, user_ptr: rawptr) -> Error
gif_header       :: proc(data: []u8) -> (picture: Picture, error: Error)
gif_decode       :: proc(d: ^Gif_Decoder, picture: ^Picture, data: []u8, ground: u32, check: Check, user_ptr: rawptr) -> Error
gif_open         :: proc(d: ^Gif_Decoder, data: []u8) -> (picture: Picture, error: Error)
gif_next         :: proc(d: ^Gif_Decoder, picture: ^Picture, ground: u32, saved: []u8, check: Check, user_ptr: rawptr) -> (step: Gif_Step, ok: bool)
jpeg_header      :: proc(data: []u8) -> (picture: Picture, error: Error)
jpeg_decode      :: proc(d: ^Jpeg_Decoder, picture: ^Picture, data: []u8, check: Check, user_ptr: rawptr) -> Error
jpeg_decode_bgra :: proc(dec: ^Jpeg_Decoder, data: []u8, dst: []u32, pitch: int) -> (w, h: int, err: Error)
jpeg_begin       :: proc(e: ^Jpeg_Encoder, width, height, quality: int, write: inflate.Write, user_ptr: rawptr, sampling: Jpeg_Sampling)
jpeg_row         :: proc(e: ^Jpeg_Encoder, row: []u32)
jpeg_end         :: proc(e: ^Jpeg_Encoder) -> bool
jpeg_encode      :: proc(e: ^Jpeg_Encoder, picture: ^Picture, quality: int, write: inflate.Write, user_ptr: rawptr, sampling: Jpeg_Sampling) -> bool
jpeg_encode_bgra :: proc(e: ^Jpeg_Encoder, pixels: []u32, pitch, width, height, quality: int, into: []u8, sampling: Jpeg_Sampling) -> (size: int, ok: bool)
```

## 18 2D Drawing: `userspace/lib/draw`

- **18.1 `Surface`:** `0x00RRGGBB` 32-bit pixel buffer plus clip rectangle. Setting `pitch == 0` represents a single reusable scanline so `wm` composes row-by-row with the same primitives.
- **18.2 Primitives:** `fill`, `stroke`, `hline`, `rounded_rect`, `line`, filled `circle`, filled `triangle`, `blit`, nearest-neighbor `stretch`, and color-keyed/mirrored `sprite`. Of these only rounded corners are antialiased, so that they can draw into pictures where one color is a hole. `line_smooth`, `circle_smooth`, `shadow`, and `icon` have soft edges, and anything else is a path (18.5).
- **18.3 Linear-light blending:** Alpha blends convert through linear light rather than sRGB. How much of each pixel a round corner covers is the exact area under the circle, kept in tables for each radius up to 16. Tables of less than 6 KiB together take colors to light and back, so mixing is a few lookups.
- **18.4 Layout slicing:** `split_top`, `split_bottom`, `split_left`, and `split_right` carve clamped sub-rects from a `Rect`.
- **18.5 Paths:** `Path` holds lines and quadratic and cubic curves in arrays of the caller, and `Mat2D` maps it to pixels when it is drawn. Curves become lines that stray at most 0.05 pixels. Coverage is the exact area for the nonzero and the even-odd rule, also where shapes overlap: edges that share a place in a row of pixels are put in order, and the row is cut where they cross. Only where more than 64 of them meet are 16 lines of the row sampled. All work memory is one `Raster`: 84 bytes for each edge. A path with more edges is not filled at all (`Too_Complex`), and one that takes too much work is given up, so no document can hold a program up. Points that are no numbers are left out.
- **18.6 Paint and clip:** `path_fill` paints a color or what a `shade` callback gives for each pixel (pictures, gradients), mixed in linear light like the desktop or by sRGB numbers as documents expect. `path_cover` gives the coverage alone, and `mask_paint` paints through one that was kept, such as a glyph. A `Clip` is a value: copying it saves the state. A rectangle along the axes only narrows it, to whole pixels; any other path takes a byte for each pixel of its bounds from memory of the caller.
- **18.7 Strokes:** `path_stroke` draws width, caps, corners, and dashes as ISO 32000-1, 8.4.3 has them, in the coordinates of the path, so that a map can stretch the line too. It is a union of small polygons, not one outline: simple, and right where a line crosses itself. One with more edges than there is room for is drawn in parts, whose seams show in paint that lets the ground through.

## 19 Immediate-Mode Widgets: `userspace/lib/ui`

- **19.1 Immediate mode:** Redraws widgets from scratch each frame; each widget call renders and returns interaction state, with no retained widget tree or callbacks to synchronize.
- **19.2 Caller-owned state:** The app owns `ui.Context` and persistent widget state (`ui.List`, `ui.Field`); zero allocation.
- **19.3 Click handling:** Buttons fire on release inside the pressed rect; list items respond immediately on press. Apps draw on every button event so rapid clicks are never merged. A press counts for what the window showed when it was made: a list takes the entry that was there, and a button or dialog that came later does not answer.
- **19.4 Hover caching:** `Context` tracks up to 64 hover-sensitive hit rects so pointer motion only triggers redraws when entering/leaving a hot region.
- **19.5 Dirty-row diffing:** `lib:app` diffs the rendered pixel buffer against the previous frame and flushes only changed rows.
- **19.6 Text apps:** `terminal` and `edit` bypass `lib:ui` and draw via `lib:font`'s dirty-cell grid directly.
- **19.7 Modal dialogs:** Block clicks/scroll behind them and accept only `y`, `n`, Escape, or button clicks. Enter is ignored to prevent accidental type-ahead confirmation, and so is a press from before the dialog was shown.
- **19.8 Sliders:** Interactive click/drag bars returning `(value, .None | .Held | .Done)`.
- **19.9 Left out (current gaps):** Keyboard Tab-focus traversal between controls, multiple font sizes, and dropdown menus.
- **19.10 More parts:** `icon_button`, `toggle_switch`, `focus_ring`, `tooltip`, and `smooth_scroll` are there for programs that want them.
- **19.11 Out of sight:** `wm` takes new rows only from windows that are on show. So when rows stay for half a second, `lib:app` leaves out further pictures and looks every 50 ms whether they are gone. *(Trade-off: some wakeups, but no change to the protocol. A program that waits by other means draws as before.)*
- **19.12 Typing:** `ui.Field` has the keys of readline that the terminal has (9.10), in every app: `Ctrl+A`/`E` or Home/End to the start and the end, `Ctrl+B`/`F` or the arrows by a character, `Alt+B`/`F` or Control and an arrow by a word, `Ctrl+H` and `Ctrl+D` delete a character before and behind the cursor, `Ctrl+W` or `Alt+Backspace` the word before it, `Alt+D` the one behind it, `Ctrl+U` all before it, and `Ctrl+K` all behind it. A word ends at a space. What an app takes for itself goes first: in the launcher `Ctrl+K` moves up while there is nothing behind the cursor to delete. *(Trade-off: what was deleted is not kept for a `Ctrl+Y`.)*
- **19.13 A new size:** Nothing but a wake-up tells a program that its window has another size, and it can come together with an event that changes nothing, such as the release of a key. So `app.wait` compares the size with that of the picture, and returns at once if they differ, but only once until the next event. A program that waits by other means asks `app.is_picture_due`.

## 20 Post-Quantum Signatures: `userspace/lib/crypto/lms`

- **20.1 Algorithm:** Leighton-Micali Signatures (RFC 8554) covering all parameter sets in NIST SP 800-208, 4.1, built purely on SHA-256.
- **20.2 Verify-only in OS:** LMS is stateful (reusing a leaf breaks security), so only verification ships in Ragnarök; signing lives in `meta/` with persistent leaf-index tracking.

```
verify          :: proc(key: ^Public_Key, message, signature: []u8) -> bool
signature_bytes :: proc(key: ^Public_Key) -> (bytes: int, ok: bool)
```

## 21 Signed System Manifest: `userspace/lib/manifest`

- **21.1 Format:** `/PROGRAMS/MANIFEST` contains an LMS signature followed by 96-byte `(sha256, path)` records covering `/PROGRAMS/`, `/WALLPAPERS/`, `/MUSIC/`, and `/VIDEOS/`. `init` embeds the matching public key.
- **21.2 Boot volume selection:** `init` scans FAT32 volumes until it finds one with a manifest matching its embedded key, logging rejected volumes on COM1 and waiting for a disk if none matches.
- **21.3 Verification:** `init` hashes its own RAM copy of each loaded system binary against the manifest so a hostile disk cannot swap data between check and load. Music and pictures are listed too, but `play` and `wallpaper` read them unchecked.
- **21.4 Wallpaper caveat:** `wallpaper` reads its image independently; a disk swapping bytes between check and read can only affect the isolated `wallpaper` process (Security 3.10).
- **21.5 Third-party volumes:** Programs on other volumes are unsigned and run under normal explicit capability grants (Security 3).
- **21.6 Build keys:** Local builds (`build`, `run`, `debug`, `log`) sign with `build/build.key` (`LMS_SHA256_M32_H5`, `LMOTS_SHA256_N32_W4`), which has 32 signatures. After those there is a new one by itself. *(Trade-off: a key for each build would never be on the disk, but its public half is in `init` and `update`, and `init` is in the kernel, so all three would be built anew each time. Whoever can read this key can sign for a system that was built here with it, and nothing else: what goes to other machines has the key of 21.7.)*
- **21.7 Persistent keys:** `odin run meta -- keygen` creates `build/lms.key` (`LMS_SHA256_M32_H10`, 1024 signatures). Only `usb`, `deploy` and `--sign` use it, as a day of local builds would use up many of them, advancing and persisting the next leaf index before every signature. Never restore an old copy of `lms.key` from backup.
- **21.8 Samples:** Every files disk has something to open in each app: `1:/samples/`, a note, an event, and four bookmarks. They are in `meta/samples/` with their licenses, and are ordinary files of the user, who can change or delete them. Samples that are new since the last time are put on a disk that is there already by each build and run, into free space only: a file of the same name stays as it is. Which ones a disk has had is written down beside it (`build/files.img.samples`), so one that was deleted does not come back. `--reset-files` makes `build/files.img` anew, and all that was on it is gone. *(Trade-off: a sample that has changed since does not reach a disk with the older one.)*

## 22 Tool & App Registry: `userspace/lib/tool`

- **22.1 Separation:** Tools have no window and emit plain text; apps own a window (Architecture, "Tools vs. Apps").
- **22.2 Single source of truth:** Each tool/app has one constant `Entry` specifying name, summary, options, arguments, and required capabilities, or, for a tool that does several things, `verbs`: an `Entry` for each first word. Each app has a `Category` for the launcher (`System`, `Utilities`, `Media`, `Games`; `Programs` is for those in `/programs` on other volumes).
- **22.3 Tool kinds:** `Stream` (between two pipes, in `tools` or in the `program` that the entry names), `Builtin` (executed by the terminal/runner), and `Prompt` (interactive terminal state such as `cd`, `help`, `run`, `exit`).
- **22.4 Metadata, not authority:** Required capability flags tell runners what to request; they never bypass Security 3.1 or 3.14.
- **22.5 Option syntax:** Short flags (`-a`, `-abc`, `-fval`, `-f val`, but a path is always a word of its own), long flags (`--flag`), and `--` option terminator. For `head` and `tail`, `-5` is short for `-n 5`. Tools with zero defined options treat leading `-` arguments as plain text.
- **22.6 Exhaustiveness:** Terminal dispatch maps the tool enum exhaustively so unregistered tools cannot compile and dead entries are caught at build time.
- **22.7 Plain text output:** Tools never emit ANSI/color codes; presentation belongs to the terminal window (9.12). The exceptions are a tool with `colors`, and only if `tool.screen_size` finds a screen (22.13), and `grep` and `diff` with `--color=always` (7.12).
- **22.8 Fed vs. given arguments:** Registry marks whether a stream tool's file arguments are fed through stdin (`grep`, `sed`) or granted as confined filesystem connections: `given` ones to read only, and those of the types `Output` and `Output_Folder` to write as well. A path behind an option, such as `-o <file>`, is always granted.
- **22.9 File-or-folder apps:** Apps accepting either (like `play`) get an exact single-file or directory connection depending on what the path resolves to.
- **22.10 Tools in programs of their own:** What only one tool needs, such as a decoder, stays out of `tools`. Such a tool has a line in `Id`, an entry with `program`, `nil` in `g_runners`, and its folder in `PROGRAMS`. `tool.open` checks its words against the entry and pairs each path with its connection; what it puts out, how it fails, and how it saves a file is the same code as in `tools`.
- **22.11 A folder to write to:** An entry can name one (`makes`), and whoever starts the app then gives it that folder on the first volume it can write to as a whole, as the last one, and makes it if need be. With `reads` the arguments themselves are given only to read.
- **22.12 Tools that talk:** `talks` marks a tool that reads whatever comes in front of it, and at a prompt may ask for the screen and the keys (`tool.screen_size`, `tool.screen_take`). `makes` names a folder that it gets on the first volume that can be written, made if it is missing, as for apps. An argument of the type `Far_Path` or `Far_Output` is a file that the tool is given, unless it is `user@host:path`, which is only a word. A `Page`, for `browse`, is a file or an address with `://` in it.
- **22.13 What a tool looks at:** `looks` names files and folders at the top of a volume that a tool gets only to read, each from the first volume that has it. `wants` is a right that it gets if whoever runs it has that, and otherwise does without. `colors` lets it put out colors (9.16).

```
open       :: proc(start: ^ipc.Start) -> (id: Id, verb: string, operands: []Word)
option     :: proc(name: string) -> (value: Word, given: bool)
put        :: proc {put_bytes, put_string}
save_begin :: proc(f: ^ipc.Files, path, name: string)
fail       :: proc(parts: ..string) -> !
finish     :: proc(code: u32 = 0) -> !
```

## 23 File Browser: `userspace/programs/files`

- **23.1 Listing:** Displays one folder at a time (folders first, with size and UTC mtime), up to 4096 entries, in an order that the user chooses (23.14).
- **23.2 Navigation:** `j k G`, arrows, Home/End, Page Up/Down, `l`/Enter to open, `h` parent directory, `Ctrl+R` refresh, `q` quit, `P` play audio, `v` read a file in `read`, `e` edit: a `.png` in `paint`, any other file in `edit`. Opens files into (`lib:opener`, the same table as for the launcher) `edit`, `read` (`.pdf`, `.md`, `.txt`, `.epub`), `view` (`.png`, `.jpg`, `.jpeg`, `.gif`, `.webp`, `.ico`, `.svg`), `play` (`.flac`, `.wav`, `.mkv`, `.m3u`, `.m3u8`), `browse` (`.html`, `.htm`, without the network), or `doom` with single-file confinement, and with `x` any file into `inspect` (46) in the same way; `doom` and `view` also get the folder that the file is in, to save games and to go on to the next picture.
- **23.3 Live filter:** `/` filters case-insensitively while typing; Enter locks filter, Escape clears.
- **23.4 Mutations:** `n` new file, `N` new folder, `r` rename, `d` or Delete to the trash (23.9), `D` or Shift+Delete for good, folders with all in them, after a question (19.7). Nothing here ever overwrites an existing entry: what comes to a name that is taken gets a number behind it.
- **23.5 Archives:** Opening a `.zip` lists what is in it, with the packed and the real size (7.10). `x` unpacks it, after a question, into a new folder beside it that has its name, or its name and a number if there is something of that name already. `unzip` does that as a program of its own, which gets the archive and that folder and nothing else, while `files` counts what it has done; Escape stops it. The folder goes away again if nothing came into it. A file that `files` was given alone, as with `files 1:/a.zip`, is the only entry, an archive is opened at the start, and what needs the folder beside it says that there is none.
- **23.6 Left out:** Opening or unpacking single files of an archive, undo, and the date of a file that is copied.
- **23.7 Several at once:** Space, Control with a click, Shift with a click, and `Ctrl+A` mark entries, Escape unmarks them. `Ctrl+C` or `Ctrl+X` remembers them, or the picked one, and `Ctrl+V` copies or moves them to the folder on show, across volumes as well. On one volume moving is one change of the directory (`Move`, 3.4), whatever is in a folder; otherwise it is a copy, and the original goes once that is whole. All of this is done in one go in `files` itself, which looks at the window ten times a second: a bar shows how far it is, and Escape stops it. What was done by then stays.
- **23.8 Packing:** `Z` packs them into a new `.zip` beside them, with their dates, named after the one thing in it or after the folder. Files of up to 4 MiB are stored as they are if packing saves nothing.
- **23.9 Trash:** `.trash` at the top of a volume: `files` has what was deleted, `notes` a text file for each with the path that it had. `T` shows it, `r` puts entries back where they were, making folders that are gone, and `E` empties it after a question. Only whoever was given the whole volume has a trash; in a folder that was given alone `d` asks and deletes for good. It never empties itself. `.trash` is not in the list of its volume, and the search in the launcher passes over it.
- **23.10 Two folders:** `Tab` opens a second folder beside the first, and then goes from one to the other, as a click does. `c` copies what is marked or picked to the other side, and `m` moves it, by the rules of 23.7. `Ctrl+W` closes a side. In a window with less than 24 columns for each, only the side that has the keys is on show.
- **23.11 Pictures:** `g` changes between the list and tiles, for each side on its own (Home goes to the first entry). `.png`, `.jpg`, `.gif`, `.webp`, `.svg`, and `.ico` files show what is in them. Up to 64 small pictures of 128x96 are kept, in memory that is only taken as they come, and then the one that was not seen for the longest time gives way. They are made one at a time between the keys; files of more than 8 MiB, or pictures that take more than 24 MiB, get none.
- **23.12 Path:** `Ctrl+L` types where to go: a whole path such as `1:/notes`, or one from here. For a file it goes to the folder and picks the file. It only reaches the folders that were given.
- **23.13 Changes by others:** A folder on show is read again when something in it changes (3.7), and the picked entry stays picked. It waits while something is marked, typed, or asked.
- **23.14 Order:** `s`, or a click on the head of a column, sorts by name, size, date, or ending, either way around. Folders stay first, and numbers within names count as numbers.
- **23.15 Renaming many:** `R` renames all that is marked by one rule: a text to find (`*` is all before the ending) and what takes its place, something in front, something behind, and a number. Each new name is on show before Enter applies them. Names that are bad, taken, or given twice stop it. They are changed in an order in which each is free by then, and a circle such as `a` to `b` and `b` to `a` goes by a name in between. If one fails, the window says what each file is called now.
- **23.16 Properties:** `i` shows the size, date, and kind of an entry. What is in a folder is counted a slice at a time.
- **23.17 Places:** At the left are the volumes, the folders that are often used, as far as they exist, the trash, and up to 32 folders that `B` has pinned. `b` gives them the keys (Enter opens one, `d` unpins it), and `Ctrl+B` hides them, as does a window of less than 72 columns. Pins, the order, and what is on show are in `files.ini` on the first writable volume.
- **23.18 Preview:** At the right is what is in the picked entry, if the window is wide enough: the first part of a text with colors, bytes of what is no text, a picture, the first page of a PDF, the names in a folder, what is in an archive or an EPUB as a tree, and always its details. It is made 120 ms after the cursor has stopped, and what is no longer wanted is dropped. `p` switches it off or on, and `J`/`K` scroll it. Pictures of up to 8 MiB (48 MiB unpacked) and PDFs of up to 4 MiB are shown, if there is memory for them. *(Trade-off: this decodes files in a program that holds all volumes, see Security 3.12.)*

## 24 Host Bridge & JSON: `userspace/programs/bridge` and `userspace/lib/json`

- **24.1 Purpose:** Lets host scripts, tests, and agents drive a running VM over virtio console (`odin run meta -- run --rpc`, default `127.0.0.1:47110`; Drivers 14). Only started when a virtio console is attached. Because QEMU binds the socket before guest boot finishes, clients poll a harmless method like `windows` until `bridge` answers.
- **24.2 Wire format:** Line-delimited JSON-RPC (`{"id":1,"method":"call","params":{...}}`), handled sequentially, 1 MiB max line. Unknown or duplicate keys return an error. `meta` compacts multi-line params to one line and rejects unescaped control characters (RFC 8259, 7).
- **24.3 Flow control:** Host sends an empty-line ACK every 32 KiB of response to prevent QEMU console drops; unexpected input or a 10-second stall aborts the response.
- **24.4 Self-description:** `describe` returns all methods, parameter schemas, examples, the full `lib:tool` registry, mounted volumes, and version, driven from the same static table that validates requests.
- **24.5 `call`:** Runs a 1–4 stage tool pipeline via headless `terminal` (9.13) with explicit `dir`, `file`, `net`, `audio`, `telemetry`, `record`, `stdin`, `save`, and `timeout_ms` (default 10 s). Returns `ok`, `status` (`done`/`failed`/`timeout`/`refused`), `code`, `stdout` (up to 1 MiB + `truncated`), `stderr`, and `encoding` (`base64` for non-UTF-8).
- **24.6 Desktop control:** `windows` lists open windows from `wm` telemetry; `open` launches an app or binary and waits up to 10 s for a window or exit; `stop` kills a window's task; `screenshot` captures a base64 PNG via `screenshot`, or only the part `rect` `[x, y, width, height]` of it, cut to the screen.
- **24.7 Privilege boundary:** `bridge` delegates all launching to `init` and parses only JSON; it never parses images or files, and of what comes from the network only what somebody with the key sent (24.12).
- **24.8 `lib:json`:** Zero-allocation RFC 8259 validator/cursor. Validates the full input upfront (strict UTF-8, no lone surrogates, max nesting depth 32), reads values in place, leaves duplicate-key policy to callers, and parses only unsigned whole numbers below $2^{53}$ (the subset `bridge` needs).
- **24.9 Left out:** Concurrent requests, unsolicited server events, and delegating `Launch` or `Clipboard`. So `calc`, `glyphs`, and `paint` cannot copy or paste if `open` started them.
- **24.10 Parallel ephemeral VMs:** Build once (`odin run meta` + `odin build meta -out:build/rk.exe`), then run as many isolated headless instances as needed on separate `--rpc=<port>` ports (Drivers 13.4), or with `--rpc=auto`, which finds a free one and prints it. Send `halt` over COM1 to shut down. Rebuilding while VMs run is fine: each has its own copy of the system.
- **24.11 `input` and `log`:** `input` moves the pointer to `mouse_move` `[x, y]`, presses `mouse_button` and `key` with `modifiers` around them, turns the wheel by `scroll` lines, and types `text`, in that order. `hold_ms` keeps the key down for a while, as games want it, and `down` does only one half of a press, for dragging. It answers once `wm` has taken all of it, so a `screenshot` that follows shows what it did, unless the program is slower. Only what a US keyboard has can be typed. `log` has what the kernel has said, and what `hw` tells (72). `deploy` brings another system (73).
- **24.12 Over the network:** If `1:/.ragnarok/puppet.key` is there when the machine starts, or once the user turns it on in `settings` (40.8), `init` starts `bridge` once more, and that one listens at TCP port 47110 on whatever network there is, for hosts on the same link (4.17). Without that file of 32 bytes nothing listens. Both sides have to prove that they have it before anything is read as a request, and all that follows is encrypted, with a new key for each connection (`userspace/programs/bridge/lan.odin` has the steps). The methods are the same, without the flow control of 24.3, as TCP has its own. One connection at a time, which ends after a minute of silence and lets go of what it held down. From this computer: `odin run meta -- rpc --host=<ip> windows`. *(Trade-off: the steps are ours and not TLS, because both sides have one secret and there is nobody to sign certificates. They only use what TLS 1.3 uses too.)*

```
odin run meta
odin build meta -out:build/rk.exe
build/rk.exe run --ephemeral --headless --rpc=47201
build/rk.exe rpc --port=47201 call '{"tools":[["ls","1:/"]],"dir":["1:/"]}'
```

## 25 Post-Quantum KEM: `userspace/lib/crypto/kem`

- **25.1 SHA-3 / SHAKE:** Byte-oriented streaming SHA3-256, SHA3-512, SHAKE128, and SHAKE256 (FIPS 202).
- **25.2 ML-KEM-768:** Key generation, encapsulation, and decapsulation (FIPS 203), taking all randomness explicitly from the caller.
- **25.3 Side-channel discipline:** Constant-time (no secret-dependent branches, indexing, or divisions). Uses a single scratch block wiped before return (non-reentrant). Seeds, messages, and hash states on the stack are not wiped, although FIPS 203, 3.3 asks for it: `net` holds the connection's own traffic secrets for longer than that.
- **25.4 Validation:** `encapsulate` rejects out-of-range public key coefficients ($\ge 3329$); `decapsulate` checks ciphertext length and key integrity, implementing implicit rejection on tampered ciphertexts.

```
Sponge :: struct {...}
sha3_256_begin, sha3_512_begin, shake_128_begin, shake_256_begin :: proc(s: ^Sponge)
sponge_add  :: proc(s: ^Sponge, data: []u8)
sponge_take :: proc(s: ^Sponge, out: []u8)
key_make    :: proc(d, z: [32]u8, public: ^[1184]u8, private: ^[2400]u8)
encapsulate :: proc(public: []u8, m: [32]u8, ciphertext: ^[1088]u8) -> (shared: [32]u8, ok: bool)
decapsulate :: proc(private: ^[2400]u8, ciphertext: []u8) -> (shared: [32]u8, ok: bool)
```

## 26 Diff & Patch: `userspace/lib/diff`

- **26.1 Algorithm:** Line-based linear-space Myers diff (Myers 1986, section 4b), including trailing newlines as part of line identity.
- **26.2 Step budget:** Worst-case runtime is $O(D^2)$, so callers supply a `steps` budget; if exhausted, the remaining open box is emitted as changed (valid diff, just non-minimal).
- **26.3 Unified format:** 3 lines of context; filenames containing spaces get a trailing tab.
- **26.4 Streaming apply:** `unified_apply` streams both input and patch line-by-line (no full-file buffering), skipping preamble lines before `---`, refusing patches missing a final newline, and requiring exact matches. A `Read` that is not `ok` means the end of the text; one that fails has to end the program instead.
- **26.5 Memory:** All buffers come from the caller.

```
Line :: struct {...}
Text :: struct {bytes: []u8, lines: []Line, count: int}
text_split    :: proc(bytes: []u8, lines: []Line) -> (text: Text, ok: bool)
work_count    :: proc(a, b: ^Text) -> int
compare       :: proc(a, b: ^Text, work: []i32, steps: int)
Error         :: enum u8 {None, Not_A_Diff, Malformed, Cut_Off, Several_Files, Mismatch}
error_text    :: proc(error: Error) -> string
unified_write :: proc(a, b: ^Text, name_a, name_b: string, put: proc(bytes: []u8))
unified_apply :: proc(old, patch: proc() -> (line: []u8, whole, ok: bool), put: proc(bytes: []u8)) -> Report
```

## 27 FLAC & Resampling: `userspace/lib/flac`

- **27.1 Coverage:** Full file-level RFC 9639 support: 4–32 bit samples, 1–8 channels, arbitrary sample rates, fixed/variable block sizes, all subframe/residual types, and frame header/footer CRCs. Reads `STREAMINFO`, `SEEKTABLE`, and first Vorbis `TITLE`/`ARTIST`/`ALBUM` tags. Integer arithmetic throughout.
- **27.2 Defensive decoding:** Caller owns all memory and provides a `Read` callback, which is given their `user_ptr`, and room for the largest blocks there can be. Validates sample bit widths, block counts, and zero-run bounds (RFC 9639, 11).
- **27.3 Resynchronization:** Corrupt frames are skipped whole; `next` bounds resync scans and frame reads at 16 MiB so a hostile file cannot hang playback.
- **27.4 Seeking:** Validates seektable points by verifying the frame sample number at that offset, falling back to binary search over frame headers. `seek` decodes only up to where that search says the sample has to be, and returns `Damaged` if it is not there, so false numbers cannot make it walk a whole file (RFC 9639, 9.1.5, 11).
- **27.5 Resampler:** Windowed-sinc (Blackman-Harris, up to 512 taps) to 48 kHz; 48 kHz input passes through bit-exact. Stopband rejection ~110 dB up to 0.8 Nyquist. A rate that shares little with 48000 (such as 44056) uses the nearest of at most 1024 rows of weights, so there the error is only 62-67 dB below the signal in the upper half of the band; above 384 kHz the sine is cut short.
- **27.6 Downmix:** Mixes up to 8 channels to 24-bit stereo (surround channels at 0.71, LFE omitted, scaled to prevent clipping).
- **27.7 Left out:** Ogg-FLAC, whole-file MD5 check, embedded artwork, cue sheets, mid-stream rate/channel changes (RFC 9639, 9), and seeking in variable-block files from before July 2007, which do not say that they are such (RFC 9639, B.1): they play, but most seeks in them return `Damaged`, and `play` then goes on from the start of the track.
- **27.8 Packets:** For a FLAC track in another kind of file (RFC 9639, 10.2), `open_header` reads the metadata from memory, and `decode_packet` decodes one frame, again from memory. A packet is checked like a frame of a file. If it is damaged, only that packet is lost. The file around it does the seeking.

```
Read  :: #type proc(user_ptr: rawptr, offset: u64, into: []u8) -> int
Error :: enum u8 {None, Not_Flac, Cut_Off, Damaged}
open  :: proc(d: ^Decoder, read: Read, user_ptr: rawptr, size: u64, samples: ^[SAMPLES_MOST]i64) -> Error
error_text :: proc(error: Error) -> string
next :: proc(d: ^Decoder) -> (count: int, status: Status)
seek :: proc(d: ^Decoder, sample: u64) -> (at, count: int, status: Status)
open_header   :: proc(d: ^Decoder, header: []u8, samples: ^[SAMPLES_MOST]i64) -> Error
decode_packet :: proc(d: ^Decoder, packet: []u8) -> (count: int, ok: bool)
channel_samples :: proc(d: ^Decoder, channel: int) -> []i64
stereo          :: proc(samples: []i64, stride, at, channels, depth: int, to: [][2]i32)
resample_begin  :: proc(r: ^Resampler, rate: int)
resample        :: proc(r: ^Resampler, from, to: [][2]i32) -> (used, made: int)
resample_rest   :: proc(r: ^Resampler) -> int
```

## 28 Media Player: `userspace/programs/play`

- **28.1 Input:** `play <file|folder>` plays one file or recursively collects `.flac`, `.wav` (8–32 bit PCM, up to 8 channels) and `.mkv` (MJPEG pictures with FLAC or PCM sound, 33) sorted naturally (`2` before `10`). A playlist is the third kind (28.12). Also launched from `files` (23.2).
- **28.2 Isolation:** Read-only file/folder access, its own audio stream, and a folder for clips (Security 3.13). Opens and displays status even without a sound card.
- **28.3 Layout:** Stage area (metadata, format, peak meter, spectrum), track queue, and transport bar (seek slider, buttons, volume). A video takes the stage and the room of the queue, as large as fits in the shape the file asks for; in a window of 90 characters or more the queue stands beside it, in a narrower one three lines at most stay, and none if there is only one file. Going to another place, the volume, and the speed are shown above the stage for a moment.
- **28.4 Keys:** `Space` play/pause, `n`/`p` next/prev, `Left`/`Right` seek ±5 s, `,`/`.` one picture back or on in a video, which pauses it, and 5 s in sound, `+`/`-` app volume, `<`/`>` slower or faster, Backspace the usual speed, `z` shuffle, `l` repeat off/all/one, `Tab` shows the queue beside the stage, not, or alone, `v` spectrum, `j k g G` + Enter for queue, `q` quit. `[` and `]` mark a part, `b` plays it again and again, and `x` saves it from a video (28.11).
- **28.5 Gapless playback:** Advances seamlessly across tracks, stops at the end of the queue unless it repeats, flags undecodable files in red, and skips corrupt mid-track frames. Looks at the keys after each damaged place, so a hostile file delays them by seconds at most, and not for all of its length.
- **28.6 Metering:** Displayed playback position tracks samples actually consumed by `audio` (not decoded ahead); level meter tracks peak over the next 50 ms (60 dB range).
- **28.7 Single thread:** Refills audio between events and via `app.g_meanwhile` during slow QEMU redraws (e.g., 4K windows).
- **28.8 Spectrum and speed:** The spectrum is an FFT of 2048 of the samples that `audio` has just taken, in up to 96 bands, before the volume of the app, and rests while nothing plays. The speed is 0.5 to 2 times, in steps of a quarter, and the pitch stays: pieces of the sound are laid over each other where they fit best (WSOLA), so very sharp knocks can get weaker above 1.5. Pictures follow the sound (28.9). At the usual speed no sample is changed.
- **28.9 Video:** The sound is the clock (28.6), less the 85 ms that the mixer is ahead of the card: a picture belongs to what is heard. Reading ahead for the mixer only notes where each picture is, in a ring of 64, so a picture whose time has passed is never read or decoded. The one that is due is decoded into one buffer that lasts as long as the track. Where a file has no sound there is silence, so its pictures move all the same.
- **28.10 Seeking in a video:** While it is paused, the picture of the new place is shown at once. Packets come from the start of the cluster (33.5), and what is before the place is passed over.
- **28.11 Saving a part:** `x` copies what is between the two marks without loss (33.12) to `videos/<name>_clip.mkv` on the first writable volume, or to the next free name. A missing mark is the start or the end. Playing pauses, Escape stops it, and a new track clears the marks. `b` plays from one mark to the other again and again, also in sound, if they are at least 0.25 s apart, with 5 ms of fading at the seam; going beyond the end leaves it.
- **28.12 Playlists:** `.m3u` and `.m3u8`, as text in UTF-8 with the titles of `#EXTINF` (RFC 8216, 4.3.2.1). An app cannot follow paths that it was not given, so whoever starts `play` gives it the folder that the playlist is in, and the name behind that. What leads out of the folder is left out, and the window says so. A playlist in a folder that is played does not count: its files do.
- **28.13 Order:** Shuffling leaves the current track where it is and mixes all others behind it, once, so `p` goes back the same way. The queue on the screen stays as it was. A file without any sound in it is repeated once and not forever.
- **28.14 Left out:** Writing playlists, other codecs, subtitles, choosing between tracks of one file, and moving pictures on a machine without a sound card, where only the first one of a place is shown.

## 29 Math Library: `userspace/lib/math`

- **29.1 Scope:** Drop-in freestanding coverage for standard `math.h`, raymath-style 2D/3D linear algebra, geometric intersections, easing, PRNG, and noise (`abs`, `min`, `max`, `clamp` are Odin built-ins). Codecs needing bit-exact integer trig keep their own.
- **29.2 Accuracy:** Verified against 240-bit reference values: core transcendentals (`exp`, `exp2`, `log*`, `pow`, `sin`, `cos`, `cbrt`, `hypot`, `sqrt`) within <1 ULP for `f64`, others within 2.5 ULP; rounding, `mod`, `frexp`, and `ldexp` are exact.
- **29.3 Edge cases:** Full Payne-Hanek range reduction (`sin(1e300)` stays accurate); C-compatible NaN, infinity, and `-0` behavior.
- **29.4 Portability:** Uses only `+`, `-`, `*`, `/`, and `sqrt` so results are bit-identical across CPUs.
- **29.5 Odin types:** Uses native Odin array vectors, matrices, and quaternions (`a + b`, `a * b` applying `b` then `a`) instead of C-style `Vector2Add` wrappers.
- **29.6 Coordinate conventions:** Radians, CCW with +Y up (CW on screen with +Y down); cameras look along -Z into `[-1, 1]` NDC (matching classic OpenGL projection conventions).
- **29.7 Shapes:** Dimension-polymorphic 2D/3D primitives (a sphere is a center and a radius, and a circle in the plane; `Box` covers AABB; `draw.Rect` stays separate for integer pixels). Boundary touch counts as intersecting, except along the high edges of `polygon_contains`, and for a `sweep_box` that slides; rays return `t` in units of ray direction length.
- **29.8 `Random`:** Deterministic non-cryptographic PRNG for games only.
- **29.9 Citations:** Named algorithms cite the source actually consulted and note deviations.
- **29.10 Left out until needed:** Inverse hyperbolic functions, `erf`, `gamma`, and color spaces (`lib:draw`).

| File | Exports |
|---|---|
| `math.odin` | `trunc` `floor` `ceil` `round` `modf` `mod` `wrap` `wrap_between` `frexp` `ldexp` `floor_div` `ceil_div` `gcd` `is_nan` `is_inf` `is_close` `sign` `sign_bit` `copy_sign` `fract` `snap` `lerp` `unlerp` `remap` `smoothstep` `damp` `ping_pong` `radians` `degrees` `angle_difference` `lerp_angle` |
| `trigonometry.odin` | `sin` `cos` `tan` `sincos` `asin` `acos` `atan` `atan2` |
| `exponent.odin` | `sqrt` `cbrt` `hypot` `exp` `exp2` `expm1` `log` `log2` `log10` `log1p` `pow` `sinh` `cosh` `tanh` |
| `vector.odin` | `dot` `cross` `length` `length_squared` `distance` `distance_squared` `normalize` `clamp_length` `min_each` `max_each` `clamp_each` `abs_each` `rotate` `angle_of` `from_angle` `angle_between` `perpendicular` `project` `reject` `reflect` `refract` `orthonormalize` `move_towards` |
| `matrix.odin` | `transpose` `trace` `determinant` `inverse` `translation` `scaling` `rotation` `rotation_x` `rotation_y` `rotation_z` `compose` `decompose` `transform` `look_at` `frustum` `perspective` `orthographic` `project_point` `unproject_point` |
| `quaternion.odin` | `quaternion_from_axis` `quaternion_to_axis` `quaternion_from_euler` `quaternion_to_euler` `quaternion_from_matrix` `quaternion_from_axes` `quaternion_between` `nlerp` `slerp` |
| `curve.odin` | `bezier` `hermite` `catmull_rom` `b_spline` `ease_in` `ease_out` `ease_in_out` |
| `shape.odin` | `box_around` `box_center` `box_size` `box_grow` `box_union` `box_intersection`, `nearest_in_box` `nearest_on_segment` `nearest_in_triangle` `nearest_of_segments` `barycentric` `plane_through` `plane_distance` `line_side`, `box_contains` `sphere_contains` `triangle_contains` `polygon_contains`, `box_touches_box` `box_touches_sphere` `box_touches_segment` `sphere_touches_sphere` `sphere_touches_segment` `sphere_touches_triangle` `lines_cross` `segments_cross`, `ray_plane` `ray_sphere` `ray_box` `ray_triangle` `ray_segment` `sweep_box`, `frustum_planes` `frustum_touches_box` `frustum_touches_sphere` |
| `random.odin` | `random_next` `random_int` `random_unit` `random_float` `random_chance` `random_normal` `random_direction_2` `random_direction_3` `random_pick` `random_shuffle` `noise` |

## 30 Shared Userspace Structures: `userspace/lib/dsa`

- **30.1 Scope:** Non-allocating generic structures shared by multiple userspace programs (separate from `kernel/dsa`, Foundations 3/5/8, because userspace and kernel never cross-import).
- **30.2 Sorting:** `sort` is in-place heapsort ($O(N \log N)$ worst case, unstable); `sort_few` is stable insertion sort for small $N$.
- **30.3 Generational `Pool`:** Fixed-capacity `N` slots returning generational `Handle`s; stale handles resolve to `nil`, and live items have stable addresses.
- **30.4 `Arena`:** `arena_push` returns zeroed, aligned bytes from a buffer of the caller's, or `nil` when full; `arena_reserve` skips the zeroing. Everything goes at once with `used = 0`, or back to an earlier point with `arena_temp_begin` / `arena_temp_end`.
- **30.5 Promotion rule:** Keep a data structure local to its program until a second program genuinely needs it.

## 31 Game Framework: `userspace/lib/game`

- **31.1 Loop:** Thin fixed-timestep wrapper over `lib:app`: `next()` sleeps and pumps audio/events, `tick()` steps simulation at fixed `rate`, and `draw_begin()` returns a software canvas when a redraw is due.
- **31.2 Catch-up cap:** Clock-driven ticks (no drift), capped at 4 catch-up ticks per frame so slow machines slow down cleanly instead of spiraling.
- **31.3 Scaling:** Fixed virtual resolution; integer-scaled square pixels by default, or stretched to a requested `aspect` ratio with letterbox bars. Flushes only dirty rows.
- **31.4 Input snapshotting:** Input is latched per tick; brief presses between ticks are guaranteed visible for at least one tick.
- **31.5 Focus pause:** Pauses simulation and audio when focus leaves the window unless `runs_unseen` is set.
- **31.6 Audio mixing:** Mixes up to 16 concurrent sound effects (volume, pan, pitch; 17th evicts oldest) plus an optional music callback, buffering 100 ms ahead automatically inside `next()`.
- **31.7 Mouse capture:** `mouse_capture(want)` deduplicates state changes so games can simply call it every tick with their desired state; `motion()` returns per-tick deltas (5.15).
- **31.8 Game pads:** `is_down`, `was_pressed`, and `was_released` also take a `game.Pad`, whose buttons go by where they are (`South` is A on one pad and a cross on another), and `stick(.Left)` tells where a stick is, up to a length of 1 and exactly 0 around the middle. The kernel makes all pads look alike (Drivers 7.5), `wm` gives them to the window with the keys, and all pads together are one. *(Trade-off: two people cannot play against each other, and the triggers are only buttons.)*

## 32 DOOM: `userspace/programs/doom`

- **32.1 Clean-room implementation:** Built from Matt Fell's Unofficial DOOM Specs 1.666 (`https://www.gamers.org/dEngine/doom/spec/uds.1666.txt`), not from id Software's GPL source. WAD files are not bundled. From the launcher, reads the first WAD in `/doom` on the first writable volume (creating `/doom` if absent); from the terminal, `doom [wad_or_dir] [save_dir]`.
- **32.2 Loading:** Loads the entire WAD into memory (up to 32 MiB), validates directory bounds on open, and validates individual lump structures on use. All wall textures share one arena, sized from the WAD so that each fits once: they are composed when first drawn and stay. Entering a level therefore never needs more memory than the first one did.
- **32.3 Lump lookup:** Last lump wins globally; level lumps resolve sequentially immediately after the map marker.
- **32.4 Rendering:** 320x200 indexed-color software renderer converted via palette to 4:3 window output, at any size. A pixel of the window that lies on two of them gets a part of both, and all others stay sharp. Where it costs a sixteenth of the width at most, all columns are as wide.
- **32.5 Compatibility:** Plays DOOM 1 (shareware, registered, Ultimate DOOM episode 4, and Freedoom Phase 1) per the Specs; it is not demo-compatible tick-for-tick with vanilla DOS DOOM. As there, the floor that ends E1M8 (sector type 11) also ends `iddqd`, since the level is over when that floor has hurt the player enough.
- **32.6 Geometry:** Front-to-back BSP wall traversal with column-by-column floor/ceiling spans; movement tests against level linedefs directly without using the blockmap.
- **32.7 Controls:** Arrows / `WASD` move, `Shift` run, `Alt`+arrows strafe, `Ctrl` / LMB fire, `Space` / `E` use, `1`–`7` weapons, `Tab` automap, `Escape` menu. Captures mouse for turning during gameplay and releases it in menus (5.15). On a game pad the sticks move and turn, the right trigger fires, the left one runs, `South` uses, the shoulders change the weapon, `Select` shows the map, and `Start` the menu, where the left stick moves too.
- **32.8 Save games:** `doom1.sav`–`doom6.sav` dump mutable level state directly as flat pointer-free POD structs, tagged with checksums of the save data, WAD, and struct layout.
- **32.9 Audio:** 18-voice FM synthesizer (AdLib-style) driven by the WAD's `GENMIDI` instrument bank. Songs repeat, but the one of the title plays once each time the title opens.
- **32.10 Left out:** DOOM 2 levels, PWADs, demo playback, multiplayer, par times, shrinking viewport, and mouse forward/back movement.

## 33 Matroska: `userspace/lib/mkv`

- **33.1 Coverage:** Files of the `DocType` `matroska` or `webm` (RFC 8794, RFC 9559): `Info`, `Tracks`, `Cues`, `SeekHead`, and clusters of `SimpleBlock` and `BlockGroup` with all three kinds of lacing and with unknown sizes. Knows the codecs `V_MJPEG`, `A_FLAC`, and `A_PCM/INT/LIT`; tracks of any other are listed as `Unknown`, and their packets are passed over.
- **33.2 Packets:** `next_packet` says where a packet is, how long it is, and when it is due, without reading it. Passing over a picture therefore costs one read of 4 KiB, however large it is.
- **33.3 Defensive reading:** Caller owns all memory and provides the same `Read` callback as for `lib:flac` (27.2). Checks the width of each number, that each element ends inside of the one around it, and how many elements one call looks at: `next_packet` returns `Again` rather than keep the caller waiting. Calls nest only as deep as the format does.
- **33.4 Damage:** `Damaged` is told once, and the next call goes on behind the block, or behind the cluster if nobody can tell where the block ends. A file that was cut off plays up to there.
- **33.5 Seeking:** `seek` goes to the cluster that the time is in, by the cues of the video track, or without cues from one cluster to the next. Packets then come from its start, so the caller passes over those before the time. At most 2048 cues are kept, evenly spread.
- **33.6 Left out:** Packed or encrypted tracks (`ContentEncodings`), linked segments, chapters, tags, attachments, subtitles, `CodecDelay`, `TrackTimestampScale`, cropping, and seeking by time in a file with neither cues nor sizes of clusters: that begins anew, and has no duration.
- **33.7 Muxer:** Tracks of the same three codecs, whole packets as they are, times in milliseconds, and any time between two pictures. So copying a part of a file loses nothing but fractions of a millisecond, and those do not add up. A cluster ends at the first keyframe after a second, or if the caller's buffer is full, and has a cue for its first keyframe.
- **33.8 Measured:** A new file is written from front to back (3.3), but its length, its duration and the place of the cues stand in front. For whoever knows all packets beforehand, all calls are made twice: a pass without a `write` measures, with the sizes of the packets only, and the next one writes the same with all of that known. This suits copies, and recordings that are still in memory, and costs one more walk over the list of packets. A second pass that differs ends with `Not_As_Measured`.
- **33.9 Patched:** A recording that goes straight to a disk has one pass and a `patch`. The front keeps room, and `mux_end` writes the cues behind the last cluster and then the front once more, now with the length, the duration and the place of the cues. The file is byte for byte the one that two passes make. All calls of `write` come before the only one of `patch`, so a caller that collects chunks sends off the last one first.
- **33.10 As it comes:** Without the first pass and without a `patch` the segment has an unknown size (RFC 8794, 6.2), no duration and no cues, but every cluster still says its size. A patched file that never came to `mux_end` is the same. `open` then goes from cluster to cluster to find both, one or two reads of 4 KiB for each second, and gives up after some hours of video. Other players may not show how long it is; copying it in two passes afterwards makes a file like any other.
- **33.11 Not written:** Lacing, checksums, chapters and tags, `BlockDuration`, and times finer than a millisecond.
- **33.12 Cutting:** `cut_begin` and `cut_next` copy a part of a file as it is, one packet a call, so a program with a window can look at its keys in between. The picture that is there at the start stays, however long ago it came. Sound begins with the first whole packet, so up to one packet in front of it is silent.

```
Read  :: #type proc(user_ptr: rawptr, offset: u64, into: []u8) -> int
Error :: enum u8 {None, Not_Matroska, Too_New, Cut_Off, Damaged, No_Tracks}
Packet :: struct {track: int, kind: Kind, pts_us, file_offset, size: u64, keyframe: bool}
open        :: proc(d: ^Demuxer, read: Read, user_ptr: rawptr, size: u64) -> Error
error_text  :: proc(error: Error) -> string
track_first :: proc(d: ^Demuxer, kind: Kind) -> int
next_packet :: proc(d: ^Demuxer) -> (pkt: Packet, status: Status)
seek        :: proc(d: ^Demuxer, target_us: u64) -> bool

Write :: #type proc(user_ptr: rawptr, bytes: []u8) -> bool
Patch :: #type proc(user_ptr: rawptr, offset: u64, bytes: []u8) -> bool
Mux_Error :: enum u8 {None, Write_Failed, Too_Little_Memory, Bad_Track, Bad_Packet, Bad_Time, No_Packets, Not_As_Measured}
mux_open      :: proc(m: ^Muxer, buffer: []u8)
mux_track_add :: proc(m: ^Muxer, t: Track, private: []u8) -> (index: int, error: Mux_Error)
mux_begin     :: proc(m: ^Muxer, write: Write, user_ptr: rawptr, patch: Patch)
mux_measure   :: proc(m: ^Muxer, track: int, time_ms: u64, size: int, keyframe: bool) -> Mux_Error
mux_packet    :: proc(m: ^Muxer, track: int, time_ms: u64, bytes: []u8, keyframe: bool) -> Mux_Error
mux_end       :: proc(m: ^Muxer, end_ms: u64) -> Mux_Error
```

## 34 Minesweeper: `userspace/programs/mines`

- **34.1 Levels:** Beginner (9x9, 10 mines), Intermediate (16x16, 40), and Expert (30x16, 99), by `1`–`3` or the buttons at the bottom. `4` asks for columns, rows, and mines, up to 60x40, with nine cells left free at least. `r` or the button at the top begins anew.
- **34.2 First cell:** The mines are laid when the first cell is opened, and never in that cell or around it, so every game begins with an area and not with a guess. Every other choice of cells is as likely (Knuth's Algorithm S, with `lib:math`'s `Random`).
- **34.3 Opening:** A cell that touches no mine opens all around it, by a list with room for the board instead of recursion. Flags are never opened, neither by that nor by a click.
- **34.4 Chord:** On an open number with as many flags around it as it says, opens all its other cells. One wrong flag loses.
- **34.5 Mouse:** Left opens as it goes up, right flags as it goes down. Middle, or left and right together, is a chord.
- **34.6 Keys:** Arrows or `h j k l` move the cursor, `Space` or Enter opens, `f` flags, `c` is a chord, `q` quits. The pointer takes the cursor along, so the keys also act on the cell below it.
- **34.7 End:** Won when all cells without a mine are open; the mines get their flags. After a loss all mines are shown, and wrong flags are crossed out.
- **34.8 Clock:** Runs from the first opened cell to the end, up to 999 seconds. Only then does the program wake once a second; otherwise it sleeps until there is input.
- **34.9 Best times:** Those of the three levels are in `[mines]` of `scores.ini` (35.8), in milliseconds. That file and a window are all that it gets (Security 3.8).
- **34.10 Left out:** Question marks, sound, and boards that can always be solved without a guess.

## 35 Tetris: `userspace/programs/tetris`

- **35.1 Parts:** `rules.odin` is the game without a window, keys, or sound: `game_step` takes what the player wants in one tick and returns what happened as a set of `Effect`s. Each effect has a sound (`sound.odin`), and a tick without any needs no new picture (`view.odin`). `tetris.odin` has the loop and the keys.
- **35.2 Rules:** Those of the Tetris Guideline as `https://tetris.wiki/Tetris_Guideline` tells them. 10 by 20 cells with 4 hidden rows above, and pieces in bags of seven with the next five shown. A piece stays 0.5 s after it has landed; moving or turning it begins that time anew, but 15 times at most until it gets lower. The game is over when a new piece has no room, or when one stays entirely above what is shown.
- **35.3 Turning:** Super Rotation System with its wall kicks, worked out from the published offsets of each turn rather than from the table of all eight turns.
- **35.4 Speed and score:** One level per 10 lines; a row takes `(0.8 - (level - 1) * 0.007) ^ (level - 1)` seconds, and from level 20 on it gets no faster. 100, 300, 500, or 800 points for one to four lines, times the level, 1 per row of a soft drop and 2 of a hard one. T-spins and small ones, combos, a tetris or T-spin after another, and an empty board earn what the Guideline gives.
- **35.5 Keys:** Left/Right move and repeat after 10 ticks every 2, Up/`x` turn clockwise, `z` the other way, Down soft drop, Space hard drop, `c` hold (once per piece), `s` the best games, `p` pause, `r` new game, `q`/Escape quit. The pause lists them. On a game pad: the pad of arrows or the left stick, `South` and `East` to turn, up to drop, a shoulder to hold, and `Start` for a pause or a new game.
- **35.6 Drawing:** The canvas is as large as the window, and all is measured in cells of the board, so text and blocks are sharp at any size.
- **35.7 Sound:** Worked out at the start from a table of notes, and played with `sound_play` (31.6). Without audio the game is silent and otherwise the same.
- **35.8 Best games:** `scores.ini` on the first writable volume is shared by the games: each has a section, and leaves the others as they are. It reads the file again once nobody else can write it, so two windows lose nothing. `[tetris]` has the ten best games with their score, lines, and level. A game that ends because its window is closed does not count. Started from a prompt a game has no such file, and its results last as long as the window.
- **35.9 Left out:** Music, choosing a level, and changing the keys.

## 36 Solitaire: `userspace/programs/solitaire`

- **36.1 Game:** Klondike with one deck. It gets a window and `scores.ini` (35.8, Security 3.8), where `[solitaire]` counts games, wins, streaks, and the fewest moves; a game counts once a card was moved. No game itself is saved, and every deal is random, so not each can be won. A card can come back from its foundation. The stock can be gone through without limit.
- **36.2 Mouse:** Cards are dragged, one or a run, and go to the pile that would take them and that they cover most of; without one they go back. Or a click chooses and a second one places. A double click sends a card home, that is, to its foundation. A click on the stock deals, and on the empty stock turns the waste over.
- **36.3 Keys:** `Space` deals, `h j k l` or arrows move a cursor (`k` also goes up a run), Enter does what a click does, `f` sends the card there home, `a` all that can go, `u` or `Ctrl+Z` undo, `t` shows a move that helps, `s` the statistics, `d` switches between one and three cards, `r` deals anew, `q` quits.
- **36.4 One or three cards:** `d` counts from the next time the stock deals, since a new game for it would cost the one that is being played. It is a setting and no move, so undo leaves it alone.
- **36.5 Undo:** A ring of the last 2048 tables, each whole (528 bytes). Nothing is reversed, so turning a card over or the waste back needs no case of its own. `a` is one step. A new deal empties the ring.
- **36.6 Look:** All measures come from the width of a card, which is a seventh of the table or less, so that a card takes a fifth of the height at most. In a long column the cards face down move together first, then those face up, and it always ends inside the window. The suits are shapes, sampled once for each size; the font only has the ranks.
- **36.7 The end:** With all 52 cards home they jump off one after another and leave trails. These are drawn right into the window over the last picture, around the banner, 40 times a second; then the program sleeps again. A new size of the window wipes the trails.
- **36.8 By itself:** Once no card is hidden and the stock can be used one by one, the rest goes home without the player. Hints look only at what the player can see and at the stock.
- **36.9 Left out:** Points, a clock, telling when a game is lost, saved games, and other kinds of solitaire.

## 37 Chess: `userspace/programs/chess`

- **37.1 Parts:** `rules.odin` (positions, legal moves, the end of a game), `search.odin` (the computer's move), `worth.odin` (what a position is worth), and `pgn.odin` know nothing of a window or a clock. `pieces.odin` draws the pieces, `view.odin` the window, `sound.odin` makes the sounds, and `chess.odin` takes the input.
- **37.2 Rules:** The FIDE Laws of Chess of 2023 with castling, en passant, and promotion to any piece. A game ends by checkmate, stalemate, or a dead position, as far as the pieces left tell. The third time the same position appears, or 50 moves of each side without a capture or a pawn move, is a draw at once, although the Laws want a player to claim it (9.2, 9.3). Two positions are only the same if castling and en passant are possible in both.
- **37.3 Moves:** Made and unmade in place on a board of 16 x 8, where one bit test finds each step over an edge. The 50-move rule bounds the length of a game, so all of it fits in a fixed table and can be undone back to the start.
- **37.4 Search:** Alpha-beta that goes one move deeper each time, looks at the first move in full and at the others only for whether they are better, and ends in captures and queens. A table of 16 MiB remembers positions; without that memory it works too. Material, places, pawns, open files, two bishops, and the shield of the king count. Draws by repetition and by 50 moves are seen in it.
- **37.5 Responsiveness:** The search works on its own copy of the position and asks a callback every 256 positions if it should stop. That one takes in events every 10 ms and draws what they change, so the window goes on. It ends the search after 2 seconds for Hard and 1 for the others, with the best move so far, or when the game has changed, without one.
- **37.6 Players:** `m` goes from White against the computer to two players to Black against it, also in the middle of a game. `u` takes back a move, and against the computer its answer too. `f` turns the board, `n` begins a new game and asks first if one is not over, `q` or Escape quits.
- **37.7 Input:** Click a piece and then a square, or drag it. With the keys, arrows or `h j k l` move a cursor and Enter or Space picks and puts down; Escape lets go. `c` or `Ctrl+C` copies the game as PGN, and `s` switches the sound. A pawn on the last rank asks for a piece: click it, or press `q`, `r`, `b`, or `n`. Page Up and Page Down scroll the moves, which are in the notation of PGN.
- **37.8 Pieces:** Each is a short text of polygons, curves, and discs. It is drawn once for each size, up to 8 times as large, with the plain shapes of `lib:draw` (18.2), and scaled down, which gives the smooth edges that those do not have.
- **37.9 Layout:** Moves, captured pieces, and buttons stand beside the board or below it, whichever leaves it larger. A small window keeps only the last move and the buttons.
- **37.10 Levels:** `d` goes from Casual to Club to Hard. Casual is meant to be beaten, Club looks 5 moves ahead and misjudges a little, and Hard uses all of its time.
- **37.11 Left out:** Clocks, saved games, reading PGN, an opening book, moves in advance, and more than one thread for the search.

## 38 INI Files: `userspace/lib/ini`

- **38.1 Text:** UTF-8 of at most 64 KiB; a larger text reads as empty. Lines end with LF or CRLF. Spaces and tabs at both ends of a line, a title, a key, and a value do not count.
- **38.2 Comments:** Only whole lines, with `#` as the first character. There are none behind a value, so a color such as `#89b4fa` needs no quotes.
- **38.3 Sections:** `[title]`, without brackets inside. They do not nest. Keys above the first title are in the section `""`.
- **38.4 Keys:** `key = value`, split at the first `=`. The value is what stands there: no quotes, no escapes, and it may be empty. If a key is there twice, the last one counts. Callers ignore what they do not know.
- **38.5 Damage:** A line that is none of these, has control characters, or is not UTF-8 is passed over. Below a title that cannot be read all keys are passed over up to the next title, as nobody knows whose they are.
- **38.6 Writing:** `put` refuses whatever `next` would not give back exactly as it was, such as a value with spaces at its ends.

```
reader  :: proc(text: string) -> Reader
next    :: proc(r: ^Reader) -> (section, key, value: string, ok: bool)
parse_i64   :: proc(text: string) -> (value: i64, ok: bool)
parse_bool  :: proc(text: string) -> (value, ok: bool)      // true, false
parse_color :: proc(text: string) -> (color: u32, ok: bool) // #RRGGBB
Writer      :: struct {into: []u8, count: int, ..}
put         :: proc(w: ^Writer, section, key, value: string) -> Error
put_comment :: proc(w: ^Writer, text: string) -> Error
```

## 39 Settings: `1:/settings.ini` and `userspace/lib/settings`

- **39.1 File:** `settings.ini` at the top of the first writable volume, as in section 38. Without it, or without any of its lines, everything is as in the table. A value out of its range counts as missing.

| Section | Key | Values | Without it |
|---|---|---|---|
| `appearance` | `theme` | `dark`, `light`, `contrast` | `dark` |
| | `wallpaper` | A file in `/wallpapers/` of any volume, such as `0:/WALLPAPERS/AURORA.PNG` | That of the system |
| | `font_scale` | `1` to `2`, with up to two decimals | `1` |
| | `bar_position` | `top`, `bottom` | `top` |
| `windows` | `small_float` | `true` or `false`: small apps float (5.18) | `true` |
| `input` | `repeat_delay_ms` | `100` to `2000` | `400` |
| | `repeat_rate_ms` | Between two repeats, `10` to `500` | `33` |
| | `mouse_sensitivity` | Percent, `10` to `500` | `100` |
| `clock` | `utc_offset_min` | `-720` to `840` | `0` |
| | `hour_24` | `true`, `false` | `false` |
| | `clock_seconds` | `true` or `false`: also the seconds in the bar | `false` |
| `capture` | `fps` | Pictures a second at most, `1` to `60` | `20` |
| | `max_height` | `120` to `1080` | `1080` |
| | `jpeg_quality` | `20` to `95` | `75` |
| | `replay_seconds` | `5` to `60` | `30` |
| | `pointer` | `true`, `false` | `true` |
| | `gain_db` | Of the sound in the file, `-20` to `20` | `0` |
| | `countdown` | `true` or `false`: three seconds before a recording | `false` |
| `browse` | `bookmarks_bar` | `true` or `false`: the row below the address (65.17) | `true` |
| `guide` | `visible` | `true` or `false`: the raven comes with the desktop (75) | `true` |
| | `tour_done` | `true` or `false`: it does not offer its tour at the start any more | `false` |
| `lock` | `passphrase` | Up to 128 characters that a US keyboard has: opens the lock (5.27) | Any key opens it |

- **39.2 One reader:** Only `wm` reads the file, except for `capture`, which only `record` reads (54.7), `browse`, which only that program does, and `guide`, which the raven watches (75.4): when it starts, and when a program raises `saves` in its `Window` (`ipc.settings_saved`), at most four times a second. Any program may do that, as it leads to nothing but the same file being read again.
- **39.3 No waiting:** `wm` sends its requests with `fs_begin` and looks at the response when it wakes for it, so a slow disk never stops the desktop.
- **39.4 Programs:** `wm` writes `Preferences` (theme, key repeat, UTC offset, 12 or 24 hours) into each `Window` before its first size, and again when they change. `settings.follow` takes them over. Font scale works through the text size that every window is told.
- **39.5 Wallpaper:** `wm` hands the path to `init` (`Backdrop`), which has it drawn as any other (17.4). It takes only paths in `/wallpapers/`.
- **39.6 Time:** The offset is for the eyes only. Files, the network, and all that programs tell each other stay in UTC. There is no daylight saving time.

## 40 Settings App: `userspace/programs/settings`

- **40.1 Sections:** Appearance, Bar & Desktop, Audio, Input, Capture, Browse, Guide, and Network, and About at the left, what is in the chosen one at the right, with a small picture of what it leads to: the desktop, what a held key types, how far the pointer goes, or a picture in the quality of a recording. A change is saved and seen at once; a slider saves when it is let go. `record` and `browse` take theirs when they are opened next, and the window says so. There is nothing to confirm but restarting, powering off, and a new key.
- **40.2 Keys:** `j`/`k`, `Tab` or `Shift+Tab` go through the sections. Enter or `l` goes into one: there `j`/`k` move from row to row, `h`/`l` change the value, Enter presses a button, and Escape goes back. Page Up and Page Down scroll About. `q` quits.
- **40.3 Saving:** What is in the file is read first and gets only what was changed here, so what another program has written meanwhile stays, and the window follows the file. A `record` that is open writes all of `[capture]` as it knows it. The whole file is written anew (`Create`, `Write`, `Keep`), so there is never half of one. Comments and unknown keys that somebody has typed into it are lost then. If saving fails, all shows what is still in the file.
- **40.4 Volume:** That of all sound, which is not in the file: it belongs to `audio`, and the bar sets the same one.
- **40.5 What it shows:** Its own `Start` has the status of sound; the frame counters and all about the machine come from the telemetry (5.14). It asks the network service every 5 s while the section Bar & Desktop or About is open, and every 2 s in Network. That connection only takes `Status`: `net` refuses every other request on it.
- **40.6 Started by `wm` only:** Nobody else can give it the file, so it ends with a word about that when it is started from a prompt.
- **40.7 Left out:** Changing the size of the screen, choosing one of several sound cards, names of zones, and daylight saving time.
- **40.8 Remote control:** The section Network turns 24.12 on and off at once. On makes a new key of 32 random bytes and shows it as 64 digits, and `meta -- pair` on the other computer asks for them (71.6). A key from there can be typed or pasted instead. A new key and Off end the connection that is open, and Off deletes the key. The section also has the addresses, as that is what the other computer needs next, and asks for them every 2 s. `init` does all of it (`Init_Op.Remote`) and has the file; `settings` only gets the key. `> setup` in the launcher opens the section, and the wireless networks beside it if there is a card that is not connected. *(Trade-off: a short code would be easier to type, but whoever records one connection could try all of them.)*

## 41 Calendar: `userspace/programs/calendar`

- **41.1 Window:** The week with its hours, an agenda of what comes, or the month with its weeks from Sunday to Saturday, and the chosen day with its events beside it, or below it in a narrow window. The day is left out if there is no room for it. In large cells the events of a day have their titles, in small ones a dot each, up to three. Words like `#work` in a title are categories, each with a color from its letters.
- **41.2 Keys:** Arrows or `h j k l` move the day, `[` and `]` (or Page Up and Page Down) the month, `{` and `}` the year, `g` and `G` go to the ends of the month, and `t` to today. `m`, `w`, and `a` show the month, the week, and the agenda. `Tab` picks the next event of the day, `n` or Enter adds one, `e` changes the picked one, `d` deletes it after a question, `c` shows one category alone, `q` quits. The wheel goes through the months. The years are 1 to 9999.
- **41.3 File:** `events.txt` in `/calendar/` on the first writable volume, UTF-8 of at most 256 KiB, a line for each event:

```
2026-12-24 14:30 45 Dentist     a time, how many minutes, and the title
2026-12-24 14:30 Dentist        nobody said how long
2026-12-25 Office closed        no time: all day
*-03-14 Birthday of Ann         every year, all day
*-12-31 23:00 60 Fireworks      every year, with a time
2026-01-31/month Rent           every month
2026-01-05/2week/2026-06-30 9:15 15 Call #work   every other week, up to a day
```

- **41.4 Details of a line:** The date begins it, and spaces or tabs follow. A first word with digits and a `:` has to be a time, and a number behind that is always the minutes, up to 1440: `14:30 0 7 dwarfs` keeps a title that begins with a number. A line has at most 512 bytes and no control characters. An event is on the day where it begins, even if it goes on past midnight.
- **41.5 Repeats and short months:** `/day`, `/week`, `/month`, or `/year` stand right behind the date, with a number for every so many, and a last day if there is one. Months and years count from the first day. What is on a day that a month does not have, such as the 31st or `*-02-29`, is on its last one, so it is never missing.
- **41.6 Adding:** What is typed is such a line without its date, for the chosen day, with a `*` in front for every year: `14:30 45 Dentist`, `* Birthday of Ann`. `Tab` goes through the repeats. What it will be stands below it, or an error after Enter, and then nothing that was typed is lost. Another day can be clicked meanwhile. Characters that the keyboard does not have can be pasted.
- **41.7 Nothing is lost:** Comments (`#`) and lines that are not understood stay byte for byte, and so do the ends of lines. A new event goes behind the last line, and deleting takes out one line. Before each change the file is read again, so what was written in `edit` meanwhile stays too; it is also read when somebody else has changed it. The bar says which line is not understood.
- **41.8 Saving:** The whole file at once (`Create`, `Write`, `Keep`). A file that is too large or cannot be read is not shown and not written, and one that would become too large stays as it was. There is no limit for the number of events but that of the file.
- **41.9 Time:** Days and times are those of the user's clock: today follows the UTC offset (39.4), and the file has no zone, so events do not move when the offset changes. The program sleeps until there is input or the next midnight.
- **41.10 Isolation:** Its one folder and a window (Security 3.8). From a prompt it has no folder, and only shows the days, but `run --dir /calendar 0:/programs/calendar.exe` gives it one.
- **41.11 Left out:** Reminders while it is not open (5.17), leaving out one day of a repeated event, events over several days, zones, iCalendar files, and a search (use `grep`).

## 42 Notes: `userspace/programs/notes`

- **42.1 Files:** The `.md` and `.txt` files in `/notes/` on the first writable volume, which is made if it is not there, or in the folder that is named at a prompt (`notes 1:/lists`). The launcher adds the name of a note to begin with (5.20). Up to 1024 of them are listed by name; subfolders and other files are left out. There is no format of its own, so `edit` and `grep` work on them as well.
- **42.2 Saving:** Every change is saved at once, as a whole new file (`Create`, `Write`, `Keep`). There is no key for it and nothing that could be lost by closing the window. Only the bytes of the line that is changed become others: line ends of either kind, a byte order mark, and bytes that are no UTF-8 stay as they are.
- **42.3 Changes from elsewhere:** Before it saves, it compares the whole file with what it has read, after `Create`, so that nobody else can write in between. If the two differ, nothing is saved, the new text is shown, and a line that was being typed can be added to that. The file service tells when something in the folder changes, and the note and the list are read again then.
- **42.4 Lines:** Headings, lists, quotes, and fenced code as in CommonMark 0.31.2 (4.2, 4.5, 5.1, 5.2), and tasks (`- [ ]`, `- [x]`) as in GitHub Flavored Markdown 0.29 (5.3). Each line is looked at alone, but for fences. Long lines wrap between words, below where their own text begins; what is done is muted and struck through.
- **42.5 Keys:** `j k g G`, arrows, and Page Up/Down move, `Tab`, `h`, and `l` go from pane to pane. `Space` ticks a task off or on again, `a` adds lines at the end and `o` below the picked one, Enter changes a line, `x` cuts it out, `u` takes the last change back, and once more does it again. `n` makes a note (`.md` unless the name says otherwise), `d` deletes it after a question, `e` opens it in `edit`, `R` reads all again, `q` quits. `Ctrl+P` shows the preview (42.11), `Ctrl+D` opens the note of today, by the user's own clock, and makes it if need be.
- **42.6 Typing:** A new line goes on with the task or bullet above it, and Enter on an empty one ends that. `Tab` makes a line a task and back. A line is up to 255 bytes here; longer ones can be ticked and cut, but only `edit` changes them.
- **42.7 Filter:** `/` finds a pattern (section 16) in names and texts while it is typed, picks the first line that has it, and marks all in sight. Without a capital letter in it, all letters are alike. A pattern that is not complete yet is taken as plain text. It looks into 4 MiB of texts, in pieces of 4 KiB of a line, for at most 100 ms a key, and says so if some were not searched.
- **42.8 Large notes:** One above 256 KiB is only shown, and only its start: nothing changes it here, as saving would cut it. No change makes a note larger than that.
- **42.9 Mouse:** Click a box to tick it, a line or a note to pick it, and the names at the bottom instead of their keys. A window too narrow for both panes shows the one that has the keys.
- **42.10 Isolation:** Gets its folder and `Launch` (Security 3.8). `edit` is given the one file and nothing else.
- **42.11 Preview:** Beside the text, with larger headings, bold and italic text, code, and links. Each line stays a line of its own. A click leads to that place in the text, and one on a box ticks it.
- **42.12 Links:** `[[note]]`, `[[note#heading|words]]`, and `[words](note.md)` open that note by a click or with `f` and a number, and `b` goes back. If there is none of that name, it asks whether to make it. Links to the web are only shown.
- **42.13 Tags:** Words like `#home` are listed below the notes. `#` filters by one, also for those below it (`#home/garden`), and so does a click.
- **42.14 Left out:** Subfolders, renaming (`files` does it), more than one step of undo, dates and reminders for tasks, tables, and pictures.

## 43 Calculator: `userspace/programs/calc`

- **43.1 Parts:** In `lib:calc`, which the launcher uses too (5.20), `evaluate.odin` turns a text into a value or an `Error` with its place, and `format.odin` numbers into text and back. Neither knows of a window. In the program, `calc.odin` has the input and the history, `units.odin` the units, `graph.odin` and `plot.odin` the graphs, `view.odin` the window.
- **43.2 Standard:** `f64`, with `+ - * / %`, `^`, parentheses, `sin cos tan sqrt log ln exp abs floor ceil`, `pi`, `e`, and `ans`, the last result. `log` is to the base 10, angles are in radians, and `%` is the remainder with the sign of the left side. `^` goes from right to left and binds tighter than a sign in front of it: `-2^2` is -4, `2^3^2` is 512, and `2^-1` is 0.5. A product needs its `*`, and a function its parentheses.
- **43.3 Programmer:** Whole numbers of 8, 16, 32, or 64 bits, signed or unsigned, written as decimal, `0x`, `0b`, or `0o`. The operators are those of C with its precedence: `| ^ & << >> + - * / %` and `~`, where `^` is exclusive or. Everything wraps around, also a number that is typed with more bits than the width; one of more than 64 bits is an error. The sign counts for `/`, `%`, `>>`, and what DEC shows.
- **43.4 Edge cases:** Division by zero is an error in both modes, and so is a result that is not finite or not real. The lowest signed number divided by -1 is itself. Shifting by the width or more leaves 0, or -1 for a number below 0 that goes right; shifting by less than 0 is an error.
- **43.5 Bounds:** A text has at most 255 characters, and at most 64 parentheses, signs, and powers inside of each other, so none can overflow the stack.
- **43.6 Results:** Up to 15 digits, which hides what `f64` loses at the end (`0.1+0.2` is 0.3), and an exponent below 10^-6 and from 10^15 on. `ans` keeps all bits. `sin(pi)` is not quite 0, as `pi` is not quite π.
- **43.7 Input:** The result shows while one types, and Enter or `=` keeps it. After an error the line stays, with a mark below the place. An operator at the start of a line goes on with `ans`, but for `-`, which begins a number below 0. Up and Down recall what was typed, as does a click in the history, which has the last 100 of each mode; a click on a result there puts that into the line.
- **43.8 Keys:** Letters belong to the line, so commands are on Control: `Ctrl+Y` copies the result, and in programmer mode `Ctrl+W` changes the width, `Ctrl+T` the sign, `Ctrl+B` the base; `Alt+Backspace` deletes a word there too (19.12). While the line is empty, `y` copies and `q` quits, since no name begins with either. Escape empties the line, and then quits. `Tab` goes through the three modes, and takes a new result along if the other mode can hold it exactly.
- **43.9 Bases:** DEC, HEX, OCT, and BIN are always shown. The marked one is what is copied, with its prefix, and what the history gets (HEX for BIN, which is too long). A click on one marks and copies it, and one on a bit of BIN turns that bit around.
- **43.10 Layout:** A pad of keys for each mode if there is room for it and for two lines of history. A wide window has the history beside the rest.
- **43.11 Isolation:** Gets a window and the clipboard (Security 3.8). Nothing is saved.
- **43.12 Units:** `5 km to mi`, `20 C to F`, or `3 MiB to GB` in the line of the standard mode. Each unit is an exact fraction of whole numbers (NIST SP 811 and Handbook 44), and only the end is rounded.
- **43.13 Graphs:** Up to six functions of `x`, such as `sin(x) * x`, each with a color. Page Up and Page Down or the wheel zoom, the arrows with Shift or the mouse move, Home goes back, and the pointer reads values. Where a function jumps or has a pole there is a gap and no line.
- **43.14 Left out:** Moving the cursor within the line, degrees, inverse functions, variables but for that `x`, memory keys, fractions, numbers of more than 64 bits, and a history that outlives the window.

## 44 Clock: `userspace/programs/clock`

- **44.1 Parts:** `zones.odin` (cities and daylight saving time) and `timers.odin` (how the stopwatch and the timers count) know nothing of a window, so a host program can check them. `digits.odin` draws large digits, `face.odin` the hands, `chime.odin` makes the sound, `view.odin` draws the window, and `clock.odin` has the keys and decides when to wake.
- **44.2 World:** The user's own time and date, by the offset and the 12 or 24 hours of the settings (39.4), as digits and as a face with hands, and up to 57 cities from west to east, which `c` chooses; at first there are twelve. Each has its offset to UTC as it is today and `+1 d` or `-1 d` if its date is another one. They are cards with the digits below or beside the name, or a list to scroll with `j`/`k` in a small window.
- **44.3 Daylight saving time:** The rules of today for the US and Canada, the EU with the United Kingdom, Australia, and New Zealand, from the IANA tz database (2026f). A country that changes its rules needs a change here.
- **44.4 Stopwatch:** `Space` starts and pauses, `l` takes a lap, `r` begins anew. Up to 999 laps, the last one at the top, with the change to the one before and the total; the fastest is green and the slowest red. Laps are kept in whole hundredths, so what is shown adds up.
- **44.5 Timers:** Up to eight count beside each other, and `[`/`]` go from one to another. `n` makes one by its name and time (`Tea 4`, `Bread 1h15m`), `e` changes it, and `d` deletes it. `p` makes one that takes turns between 25 minutes of work and a break of 5: the key that stops its bell starts the next part. `1`–`3` choose 5, 15, or 25 minutes, `j`/`k` or `-`/`+` change it by a minute and `h`/`l` by 10 seconds, also while it runs, up to 24 hours. `Space` starts and pauses, `r` goes back to the beginning.
- **44.6 The end:** The timer shows itself whichever tab is open, blinks, says so in the title of the window, and rings: three bells every 2 seconds, each made by a damped recurrence that starts and ends at 0, so nothing clicks. Any key or click stops it, does nothing else, and brings back the tab from before. After a minute it stops by itself and tells when the time was up. Without a sound card all but the sound is the same.
- **44.7 Digits:** The outlines of the system font at up to 256 pixels for one em, past the 48 of `font.Renderer`, kept for two sizes at a time.
- **44.8 Waking:** Both go by `ipc.now_us()` and need no ticks, so they go on behind another tab. The program wakes once a second for the clocks or a timer on show, 30 times a second for a stopwatch that runs on show, and otherwise only for the end of the timer.
- **44.9 Other keys:** `Tab` goes to the next tab, `w`, `s`, and `t` to a certain one, and `q` or Escape quits.
- **44.10 Left out:** Zones of the past, daylight saving time for the user's own offset, alarms at a time of day, and keeping anything after the window is closed: timers and chosen cities go with it.

## 45 Disk Usage: `userspace/programs/storage`

- **45.1 Parts:** `tree.odin` (the table of folders and their sums) knows nothing of a window or a disk. `tiles.odin` lays out the rectangles and `map.odin` draws them, `trash.odin` moves things to the trash, `scan.odin` fills the table and makes the list, `draw.odin` draws the window, and `storage.odin` takes the input.
- **45.2 What it shows:** The folders and files of one folder, the largest first, each with its size, its share of that folder, a bar for the share, and how many files are in it. Started from the launcher it has all volumes, and begins with a list of them; `storage [folder]` shows that folder, or the current one. A narrow window leaves out the number of files, then the bar, then the share.
- **45.3 Sizes:** The bytes that the files have, not the clusters that they take. The status line has the exact number for the picked row.
- **45.4 Scan:** The table of folders is also the queue: they are listed in the order in which they were found, with no recursion. A connection has one listing open at a time, so each one ends before the next begins, and the folders of one folder are next to each other in the table. It works for 15 ms at a time between looks at the input, so one can already go through the folders while the sums grow.
- **45.5 Files:** Only their sums are kept. The folder that is shown is listed once more for its files, which also corrects the sums of all folders above it if a file has changed since.
- **45.6 Limits:** 32768 folders with 1 MiB of names, paths of 1024 bytes, and 2^20 entries in one folder, as a damaged one may have no end. A folder that does not fit or cannot be read is counted: the status line says how many were not read, and `≥` stands before every sum that lacks them. Of the files in one folder the 4096 largest are shown, and the status line counts the others. The tables begin small and double when they are full.
- **45.7 Deleting:** `d` moves the picked file or folder to the trash of its volume after a question, as `files` does (23.9), if the whole volume was given; `D` deletes a file or an empty folder for good (19.7). The sums of all folders above it change at once. It has to wait for the end of the scan. A volume that can only be read says so.
- **45.8 Keys:** `j k g G`, arrows, and Page Up/Down move, `l` or Enter opens a folder, `h` or Backspace goes up, `t` or `Tab` changes between the list and the map, `o` opens the folder in `files`, `R` reads all anew and comes back to the same folder, `q` or Escape quits. A click picks a row, one more opens it, and the buttons do the rest.
- **45.9 Isolation:** Its folders and a window, no network, and from the launcher the right to start programs, which it uses to open one folder in `files` (Security 3.8).
- **45.10 Left out:** Free space, which the services do not tell, the space that clusters waste, and opening single files (use `files`).
- **45.11 Map:** Rectangles within rectangles, as large as what they stand for and colored by one of eight kinds of files, laid out as in "Squarified Treemaps" (Bruls, Huizing and van Wijk). The pointer names what is below it, with its size and share, and a click goes into its folder. The 8192 largest files have tiles of their own, the others of a kind share one in their folder, and what is smaller than a pixel has none.

## 46 Hex Editor: `userspace/programs/inspect`

- **46.1 Scope:** `inspect <path>` shows a file of any size as offsets, bytes in hexadecimal, and text, and writes over its bytes. The file keeps its length. Only 16 MiB of it are in memory at a time.
- **46.2 Confinement:** Gets that single file and a window, as `edit` does, but no clipboard (Security 3.8). It is started from a terminal or by `x` in `files`. Where a volume can only be read, so can the file.
- **46.3 Parts:** `bytes.odin` (edits, undo, search), `decode.odin` (what the bytes mean), and what tells formats apart know nothing of a window or of files. `view.odin` draws, `inspect.odin` takes the input, loads, and saves.
- **46.4 Moving:** Arrows or `h j k l`, Page Up/Down, `Ctrl+U`/`Ctrl+D`, Home/End or `0`/`$` in the row, `g`/`G` to the start and end, `:496` or `:0x1F0` to an offset. `Tab` changes between the hexadecimal and the text column. A click goes to a byte and its column, and the wheel scrolls.
- **46.5 Editing:** `i`, Enter, or a second click on the same byte begins it. Then two digits, or one character in the text column, replace each byte. Escape ends it. Bytes that differ from the file have a color and a ground of their own, 65536 of them at most.
- **46.6 Undo:** `u` and `U` go back and forth through a ring of the last 65536 edits. The two digits of a byte are one edit. A byte that is again as in the file does not count as changed.
- **46.7 Search:** `/` takes text as it is, with its case, or bytes as `/x:4D 5A 90`. `n`/`N` go on to the next and previous one, around the ends. It goes over each byte once (Knuth, Morris, and Pratt), so no pattern makes it slow.
- **46.8 Saving:** `:w`, `:wq`, or the button. Only the bytes that were changed are written, where they are (3.8). If the file is not what was loaded any more, by its size, its time, or its bytes, `:w` refuses, and `:w!` writes over it. Of a file that does not fit into memory only the bytes that are to be written over are compared. `:e` reads it again. `q`, Escape, and closing the window refuse as long as something is not saved; `:q!` drops it.
- **46.9 Inspector:** The bytes from the cursor on as `u8`, `i8`, `u16`, `u32`, and `i32` in both orders, as are `u64`, `f32`, and `f64`, as bits, and as a character of UTF-8. An `f32` or `f64` has the fewest digits that lead back to it, worked out with exact decimal numbers.
- **46.10 Size:** 16 bytes in a row, or 8 and then 4 in a narrow window. In a low one the title goes first, then the inspector from its end.
- **46.11 Formats:** PE32+, PNG, JPEG, Matroska, ZIP, WebAssembly, and PDF are known by their first bytes. Their parts have colors, and a tree beside the bytes has their fields: `t` goes there, `T` hides it, and a click or Enter leads to the bytes. `f` follows an offset to what it points at, and `b` goes back. Nothing in the file is believed: parts end with the file, and depth, work, and the 65536 fields are bounded, so a damaged one gets a tree that says where.
- **46.12 Bookmarks:** `m` sets one on the byte or takes it away, and `[`/`]` go from one to another, up to 64. They last as long as the window.
- **46.13 Left out:** Inserting and deleting bytes, since most binary formats have offsets in them that would no longer be right; selecting, and copy and paste.

## 47 Comparing Files: `userspace/programs/compare`

- **47.1 Start:** `compare <old> <new>` from a terminal, with two files or two folders. It needs both, so the launcher does not list it. It begins at the first change.
- **47.2 Rows:** `rows.odin` makes them from what `lib:diff` marked (26), and knows nothing of a window. In a change the first removed line stands opposite the first added one, and so on; the side with fewer lines stays blank. Both sides share one row number and one column, so they cannot get out of step.
- **47.3 Views:** Side by side from 88 columns on, or else unified, where the added lines of a change stand below the removed ones. `w` switches, and stays at the same lines. With fewer than 72 columns there is only the unified view, until the window is larger again.
- **47.4 What differs in a line:** Words that differ have a stronger ground, and in words that are alike the characters. The words come from the longest common subsequence with weights, so that a few signs in common do not pull the rest out of step.
- **47.5 Ends of lines:** `LF`, `CRLF`, or `no newline` stands behind two lines that differ in it, as nothing else would show why they are not equal.
- **47.6 Keys:** `j`/`k`, `Ctrl+d`/`Ctrl+u`, Page Up/Down, `g`/`G` scroll, `h`/`l` and `0` go sideways, `n`/`p` go to the next and previous change, `z` folds equal lines and Enter one place of them, `r` reads both again, `q` quits. `p` first goes back to the start of a change that begins above the window.
- **47.7 Mouse:** The wheel, the buttons at the bottom, a slider there if a line is too long, and the map at the right: all rows, with removed ones at its left half and added ones at its right. A click or a pull takes the window there.
- **47.8 Limits:** 16 MiB for each file, and a million lines for both. A file with a zero byte, or one that is not UTF-8, is refused; `diff` (7.8) takes these as well. The comparison may take 2^26 steps, about one to three seconds; after that the rest counts as changed (26.2).
- **47.9 Colors:** Grounds are mixed from the theme's background and its colors for errors and success, and the signs `-` and `+` say the same without color.
- **47.10 Isolation:** Two connections, each to one file or folder, and a window (Security 3.8). They are writable where the volume is, and it writes only by `s`.
- **47.11 Merging:** `>` and `<` copy the change to the other side, `u` and `U` take that back and do it again, and `s` saves both sides. All bytes of a file are compared with what was read before it is written over; if something else has changed it, it stays, and `R` reads both again. There is no way to force it. With changes that are not saved `q` refuses, and `Q` drops them.
- **47.12 Folders:** All that is in the two, with what is only in one, and files of one size compared by their bytes, a little at a time. Enter opens two texts, `q` leads back, and `z` hides what is the same.
- **47.13 Left out:** Finding text, typing into the texts, copying whole files between folders, and following a file that changes.

## 48 Character Map: `userspace/programs/glyphs`

- **48.1 Parts:** `blocks.odin` (the blocks, the filter, and how characters lie in lines of cells) knows nothing of a window. `cache.odin` keeps the glyphs that were drawn, `state.odin` what the user keeps. `glyphs.odin` draws and takes the input.
- **48.2 Characters:** All that `lib:font` finds a glyph for in the font that every window is given, asked once at the start for each code up to U+10FFFF. That takes a few hundredths of a second, so `lib:font` needs no way to list them. At most 8192 are kept; the system's font has 1363.
- **48.3 Blocks:** The names and ranges of Unicode's `Blocks.txt`, for the 51 blocks that one of the three fonts has anything of. What is in none of them stands under "Other".
- **48.4 Keys:** Arrows or `h j k l` move, Page Up and Page Down or `Ctrl+U` and `Ctrl+D` by half a window, `g` and `G` to the ends, `[` and `]` from block to block. `y` or Enter copies, `f` keeps the character or forgets it, `t` goes to the next font, and `Tab` into the row of kept and recent ones and back. Escape clears the filter, and without one quits as `q` does.
- **48.5 Mouse:** A click picks a character and a second one copies it. The wheel scrolls and leaves the picked one alone.
- **48.6 Filter:** `/` or a click on the top line. One character finds itself, and so does each one in a text that is not all ASCII, which only a paste can bring. Other text finds a code (`2500`, `U+2500`) or how it begins, and all blocks with it in their name. If a code matches as a whole, that character is picked.
- **48.7 Preview:** Drawn straight from the outline, up to 200 pixels for one em, as a `Renderer` ends at 48. Its frame is the cell of the font with the baseline. A combining mark lies left of the pen, so it is shown on a dotted circle. What has no ink is a small square among the others. The coverage of the characters at the size of the cells, in as much memory as the font needs, up to 8 MiB, of which the oldest goes first, and that of the preview are kept: at the usual sizes a whole font fits. So the pointer, the keys, and the wheel read no outline again, only the first look at a character does. Of several motions in a row only the last counts, and it makes a picture only if another cell is under it.
- **48.8 Copying:** Hands the character to `wm` as UTF-8 (5.9). `terminal` takes only ASCII from a paste, `edit` takes all.
- **48.9 Layout:** The preview is beside the characters, or below them in a narrow window, and left out in a very low one. The buttons go before it does.
- **48.10 Kept and recent:** The row above the characters has up to 32 that the user keeps and the last 16 that were copied. With the font they are in `glyphs.ini` on the first writable volume, as codes, written a second after the last change. Two windows do not undo what the other has kept. Started from a prompt it has no such file, and all of it lasts as long as the window.
- **48.11 Fonts:** JetBrains Mono, Liberation Sans and Liberation Serif, in cells of one size. What the font on show lacks is not in the row, but stays kept.
- **48.12 Left out:** Names of single characters, and copying several at once.

## 49 Paint: `userspace/programs/paint`

- **49.1 Parts:** `tiles.odin` has the memory for pixels, `layers.odin` the layers and how they are put together, `canvas.odin` the strokes and shapes, `fill.odin` filling, `select.odin` and `text.odin` what their names say, and `history.odin` undo and redo. None of these knows of a file. `picture.odin` has the files, `view.odin`, `zoom.odin`, `panel.odin`, and `color.odin` the window, and `paint.odin` the keys and the pointer.
- **49.2 Canvas and layers:** 800x600 pixels for a new picture, and up to 4096 each way and 8 Mi pixels in all for one that is opened. Pixels are in 64x64 tiles from one pool of up to 80 MiB, and a tile that is the same in two places is there once, so a copy of a layer costs nothing until it changes. There are up to 8 layers in a picture of up to 1920x1080, 3 at 2560x1440, and one at 3840x2160, which cannot be faded: a full layer has to find room for a change to all of it. The status line says so when there is no room. `N` adds a layer, `D` copies it, `M` merges it with the one below, `v` hides it, `Shift+Delete` deletes it, Page Up and Page Down go to another, and with `Shift` move it. The side has all of that too, and a slider for how much it covers.
- **49.3 Tools:** By `1`-`9`, or `p b e n r E g i d`: pencil, brush, eraser, line, rectangle, circle, fill, picker, gradient. Also `R` rounded rectangle, `a` arrow, `t` text (`Shift+Enter` begins a line, `T` changes between Sans and Mono), and `m` select. All that draw a line but the pencil have a size of 1 to 81 pixels, by `[` and `]` or the slider, and a softness, by `{` and `}`. `s` switches smooth edges off or on, and `f` fills shapes, or makes the gradient round. With `Shift` boxes are square, and lines go level, upright, or at 45 degrees. The eraser and Delete leave nothing, so that what is below shows.
- **49.4 Pointer:** The brush is painted along the line from each place to the next, so fast moves leave no gaps. A shape is painted while it is pulled, and taken back for the next place (`change_restart`); Escape takes it back for good. The outline of the brush is around the pointer.
- **49.5 Filling:** Colors what is connected over the four sides of a pixel on the layer and is no further from the first color than the tolerance, 0 to 255 (32 unless chosen), by whole spans, never recursive.
- **49.6 Undo:** `u` or `Ctrl+Z`, and `U`, `Ctrl+Y`, `Ctrl+Shift+Z`, or `Ctrl+R` for redo, for painting, selections that changed pixels, and layers: 32 steps. A step keeps the tiles that it replaced, and the oldest steps go first, also when the pool of 49.2 is empty.
- **49.7 Colors:** A square for hue, saturation and value, sliders for red, green and blue, three palettes (`P`), the last 12 colors, and a color for the background, which `x` changes places with. `,` and `.` go through the palette, and `#` takes six hexadecimal digits. The picker, or the right button with any tool, takes the color below the pointer. `c` copies the color as `#RRGGBB`.
- **49.8 View:** `+`/`-` or the wheel zoom about the pointer in 15 steps from 1:8 to 32:1, `0` shows all as large as it fits, `G` draws lines between large pixels, and `h j k l`, arrows, the middle button, or `Space` and pulling move. Larger pixels stay sharp. Smaller ones are averages, so thin lines do not vanish. Transparent parts show a pattern of squares. In a narrow window the side goes away, and `Tab` shows it in place of the canvas. None of this ever changes the picture.
- **49.9 Files:** From the launcher it has `/pictures/` on the first writable volume, and shows a list if there are any. A new picture is `paint-1.png` or the next number that is free. `paint <file.png>` in a terminal, and `e` in `files`, give it that one file, which need not be there yet; `paint` alone in a terminal gives it the current folder. `o` goes back to the list.
- **49.10 Saving:** `Ctrl+S`, or `S` with another name, as PNG with 8 bits for each color, and transparency if there is any, or as JPEG by the ending of the name, on white and with quality 92. Whole or not at all (`Create`, `Write`, `Keep`). No other name than its own is ever written over, and what is damaged stays as it is. A JPEG that was read whole is saved under its own name, and loses a little each time. Files have no layers: the status line says so once, and the program keeps them until it ends.
- **49.11 Leaving:** `q`, Escape, closing the window, and the list ask first if there are changes that are not saved. Going back to the saved state by undo counts as saved.
- **49.12 Isolation:** Its folder or its one file, and the clipboard (Security 3.8). `files` has no clipboard to pass on, so a picture that it opens cannot copy colors, and says so.
- **49.13 Selecting:** `m` and pulling selects a box, and `Ctrl+A` all. What is painted then stays inside of it. Pulling it, or arrows (with `Shift` by 10), move what is in it; `H` and `V` flip it, `<` and `>` turn it by a quarter, or the whole layer if nothing is selected. It floats meanwhile, so no step loses pixels, until Enter, `Ctrl+D`, or another tool. `Ctrl+C`, `Ctrl+X`, and `Ctrl+V` use the picture on the clipboard (5.22): what is pasted floats too, and in the list it begins a new picture of that size. Escape ends what is being pulled, then the selection, and only then the program.
- **49.14 Left out:** Selections of other shapes, turning by any angle, stretching, cropping, other sizes for new pictures, and files with layers.

## 50 Reader: `userspace/programs/read`

- **50.1 Files:** `read <file>` shows PDFs, Markdown (`.md`, `.markdown`), EPUB books, and plain text, which are known by their name or by how they begin. In `files`, `.pdf`, `.md`, `.txt` and `.epub` open in it, and `v` reads any file. It gets that one file, read-only, a window, and the clipboard (Security 3.8). Started by itself it lists the files of `documents/` on the first writable volume, and `o` comes back to that list. Either way it also gets `read_state.ini`, which it can write (50.17).
- **50.2 One model for text:** `plain.odin`, `markdown.odin`, and `xhtml.odin` all turn a text into the blocks of `book.odin`: a kind, a level, a range of the text, and spans of emphasis, code, and links. Wrapping, search, and the window know only those. None of these files knows of a window. A PDF is shown page by page as `lib:pdf` draws it (55).
- **50.3 Lines:** Liberation Sans, and JetBrains Mono for code and tables, at most 36 times as wide as the letters are high, in the middle of the window. They are made anew when the window or the size of its text changes, and the place in the text stays. Only every 64th line is remembered, so there is no limit for how many there are. Breaks are at spaces, behind dashes between words, and within words that are longer than a line. Leaning letters are the upright ones, slanted, and strong ones are drawn twice. The columns of a table stand below each other as far as they fit (16 columns, 512 tables).
- **50.4 Keys:** `j`/`k`, arrows, and the wheel scroll, `h`/`l` move a page that is wider than the window, `Space`/`Shift+Space` and Page Down/Page Up go by windows, `Ctrl+D`/`Ctrl+U` by half of one, `g`/`G` to the ends, and `:` and a number to a page. `+`, `-`, `0`, and `Ctrl` with the wheel zoom, `s` fits the width and `a` the whole page. `Tab` shows the contents, with `j`/`k` and Enter, or a click, to go to an entry; in a narrow window they take the place of the text. `[` and `]`, Backspace, or `Alt` with Left and Right go back and forward through the last 64 jumps. `i` turns dark into light and leaves the hues, `r` reads the file again. Escape ends a search or what is selected, and then quits, as `q` does. `d` shows two pages side by side, the first alone as a cover unless `D` turns that off; a window that is too narrow for two shows one. `t` shows all pages as small pictures, to choose with the arrows and Enter or a click. `m` and a letter set a mark, `'` and a letter go there, and `''` goes back to where the last jump began. There are no buttons: the bar has the name, the pages in sight, such as `[2-3/20]`, and the zoom. Scrolling glides, and most of the way takes a tenth of a second.
- **50.5 Search:** `/` goes to the first match while it is typed, then `n` and `N`, with `lib:pattern` and smart case as in `edit`. A match lies within one paragraph, or on one page, where the end of a line counts as a space. A search in a text gives up after 2 seconds. In a PDF it goes on a page at a time, with the number of the page in the bar, and any other key can be used meanwhile. The bar counts all matches, `3 / 14`, in slices of 8 ms, and says `counting` until it is done; it stops at 65,536 matches in a text, or after a minute of work. The match that was gone to is brighter than the others and comes to the middle.
- **50.6 Plain text:** An empty line ends a paragraph. Its lines are joined again if they were wrapped: the longest has 50 to 85 characters, and a line ended only where the next word had no room. Verses, tables, and indented lines so stay as they are. A paragraph of one line such as `Chapter 4` or `PART II` is a heading. Bytes that are no UTF-8 are taken for Windows-1252; UTF-16 and files with a zero byte are refused.
- **50.7 Markdown:** CommonMark 0.31.2, checked against another reader of it, with the tables of GitHub. Of HTML only known tags and comments are left out, so `List<Item>` stays. A link shows its text and not where it leads, and a picture what it is called.
- **50.8 EPUB:** `lib:zip` reads the archive, `container.xml` names the package document, and its spine gives the order of the chapters (EPUB 3.3, 4.2.6.3.1 and 5.7.1). Addresses are decoded and followed within the archive only. A chapter without a heading is in the list of headings with its first words. Pictures, styles, and scripts are left out. The rows of a table are lines with `│` between the cells.
- **50.9 XML:** `lib:xml`, which drawings (69) use as well, hands out tags and text one after another, never recursive, in a time that grows only with the length. What cannot be a tag is text. Lists and quotes move a block in down to 32 levels, and by at most 32 columns.
- **50.10 Limits:** 8 MiB of text, 262,144 blocks, and as many spans; for a book also 8 MiB for a chapter, 64 MiB unpacked, 4096 parts, and 4 MiB for the list of files. The bar says so if the end is missing for that, and how many chapters are missing or damaged; the rest can be read. Behind the last span the text is plain, and behind 4096 headings none are listed.
- **50.11 Encryption:** A book is refused if `encryption.xml` names anything but fonts that are only hidden (EPUB 3.3, 4.4.5).
- **50.12 Left out:** Following links in Markdown and books, pictures in them, cells of a table that wrap within their column, footnotes and links of Markdown that are defined elsewhere, UTF-16, printing, notes in a PDF, and forms.
- **50.13 Following the file:** `exfat` tells of changes (3.7), and 40 ms after the last one the new version is loaded into a second document. Only when it is ready does it take the place of the first, at the same page, or at the same paragraph of a text, with the same zoom. The bar says `reloaded` and lights up for 0.7 s, and the marks and the count of matches follow the new version. If it cannot be read, the old one stays with `reload failed` in the bar, and `read` tries again twice a second for 10 seconds. The same bytes again change nothing. So it can stand beside an editor and a program that makes a PDF.
- **50.14 Pages:** What was drawn is held in tiles, one for a page, or one for each strip of a page that is larger. They are parts of up to 5 slabs of 10 MiB, or 8 if the screen needs them, each split into up to 64. The small pictures of `t` use them too. Those in sight are drawn first, then the next page and the one before. The least recently seen goes first, but none in sight. While a tile is missing an old one of that page stands in for it, stretched, or white. Each page has a thin edge, as in the light theme it is as white as the window. A page in work does not stop the window: scrolling goes on over what is there, and any other key ends the drawing and is taken at once.
- **50.15 Selecting:** The mouse selects from letter to letter, across paragraphs and pages, and `Ctrl+C` copies up to 64 KiB. In a PDF the letters are those of 55.6 in the order of the file, so columns can come out mixed if the file has them so. A click on a link of a PDF goes to its page; an address outside the file is only shown in the bar.
- **50.16 Memory:** At most 112 MiB are taken, counted before each step, of the 128 MiB of a program. A new version of a PDF needs room beside the old one, for which the tiles go. If that is not enough the reload fails, so a PDF of more than some 30 MB can be read, but does not follow its file.
- **50.17 Where a document was left:** `read_state.ini` on the first writable volume has the place, the zoom, one or two pages, and the marks of the last 100 documents, by their whole path, so one that is renamed starts anew. It is written 2 s after the last change and at the end. Numbers out of range are clamped or passed over. Without the file, as in the tour of `guide`, all of it lasts as long as the window.

## 51 Map Viewer: `userspace/programs/maps`

- **51.1 Parts:** `mercator.odin` turns places into pixels and back, `cache.odin` says which tiles stay in memory, `pins.odin` reads and writes lines of `pins.txt`, `goal.odin` reads places that are typed, `sphere.odin` measures. `fetch.odin` asks the server, and `store.odin` keeps what it gave (51.15). None of the first five knows of a window or a file. `folder.odin` has the files, `maps.odin` the keys and the mouse, `view.odin` the window.
- **51.2 Tiles:** `<z>/<x>/<y>.png`, `.jpg` or `.jpeg` in `/maps/` on the first writable volume, or in the folder that a terminal is in. This is the layout of [OpenStreetMap](https://wiki.openstreetmap.org/wiki/Slippy_map_tilenames), with y from the north. A tile has 256x256 pixels and at most 1 MiB, and what is in it counts, not its name. One that is missing, damaged, of another size, or not readable is shown as such, with its number. Without any level, and without a server (51.15), the window says how the folder has to look.
- **51.3 Projection:** Spherical Mercator, so the map ends at 85.0511 degrees north and south, where the world is a square. It goes around to the east and west for ever. A pin further north or south is at the edge.
- **51.4 Levels:** The folders 0 to 22 that are there, and 0 to 19 of the server; zooming goes to the next one of them. The point below the pointer stays where it is, or the one in the middle for keys. The map starts at 40 N 10 E, or without the server in the middle of what the lowest level has, at the first level that fills the window from top to bottom.
- **51.5 Memory:** One block with room for the decoded tiles (16 MiB at 1280x800), and one buffer for a file and each decoder; no tile makes memory of its own. A window with more tiles in sight than 1280x800 gets a larger block in place of it, a third more than it can show, up to 200 tiles (50 MiB). The least recently used tile goes first, but never one in sight. So if even that is too few, the tiles at the edge stay as coarse as in 51.6, and nothing is loaded over and over. Bad and missing tiles are remembered too, until `R`.
- **51.6 Loading:** At most 4 tiles or 15 ms between two pictures, the nearest to the middle first. Meanwhile the part of a higher level stands in for a tile, if one of the six above it is in memory, or the tiles of the level before. After a jump one from two levels above comes first. Once all in sight is there, the tiles around it and those of the next level above are loaded as well, but only from the disk.
- **51.7 `pins.txt`:** A line for each pin: latitude, longitude, and a name, which can be missing. Degrees with a point, north and east above 0. `#` begins a comment. At most 256 KiB, 512 bytes in a line, and 4096 pins:

```
51.50740 -0.12780 London
```

- **51.8 Adding a pin:** `a`, or the right mouse button, and then its name. It goes to the end of the file, which is read again first and then saved as a whole. All else stays byte for byte, also lines that are not understood. A file that is too large or cannot be read is never written. Nothing else is remembered on the disk but the tiles of 51.15.
- **51.9 Keys:** `h j k l` or arrows move the map, with Shift by half a window, `+` and `-` zoom, `g` goes back to the start, `G` to the deepest level, `p` and `P` to the next and the previous pin, `d` deletes the chosen one after a question, `/` goes to a place, `m` measures, `R` reads everything again, `q` quits. The mouse drags the map, zooms with the wheel, and chooses a pin by a click. The bar has the place below the pointer, or in the middle after a key, and the tile that it is on.
- **51.10 Attribution:** Whoever shows tiles made from OpenStreetMap data has to [credit it](https://www.openstreetmap.org/copyright), as its license, the ODbL, asks. The first line of `attribution.txt` in the folder, up to 120 bytes, is shown at the bottom left of the map all the time, where the raven does not cover it: `(c) OpenStreetMap contributors`. Without that file it is `© OpenStreetMap contributors` while the server is used, and a click on it tells where the license is and where to report mistakes. Without either there is no such line, as the program cannot know whose tiles they are.
- **51.11 Isolation:** Its one folder, a window, and the network (Security 3.8 and 3.30).
- **51.12 Left out:** Another tile server, fetching an area ahead for later, vector tiles, MBTiles and other archives, tiles of 512 pixels, y from the south (TMS), several layers, routes and GPX, and changing a pin (use `edit`).
- **51.13 Going to a place:** The cross goes there, also where a low level cannot have it in the middle, and `a` and `m` mean exactly that place until the map moves. `/` takes degrees with a point or with minutes and seconds, `geo:` addresses, those of openstreetmap.org, tiles as the bar shows them, or a part of the name of a pin.
- **51.14 Measuring:** `m`, and then clicks or Enter, up to 64 places; Backspace takes the last one back, and `m` or Escape ends it. Lengths are great circles on a sphere, up to 0.5 % off. The scale at the bottom left holds for the middle of the window.
- **51.15 Tiles from the network:** What is in sight and not in the folder comes from `https://tile.openstreetmap.org/<z>/<x>/<y>.png`, by its [policy](https://operations.osmfoundation.org/policies/tiles/): at most 4 at a time, the nearest to the middle first, once the map has been still for 120 ms, and never one that is out of sight; what leaves the window meanwhile is cancelled. `User-Agent` names the program. A tile is asked for again only when the time that the server gave it is over (7 days if it gave none, 30 at most), with its `ETag`, and the old one is shown until then. Three dots mark those on their way, over the part of a higher level. After a failure `Offline` is in the bar, and one tile at a time is tried again after 2 seconds, then twice as long up to a minute. If the server refuses, nothing more is asked until `R`. What came is kept as `<z>/<x>/<y>.png`, up to 4096 tiles and 128 MiB, and those fetched longest ago go first, also when the disk is full. The list of them is `tiles.idx`: a header of 16 bytes and 80 for each tile. Only files on that list are ever replaced or deleted, never your own. Tiles are kept only in a folder with the name `maps`, as a terminal hands over whichever folder it is in. If `attribution.txt` names somebody other than OpenStreetMap, nothing is fetched, so that two maps are never mixed.

## 52 Changing pictures: `userspace/programs/img`

- **52.1 One step for each start:** `img <verb> <in> ... -o <out>`: `info`, `crop`, `resize`, `rotate`, `flip`, `pad`, `border`, `overlay`, `montage`, `annotate`, `adjust`, `blur`, `sharpen`, `invert`, and `convert`. `<in>` can be all that `lib:image` reads, or an SVG (52.10). The ending of the new name says if it is a PNG or a JPEG (`--quality`, 85 unless given). It is a program of its own (22.10), so that `tools` does not carry the decoders.
- **52.2 Whole or not at all:** The new file takes its place once it is complete (3.3), so `<out>` may be `<in>`. A damaged picture is refused, as nobody would see the damage in what comes out; `info` tells what is wrong and ends with code 1.
- **52.3 Memory:** The picture is loaded whole, and what comes out is made a row at a time. So a step on the largest picture (17.7) needs little more than showing it. Only `overlay` holds two, and ends if they do not fit together. `montage` holds what it makes and one of its pictures at a time.
- **52.4 Sizes:** A side that shrinks takes the mean of what each new pixel covers, one that grows goes in a straight line between the middles of two pixels. Both in sRGB numbers, as most programs do. `--fit` keeps the proportions inside the given size.
- **52.5 Transparency** stays in a PNG, and counts in `resize` and `overlay`. A JPEG has none, so white is put behind it.
- **52.6 Numbers below zero** look like options: `img overlay a.png b.png -o c.png -- -20 -10`.
- **52.7 Left out:** Several steps at once (each writes a file for the next), turning by other angles, reading from a pipe, and copying JPEG blocks without decoding them, so each step on a JPEG loses a little.
- **52.8 `blur`** weighs the pixels around each one by a bell curve, first along the rows and then down the columns, which is the same as both at once and far less work. `--radius` is 4 unless given, and at most 100. Colors count by their opacity, so nothing bleeds out of transparent places. Only the rows that the radius reaches are kept. **`sharpen`** adds what a blur of radius 3 takes away. **`invert`** turns the colors around and leaves the transparency. **`border`** `<px> <color>` puts a frame around the picture.
- **52.9 `montage`:** `img montage <files...> --cols <n> [--gap 8] -o <out>` puts up to 15 pictures into one, in rows, so that somebody can look at all of them at once. A column is as wide as its widest picture and a row as high as its highest, on white. If the whole would have more than 8 million pixels, or fewer if a large picture needs the room, all get smaller by the same part.
- **52.10 SVG:** `lib:svg` (69) draws it once, at the size it asks for or that `--width` and `--height` of `convert` say; one of them alone keeps the proportions. At most 16 million pixels. The other kinds of pictures refuse these options and point to `resize`.

## 53 Changing videos: `userspace/programs/vid`

- **53.1 One step for each start:** `vid <verb> <in> ... -o <out.mkv>`, a program of its own like `img` (52.1), for files that `lib:mkv` reads (33.1): `info`, `trim`, `concat`, `frame`, `frames`, `crop`, `resize`, `speed`, `mute`, `audio`, `fade`, `sheet`, and `gif`. Times are in milliseconds.
- **53.2 Without loss:** `trim`, `concat`, `mute`, and `audio` copy the pictures as they are, and so does `speed`, which only changes when they are due. `trim` starts and ends at any picture, as each of MJPEG stands for itself (33.12). `crop` and `resize` decode and encode each picture anew (`--quality`, 85 unless given), and `fade` those that change.
- **53.3 Sound:** `trim`, `concat`, and `mute` never decode it. `speed`, `audio`, and `fade` write it as 16-bit PCM with 48 kHz, which every player knows and costs no time. `speed` changes the pitch with it, as a tape does.
- **53.4 `concat`** takes files whose pictures have the same size and whose sound is of the same kind, and says which one differs. Where the sound of one is shorter than its pictures, the next still begins with its pictures.
- **53.5 `frame`** writes the picture nearest to a time as a PNG or JPEG, to look at. **`frames`** makes a video of all PNG and JPEG files in a folder, in the order of their names (`2` before `10`), which must have the same size.
- **53.6 Whole or not at all:** As for `img` (52.2): `<out>` may be `<in>`, and a damaged file is refused. `info` tells what is wrong and ends with code 1.
- **53.7 Left out:** Several steps at once, other codecs, stretching sound without changing its pitch, mixing sounds, fading from one video into another, and more than one track of each kind: only the first of each is taken.
- **53.8 `sheet`:** `vid sheet <in> [--cols 4] [--rows 3] -o <out.png>` shows a whole video in one PNG or JPEG: it is cut into as many parts of the same length as there are places, and each place has the picture from the middle of its part, with its time below. Pictures are 320 pixels wide, or less if the whole would have more than 8 million. Only those that are shown get decoded.
- **53.9 `gif`:** `vid gif <in> [--fps 10] [--width 480] -o <out.gif>` writes [GIF89a](https://www.w3.org/Graphics/GIF/spec-gif89a.txt) that begins again for ever, without the sound. Each picture has a palette of its own with 255 colors, found by cutting the box of colors that is wrong by the most until there are enough. The 256th leaves what is there: only what has changed is written, and nothing at all if nothing did. The times are rounded one by one to hundredths of a second, so the errors do not add up. At most 50 pictures a second, as many programs show faster ones slowly, and 4 million pixels. *(Trade-off: no dithering, so soft gradients get steps, but still areas stay still and files are smaller.)*
- **53.10 `fade`:** `vid fade <in> [--in <ms>] [--out <ms>] -o <out.mkv>` comes out of black and silence and goes back into them, in a straight line. The pictures between are copied as they are. One that stays for long, as in recordings (54.2), becomes one every 40 ms while it fades, and the last is all black. A first pass finds the end, so nothing is held in memory.

## 54 Recording: `userspace/programs/record` and `userspace/programs/rec`

- **54.1 Two ways:** `record` writes what is seen and heard to a file until it is told to stop, or keeps the last seconds in memory, from which a replay can be saved after something has happened. Both can run at once. Nothing of it runs before `record` is open, and it takes the memory for pictures (28 MiB with the sound) only while one of the two is on.
- **54.2 Pictures from `wm`:** `record` wishes for one, and `wm` writes it into memory that both share as soon as something has changed since the last. So a screen on which nothing moves costs nothing, and the file has pictures of varying length. `wm` never waits. It makes the picture smaller if the screen is higher than `max_height`, taking the mean of what each new pixel covers, and draws the pointer into it if that is wished for.
- **54.3 Keeping:** Each picture is encoded at once as a JPEG of its own (17.11) into a ring of 16 MiB. Beyond the wished seconds the oldest go, and earlier if the ring is full: large pictures full of movement at a high quality can fill it before. The one that was on the screen when a replay begins stays, however old. A picture that would replace one still to be written is left out and counted as lost.
- **54.4 Files:** Matroska with MJPEG and 16-bit mono sound at 48 kHz (section 33), copied from the ring without encoding again. They go to `videos/` on the first writable volume, named by the time in UTC: `rec_YYYY-MM-DD_HH-MM-SS.mkv` or `replay_...`. A name that is taken gets a number, or an error if the user has chosen it. A file appears there only once it is whole (3.3). If the disk is full, it keeps what fitted, which `play` can show and `vid trim` can repair. Closing the window ends a recording properly.
- **54.5 Sound:** It comes from `audio` (6.5) and is 100 ms behind, so the pictures wait for it. Muted, the file has silence. Without a sound card it has only pictures. The knob on the meter, `-`, `+` and `0` change how loud it is in the file, by up to 20 dB, and never what is heard. It is never cut off at the top: before a peak the gain goes down within one block of 5 ms, and comes back slowly. A replay has the gain from when the sound came in.
- **54.6 Source:** The whole screen, or a part that is chosen as for a screenshot (5.16). Both can change only while nothing is kept, as all pictures of a file have one size. If the display changes its size, the recording ends there.
- **54.7 Options** are in `[capture]` of `settings.ini` (39.1). `settings`, `record`, `browse` and `guide` each keep the lines of the others.
- **54.8 Orders:** `rec status`, `start`, `stop`, `replay on|off`, and `save [name]` go to `wm`, which hands them on, one at a time, as it does for `Super+Shift+R` and `Super+Alt+R`. `start` and `replay on` open `record` if it is closed, and `stop` and `save` wait for the file. The count of `countdown` is only for the button and the key in the window: an order begins at once. This needs the right `record` (Security 3.18).
- **54.9 Speed:** One processor encodes all pictures, so `fps` is what is reached at most. In QEMU without acceleration one of 1280×800 takes about 60 ms.
- **54.10 Clips:** Each file in the list has a button that opens it in `play`, where a part can be cut out (28.11).
- **54.11 Left out:** How much room the disk has, as no request tells it, microphones, sound of single programs, several sources in one picture, streaming, and codecs that use what pictures have in common: files are larger, but every picture can be cut at, and encoding stays simple.

## 55 PDF: `userspace/lib/pdf` and `userspace/programs/pdf`

- **55.1 Shape:** ISO 32000-1. `open(d, bytes, memory)` takes the whole file and one block of memory; everything about a file is in its `Document`, nothing is global, so a reader can open a new version while the old one is on show. The bytes are never changed. The library knows no window, no file and no `ipc`.
- **55.2 Objects are read in place:** A `Value` is a piece of the file, and what is in it is found by going through its text again. *(Trade-off: a dictionary is searched from its start each time, but nothing is built, freed or limited in number.)* Object streams (7.5.7) are unpacked into a ring that is a quarter of the memory. A value from there is good until about half of the ring was filled again; `hold` makes a copy for longer.
- **55.3 Finding objects:** By the tables and streams of the file (7.5.4, 7.5.8), and an object only counts if its own number stands in front of it. The first one that does not, or a file without tables, leads to one search through all of the file for `12 0 obj`, where the last one with a number wins. The length of a stream only counts if `endstream` is behind it.
- **55.4 Filters (7.4):** Flate, LZW, ASCII 85, ASCII hex, run length, and the predictors, each a stage that pulls from the one before. What was good before a damaged place counts. DCT, JPX, JBIG2, and CCITT come out as they are, with a `Codec` that says so: the first is for `lib:image`.
- **55.5 One walk:** `page_walk` goes through what a page draws, forms within forms and what annotations look like, and tells a `Device`. Text uses it, and whatever draws a page has to use it too, so that a letter is found where it is seen.
- **55.6 Text:** `page_text` fills a list of letters, each with its box in points from the top left of the page as it is shown, already turned. The order is that of the file. Blanks and ends of lines are made up from the gaps: more than 0.15 of the size along the line, or 0.6 across. Ligatures come apart, radicals become ideographs, and Hebrew and Arabic words that are painted from the left are turned around, all so that a search finds them. A letter that the file does not name is U+FFFD.
- **55.7 Letters (9.10.2):** From `ToUnicode`, else from the encoding and the names of its glyphs. The widths of the standard 14 fonts are in the library, as files leave them out; `NOTICE.txt` says where they and the names are from.
- **55.8 Places:** `outline_next` and `link_next` hand out one entry at a time, with the title or address in a buffer of the caller. Named destinations are looked up in both the old dictionary and the tree of names. An address on the web is only reported: following it is up to the caller.
- **55.9 Limits:** Each call has a budget of work, about a byte that is read or unpacked for each: 512 MiB to open a file, 256 MiB for a page. After that every object is missing and every stream over, so it ends with `Too_Complex` and what there is so far. Also 1,048,576 objects, 65,536 pages, 12 forms and 128 states one within the other, 128 KiB for one operator with its operands, and 1 MiB for an object stream (a sixteenth of the memory). 16 MiB of memory is good for files of up to about 700,000 objects; 4 MiB is the least.
- **55.10 Encrypted files** open by themselves if the password is the empty one, with RC4 or AES-128 (7.6.3, revisions 2 to 4). What they ask their readers not to do is not enforced. `pdf` takes no other password, and AES-256 is not read. *(Trade-off: many published specifications are locked like that only against copying, and could not be read at all.)*
- **55.11 Left out:** Signatures, JavaScript, forms as something to fill in, layers that are switched off (8.11), the replacement text of tagged files, and `UserUnit`. The old encodings for Chinese, Japanese, and Korean (all of Table 118 whose names do not say Unicode) have no letters.
- **55.12 `pdf`:** `pdf info <file>`, `pdf toc <file>`, and `pdf text <file> [pages]`, with pages such as `3`, `2-5`, or `7-`. `pdf render <file> <page> [--dpi 150] -o <out.png>` draws a page, in bands of 12 MiB, so that a large one needs no more memory. There are also `search` (55.19), `images` (55.20), `merge`, and `split` (55.21). A program of its own (22.10) that puts out plain text, so `pdf text 1:/a.pdf | grep word` works, and the bridge can `call` it. `toc` has the number of the page in front. Between two pages of `text` is an empty line. If a page ends early for a limit, its text up to there comes out, and then the tool fails, so that `>` keeps no half of a file.
- **55.13 Isolation:** It gets the files that are named, read-only, the file or folder behind `-o`, and two pipes. Files of up to 72 MiB, and 262,144 letters on a page.
- **55.14 Drawing:** `page_render` draws a page, or the part of it that the surface shows, at any scale. It is a second `Device` of the walk (55.5). It needs memory of its own: 24 MiB is good, 12 MiB the least. That holds the edges of paths (18.5), masks of clips, font programs, one picture, and 4,096 glyphs as pixels, at quarter steps of a pixel. When fonts and clips need the same place, the fonts go and are read again. `stop` is asked again and again, so that a reader can answer a key while a heavy page is drawn.
- **55.15 One surface:** All is painted right onto the page. For a transparency group (11.4) that needs it, and for a fill with its stroke (11.7.4.4), the pixels below are kept, the parts are drawn over them, and then both are mixed. *(Trade-off: that takes only the memory of the area, and no second page. If there is not even that much, each part takes the opacity of the group for itself, and they show where they lie over each other.)* A soft mask becomes part of the clip. The blend modes that take each color for itself work; the four others count as Normal.
- **55.16 Fonts that are not in the file:** Helvetica is Liberation Sans, Times Liberation Serif, and Courier JetBrains Mono, each glyph stretched to the width in the file, so that lines end where they should. `Fonts` hands in their bytes. They have no bold: the outline is drawn four times, a bit apart. Nor an italic: Times is slanted, the others stay upright. Signs of Symbol and ZapfDingbats that they lack are empty boxes.
- **55.17 Colors:** An ICC profile counts as the colors of the screen with as many parts. `CalGray` and `CalRGB` go by their gamma and primaries (8.6.5), unless those are the ones of sRGB. CMYK goes by a table of what full inks look like on paper, which is a guess at common print; black is black.
- **55.18 Stand-ins:** Axial and radial shadings are drawn. One by a function of the place, and all meshes, are one color from their middle. A picture that cannot be read is a gray box: JPX, JBIG2, CCITT, and JPEG in CMYK (17.10).
- **55.19 `pdf search <file> <pattern>`** prints each line that matches as `page:line: text`, with the lines counted as `pdf text <file> <page>` has them, and at most 160 bytes around the match. The pattern is one of `lib:pattern` (16). Capitals and small letters are the same, unless it has a capital. The code is 1 if nothing matches. Words that go on in the next line are not found.
- **55.20 `pdf images <file> -o <folder>`** writes each picture once, as `p012_1.jpg` or `.png`, by the page that names it first, also those within forms and patterns. A JPEG is copied as it is in the file, without its mask. The others are decoded a row at a time, with masks as transparency; CMYK goes by the plain rule of 10.3.5. JPX, JBIG2, CCITT, `Lab`, `Separation`, and `DeviceN` are left out with a word on why. So are those of an encrypted file whose table of colors is a string. Pictures right within the content of a page (8.9.7) and in annotations are not looked for.
- **55.21 `pdf merge <files...> -o <out.pdf>` and `pdf split <file> <pages> -o <out.pdf>`:** Each object is written as soon as something refers to it, with a new number, and at the end the table with the place of each (7.5.4). So what no page needs stays behind, and only one input is in memory. Streams are copied as they are, and objects come out of their object streams. All pages are right below one node, and get what they had from those above (7.7.3.4). Links to pages that are left out lead nowhere. `split` keeps the layers as they are; `merge` puts those of all files together, and what was off stays off, but their groups and automatic states go. Title and author are those of the first file that has any. `<out>` may be one of the inputs. An encrypted file is refused, as its streams would be copied still encrypted. Table of contents, named destinations, forms to fill in, article threads, and tags are lost, as they belong to a whole document. At most 1,048,576 objects and 131,072 pages.

## 56 Finding files: `userspace/lib/walk` and `userspace/programs/find`

- **56.1 `find`:** `find [dir] [-name <glob>] [-grep <pattern>] [-type f|d] [-size [+|-]<n>[k|M|G]] [-maxdepth <n>] [-sort size|name|time]` prints the paths below a folder, or the current one, that fit all that is asked. In a glob `*` is any characters and `?` one, and letters match in either case, as on the disk. `-grep` takes the patterns of `grep` (`lib:pattern`) and names each file that has a matching line. The code is 0 if anything was found, 1 if not, and 2 if a part could not be read or did not fit, after all the rest was printed.
- **56.2 Long options:** One dash is enough for them, for `find` as its users know it. A word that names no long option as a whole is still read as letters.
- **56.3 `lib:walk`** goes through folders near to deep, without recursion: folders that wait stand in a ring, and each is read as a whole before its names are handed out, so its user can open files between two of them on the same connection. The memory is the caller's. What has no room, and more than 1,048,576 entries, is left out and said to be missing.
- **56.4 Isolation:** `find` gets the one folder, read-only, and two pipes.
- **56.5 Left out:** Conditions on time, `-exec` (a pipe does most of it), and lines longer than 64 KiB, which are cut there.
- **56.6 `-size`** counts files only, to the byte: `+100k` is more than 102,400 bytes, `-2M` less than 2 MiB, and a number without a sign just that many. *(GNU `find` rounds up to whole units first, so that its `-1M` finds only empty files.)* **`-maxdepth 1`** is only what is in the folder itself, and what is deeper is not read.
- **56.7 `-sort`:** The largest or the newest first, or by name as in `files` (`2` before `10`); those that are alike go by name. Nothing is printed before the end then. The list has 32 MiB, which is good for some 300,000 paths. If there are more, those that were found first are sorted and printed, and then the tool fails with a word on it.
- **56.8 Colors:** Folders are blue if it stands alone at a prompt in a window (9.16). Through a pipe, into a file, and for `bridge` it is always plain text.

## 57 Addresses: `userspace/lib/url`

- **57.1 `parse`:** Takes an `http` or `https` URL apart into host, port, and path. Without a scheme it is `http`. Names of users in it are refused, as RFC 9110, 4.2.4 wants.
- **57.2 `resolve`:** Where a reference leads from a base (RFC 3986, 5.2), without `.` and `..`. Characters that no URL has, such as spaces, are written as `%20`, as many servers send them.
- **57.3 `same_origin`:** Whether two share scheme, host, and port, for whatever has to stay with the server it was for.

## 58 Asking servers: `userspace/programs/http`

- **58.1 `http`:** `http [-X method] [-H field] [-d text | --data-file file | --json json] [-b file] [-c file] [--retry n] [-i] [-L] [-o file] <url>`. The words are those of `curl`. A body makes it a POST of the type `application/x-www-form-urlencoded`, unless `-X` or a `-H` says otherwise. `-H` can come many times.
- **58.2 Codes:** An answer such as 404 is an answer: it is printed, and `-i` shows the status. Only a request without an answer fails, or one whose answer is cut short, and then `-o` leaves no file.
- **58.3 Isolation:** It gets the network for pages, two pipes, and the files of `-o`, `--data-file`, `-b`, and `-c`. All parsing of what servers send is done in `net`.
- **58.4 Left out:** Other methods, forms with files, and names with passwords in a URL.
- **58.5 Cookies:** `-b <file>` sends those in a file, and `-c <file>` writes all there are at the end, old and new, by the rules of `lib:cookie` (domain, path, `Secure`, and end). Both can name the same file, and one that is not there yet is empty. It has the format of `1:/cookies.ini`, so `-b 1:/cookies.ini` is logged in as `browse` is. Cookies that end with the browser are kept too, as a login would be of no use otherwise; `browse` passes over those. With `-H 'Cookie: ...'` only that is sent. *(Trade-off: whoever can read the file is logged in as well.)*
- **58.6 `--json`:** `{name:bob,age:5,tags:[a,b]}` becomes `{"name":"bob","age":5,"tags":["a","b"]}`: a word that JSON knows stays what it is there, any other is a text, and quotes make a text of anything. Strict JSON goes out as it was typed. What comes out is checked by `lib:json` before anything is sent. It is a POST with `Content-Type` and `Accept: application/json`, unless `-X` or `-H` says otherwise. A word with a space, a `;`, or a `|` in it needs the quotes of the shell too (70.2).
- **58.7 `--retry <n>`:** Up to so many tries more, if there was no answer for whatever reason, or if it was 408, 429, or 5xx. It waits 1, 2, 4 seconds and so on, 60 at most, or as long as `Retry-After` says; if that is more than 60, the answer counts. Nothing of a failed try is put out, and an answer that breaks off is not tried again, as a part of it is out already. *(Trade-off: as with `curl`, this repeats a POST too, which RFC 9110, 9.2.2 leaves to whoever knows that it does no harm: here that is who types it.)*
- **58.8 Moves and progress:** With `-L` it goes to where the page has moved itself, up to 5 times, by the rules of 4.13, so that each step can set and get cookies. With `-o`, alone at a prompt in a window, a line shows how far the file is, and its size at the end. On such a screen an escape in what a server sends is shown as a dot, so that only tools have colors.

## 59 Other machines: `userspace/lib/ssh`, `userspace/programs/ssh`

- **59.1 `ssh`:** `ssh [-p port] [-i key] [-t] [user@]host [command]`. Without a command it is a shell with a screen of xterm (9.14). With one, its output goes through the pipe like that of any tool, its exit code is the code of the line, and what comes in front of it is its input. `-t` gives a command a screen too.
- **59.2 Protocol:** SSH 2 (RFC 4251 to 4254), with one key exchange (Curve25519 with SHA-256), three ciphers (ChaCha20-Poly1305, AES-256-GCM, AES-128-GCM), host keys of three kinds (Ed25519, ECDSA P-256, RSA with SHA-256), the strict key exchange that stops the Terrapin attack, and new keys after each GiB. `lib:ssh` does no input or output: it takes bytes and returns events and bytes, so all of what a server sends is parsed in a program that has one connection and one folder.
- **59.3 Who is it:** The first time a host is seen, its fingerprint is shown and a person has to say yes; where nobody can, only `--accept` goes on. The key is then kept in `1:/.ssh/known_hosts`. A host that shows another key than before is refused, and there is no option against that: its line has to be taken out by hand.
- **59.4 Logging in:** With the Ed25519 key of `-i` or `1:/.ssh/id_ed25519`, or else with a password, which is asked for up to 3 times and never shown. There is no option for one, as lines are kept in the history.
- **59.5 `scp`:** One file, there or back: `scp file user@host:path`, or the other way around. It speaks to the `scp` there; a server with only SFTP is of no use to it. No folders, times or rights. A copy that breaks off leaves the old file here as it was, but not at the other end.
- **59.6 `ssh-keygen`:** Makes `id_ed25519` and `id_ed25519.pub` in the format of OpenSSH, and shows the line for `authorized_keys`. It never writes over a key.
- **59.7 Left out:** Forwarding of ports, agents and windows; certificates; compression; keyboard-interactive; keys with a passphrase; names in `known_hosts` that are hashed; and everything with SHA-1. `-L` would need the right to listen (4.2).
- **59.8 Other names:** `1:/.ssh/config` is written as for OpenSSH: `Host` with patterns (`*`, `?`, and `!` for not), and below it `HostName` (`%h` is the name that was typed), `User`, `Port`, and `IdentityFile`. The first value that fits wins, and what is typed counts before all of them. Then `ssh box` is enough, and `scp` takes `user@box:path`, where the `user@` tells that it is no file here. A key has to be in `1:/.ssh`, as `ssh` can read nothing else: `~/.ssh/work` or only `work`. `known_hosts` has the real name of a host. All other settings are passed over, so `Include` does nothing, and what is below a `Match` other than `Match all` does not count. A line that makes no sense ends the program with its number. 32 KiB at most.

## 60 Screens of terminals: `userspace/lib/vt`

- **60.1 What it does:** Takes bytes, and keeps the grid of cells that a terminal would show: ECMA-48 as far as programs use it, and what they expect of an `xterm-256color` beyond that, such as the second screen of editors, rows that scroll, line drawing, 256 colors and direct ones. No memory of its own, and no drawing.
- **60.2 Answers:** A program can only ask where the cursor is and what kind of terminal it is. Nothing that it prints comes back as if it was typed, which titles and some settings allow elsewhere.
- **60.3 Left out:** The mouse, titles, pictures, italics, blinking, margins at the sides, and signs that stand on other characters: each cell has one character. How wide a character is comes from a short list of ranges.

## 61 Reading HTML: `userspace/lib/html`

- **61.1 What it does:** Turns the bytes of a page into a tree, by the algorithm that all browsers share (HTML Living Standard, 13.2), so that forgotten end tags, tags in the wrong order, and text in the wrong place in a table end up where the author saw them. No memory of its own: nodes, attributes and text are three slices of the caller, and what has no room is left out and `cut` says so.
- **61.2 Text:** All of a page becomes UTF-8. A page can be UTF-8 or windows-1252, as the server, a mark at its start or a `<meta>` says; one that says nothing is UTF-8 if all in it is valid. *(Trade-off: pages in the older encodings for Japanese, Russian and others show the wrong letters.)*
- **61.3 No scripts:** They are read over, and `<noscript>` counts. There is no way to run one: Security 4.1.
- **61.4 Forms:** `form_encode` writes what a form sends, as `application/x-www-form-urlencoded`. What the controls hold is asked of the caller, as the tree does not change once it is read, but for `attr_flip`: it opens and closes a `<details>`.
- **61.5 Left out:** Comments, shadow trees, and parsing a part of a page. A tree has at most 512 levels; what is deeper stands beside its parent.

## 62 Looks of pages: `userspace/lib/css`

- **62.1 What it does:** Gives each element of a page its style, from the sheets of the page, its `style` attributes, its old attributes such as `bgcolor`, and what an element looks like by itself, in the order of the cascade. No memory of its own.
- **62.2 What it knows:** The boxes, colors, fonts, floats, tables, flex containers, grids, positions, lists, counters and `aspect-ratio` that pages made of text use; selectors, also `:has()`; variables, `env()`, `calc()`, `min()`, `max()` and `clamp()`; `@media`, `@supports`, `@container`, `@layer` and `@import`; rules in rules. What it does not know is passed over, and the rule before it counts, as the syntax wants it.
- **62.3 Imports:** A sheet only says which others it wants. The caller gets them and adds them in front of it, as the library has no network.
- **62.4 One theme:** Pages are told that the screen is light and that nothing should move.
- **62.5 Limits:** Sizes of all tables are the caller's. Rules and `@media` go 8 deep into one another, and there are at most 128 layers. Matching takes at most 50,000 steps for one element and 30 million for a page, after which each element only gets 1,000. What `:nth-child()` and `[a*=b]` walk over counts as steps, too. Variables go 24 deep into one another, and a value takes at most 1,000 of them, so no sheet can hold up everything.
- **62.6 Left out:** Animations, `conic-gradient()`, shadows of text, filters, columns, `@scope`, `revert-layer`, `@counter-style`, `style()` in `@container`, and fonts from the network. Colors are mixed in the space of the screen, whatever a sheet asks for.
- **62.7 Rules in rules:** Each becomes a rule of its own, with `&` as an `:is()` of the selectors around it. *(Trade-off: declarations behind a nested rule need a copy of the selectors, which costs room in the tables, but matching stays as it was.)*
- **62.8 `@supports` is honest:** It reads the value as if it counted, and says no if any part of it is not known here. So a site gives its simpler layout and not one that breaks.
- **62.9 Layers of imports:** A sheet imported into a layer is read before the one that imports it, so an `@layer` statement in front of the `@import` does not change the order.
- **62.10 Fonts of icons:** A text in "Material Icons" or "Material Symbols" is the name of a picture in a font that we do not get. It is not shown, but takes the place of one letter.
- **62.11 Clips:** `clip` and `clip-path` only count when they leave nothing, which is how pages keep a text for those who hear it.
- **62.12 `@container`:** How large a container is comes out of the layout, so a page that asks is styled and laid out again with the answer, up to 4 times where containers stand in one another. Its width is that of an empty box, so this cannot go back and forth. *(Trade-off: such a page costs at least two layouts. One without containers pays nothing.)*

## 63 Places on pages: `userspace/lib/layout`

- **63.1 What it does:** Turns a tree and its styles into a flat list of what to draw, from back to front, each with its place on the page. The same list serves drawing, finding what is under the mouse, selecting and searching. It asks its caller how wide a text is and how large a picture is.
- **63.2 Modes:** Blocks whose margins collapse, floats, lines, tables, flex containers, grids, and positioned boxes, after CSS 2.2, Flexible Box Layout 1 and Grid Layout 1. A grid has at most 1000 tracks each way, and one inside another has tracks of its own, as `subgrid` is not known.
- **63.3 All at once:** The whole page is laid out in one go, each time. *(Trade-off: a picture that arrives without a known size costs a new layout of all, some milliseconds for a page of 10,000 pixels; there is nothing to keep in step.)*
- **63.4 Frames:** What scrolls inside of its box, stays in the window or in sight, or is transformed, is laid out as if it did not. Each piece of the list names a frame, which says what happens to it, and a frame can be in another. So scrolling never needs a new layout.
- **63.5 Limits:** 140 boxes one within the other. What is deeper stands right in the last one, so its text is still there. Sizes of all tables are the caller's, and `cut` says if one was full.
- **63.6 Left out:** Columns, text from right to left, justified text, and hyphens at the ends of lines.
- **63.7 Order:** In each stacking context of CSS 2.2: what has a negative `z-index`, all in the flow, floats, and the positioned boxes. *(Trade-off: floats come after the text and not before it, which only shows where a margin pulls one over the other.)*

## 64 Pages as a whole: `userspace/lib/page`

- **64.1 What it does:** Puts `lib:html`, `lib:css` and `lib:layout` together with fonts, and draws a part of a page onto a surface. It also says what is under the mouse, which link that belongs to, and where a letter of the page is, for selecting and searching.
- **64.2 Memory:** One region of its caller's holds everything of one page. *(Trade-off: about 60 MiB, all of it taken when the program starts.)*
- **64.3 Questions:** Pictures, what controls hold, and which one has the focus are asked of the caller while the page is laid out and drawn. The library never waits for anything.
- **64.4 Fonts:** Liberation Sans, Liberation Serif and JetBrains Mono stand in for all others. Slanted letters are made from the upright ones, and so are bold ones in JetBrains Mono. Signs from the private areas of Unicode, which only a font of the page could show, are not drawn.
- **64.5 Drawings in a page:** The text of an `<svg>` is written anew for `lib:svg`, with what the sheets of the page say about its parts, and with those parts of other drawings that it uses. *(Trade-off: a second reading, but only one reader of SVG.)*
- **64.6 Scrolling:** The library keeps how far each box is scrolled, for up to 64 of them, until another page is loaded. The wheel moves the innermost box that still can, and with `Shift` it moves across. The keys move the page, or the largest box if the page itself does not scroll. *(Trade-off: the thin bars at the edges only show the place, and cannot be dragged.)*
- **64.7 Turned and scaled:** Such a part is drawn aside, on black and on white to know what shows through, and then put in its place. *(Trade-off: at most 256 Ki pixels, and none within another; what is larger is only moved to where its middle belongs.)*
- **64.8 States:** `:hover`, `:active`, `:focus` and `:checked` are live, so menus, tabs and switches made of CSS alone work. When one changes, the page is only styled again if a selector that names it could fit one of the elements it changed for, and laid out again only if more than colours came out different. *(Trade-off: all elements are styled again then, not only those near by.)*
- **64.9 Round corners:** What is under the four corners of a round box is kept before the box is drawn, and put back after it as far as the rounding wants, for backgrounds, pictures and all that a box cuts off alike. *(Trade-off: at most 64 Ki pixels of corners at a time; beyond that they stay square.)*
- **64.10 Shadows:** How dark one is comes from the distance to the edge of its box, with no picture that is blurred, so a large one costs no memory.

## 65 Web Browser: `userspace/programs/browse`

- **65.1 What it is for:** Reading: news, forums, encyclopedias and documentation, with logging in and answering where a site only needs forms for that. *(Trade-off: there are no scripts, by Security 4.1, so sites that are programs do not work, and a button that needs one says so.)* What it knows of HTML and CSS is in 61 to 64.
- **65.2 The window:** Tabs, up to 12, and below them back, on, reload, the address, reading, the star, downloads and the menu. All of that and what opens over the page is drawn by the window itself and is no page (65.23). The address is always that of the page on show: where a link leads only gets there with the answer, and until then the line at the bottom names the host, or else a page could pass for a slow site that it links to. An empty tab has nothing that could pass for a site, so it shows at once what was asked for, after `Loading` and without a lock. `Ctrl+L` or `o` types an address, or words, which go to the HTML page of DuckDuckGo, the one site that is built in. While one types, bookmarks and pages from before that fit are listed below (65.21). A host without `https://` in front is asked safely; an IP address, `localhost`, or one with a port is not, as machines nearby seldom have a certificate.
- **65.3 Loading:** Up to 6 requests at once, each on a connection of its own to `net` (9). The page is there as soon as its HTML is, or up to 0.4 s later if sheets are on their way; as sheets and pictures come it is laid out again, at most 5 times a second, and the text in sight stays where it is. Pictures are only asked for in sight and two screens on. Parts of a page wait behind pages.
- **65.4 What is kept:** The last pages, sheets and pictures as they came, up to 16 MiB, and 16 MiB of pixels, for as long as the window is open. On a large screen it is less, as the picture of the window also counts against the 128 MiB of a program; so does a PNG or GIF while it is unpacked, and one that does not fit stays a box. Going back needs no network if the page is still there. Nothing looks at `Cache-Control`: `r` or `F5` asks for the page again and for the parts that went wrong, and `Ctrl+F5` for all of its parts. A picture has at most 1.2 million pixels here, and a larger one is made smaller by a whole factor.
- **65.5 Forms:** All common controls, sent with GET or POST. `Tab` goes from one to the next, and Enter sends. What was typed is still there after a look at another tab or a step back. An answer to a POST is never asked for again by itself. Files cannot be sent.
- **65.6 Cookies: `userspace/lib/cookie`:** After RFC 6265, with `SameSite` and the names that begin with `__Host-` or `__Secure-`, which only a safe connection can set. One from plain `http` cannot take the place of a `Secure` one, or stand beside it. Up to 256. Those with a date are in `1:/cookies.ini` and outlive the window, all others do not. Who gets them is in Security 3.22. *(Trade-off: there is no list of public suffixes. A cookie for all of `co.uk` is refused by a rule of thumb, which does not know every such name.)*
- **65.7 Feeds: `userspace/lib/feed`:** RSS 2.0 and Atom are shown as a page with a title, a date and the text of each entry.
- **65.8 Reading:** `R` leaves out the looks of the site and shows the one `<article>`, or `<main>`, or all, in one column. `+`, `-` and `0`, or `Ctrl` and the wheel, change the size, from 50 to 300 percent, and up to 100 sites each keep theirs. `/` finds in the page, where Enter goes to the next place, as `n` and `N` do once the page has the keys again. Dragging selects, `Ctrl+C` copies, and `y` copies the address of the link below the pointer, or of the page.
- **65.9 Saving:** What is no page, text or picture, or is sent as an attachment, goes to `1:/downloads/`, one file at a time, with a note at the end; `x` opens it with the app for it (23.2). `Ctrl+D`, or the star beside the address, keeps the page in `1:/bookmarks.ini` or takes it out. A new tab shows the first of them, and the drawer all (65.23). `Ctrl+J` lists what is in `downloads/`, what is on its way, and what went wrong. `Ctrl+S` saves the page there, just as it came and without its pictures, and `Ctrl+U` shows its source while it is still in memory. Bookmarks and saving only work if the window was opened with `Super+R`.
- **65.10 Files:** `browse <file>` shows an HTML file. From a terminal it has the network as well, and pictures with whole addresses come; those beside the file do not, as it is given only that one.
- **65.11 Left out:** Scripts, frames, video and sound, AVIF pictures, moving GIFs, passwords that are kept, `<meta http-equiv=refresh>`, and HTTP logins.
- **65.12 The page that came with the system:** `1:/samples/welcome.html` (21.8) is the one file on the disk that a window opened with `Super+R` can show, for a look without a network. Only a bookmark leads there, never a link of a page.
- **65.13 Pictures in the page:** `data:` addresses ([RFC 2397](https://www.rfc-editor.org/rfc/rfc2397.html#section-3)) work for `<img>` and in sheets, in base64 or as they are.
- **65.14 The first bookmarks:** Hacker News, Lobsters, an article of Wikipedia, and the page of 65.12 are built in, and are there as long as `1:/bookmarks.ini` is missing or has none. The first change writes all of them to the file, so one that was removed stays away. Once the last is removed, the file says so with `none = yes`.
- **65.15 Drawings:** An SVG is drawn in just the size in which it is seen (69), so an icon is sharp at each zoom, and up to 384 of them are kept beside the other pictures (65.4). What would take longer than 0.12 s in one picture of the page comes with the next one.
- **65.16 Icons of sites:** Tabs, the address and the bookmarks show the picture that a site gives, or its `/favicon.ico`, at 16x16. A dark one gets a light ground. *(Trade-off: they are kept until the window closes, and not on the disk; asking for those of all bookmarks would tell each site when a window opens.)*
- **65.17 Bookmarks bar: `shelf.odin`:** A row of the bookmarks below the address, as many whole ones as there is room for; `»` leads to all. A click opens one here, the middle button in another tab, and the right one has a menu to remove it. `Ctrl+Shift+B` hides or shows the row, which `settings.ini` remembers (39.1). The star is full on a page that is kept. *(Trade-off: until a site was opened in this window, its first letter stands in for its icon, for the reason in 65.16.)*
- **65.18 History: `history.odin`:** `Ctrl+H` lists the pages by day in the drawer (65.23), and forgets one or all. `1:/history.ini` has lines `visit = <unix seconds> <visits> <address> <title>` and `zoom = <percent> <site>`, and is written 5 s after the last change, or 60 s after the first. Beyond 1500 pages the oldest goes. Each write reads the file again while it is locked, joins it with what is new, and leaves out what the user has forgotten, so several windows can be open. What never gets in is in Security 3.22. A window that was not given the file keeps its history until it ends.
- **65.19 Letters on links: `hints.odin`, `labels.odin`:** `f` puts letters on every link, button, and field in sight, and typing them is a click; `F` opens links in a tab behind. Labels are made of `fjdkslagh`, none begins with another, and they are as short as possible. A link over several lines gets one, and what is covered or disabled none; at most 1024. Backspace takes a letter back, and Escape or scrolling ends it.
- **65.20 Gliding: `glide.odin`:** What is left of the way shrinks to a third every 55 ms, in steps of 16 ms, and of a long way only the last screen and a half is shown. Then the program sleeps. Finding, going to a place within a page, and dragging do not glide.
- **65.21 Suggestions: `suggest.odin`, `match.odin`:** Up to 8, by how well they fit, how often and how long ago the page was seen, and whether it is a bookmark. Enter without a choice goes to exactly what was typed, and the first Escape only closes the list. Nothing is sent anywhere while one types.
- **65.22 Keys of other browsers: `shortcuts.odin`:** The keys of Firefox and Chrome stand beside the single letters, and most work wherever the keyboard is, also in a form: `Ctrl+L`, `Alt+D` or `F6` for the address and `Ctrl+K` or `Ctrl+E` for a search, `Alt+Left`, `Alt+Right` and `Alt+Home`, `Ctrl+Tab`, `Ctrl+PageDown` and `Ctrl+1` to `Ctrl+9` for tabs, `Ctrl+Shift+PageUp` and `Ctrl+Shift+PageDown` to move one, `Ctrl+F`, `F3` and `Ctrl+G` to find, and `F9` to read. `Backspace` goes back only while the page has the keys. In the address, `Alt+Enter` opens another tab, and `Ctrl+Enter` makes `https://www.foo.com/` of `foo`. `Ctrl+Shift+T` opens one of the last 16 closed tabs again, which are only in memory: its page, and not where it had been before. `Ctrl+N` opens another window, which gets what this one was given (Security 3.22), so it only works in one opened with `Super+R`. The wheel button closes a tab, the right one has a menu (65.25), and two clicks behind the last one open another. `Ctrl` and a click open a link behind this tab, and with `Shift` in front. The drawer `Keys` in the menu lists them all. *(Trade-off: there is no printing, no private window and no tools for developers, so their keys do nothing, and the whole screen is `Super+F` of the window manager.)*
- **65.23 Around the page: `chrome.odin`, `drawer.odin`, `menu.odin`, `start.odin`:** The drawer at the right shows bookmarks, history, downloads or the keys, each with a search, and is there for as long as it has the keyboard. Titles, addresses and names of files are only text in it, and never HTML. Deleting a file asks once more, as this program sees no trash. An empty tab has a place to type and up to 8 bookmarks as cards. `about:bookmarks`, `about:history`, `about:downloads` and `about:keys` open the drawer when they are typed.
- **65.24 Fonts of a page: `webfont.odin`:** `lib:css` only knows what a font comes near, so the font that a page has for its text takes the place of ours without or with serifs, regular and bold. It has to be WOFF2 or TrueType with TrueType outlines and Latin letters, and at most 1 MiB; anything else leaves the page as it was. The font with a fixed width stays, as all others look there for letters they lack.
- **65.25 Moving tabs: `drag.odin`, `popup.odin`:** A tab that is dragged along the others goes to where the bar between them is, by the same steps as with `Ctrl+Shift+PageUp`; a click can move by 6 pixels, and Escape leaves the tab where it was. The one in front stays in front, and what is loading goes on. More than 36 pixels above or below the tabs, a word at the pointer says that it moves to a new window. The right button on a tab has a menu: `New tab`, `Duplicate tab`, which copies the pages to go back to as well, `Move to new window`, `Close tab` and `Close other tabs`. The new window is opened as with `Ctrl+N` (65.22) and asks for the page again, and the tab only closes once `init` has started that window. Otherwise, as in a window that was not opened with `Super+R`, it stays, and a note says why. The answer to a form sent by POST stays too, as it cannot be asked for again, and an address that is not for the history (Security 3.22) stays out of it there. *(Trade-off: only the address moves. The pages to go back to, where the page was scrolled to, what was typed there, and cookies without a date, and with them some logins, stay behind, as windows share no memory.)*

## 66 WebAssembly: `userspace/lib/wasm`

- **66.1 Shape:** The WebAssembly Core Specification, Release 2.0, without the vector instructions, which are refused. `open(m, bytes, memory)` checks a whole module, `instantiate` gives it what it asks for, and `call` runs one of its functions. The bytes and all memory are the caller's, and the library knows no file, no clock and no `ipc`.
- **66.2 An interpreter:** No machine code is ever made from a module, as nothing here may write what it runs (Security 4.1). *(Trade-off: several times slower than what a compiler makes, but no compiler that has to be trusted, and no page that is written and then run.)*
- **66.3 Slots in the place of a stack:** `open` turns each function into instructions of our own while it checks it. The module speaks of a stack; ours name their operands by number, locals first, so `a = b + c` is one instruction and not four, and a comparison is one with its branch. They take about eight times the bytes of the code.
- **66.4 No loop and no switch:** Each instruction is a procedure that jumps to the next one, which `#must_tail` makes sure of. The processor can guess each jump for itself, and what is always needed stays in registers, as does the last result, which the next instruction mostly wants. Two or three instructions that often follow each other share one procedure. *(Trade-off: the tool is nearly twice as large for that.)* A module cannot use up the stack of the program: its calls take a `Frame` each from memory of the caller, and end with a trap when there are no more.
- **66.5 What is checked when:** Types, indices, and where branches go, once, by `open`. Addresses, divisors, tables, and the depth of calls, each time. An address is worked out in 64 bits and compared with the size, so nothing relies on pages that fault.
- **66.6 Fuel:** Each branch that is taken and each call costs one, and large copies more, so whoever runs a module can say how long. There is no other way to stop it than that, a trap, or a function from outside that says so.
- **66.7 Memory:** What a module may ever grow to is there from the start, as pages here are not handed out by faults. `memory.grow` beyond it is -1. A table that grows moves within the memory of the module, and where it was is lost until the end.
- **66.8 Numbers:** As the specification has them to the last bit. Where it leaves open which NaN comes out, it is the one of the processor.
- **66.9 Traps:** The reason, in the words of the official tests, and `trace_next` for the functions that were running, with their names if the module has kept them.
- **66.10 Limits:** 65,535 locals and operands for a function, 1,000 parameters or results, and 16,384 blocks within blocks.
- **66.11 Left out:** Vectors, threads, exceptions, tail calls, garbage collection, several memories, memories of 64 bits, components, and the text format.

## 67 WASI and the tool `wasm`: `userspace/lib/wasm/wasi`, `userspace/programs/wasm`

- **67.1 What it runs:** Programs for the command line made for [WASI preview 1](https://github.com/WebAssembly/WASI/blob/wasi-0.1/preview1/docs.md), as compilers call it `wasm32-wasip1` or `wasi_wasm32`. `wasm --dir 1:/work prog.wasm in.txt` runs one. What comes behind the module is for the module; with `--` before them, also words that begin with a dash and come before any other.
- **67.2 Parts:** `lib:wasm/wasi` is all 46 functions on top of `ipc`, and the tool has the words, the memory and the pipes. `lib:wasm` below them knows neither.
- **67.3 Folders:** Each `--dir` is a connection confined to that folder (Security 3.23), and the module finds it by the name that was typed. The first is the current one as well. Without `--dir` a module can reach no file at all. All can be written to. *(Trade-off: no flag for folders that are only read.)*
- **67.4 Paths:** A path that climbs out with `..`, or that begins with a slash, is refused as `notcapable`, before the service behind the connection, which would refuse it too, hears of it.
- **67.5 Files that are written:** They stay in memory, 24 MiB together, or 12 with `--mem`, and get to the disk as a whole when they are closed or synced, with `Create`, `Write`, and `Keep` (3.3). So whoever follows a file never sees half of it. After a trap, what was not closed is dropped. That is so for files that the module makes or empties. One that it opens as it is, a database say, is changed where it is with `Write_At` (3.8), however large it is. *(Trade-off: a new file of more than that does not fit, and the module hears `nospc`; a file that is changed in place keeps what was written before a trap.)*
- **67.6 Memory:** `--mem` says how much a module can have, 64 MiB if not said and at most 96, since a program here has 128 (Program 2.2). All of it is taken at the start, or what the module says that it needs at most.
- **67.7 Input and output:** The pipes of a tool (7). At a prompt nothing that is typed goes to the module, and its errors are shown among its output. Elsewhere the end of its errors is the status of the tool. *(Trade-off: only 160 bytes of them.)*
- **67.8 The end:** The exit code of the module is the one of the tool. A trap is 134, with its reason and the functions that were running: at a prompt up to 16 of them, elsewhere the innermost. There is no limit on time: `Ctrl+C` ends the whole program.
- **67.9 `--watch`:** `wasm --watch doc.md --dir 1:/ mkpdf.wasm doc.md doc.pdf` runs the module at once and again after each change of `doc.md`, or of the module itself. The service of the volume says when something has changed (3.7), so it sleeps in between. It compares contents, so a save that changes nothing runs nothing, and what the module writes beside the source does not start it again. With `edit` on the source and `read` on the PDF (50), each save shows the new page, and nobody has to touch the reader. Only that one file is followed, and not what it includes.
- **67.10 Speed:** In QEMU without help of the processor, 150 to 370 million instructions of WebAssembly a second, and some ten times that where the processor runs it itself. That was measured before instructions shared procedures (66.4), which made ten test programs 1.6 times as fast in the mean. Opening a module of 1.6 MB takes 5 ms there.
- **67.11 Left out:** Sockets, signals, links, setting the times of a file, and giving up rights: these functions are there and say that they are not supported. Preview 2 and its components.

## 68 About the Machine: `userspace/programs/splash`

- **68.1 What it shows:** An emblem, a valknut, and beside it the system, what the kernel runs, the time since the start, screen, theme, processor, memory, programs, and network, then the 16 colors of the terminal.
- **68.2 Where it is from:** Telemetry (5.14), the screen in its `Start`, `settings.ini`, a count of the `.exe` files in `PROGRAMS`, and the network service. What cannot be found out has no line. So a program that runs it without the network or the volumes sees fewer lines, and never a guess.
- **68.3 Room:** With facts as wide as in QEMU the large emblem needs 91 columns and the small one 73. Below that there are only the facts, cut with `…`. `--small` and `--no-logo` choose.
- **68.4 Colors:** `--plain` has none, and neither has a pipe, a file, or `call` of `bridge`. The names use the theme of the terminal. Only the emblem has colors of its own.
- **68.5 Isolation:** Two pipes, telemetry, the network, and two connections that can only read. *(Trade-off: it uses the network only to ask for its state, but holds the right to all of it.)*
- **68.6 `--bench`:** Instead of the facts, how fast one processor is at what programs here do: SHA-256, copying and reading 32 MiB, and filling and blending pixels as `lib:draw` does (18.3), each for 0.2 seconds. It only touches 64 MiB of its own memory. The numbers are for comparing two machines or two builds, and other programs that run meanwhile make them smaller. There is no line for temperature or battery; the bar shows both where there are any (5.6).

## 69 Drawings: `userspace/lib/svg`

- **69.1 What it draws:** `<path>`, `<rect>`, `<circle>`, `<ellipse>`, `<line>`, `<polyline>` and `<polygon>` in `<svg>`, `<g>` and `<a>`, with `viewBox`, `transform`, `fill`, `stroke` and its dashes, corners and ends, `opacity`, linear and radial gradients, patterns, `<use>`, `<symbol>`, clips and lines of text with their anchors. Looks come from attributes, from `style=""`, or from a `<style>` whose selectors are names, classes, ids, or these together. The colors are those of `lib:css`, and the lines those of `lib:draw`.
- **69.2 Left out:** Pictures, patterns within patterns, markers, masks of more than one shape, filters, text on paths, scripts, and motion. Such an element is not drawn, and the rest is.
- **69.3 Two steps:** `open` reads the size and the gradients, which may stand behind what uses them. `render` then goes through the text once, from front to back, and draws each shape as it comes, so there is no tree and a drawing takes no more memory than its text. The caller gives all memory. A picture can be drawn in parts from `top` on.
- **69.4 `picture`:** For whoever wants pixels with their transparency. It draws each part on black and on white, and what differs is what can be seen through. *(Trade-off: twice the work, but nothing in `lib:draw` has to know about transparent ground.)*
- **69.5 Opacity:** That of a group or shape counts for each fill and each stroke in it. *(Trade-off: where a half-transparent shape has both, the fill shows through the inner half of the stroke, and in a browser it does not.)*
- **69.6 Gradients:** Worked out for each pixel from the stops themselves, so a sharp border stays sharp at any size. Rounding is spread over neighbors, as a slow gradient on a dark ground would show steps.
- **69.7 Limits:** 8 MiB, 64 elements within each other, 64 Ki points for one path, 512 gradients with 256 stops each, and work that grows with the size of the picture. What goes beyond is not drawn, and `Too_Complex` says so.
- **69.8 Who uses it:** `wallpaper` covers the screen with it (17.3). `view` draws it anew for each size of the window and each zoom, up to 8 million pixels. To be cut, turned, mirrored, copied or saved it becomes a picture like others, in the size that the file gives it, and is saved as a PNG. `browse` has it for files, `data:` addresses and what stands in a page (65.15).
- **69.9 What is used twice:** `open` notes where each id is, and `<use>` draws from there again. That goes 8 deep, and each element reached so costs some of the work of 69.7, so a drawing that uses itself comes to an end.
- **69.10 Clips:** All shapes in a `<clipPath>` count as one path. *(Trade-off: where two of them run in opposite ways and lie over each other, there is a hole.)* Three clips within each other are exact, and further ones cut only a rectangle. A `<mask>` of one shape, as drawing programs write icons, is taken for a clip.
- **69.11 From the caller:** `currentColor` and fonts. Without fonts there is no text, as in `wallpaper` and `view`.
- **69.12 Patterns:** A tile is drawn once, as a small picture, and the shape is filled from that. *(Trade-off: at most 384x384 pixels, so that it fits in what `browse` gives a drawing. A larger tile is stretched, and gets soft.)*

## 70 The Shell Language: `userspace/lib/shell`

- **70.1 What it is:** What a prompt and a script (`.rk` or `.shell`) are written in: commands as in 9.3, and around them variables, conditions, loops, and procedures that look like those of Odin. It is not a POSIX shell, on purpose: no word is ever taken apart at its spaces, no value is looked at again for signs, and blocks have braces.
- **70.2 Words:** Separated by spaces. `"..."` keeps spaces and still replaces what has a `$`; `'...'` keeps all as it is. There is no escape character, so patterns stay as they are typed. A quote ends on its line. `|`, `<`, `>`, `;`, and `&&` end a word anywhere outside of quotes; `{` and `}` are signs only if they stand alone. `//` begins a comment, and so does `#` with a space behind it or at the start of a line (`#FF8000` is a color).
- **70.3 Values:** `name := value` makes a variable in this block, `name = value` changes one that is there, and `$name` or `${name}` is always exactly one word, whatever is in it. A name that is unknown is an error and not an empty text. `$status` is what the last command left (0 is well), `$1` to `$9` the arguments, `$#` how many there are, and `$args` all of them, each a word of its own unless it is in quotes. Behind `:=` and `=`, and in conditions, `+ - * / %` count in whole numbers of up to 18 digits if they stand alone.
- **70.4 `$(...)`:** What the commands in it print, without the ends of lines at the end. As a word of its own it is one word for each line; within quotes, within another word, or as a value it is one text.
- **70.5 Lines:** `a | b`, `< file`, `> file`, `>> file` (which copies the file and adds to it, so it is atomic too), and `2>&1`, which also puts what goes wrong into the output. `a && b` and `a || b` go by the status. A command that fails does not end a script.
- **70.6 Conditions:** `if`, `else if`, `else`, and `for` take a command, which is true if it leaves 0, or a comparison (`==`, `!=`, `<`, `<=`, `>`, `>=`), or `-f`, `-d`, `-e` and a path: a file, a folder, or either is there. `!`, `&&`, and `||` join them. It is a comparison if it begins with a `$`, a quote, or a number, or if `==` or `!=` comes second. Two numbers compare as numbers, anything else by its bytes. Alone, a value is true unless it is empty, `0`, or `false`.
- **70.7 Loops:** `for x in words { }` goes through words, and through the lines within each; `for i in 0..<10 { }` and `1..=10` through numbers; `for condition { }` and `for { }` go on until something ends them. `break` and `continue` are for the innermost one.
- **70.8 `switch`:** `switch value { case a, "b": ... case: ... }`. One case is done at most, and the one without words if no other fits.
- **70.9 Procedures:** `name :: proc(a, b) { }`, called as a command, with as many arguments as it has names; without names it takes any number. `return 3` leaves a status, and what it prints is its result. It sees its own variables and those of the script around it. It, or a script, can be the first part of a line with `|` or `>`, but no later one.
- **70.10 Scripts:** `shell path.rk args`, or the path alone. A script has variables and procedures of its own. All of it is checked before any of it happens, so one with a mistake does nothing. Errors tell the line. It runs in the terminal with exactly what that holds (Security 3.7), so a script can do what its reader could type; through the bridge it only has what came with the request (9.13). One with a zero byte in it is refused, as that ends a word for whoever starts programs.
- **70.11 How it runs:** The text itself is what runs: there is no tree, a loop reads its lines again on each turn, and the first check is the same code with nothing happening. *(Trade-off: a long loop costs more than with a tree. What it starts costs far more.)*
- **70.12 Limits:** 128 KiB of scripts at a time, 256 KiB each for all values, for words, and for what `$(...)` takes, 256 variables, 64 procedures, and 120 levels within each other, which is about 24 procedures that call each other.
- **70.13 Left out:** Jobs in the background, wildcards for the words of `for` (use `$(find ...)`), arrays, fractions, and signals.

## 71 A System on a USB Stick: `meta -- usb`

- **71.1 What it makes:** `build/usb.img`, one disk with both volumes: 128 MiB of FAT32 that the firmware starts from, signed like any other (21), and 256 MiB of exFAT for files, with the samples. It is written to a stick as it is. The partitions and the disk get new GUIDs each time, so two sticks in one machine are told apart (Drivers 13.5).
- **71.2 On the volume for files:** `.ragnarok/puppet.key`, 32 random bytes that `meta` keeps as `build/puppet.key`, and `wifi.ini` if a wireless network was given. `--wifi-pass-file=<path>` takes the passphrase from a file, or with `-` from the keyboard, so that it does not stay in the history of a shell. With `--no-puppet-key` and no network nothing secret is in the image, and the user sets up both on the screen (40.8). *(Trade-off: whoever has the stick has both. The key is made once, not for each stick, so that one computer can drive all of its machines.)*
- **71.3 Firmware:** What a wireless card needs is copied from `build/firmware/` to `FIRMWARE/IWL8265.UCODE` on the first volume and signed with the rest. It is not ours, so it is never in the repository.
- **71.4 Room:** `deploy` (73) puts the new system beside the old one, so the first volume has more than twice what one needs.
- **71.5 The disks inside:** They are left alone (Drivers 8.7).
- **71.6 A key from the machine:** `meta -- pair` asks for the 64 digits that `settings` shows and writes them to `build/puppet.key`, or to the file of `--key`. It never replaces a key that is there, as other machines may have it; `pair --show` shows that one instead, to be typed into `settings`. Then `rpc` and `deploy` reach the machine with `--host=<ip>`.
- **71.7 Which disk is the stick:** `meta -- usb --list` shows the disks on USB with their model, size, and partitions, marks one that this computer runs from, and says how the image is written. On Linux it also shows disks that say that they can be taken out. It never writes to a disk itself. *(Trade-off: one command more to type, but no mistake of ours can delete a disk for backups, which is on USB too.)*

## 72 What Hardware There Is: `hw` and `userspace/lib/machine`

- **72.1 What it tells:** The processor, memory, screen, and network card, each PCI device with the driver that took it, what is in each USB port, disks with their volumes, and the connectors for sound. It is the first thing to look at on a machine where something does not work.
- **72.2 Where it is from:** Telemetry only (Kernel ABI 6.4), so anything that has that can make the same report. `boot.log` (2.9) tells what went wrong.
- **72.3 `userspace/lib/machine`:** Writes the report into memory of the caller, as the terminal and `bridge` both need it.

## 73 Another System in Place of This One: `meta -- deploy`

- **73.1 What it does:** `odin run meta -- deploy --host=<ip> --reboot` builds the system, sends it to a machine that runs, and has it start again with that, in about twenty seconds. Without `--reboot` it takes the place of the old one when the user starts the machine again or powers it off. A running program is never swapped for a newer one: old and new parts do not have to understand each other.
- **73.2 The way there:** The `deploy` method of `bridge` (24) puts the files into `.ragnarok/update` on the volume for files, with `+` for `/` in their names: only those that have changed (73.8). `init` then runs `update` twice, first only to look whether all is there and signed (21), and then to write. While it writes, nothing else has the volume. The folder is gone after that.
- **73.3 The key:** `update` only takes what was signed with the key that its own system was signed with, so `build/lms.key` has to stay (21). `meta -- usb` makes one if there is none. A virtual machine takes a new system only if it was started with `run --sign`. The kernel is in the signed list too.
- **73.4 All at once:** `userspace/lib/fat/replace` writes all files to clusters that nothing uses, then the tables, and then one sector of the root directory, which now leads to the new folders. Until that sector is on the disk the old system starts, and after it the new one. What the old one used is free after that. *(Trade-off: both have to fit beside each other, and all of the root into one sector, so 16 entries.)*
- **73.5 What it leaves alone:** Files and folders at the top of the volume that the new system does not have. If `EFI/` has anything but `BOOT`, another system starts from there too, and nothing is changed.
- **73.6 Firmware:** Only what is sent is there afterwards, so the firmware of a wireless card (71.3) goes along each time. If `meta` does not find it, it sends nothing to a machine on the network, which may not be reachable without: `--firmware=<path>` says where it is, and `--no-firmware` that none is needed.
- **73.7 Left out:** Going back to the system before, sending only the changed part of a file, and disks with sectors of 4096 bytes.
- **73.8 Only what has changed:** The response to `begin` has the signed list of the system that runs. `meta` leaves out each file that has the same path and hash there, and always sends the new list, so a change to one program is two files and about 0.1 MiB instead of 23. What was not brought, `update` reads from the system that runs, and it checks each such file against the new list, both times, like one that was brought: the old list is only a hint for `meta`, and nobody trusts it. While it writes, the volume has no service, so it finds and reads the old files itself, which stay whole until the root directory is written (73.4). If one is not as it was signed, nothing is changed, and `--full` sends everything. `meta` also does that if the machine tells no list, as older systems do, or one that our key has not signed.

## 74 Wi-Fi: `userspace/lib/wifi`

- **74.1 What it is:** All of 802.11 that a station needs, between the frames of a radio and those of Ethernet: reading beacons, joining a network, the keys of WPA2 with a passphrase, and encryption. It has no device, no clock, and no memory of its own, so it can be tried out on any machine.
- **74.2 Networks:** Open ones, and WPA2 with a passphrase and AES. Not WPA3, the first WPA, WEP, or names and passwords for each user; networks that insist on protected management frames or on members with 802.11n or newer are refused too, before anything is sent. One that offers both WPA2 and WPA3 works.
- **74.3 Speed:** The rates of 802.11a and g, so at most 54 Mbit/s and about half of that for what is in the frames. *(Trade-off: 802.11n and later need frames joined to larger ones, with a window of them to put in order, for what a desktop with small files does not miss.)*
- **74.4 Keys:** The 4-way handshake proves that both sides know the passphrase, and what the access point says there about its security has to be what its beacons said. A key that comes a second time is not set again, as its counter would begin anew. Each frame has to have a higher counter than the one before. Once there are keys, nothing without encryption is taken. With a passphrase an open network of the same name is never joined, however strong it is: anybody can set one up, and would get everything as it is.
- **74.5 Encryption in software:** The processor does it, not the card. *(Trade-off: some of its time for each frame, but the code is the same for every card, the kernel never sees a key, and known answers check it.)*
- **74.6 Left out:** Fragments, QoS, roaming from one access point to the next, and saying goodbye with proof: anyone near can end a connection of WPA2, and it is then made again.

```
beacon_read     :: proc(frame: []u8, channel: u8, signal: i8) -> (n: Network, ok: bool)
station_begin   :: proc(s: ^Station, mac: [6]u8, network: ^Network, passphrase: string, seed: [32]u8, now: u64, send: Send, user_ptr: rawptr)
station_tick    :: proc(s: ^Station, now: u64) -> (due_us: u64)
station_receive :: proc(s: ^Station, frame: []u8, now: u64) -> (ethernet: []u8)
station_wrap    :: proc(s: ^Station, buffer: []u8, length: int) -> (frame: []u8)
station_end     :: proc(s: ^Station)
```

## 75 Guide: `userspace/programs/guide`

- **75.1 Parts:** `guide.odin` decides what to do and when, `tour.odin` has the texts, `bubble.odin` makes the picture, and `raven.odin` draws the raven from a few paths. It blinks in steps, tilts its head while there is a bubble or the pointer is on it, and is pleased when a step is done. All that is one drawing with the head, the wing, and the eyelid moved.
- **75.2 The corner:** `init` marks its window with `corner`, and `wm` keeps it apart from all others (`corner.odin`): no tile, no place in `Alt+Tab`, the launcher, or what a bridge sees, and never the keys. A click there takes the focus from nobody. It stands at the bottom right of the first monitor, above the windows and below the launcher and menus, and is away while a window is fullscreen.
- **75.3 Its picture** has transparency (0xAARRGGBB) and is only as large as the program makes it, up to the room for windows. What is less than half there is clicked through. `wm` mixes only that part of the screen, and windows around it are still copied (5.7). *(Trade-off: it covers the corner of whatever is below. A click on it closes the bubble, and `Super+Shift+/` sends it away.)*
- **75.4 The tour** has 7 steps. Each waits for a `Deed`: `wm` counts how often the user has gone to a workspace, opened the launcher, floated a window, and so on, and it does not matter how they did it. [Try it] asks `wm` to do the same thing. A step that was not done can be passed over. [Not now] leaves the question for the next start, while [Skip] and the end set `tour_done`. The guide watches `settings.ini`: whoever writes there that the tour is not done starts it at once, also if the file said so already. That is what `> tour` in the launcher does (5.26).
- **75.5 Tips:** After that a click shows up to 7 keys of the program that has the focus, by its name, or those of the desktop. Below them are [Shortcuts], for the keys of windows and desktops, a button for the tour, [Open Settings], which `wm` does for it (Security 3.27), and [Hide].
- **75.6 Here or not:** `wm` starts it once it has read the settings, if `visible` is on. `Super+Shift+/`, `guide` in the launcher, and [Hide] change that for good.

## 76 A Mesh of Machines: `userspace/lib/mesh`, `bridge`, and `meta -- mesh`

- **76.1 What it is:** Machines that know each other by their keys, and one of them, the hub, that all can reach. The others connect to it from wherever they are and stay connected, so a machine behind a router that lets nobody in can still be reached, and only the hub needs one open port. No other company or server has a part in it. The hub is a computer with `meta`, on Windows or Linux, or a machine with Ragnarök. `lib:mesh` is all of the protocol and does no input or output, so both run the same code.
- **76.2 Keys and lists:** Each machine has an Ed25519 key of its own in `.ragnarok/node.key`, and `.ragnarok/mesh.ini` beside it names the others with their public keys and what each may do. There is nobody who signs keys: the list on the machine that does something decides, and taking a machine out of it ends its links at once. `bridge` watches the file. A list that it cannot read lets nobody in, and another `[node]` section has it begin again. `init` starts this `bridge`, the third of its kind, only if `mesh.ini` is there when the machine starts.

```
[node]
name = laptop
hub = hub.example.org:47111
hub_key = <64 digits>
listen = 47111                   # optional: others can connect here, too
routed = true                    # optional: also from beyond the link (Security 3.31)
relays = true                    # only on the hub

[peer desk]
key = <64 digits>
rights = rpc fs cpu
export = 1:/notes                # up to 8 folders in all
reads = 1:/photos                # the same, but nothing there can be changed
```

- **76.3 A link** (`link.odin` has the steps): X25519 and ML-KEM-768 together make the secret, joined as in [RFC 10024, 4.3](https://www.rfc-editor.org/rfc/rfc10024.html#section-4.3), so somebody who records it now needs to break both. Both sides sign all that was said with Ed25519. Who opens a link has to know the key of the other side, and that side says nothing to somebody who does not show that. Records are encrypted with ChaCha20-Poly1305, and after 4096 of them a direction gets a new key that does not lead back to the old one. All that is secret is wiped once it is used. *(Trade-off: these steps are ours, and nobody else has examined them. TLS would need certificates for machines that have only keys. They use only what TLS uses too.)*
- **76.4 Streams:** A link carries up to 8 streams at once, each opened by the name of a service. One side may only send as much on a stream as the other has room for (128 KiB), so a slow one does not hold up the rest. No machine gets more than half of the links, streams and buffers of another one, or could keep the others from it. *(Trade-off: two that work together still can.)* A side says something every 20 s; after 60 s of silence the link is over, and the hub is tried again after 1 s, then 2, and at most 60.
- **76.5 Through the hub:** The stream `relay` leads to another machine, and the two make a link of their own in it. So the hub passes on what it can neither read nor change, and has no say in who may do what: it knows only who speaks with whom, when, and how much. Who a machine is only its key says, never the name that it gives itself, or a hub could say that it is the one that was asked for. If a machine also listens, `meta` first tries for 0.7 s to reach it straight, where the hub sees it.
- **76.6 `rpc`:** The methods that `describe` lists (24.4). Each request has a stream of its own, so there is no connection that keeps others out (24.12). Two requests are done one after the other.
- **76.7 `fs`:** `list`, `stat`, `read`, `write`, `make` and `remove`, only at or below what `mesh.ini` exports to that machine. The idea is `exportfs` of Plan 9 ([*The Organization of Networks in Plan 9*, 6.1](http://doc.cat-v.org/plan_9/4th_edition/papers/net/)). A file that is written is there once all of it has come, and until then the old one stays. If 64 KiB more, or the end, do not come within 20 s it is dropped, as a volume has only one at a time on its way from the mesh. *(Trade-off: a folder of another machine cannot be mounted. A file service for that would have to answer when the network does not, and nothing here needs it yet.)*
- **76.8 `cpu`:** A line of tools with its input and output, in a terminal without a window (9.13) that `init` gives the exported folders and nothing else. What it prints comes at once, and what a person would be told at the end, as that is when such a terminal says it. One line at a time. It ends when whoever asked is gone. After the `cpu` command of Plan 9, but the files are those of the machine that computes, and not of the one that asks.
- **76.9 `status`:** Who is there, how long ago something came from each, the time there and back, and where it is. Everybody in the list of the hub can ask.
- **76.10 As a hub:** Ragnarök takes up to 7 links at once, as a program has 8 channels to the network and one is for the tools it starts. `meta` takes 64. If all are in use, one that has not said who it is after 2 s makes room.
- **76.11 Why streams, and not a network of its own:** WireGuard and what is built on it carry IP packets, so each machine gets a second address, and then every port of every machine is reachable and has to be guarded. That needs a network device, routes, and names for the addresses. Here nobody asks for an address: they ask a machine for a service by name, as `dial` and `import` do in Plan 9 (5.1 and 6.1 of the same paper), and what was not exported cannot even be named. All of it is in Ring 3, and the kernel does not change. *(Trade-off: programs that speak TCP to another machine cannot use the mesh, and as all streams share one TCP connection, a lost packet holds all of them up.)*
- **76.12 Left out:** Opening a path between two machines that are both behind routers without the hub, more than one hub, a mesh that a phone can be part of, and offering the files of a computer that runs `meta`: it can only be the hub or ask.

Setting it up, with a hub and a laptop:

```
odin run meta -- mesh keygen --name=hub                    # on each computer: its key, and the lines for the others
odin run meta -- mesh hub                                  # on the hub, with relays and a [peer] for each in its list
odin run meta -- mesh keygen --dir=<folder> --name=laptop  # both files go to 1:/.ragnarok/ of the laptop
odin run meta -- mesh status
odin run meta -- mesh rpc --peer=laptop windows
odin run meta -- mesh get --peer=laptop 1:/notes/todo.md
odin run meta -- mesh cpu --peer=laptop grep -rn TODO 1:/notes
odin run meta -- mesh deploy --peer=laptop --reboot
```
