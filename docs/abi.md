# Kernel ABI

All that a program can ask of the kernel: three kinds of handle and eleven calls. It fits on this page and is meant to stay there: whatever else a program needs, another program gives it. Code cites this page like a specification: `// Kernel ABI 4.3`. The calls as procedures are in `userspace/lib/sys`.

## 1 Tasks

- **1.1** A task is one isolated program in Ring 3: a `vspace` of its own from 64 to 128 TiB, a table of handles, a limit on its memory, and up to 8 threads that share all three.
- **1.2** `init` is the first task and the only one that may make others. It decides what each can reach, by what it grants. Nothing else is reachable: there are no names, no paths and no permissions to ask for.
- **1.3** Two tasks talk through a `Region` that both have mapped, and pass the turn with `Event`s. The kernel has no part in it and keeps no messages. Neither side believes what the other writes: each value is read once and checked.
- **1.4** A task ends with its last thread, when it does what the processor refuses, or when it is stopped. All it had goes back at once, in one piece. Nobody has to clean up after it.

## 2 Handles

- **2.1** A handle is a number from 1 to 255 in the task's own table. 0 is none. A new one gets the lowest free number.
- **2.2** It stands for an `Event`, a `Region` or a `Task`, with rights. What it stands for lives until the last handle, mapping and wait is gone.

| Right | Bit | Event | Region | Task |
|---|---|---|---|---|
| `Read` | 1 | wait for | map to read | wait for its end |
| `Write` | 2 | raise | map to write | start, stop, grant to |
| `Execute` | 4 | | none has it (3.3) | |
| `Write_Combining` | 8 | | map to write, for a framebuffer | |
| `Grant` | 16 | pass on | pass on | |

- **2.3** A grant can only take rights away, never add one. A `Task` cannot be passed on.

## 3 Objects

- **3.1 Event:** says that something may have happened. It stays raised until one waiter takes it, so the order of looking and waiting does not matter: look, wait, look again.
- **3.2 Region:** whole pages of 4 KiB, zeroed at first, up to 1 GiB. They follow one another where they are mapped, but not in RAM, so any free pages will do and it does not matter how RAM is cut up. They count against the task that made the region until the last reference is gone, and so does the list of where they are: none for a single page, else one page for each 512, and one more above 512. Only memory that a device uses (6) follows one another in RAM as well.
- **3.3** What a program has written can never run. The only code is in the sections of an image that `task_new` has checked (5.1), and no handle leads there: `region_new` gives `Read`, `Write` and `Grant`, and asking for `Execute` is refused.
- **3.4 Task:** counts as raised, for everybody and for good, once it has ended.

## 4 Calls

- **4.1** By `SYSCALL`: the number in `eax`, arguments in `r10`, `rdx` and `r8`, the result in `rax`. `rcx`, `r11` and the registers that a procedure may change are lost.
- **4.2** A result below 0 is an error, and then nothing has changed, except that a task which could not be started has ended. No argument can hurt the kernel or end the task.

| # | Call | Does |
|---|---|---|
| 0 | `event_new() -> handle` | Makes an event with every right that fits it |
| 1 | `event_raise(event)` | Raises it and wakes one waiter |
| 2 | `event_wait(list, count, deadline) -> index` | Waits until any of up to 64 events or tasks is raised, or until the deadline in microseconds, if that is not 0 |
| 3 | `region_new(pages) -> handle` | Takes zeroed pages from the task's limit, to read, write and grant |
| 4 | `region_map(region, address, rights) -> address` | Maps all of it; at 0 the kernel chooses |
| 5 | `region_unmap(address, pages)` | Takes one whole mapping away |
| 6 | `task_new(image, region, limit) -> handle` | Makes a task from a program (5), with the region mapped and its address as the argument. The limit is in pages |
| 7 | `task_grant(task, handle, rights) -> handle` | Gives a task an event or a region, before it starts or while it runs. The result is its number there |
| 8 | `task_run(task, run)` | 1 starts it, once. 0 stops all of its threads and returns at once |
| 9 | `thread_new(entry, stack, argument)` | Starts a thread on a stack that the task has set aside, aligned to 16 bytes. Without an entry, the calling thread ends |
| 10 | `handle_close(handle)` | Lets go of it |

