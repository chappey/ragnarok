# Kernel ABI

The entire interface between a Ring 3 program and the kernel: three object types (`Event`, `Region`, `Task`) and eleven syscalls. Everything else (filesystems, networking, audio mixing, windows) lives in userspace programs. Source comments cite sections here directly (`// Kernel ABI 4.3`). The Odin wrappers live in `userspace/lib/sys`.

This interface is small because the kernel delegates almost everything to userspace services. Eleven is not a magic number: if a real workload later shows that a twelfth call (or splitting `Region` into reserve/commit/decommit) solves a real problem cleaner than working around it in userspace, the ABI should change.

## 1 Tasks

- **1.1** A task is one isolated Ring 3 address space (`64 TiB` to `128 TiB`), a handle table (255 slots, or 1023 for `init`), a hard page limit, and exactly one thread. Work that needs a second core goes into a second task sharing a `Region` ([interfaces.md](interfaces.md) 6.1).
- **1.2** `init` is the first task and the only one permitted to call `task_new`. Every capability another task receives is explicitly granted through `init`. There are no ambient namespaces, paths, PIDs, or global permission tables in the kernel.
- **1.3** Tasks communicate through shared `Region`s and wake each other with `Event`s. The kernel does not copy or interpret IPC messages. Both sides treat shared memory as untrusted: read each field once into a local and validate it before use.
- **1.4** A task ends when it calls `task_exit`, when it faults, or when stopped via `task_stop`. All of its handles, mappings, and owned pages are reclaimed immediately without relying on userspace cleanup.

## 2 Handles

- **2.1** A handle is a `u32` from `1` to `255` (`1023` for `init`) local to the task's handle table. `0` is invalid/none. Allocation always picks the lowest free slot.
- **2.2** Each handle references an `Event`, `Region`, or `Task` with a `Rights` bitmask. The underlying kernel object lives until every handle, mapping, and active wait referencing it is gone.

| Right | Bit | `Event` | `Region` | `Task` |
|---|---|---|---|---|
| `Read` | 1 | wait on | map read-only | wait for exit |
| `Write` | 2 | raise | map writable | start, stop, grant to |
| `Execute` | 4 | | never granted to userspace (3.3) | |
| `Write_Combining` | 8 | | map write-combining (framebuffer) | |
| `Grant` | 16 | delegate via `task_grant` | delegate via `task_grant` | |

- **2.3** `task_grant` can only attenuate rights, never amplify them. `Task` handles cannot be granted to another task.

## 3 Objects

- **3.1 Event:** a sticky binary flag. Once raised, it stays raised until one waiter consumes it in `event_wait`. Because it is sticky, polling state before waiting never misses a wakeup: inspect shared memory, wait, inspect again.
- **3.2 Region:** an immutable-size collection of zeroed 4 KiB pages, up to 1 GiB. Pages are contiguous in virtual memory wherever mapped, but allocated individually from anywhere in physical RAM (except contiguous device buffers in section 6). Both the data pages and the page-list index pages (0 for a 1-page region, 1 per 512 pages, plus 1 root above 512) charge against the creating task's page limit until the last reference drops.
- **3.3 Code immutability (W^X):** writable memory can never become executable. Executable mappings come only from PE sections validated by `task_new` (5.1). `region_new` grants `{.Read, .Write, .Grant}` and refuses `.Execute`.
- **3.4 Task:** acts as a permanently raised wait object once the task has finished tearing down.

## 4 Calls

- **4.1 Calling convention:** invoked via x86-64 `SYSCALL`. Call number in `eax`, up to three arguments in `r10`, `rdx`, `r8`, return value in `rax`. `rcx`, `r11`, and caller-saved registers are clobbered.
- **4.2 Error contract:** negative return values are errors; on error, kernel state is unchanged (except that a task whose `task_start` fails is torn down). Invalid arguments return an error and never crash the kernel or kill the calling task.

| # | Call | Behavior |
|---|---|---|
| 0 | `event_new() -> handle` | Creates an `Event` with `{.Read, .Write, .Grant}` |
| 1 | `event_raise(event)` | Raises the event and wakes one waiter, if any |
| 2 | `event_wait(list, count, deadline) -> index` | Waits until any of up to 64 `Event`/`Task` handles is raised, or until `deadline` (microseconds, `0` = no deadline) |
| 3 | `region_new(pages) -> handle` | Allocates `pages` zeroed 4 KiB frames against the task's limit, with `{.Read, .Write, .Grant}` |
| 4 | `region_map(region, address, rights) -> address` | Maps the entire region; `address == 0` lets the kernel pick a free range with guard pages |
| 5 | `region_unmap(address, pages)` | Unmaps one exact previous `region_map` mapping |
| 6 | `task_new(image, region, limit) -> handle` | Creates a stopped task from a validated PE `image` (5), mapping `region` at `SHARED_AT` as its startup argument; `limit` is in 4 KiB pages |
| 7 | `task_grant(task, handle, rights) -> handle` | Grants an `Event` or `Region` into `task` (before start or while running); returns the new handle number in `task` |
| 8 | `task_run(task, run)` | `1` starts the task (once); `0` tells it to stop and returns immediately |
| 9 | `task_exit()` | Ends the calling task; does not return |
| 10 | `handle_close(handle)` | Releases the handle slot |

- **4.3** `lib:sys` exposes call 8 as `task_start` / `task_stop`, and call 2 as `event_wait_any`, with `event_wait` for a single handle.
- **4.4** `region_unmap` does not return until every core has flushed those pages from its TLB.
- **4.5** If multiple handles in `event_wait` are already raised, the lowest index in `list` is consumed and returned; the others remain raised.

