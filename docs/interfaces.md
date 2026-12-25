# Interfaces

This document compares how major systems handle a few concrete tasks, notes why their APIs grew to the size they are, and states which trade-offs Ragnarök makes today.

The side-by-side task comparison format is borrowed from Ginger Bill's [Virtual Memory](https://www.gingerbill.org/article/2026/12/11/memory-allocation-strategies-007/), which does the same for reserve/commit/decommit across Windows, Linux, and macOS.

## 1 Syscall Counts (And Why the Number Alone Means Little)

| System | What was counted | Count |
|---|---|---|
| Windows 11 25H2 | Kernel syscalls (`nt.csv`) [1] | 489 |
| | plus windowing/graphics (`win32k.csv`) [1] | 1485 |
| macOS | BSD syscalls [2] | 455 |
| | plus Mach traps [2] | 62 |
| Linux | x86-64 syscalls [3] | 370 |
| OpenBSD | Standard syscalls [4] | 220 |
| Fuchsia | Documented Zircon syscalls [5] | 174 |
| Plan 9 | Syscall table entries (some retired) [6] | 52 |
| Ragnarök | Kernel syscalls ([abi.md](abi.md), 4) | 11 |

A low syscall count proves nothing on its own, and these rows do not measure the same surface. Ragnarök moves filesystems, networking, audio mixing, and windowing into userspace programs, so those operations live in `lib:ipc` instead: 14 filesystem operations, 17 network operations, 14 `init` requests, and 13 window event kinds (58 IPC names on top of the 11 syscalls), besides the fields that a window sets to say what it wants. The first count found 32 IPC names. Since then the number of syscalls has stayed the same, but the total has not. Sound, clocks, and telemetry have no request opcodes at all, only shared memory structures.

Counted together, the interface is still smaller than most of these. Part of that is one design choice (section 4). The rest is that Ragnarök is new: it has no old programs to stay compatible with, and it does much less than the other systems in the table.

## 2 Four Concrete Tasks, Side by Side

### 2.1 Spawning a program with access to one file

- **POSIX** splits process creation into `fork` and `execve`. Every open descriptor is inherited by default unless marked `O_CLOEXEC`, which had to become an `open` flag because setting it afterward races with other threads [7, 8]. `posix_spawn` combines both steps at the cost of two auxiliary action/attribute structs.
- **Windows** uses `CreateProcessW` (10 parameters), including a global boolean for inheriting all inheritable handles [9].
- **Ragnarök:** `init` creates a task with an empty handle table and explicitly grants only the regions and events that program should hold (Kernel ABI 1.2). Because nothing is inherited by default, there is no cloexec race and nothing to remember to close.

### 2.2 Waiting on multiple event sources

- **Linux** accumulated `select`, `poll`, and `epoll`, then had to wrap non-file events as file descriptors (`signalfd`, `timerfd`, `eventfd`, `pidfd_open`) so `epoll` could wait on them [3]. `epoll` still carries edge cases where closing an fd leaves notifications alive if another copy exists [10].
- **OpenBSD** unifies waits in `kqueue` using nine typed event filters [11].
- **Windows** uses `WaitForMultipleObjects` across heterogeneous kernel objects, returning the lowest ready index [12].
- **Ragnarök:** one call (`event_wait`) waits on up to 64 `Event` or `Task` handles with an optional microsecond deadline (eliminating timer objects). Payloads live in shared memory; events only signal "look now."

### 2.3 Shared memory

- **Linux** (`memfd_create` + `mmap` + `F_ADD_SEALS`) [13] and **Windows** (`CreateFileMapping` with `INVALID_HANDLE_VALUE`) [14] both model anonymous shared memory as a special case of a file.
- **Ragnarök** inverts that: `Region` is the primitive (fixed size, so nothing needs sealing), and file I/O travels over regions. *(Trade-off: fixed-size eagerly committed regions are simple to account for, but lack reserve/commit/decommit for growing virtual arenas; see section 6.2.)*

### 2.4 Opening and writing a file

- POSIX `open` takes 20+ flags [8]; Windows `CreateFileW` takes 7 parameters [15] covering sharing modes, creation dispositions, caching hints, symlink behavior, and inheritance.
- **Ragnarök:** a program holds a connection confined to one file or folder and passes a relative path beneath it. Reads take an explicit offset. Writes create a whole new file and swap it into place atomically (`Create` -> `Write` -> `Keep`). For files too large to copy for a small change there are `Write_At` and `Truncate`, which work in place and give up that atomicity (Services 3.8). Locks, symlinks, append mode, and exclusive-create flags are absent.

## 3 Case Study: Mouse Capture (Pointer Lock)

A 3D game needs three things: hide the cursor, receive unbounded relative motion past screen edges, and guarantee the user can always take the mouse back.

