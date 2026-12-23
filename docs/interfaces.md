# Interfaces

What a processor or a disk expects is fixed by a specification, and we follow it. What a system offers to programs is not: it is convention, and most of it is as it is because something older was so. This page compares what others chose, asks why, and says what we take. The idea of comparing them task by task is from [Virtual Memory](https://www.gingerbill.org/article/2026/12/11/memory-allocation-strategies-007/), which does it for one of these areas.

## 1 How large they are

| System | What was counted | Count |
|---|---|---|
| Windows 11 25H2 | System calls of the kernel [1] | 489 |
| | and those for windows and drawing [1] | 1485 |
| macOS | BSD system calls [2] | 455 |
| | and Mach traps [2] | 62 |
| Linux | System calls for 64-bit programs on x86 [3] | 370 |
| OpenBSD | System calls [4] | 220 |
| Fuchsia | System calls that are documented [5] | 174 |
| Plan 9 | Numbers of system calls, some of them retired [6] | 52 |
| Ragnarök | Calls ([abi.md](abi.md), 4) | 11 |

These do not count the same thing, and a small number alone proves nothing. Ours has no files or windows in it, as other programs do that. What those take is 10 operations on files, 6 on the network and 7 for `init`, and a window has 9 kinds of event and 7 things that its program tells: 39 names more. Sound, the clock and the counters have no operations, only memory to look at. All of it is in `lib:ipc`.

## 2 The same tasks elsewhere

### 2.1 Start a program and give it one file

- **POSIX** copies the program that runs (`fork`) and replaces the copy (`execve`). The copy has every open file, and they stay open across `execve` unless each was marked not to [7]. So a program gets by accident what nobody wanted to give it. The mark is `O_CLOEXEC`, which had to become a flag of `open` because setting it afterwards is a race with other threads [8]. `posix_spawn` does both at once, with two more objects to describe the changes.
- **Windows** has `CreateProcess` with ten parameters [9]. One of them says whether all handles that can be inherited are.
- **Here** `init` starts a program and grants each thing by itself (Kernel ABI 1.2). A new program has nothing, so there is nothing to mark, close or forget.

### 2.2 Wait for whatever comes first

- **Linux** has `select`, `poll` and `epoll`, and what is not a file was made into one so that it fits: `signalfd`, `timerfd`, `eventfd` and `pidfd_open` are all calls of their own [3]. With `epoll`, a file that was closed can still be reported if a copy of it is open elsewhere [10].
- **BSD** has `kqueue`, one queue with a filter for each sort of thing: OpenBSD has nine [11].
- **Windows** has `WaitForMultipleObjects`, for objects of many types. If several are ready it returns the first in the list [12], as we do.
- **Here** there is one call, for events and for the end of a task, with a deadline that makes timers needless. What happened is in shared memory, and the event only says to look. So nothing has to be made to look like something else.

### 2.3 Share memory

- **Linux** has a file without a name, `memfd_create`, whose size is set and which is then mapped, with seals against a change of size by the other side [13]. **Windows** has a mapping of a file, with an invalid handle in place of the file [14]. In both, memory is a special case of a file.
- **Here** it is the other way round. A `Region` is the basic thing, its size never changes, so there is nothing to seal, and files are reached through one.

### 2.4 Open a file

- `open` has more than twenty flags [8], and `CreateFile` seven parameters [15]. They set who else may open it, whether it is created, how it is cached, what happens at a link, and whether it is inherited.
- **Here** a program was given a file or a folder, and says which path below that. It reads at any offset. It writes a new file from beginning to end, and either all of that is there afterwards or nothing has changed. Locks, links, append and exclusive creation are left out, and with them most flags.

## 3 Holding the mouse

A game that looks around needs three things: the pointer hidden, motion that does not stop at the edge of the screen, and a way back for the user.

| | Hide the pointer | Motion without an edge | Who lets go |
|---|---|---|---|
| Windows | `ShowCursor`, which counts: hidden twice, it has to be shown twice [16] | `RegisterRawInputDevices`, then `WM_INPUT` [17]. `ClipCursor` keeps the pointer inside [18] | The program. It must release the pointer before it gives up control [18] |
| X11 | The grab says which image is shown [19] | XInput 2 raw motion | The program that has the grab, by `XUngrabPointer` [19] |
| macOS | `[NSCursor hide]` | `CGAssociateMouseAndMouseCursorPosition` stops the pointer, and events say by how much it moved [20] | The program |
| Wayland | `set_cursor` with no surface [21] | Two protocols: one locks the pointer, the other tells the motion [22] | The compositor. The lock is a request that it may never grant |
| Web pages | Done with the lock | `movementX` and `movementY` | The browser. A page needs an act of the user first, and there must always be a way out [23] |
| Here | Done with it | One wish, `captures`, and one event, `Motion_Relative` | The window manager. Super always ends it (Services 5.15) |

**The older three have no call for this.** They have a pointer, and ways to hide it, stop it and look behind it. Programs put those together, and libraries hide the seams: SDL moves the pointer on Windows three times in a row, as the system "will occasionally inexplicably ignore" one call [24]. Wayland and the browsers saw that it is one thing, and that whoever owns the screen has to decide.

**What we take.** From the browsers, that the user acts first and always has a way out. From Wayland, that it is a wish which holds when it can. What we leave out:

- **Being told.** Wayland has events for locked and unlocked. Here `Motion_Relative` only comes while the wish holds, so it says so itself.
- **Two lifetimes.** Wayland has `oneshot` and `persistent`. A wish that stays covers both, as a program can take it back.
- **A pointer kept inside a window, or put somewhere.** Nothing here has needed either yet. A drag already goes on outside of the window while a button is down.

## 4 Why they are large

Most of the difference comes down to one policy: **what a program has without being given it.** On the others that is nearly everything the user has: all files by name, all processes by number, the pointer, the screen. Each thing that can be reached by name needs a way to find it, a check whether one may, a flag for who else may meanwhile, and a way to be left out of what is inherited. Here a program has what was granted, and most of those questions do not come up.

Three smaller causes add to it:

- **Nothing goes away.** Linux has five calls that tell about a file, `stat`, `fstat`, `lstat`, `newfstatat` and `statx` [3], and still runs all of them. We have no old programs, and that is worth more than any design. It ends with the first program that somebody else depends on.
- **A call for each case.** What waits, what is shared and what is read were built one by one, and joined later.
- **State set by calls.** What is switched on by one call and off by another can be left on, as with `ShowCursor` and `ClipCursor`. A value in shared memory has no such order, and ends with the program.

## 5 Rules for what is added

1. **Not in the kernel if a program can do it.** Holding the mouse took no call and no change to the kernel.
2. **A state is a value, not two calls.** What a program wants for longer is a field that it sets, and whoever owns the thing looks at it.
3. **Whoever owns the thing decides, and can take it back** without asking the program.
4. **It ends with the program,** by itself.
5. **No flag to correct a default.** If most callers need the flag, the default is wrong.
6. **Something has to need it.** A program in this repository, now.

## 6 What is too much here, and what is missing

- **6.1 Too much:** no program starts a second thread. Call 9 is used only for its other half, to end. The kernel could do without `thread_new` and the threads of a task beyond the first, until a program shows by measurement that it needs them.
- **6.2 Missing, and wanted by a real program sooner or later:**

| Need | Where it would go |
|---|---|
| Two connections at once | `net`, a channel for each |
| Changing part of a file | `exfat`, as one more `Fs_Op` |
| Knowing that a file has changed | A count in `Fs_Channel` and its event |
| Dragging between windows | `wm`, as a `Paste` that comes with a place |
| Gamepads | The kernel's `input`, as another kind of event |
| Several screens | `display`, one interface for each |

None of these needs a twelfth call.

- **6.3 Left out for good:** signals, inheritance, permissions on files by user, a registry, ambient names, `ioctl`, and code made while a program runs (Security 4.1).

## 7 Sources

All were read in December 2026. The counts are of the versions of that day.

1. [Tables of Windows system calls](https://github.com/j00ru/windows-syscalls), `nt.csv` and `win32k.csv`
2. [XNU](https://github.com/apple-oss-distributions/xnu), `bsd/kern/syscalls.master` without `nosys` and `enosys`, and `osfmk/kern/syscall_sw.c` without `kern_invalid`
3. [Linux](https://github.com/torvalds/linux/blob/master/arch/x86/entry/syscalls/syscall_64.tbl), `syscall_64.tbl`, entries `common` and `64` that have a function
4. [OpenBSD](https://github.com/openbsd/src/blob/master/sys/kern/syscalls.master), `syscalls.master`, entries `STD`
5. [Zircon system calls](https://fuchsia.dev/fuchsia-src/reference/syscalls)
6. [Plan 9](https://github.com/plan9foundation/plan9/blob/main/sys/src/libc/9syscall/sys.h), `sys.h`
7. [fork(2)](https://man7.org/linux/man-pages/man2/fork.2.html) and [execve(2)](https://man7.org/linux/man-pages/man2/execve.2.html)
8. [open(2)](https://man7.org/linux/man-pages/man2/open.2.html)
9. [CreateProcessW](https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-createprocessw)
10. [epoll(7)](https://man7.org/linux/man-pages/man7/epoll.7.html), questions and answers
11. [kqueue(2)](https://man.openbsd.org/kqueue.2)
12. [WaitForMultipleObjects](https://learn.microsoft.com/en-us/windows/win32/api/synchapi/nf-synchapi-waitformultipleobjects)
13. [memfd_create(2)](https://man7.org/linux/man-pages/man2/memfd_create.2.html)
14. [CreateFileMapping](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-createfilemappinga)
15. [CreateFileW](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-createfilew)
16. [ShowCursor](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-showcursor)
17. [Raw input](https://learn.microsoft.com/en-us/windows/win32/inputdev/about-raw-input)
18. [ClipCursor](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-clipcursor)
19. [XGrabPointer(3)](https://www.x.org/releases/current/doc/man/man3/XGrabPointer.3.xhtml). Raw motion: SDL, `SDL_x11xinput2.c`
20. [CGAssociateMouseAndMouseCursorPosition](https://developer.apple.com/documentation/coregraphics/cgassociatemouseandmousecursorposition(_:)). Hiding: SDL, `SDL_cocoamouse.m`
21. [wayland.xml](https://gitlab.freedesktop.org/wayland/wayland/-/blob/main/protocol/wayland.xml), `wl_pointer.set_cursor`
22. [Pointer constraints and relative pointer](https://gitlab.freedesktop.org/wayland/wayland-protocols), both `unstable-v1`
23. [Pointer Lock 2.0](https://www.w3.org/TR/pointerlock-2/), 8
24. [SDL](https://github.com/libsdl-org/SDL/blob/main/src/video/windows/SDL_windowsmouse.c), `WIN_SetCursorPos`