- **4.3** A program sees 8 as `task_start` and `task_stop`, and 9 as `thread_new` and `thread_exit`.
- **4.4** `region_unmap` returns only once no core can reach the pages through its TLB.
- **4.5** Of several raised events, the first in the list is taken and the others stay raised.

| Error | | |
|---|---|---|
| `Bad_Handle` | -1 | It is free, or stands for something else |
| `Denied` | -2 | The handle lacks a right, or 1.2 forbids it |
| `Bad_Argument` | -3 | An address, a count or a number that makes no sense |
| `No_Memory` | -4 | The task's limit or the machine's memory is reached, or no task, or no first thread for one, is left |
| `Full` | -5 | No handle, mapping or thread is left |
| `Timeout` | -6 | The deadline came first |
| `Bad_Image` | -7 | The program breaks a rule in 5 |

## 5 Programs

- **5.1** A PE image with sections only, linked for `0x400000000000`, with all headers in its first 4 KiB: no imports, no relocations, and no section that is writable and executable. Sections lie in rising order and do not overlap.
- **5.2** It begins at its entry, `program_main`, with one argument: the address of the region from `task_new`, or 0. Everything else a program knows at its start is in that region.

| Address | Holds |
|---|---|
| `0x400000000000` | The image. Its headers are not mapped |
| 1 GiB behind it | The stack, as large as the image asks for |
| 2 GiB behind it | The region from `task_new` |
| from 4 GiB behind it | What `region_map` places by itself |

- **5.3** What lies between is not mapped, so running over an end faults.
- **5.4** The 16 bytes at `0x28` of the file, which PE leaves unused, are its name for people, in lists and in the log.
- **5.5** The x87 and SSE registers are kept across switches, and no program sees those of another. AVX is off.

## 6 Hardware

- **6.1** `init` starts with one region, `System`, which holds the image of `fat`, the telemetry, the clock, and the handles of six interfaces and the pixels of the screen, and of a seventh, `host`, only on a machine with a virtio console. An interface is a region and two events: the kernel raises the first and waits for the second. The structs are in `userspace/lib/ipc/hw.odin`.

| Interface | Region | The kernel raises its event for | The program raises its event for |
|---|---|---|---|
| `block` | Eight channels, each one request and 76 KiB of data | A finished request | A new request |
| `net` | Two rings of 64 frames, and the address of the card | Frames received or sent | Slots given back, or frames to send |
| `input` | A ring of keys, buttons, motion and wheel | New events | |
| `display` | What is new in the picture, and the pointer | A picture shown | A picture ready, or the pointer moved |
| `audio` | A ring of 8192 samples for two channels | Free space | New samples |
| `system` | Requests, COM1 as two rings, and `Telemetry` | A finished request, or a disk that came or went | A new request |
| `host` | Two rings of 64 KiB, one for each direction | Bytes received or sent | Bytes read, or bytes to send |

- **6.2** `block`: `init` binds a channel to one partition, to be read or also written. Blocks count from the start of that partition, and no channel reaches any other. The kernel writes only to partitions of its own type (Drivers 13).
- **6.3** `display`: the pixels are a region of their own. With a graphics card the program draws there, says how large the picture is and which parts are new, and leaves the pixels alone until the kernel has shown them, so nobody sees half a picture. The pointer is an image of 64 by 64 pixels and a place, and moves without a new picture. It can be hidden, which is not the same as an empty image (Drivers 4.4). When the screen wants another size, `System` has it and the event of `system` says so; the next picture may have it. Without such a card, `direct` is set: the pixels are the firmware's framebuffer, write-combining, every change is seen at once, and there are no pictures to give and no pointer.
- **6.4** `system`: binding a channel, restarting and powering off are for `init` alone. `Telemetry` is only read: memory, threads, interrupts, devices, disks, partitions and the log, made new when somebody asks.
- **6.5** `host`: bytes to and from whoever runs the machine, who attaches the device or does not (Drivers 14). Without it the interface has no region, there is no thread for it, and nothing answers.
- **6.6** The kernel keeps its own counts and lists. Only the events of `input` have both counts in shared memory, where a wrong one loses events. What a program writes there can stop its own work and no more.