| System | Hide cursor | Unbounded relative motion | Who releases it |
|---|---|---|---|
| Windows | `ShowCursor` (reference-counted: hide twice, show twice) [16] | `RegisterRawInputDevices` + `WM_INPUT` [17], plus `ClipCursor` [18] | The application [18] |
| X11 | Grab specifies blank cursor [19] | XInput 2 raw motion | The grabbing client via `XUngrabPointer` [19] |
| macOS | `[NSCursor hide]` | `CGAssociateMouseAndMouseCursorPosition` [20] | The application |
| Wayland | `set_cursor(nil)` [21] | Two separate protocols: `pointer-constraints` + `relative-pointer` [22] | The compositor (lock is a request, not a guarantee) |
| Web (Pointer Lock) | Implied by lock | `movementX` / `movementY` | The browser; requires user gesture and permanent escape key [23] |
| Ragnarök | Implied by capture | One field (`captures`) + one event (`Motion_Relative`) | The window manager; `Super` always ends it (Services 5.15) |

The older three OSes never had a primitive for this, so applications glued three stateful calls together and libraries papered over the cracks. SDL literally calls `SetCursorPos` three times on Windows because the OS "will occasionally inexplicably ignore" a single call [24]. Wayland and browsers recognized it as one interaction owned by the compositor, not the client.

**What we took:** from browsers, requiring a user gesture in the window first and keeping an uninterceptable escape key (`Super`); from Wayland, treating capture as a client wish the compositor grants and revokes at will.

**What we skipped (absence, not necessarily permanent):** explicit locked/unlocked notification events (receiving `Motion_Relative` already tells the app capture is active), separate `oneshot` vs. `persistent` modes (clearing the field covers both), and pointer confinement/warping (nothing here needs either yet; mouse drags already track outside a window while a button is held).

## 4 Why Mainstream OS Interfaces Are Large

Most of the size difference comes from one policy: **ambient authority**. On Windows, Linux, and macOS, a program can name almost everything the user owns by default: files by global path, processes by PID, the screen, the clipboard. Once everything is reachable by name, every call needs lookup rules, access checks, sharing/locking flags, and inheritance opt-outs. Removing ambient authority removes most of those questions upfront.

Three secondary factors compound it:

- **Compatibility forever.** Linux still carries `stat`, `fstat`, `lstat`, `newfstatat`, and `statx` [3] because existing binaries depend on all five. Right now Ragnarök has no external users depending on a frozen ABI, which is a huge advantage that disappears the day outside binaries depend on it.
- **Accretion by case.** Waiting, shared memory, and file queries grew piecemeal over decades and got unified late.
- **Toggle-call state.** APIs switched on by one call and off by another (`ShowCursor`, `ClipCursor`) leak state when a program crashes or forgets. Putting desired state in shared memory removes ordering bugs and ties its lifetime automatically to the task.

## 5 Rules of Thumb for Growing the Interface

These are working heuristics, not dogma. If a real program breaks one of them for a good reason, fix the rule instead of making the program ugly.

1. **Keep it out of the kernel if userspace can do it cleanly.** Mouse capture needed zero kernel changes.
2. **Prefer state fields over paired enable/disable calls.** Let the owning service inspect the field; when the task dies, the state disappears with it.
3. **The resource owner stays in control.** `wm` can revoke mouse capture or close a window without asking permission from a hung client.
4. **Everything cleans up when the task exits.** No orphaned kernel state.
5. **Don't add flags to fix bad defaults.** If nearly every caller passes a flag, change the default.
6. **Build for a real caller in this repo, not a hypothetical one.** Solving problems you don't have creates complexity you definitely do.

## 6 What to Cut, What's Missing, and What's Deliberately Out

### 6.1 Candidates to cut

Nothing at the moment. The last cut was `thread_new`: Call 9 used to start a thread inside the calling task, but no program ever did, and the machinery for it (a mutex around every mapping call, 8 thread slots per task, 192 kernel stacks instead of 64) was concurrency nobody tested. Call 9 is now `task_exit()`. Bring threads back only when a real workload shows by measurement that two tasks sharing a `Region` are not enough.

### 6.2 Real gaps we expect to hit

| Need | Likely home | Notes |
|---|---|---|
| Growing virtual arenas (reserve/commit/decommit) | Kernel `Region` / ABI | `ipc.memory_new` commits all pages eagerly, so an arena needs its size up front; worth a real ABI extension if userspace arenas hit the wall |
| How much room a volume has | `Fs_Op` | `storage` and `record` would both show it, and nothing tells them (Services 45.10, 54.11) |
| Listening for connections | `Net_Op` | It is there (`Tcp_Listen`), but only `init` hands out the right, and only to `bridge`. `ssh -L` is what waits for it (Services 59.7); who may open the machine to others is the hard part, not the call |