| Error | Value | Meaning |
|---|---|---|
| `Bad_Handle` | -1 | Free slot or wrong object type |
| `Denied` | -2 | Missing right, or caller is not `init` (1.2) |
| `Bad_Argument` | -3 | Invalid address, alignment, count, or flag combination |
| `No_Memory` | -4 | Task page limit reached, RAM exhausted, or no free task slot |
| `Full` | -5 | Handle table or mapping table full |
| `Timeout` | -6 | Deadline expired before any handle became ready |
| `Bad_Image` | -7 | PE binary violates section 5 |

## 5 Program Image Format

- **5.1** Static PE32+ executable linked at fixed base `0x4000_0000_0000`, all headers within the first 4 KiB: no imports, no relocations, no section marked both writable and executable. Sections must be page-aligned, strictly ascending, and non-overlapping.
- **5.2** Entry point `program_main` receives one argument: the address of the initial shared `Region` from `task_new` (or `0`). Everything else a program knows at startup comes from that region.

| Virtual address | Contents |
|---|---|
| `0x4000_0000_0000` | Mapped PE sections (PE headers page left unmapped) |
| `+ 1 GiB` | Initial stack (size from PE header, 256 KiB unless `meta/build/build.odin` says more) |
| `+ 2 GiB` | Startup `Region` from `task_new` |
| `+ 4 GiB` onward | Kernel-chosen `region_map` placements |

- **5.3** Gaps between mappings stay unmapped, so stack or buffer overruns fault immediately.
- **5.4** The 16 bytes at file offset `0x28` (unused in the DOS header) hold the human-readable program name for telemetry and logs.
- **5.5** x87 and SSE state are saved/restored across context switches and isolated between tasks. AVX is disabled.

## 6 Hardware Interfaces

- **6.1** `init` boots with one `System` region containing the embedded `fat` image, kernel telemetry, clock parameters, the framebuffer region, and six hardware interfaces (plus `host`, only when QEMU attaches a virtio console, and `gpu`, only with a graphics card that draws in 3D). Each interface consists of a shared `Region` and two `Event`s (kernel-to-user and user-to-kernel). Layouts live in `userspace/lib/ipc/hw.odin`.

| Interface | Shared region contents | Kernel raises event on | Program raises event on |
|---|---|---|---|
| `block` | 8 channels, each 1 request header + 76 KiB data buffer | Request complete | New request |
| `net` | RX/TX rings of 64 frames + card MAC address | Frames received or transmitted | RX slots returned or TX frames queued |
| `input` | Ring of key, button, mouse motion, and wheel events | New input events | |
| `display` | Dirty rectangle metadata and hardware cursor state | Frame presented | Frame ready or cursor moved |
| `audio` | Ring of 8192 stereo 16-bit samples (48 kHz) | Space available | New samples written |
| `system` | Privileged control requests, COM1 TX/RX rings, and `Telemetry` | Request finished, hotplug, or resize | New request |
| `host` | Two 64 KiB byte rings (RX and TX) | Bytes received or sent | Bytes consumed or queued |

- **6.2 `block`:** `init` binds each channel to one GPT partition (read-only, or read/write on Ragnarök's partition type). Block offsets are relative to that partition; a channel cannot address outside it (Drivers 13). A request that the kernel has not begun when its channel is bound again is dropped, and `init` binds one only after the program that used it has ended, so none meant for one partition can reach another.
- **6.3 `display`:** Pixel memory is a separate `Region`. With `virtio_gpu`, the program renders into it, publishes dimensions and dirty rectangles, and does not touch pixels again until the kernel signals completion (preventing tearing). The 64x64 hardware cursor updates independently without a full frame flip, and can be hidden explicitly rather than by uploading a transparent bitmap (Drivers 4.4). On resize, `System` updates the new target dimensions and raises `system`'s event. `Screen.monitors` says which part of the picture each monitor shows (Drivers 4.9). Without a GPU driver, `direct` is set: pixels point straight at the write-combining UEFI framebuffer, writes appear immediately, and there is no cursor or flip handshake.
- **6.4 `system`:** Binding block channels, reboot, and power-off are restricted to `init`. `Telemetry` is read-only and refreshed on demand (memory, threads, interrupts, devices and their drivers, what is in USB ports, connectors for sound, the screen, disks and their health, partitions, kernel log).
- **6.5 `host`:** Byte stream to the host runner when a virtio console is attached (Drivers 14). Absent on bare metal or without `--rpc`: no region, no kernel thread, nothing listening.
- **6.6 Trust boundary:** The kernel maintains private shadow counters and queues for every hardware interface except `input` (where a misbehaving consumer can only drop its own input events). Malformed shared-memory writes can break the offending program, never the kernel or another task.
- **6.7 Wireless cards:** `net` then carries frames of 802.11, and also tells the state of the radio and takes one request at a time (scan, join, associated, leave). `system` has a region for the card's firmware until `init` has filled it (Drivers 16.2, 16.4).
- **6.8 `gpu`:** Work for a graphics card that draws in 3D (Drivers 4.11). One program lists up to 64 commands in its turn: make or release a resource, move pixels and vertices between it and the shared memory behind the page, and submit words for the card. The kernel copies each command before it checks it, chooses every address that the card sees, and keeps count of the card's memory. It does not read the words. They only reach resources of their own context, which the picture on the screen is not, and what is wrong in them is not reported. `Reset` takes back everything, also what an earlier program has left, so whoever gets this interface begins with it; before the first one nothing else is taken. A machine without such a card has no such interface, and nothing may depend on it.