The first might require a new syscall, and if that genuinely makes userspace memory management cleaner, adding a syscall is far better than contorting the ABI to preserve the number 11.

What used to be in this table and is closed. None of it took a syscall:

| Need | Where it went | What it cost |
|---|---|---|
| Several requests to the network at once | 16 jobs with stacks of their own in the one thread of `net` (Services 4.4) | The work of one handshake holds up the others for some milliseconds |
| Hearing that a file has changed | A `generation` in `Fs_Channel`, and the wake event that a client has anyway (Services 3.7) | It says that something changed, not what |
| Files from one window to another | `Drag` and `Accepts` in `Window`, and `Init_Op.Drop` (Services 5.21) | At most 8 at a time, and dropping never moves a file |
| A file or folder that the user chooses for a program | `Choice` in `Window`, `Init_Op.Choose`, and the event `Chosen` (Services 5.30) | The program learns its path, and gets nothing beside it. A folder comes with all below it |
| Changing a part of a file | `Write_At` and `Truncate` (Services 3.8) | A power cut can leave a part of such a write |
| Game pads | Two event kinds, `Pad` and `Stick` (Drivers 7.5) | All pads together are one, and pads that are no HID devices do not work |
| Two monitors | `Screen.monitors`, one picture with two parts (Drivers 4.9, Services 5.24) | Both share 3840x2160 pixels and one size of text |

### 6.3 Deliberately left out

Signals, handle inheritance, per-user file permissions, a system registry, ambient path/PID namespaces, `ioctl`, and runtime JIT/code generation (Security 4.1).

## 7 Sources

All sources were checked in December 2026 against the versions live at that time.

1. [Windows syscall tables](https://github.com/j00ru/windows-syscalls), `nt.csv` and `win32k.csv`
2. [XNU](https://github.com/apple-oss-distributions/xnu), `bsd/kern/syscalls.master` (excluding `nosys`/`enosys`) and `osfmk/kern/syscall_sw.c` (excluding `kern_invalid`)
3. [Linux](https://github.com/torvalds/linux/blob/master/arch/x86/entry/syscalls/syscall_64.tbl), `syscall_64.tbl` (`common` and `64` entries with an implementation)
4. [OpenBSD](https://github.com/openbsd/src/blob/master/sys/kern/syscalls.master), `syscalls.master` (`STD` entries)
5. [Zircon syscalls](https://fuchsia.dev/fuchsia-src/reference/syscalls)
6. [Plan 9](https://github.com/plan9foundation/plan9/blob/main/sys/src/libc/9syscall/sys.h), `sys.h`
7. [fork(2)](https://man7.org/linux/man-pages/man2/fork.2.html) and [execve(2)](https://man7.org/linux/man-pages/man2/execve.2.html)
8. [open(2)](https://man7.org/linux/man-pages/man2/open.2.html)
9. [CreateProcessW](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-createprocessw)
10. [epoll(7)](https://man7.org/linux/man-pages/man7/epoll.7.html), Questions and Answers
11. [kqueue(2)](https://man.openbsd.org/kqueue.2)
12. [WaitForMultipleObjects](https://learn.microsoft.com/en-us/windows/win32/api/synchapi/nf-synchapi-waitformultipleobjects)
13. [memfd_create(2)](https://man7.org/linux/man-pages/man2/memfd_create.2.html)
14. [CreateFileMapping](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-createfilemappinga)
15. [CreateFileW](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew)
16. [ShowCursor](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-showcursor)
17. [Raw Input](https://learn.microsoft.com/en-us/windows/win32/inputdev/about-raw-input)
18. [ClipCursor](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-clipcursor)
19. [XGrabPointer(3)](https://www.x.org/releases/current/doc/man/man3/XGrabPointer.3.xhtml); raw motion in SDL `SDL_x11xinput2.c`
20. [CGAssociateMouseAndMouseCursorPosition](https://developer.apple.com/documentation/coregraphics/cgassociatemouseandmousecursorposition(_:)); cursor hiding in SDL `SDL_cocoamouse.m`
21. [wayland.xml](https://gitlab.freedesktop.org/wayland/wayland/-/blob/main/protocol/wayland.xml), `wl_pointer.set_cursor`
22. [Wayland pointer-constraints and relative-pointer protocols](https://gitlab.freedesktop.org/wayland/wayland-protocols) (`unstable-v1`)
23. [Pointer Lock 2.0](https://www.w3.org/TR/pointerlock-2/), section 8
24. [SDL](https://github.com/libsdl-org/SDL/blob/main/src/video/windows/SDL_windowsmouse.c), `WIN_SetCursorPos`
