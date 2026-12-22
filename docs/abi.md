# Kernel ABI

All that a program can ask of the kernel: three kinds of handle and eleven calls. It fits on this page and is meant to stay there: whatever else a program needs, another program gives it. Code cites this page like a specification: `// Kernel ABI 4.3`. The calls as procedures are in `userspace/lib/sys`.

## 1 Tasks

- **1.1** A task is one isolated program in Ring 3: a `vspace` of its own from 64 to 128 TiB, a table of handles, a limit on its memory, and up to 8 threads that share all three.
- **1.2** `init` is the first task and the only one that may make others. It decides what each can reach, by what it grants. Nothing else is reachable: there are no names, no paths and no permissions to ask for.
- **1.3** Two tasks talk through a `Region` that both have mapped, and pass the turn with `Event`s. The kernel has no part in it and keeps no messages. Neither side believes what the other writes: each value is read once and checked.
- **1.4** A task ends with its last thread, when it does what the processor refuses, or when it is stopped. All it had goes back at once, in one piece. Nobody has to clean up after it.

## 2 Handles

- **2.1** A handle is a number from 1 to 127 in the task's own table. 0 is none. A new one gets the lowest free number.
- **2.2** It stands for an `Event`, a `Region` or a `Task`, with rights. What it stands for lives until the last handle, mapping and wait is gone.

| Right | Bit | Event | Region | Task |
|---|---|---|---|---|
| `Read` | 1 | wait for | map to read | wait for its end |
| `Write` | 2 | raise | map to write | start, stop, grant to |
| `Execute` | 4 | | map to execute | |
| `Write_Combining` | 8 | | map to write, for a framebuffer | |
| `Grant` | 16 | pass on | pass on | |

- **2.3** A grant can only take rights away, never add one. A `Task` cannot be passed on.

## 3 Objects

- **3.1 Event:** says that something may have happened. It stays raised until one waiter takes it, so the order of looking and waiting does not matter: look, wait, look again.
- **3.2 Region:** whole pages of 4 KiB that follow one another in memory, zeroed at first. They count against the task that made it until the last reference is gone.
- **3.3** No region is writable and executable: not in one mapping, and not in two at a time, in any task.
- **3.4 Task:** counts as raised, for everybody and for good, once it has ended.

## 4 Calls

- **4.1** By `SYSCALL`: the number in `eax`, arguments in `r10`, `rdx` and `r8`, the answer in `rax`. `rcx`, `r11` and the registers that a procedure may change are lost.
- **4.2** An answer below 0 is an error, and then nothing has changed. No argument can hurt the kernel or end the task.

| # | Call | Does |
|---|---|---|
| 0 | `event_new() -> handle` | Makes an event with every right that fits it |
| 1 | `event_raise(event)` | Raises it and wakes one waiter |
| 2 | `event_wait(list, count, deadline) -> index` | Waits until any of up to 64 events or tasks is raised, or until the deadline in microseconds, if that is not 0 |
| 3 | `region_new(pages) -> handle` | Takes zeroed pages from the task's limit |
| 4 | `region_map(region, address, rights) -> address` | Maps all of it; at 0 the kernel chooses |
| 5 | `region_unmap(address, pages)` | Takes one whole mapping away, on every core, before it returns |
| 6 | `task_new(image, region, limit) -> handle` | Makes a task from a program (5), with the region mapped and its address as the argument. The limit is in pages |
| 7 | `task_grant(task, handle, rights) -> handle` | Gives a task an event or a region, before it starts or while it runs. The answer is its number there |
| 8 | `task_run(task, run)` | 1 starts it, once. 0 stops all of its threads and returns at once |
| 9 | `thread_new(entry, stack, argument)` | Starts a thread on a stack that the task has set aside, aligned to 16 bytes. Without an entry, the calling thread ends |
| 10 | `handle_close(handle)` | Lets go of it |

- **4.3** A program sees 8 as `task_start` and `task_stop`, and 9 as `thread_new` and `thread_exit`.
- **4.4** `region_unmap` returns only once no core can reach the pages through its TLB.
- **4.5** Of several raised events, the first in the list is taken and the others stay raised.

| Error | | |
|---|---|---|
| `Bad_Handle` | -1 | It is free, or stands for something else |
| `Denied` | -2 | The handle lacks a right, or the rule in 3.3 or 1.2 forbids it |
| `Bad_Argument` | -3 | An address, a count or a number that makes no sense |
| `No_Memory` | -4 | The task's limit or the machine's memory is reached |
| `Full` | -5 | No handle, mapping or thread is left |
| `Timeout` | -6 | The deadline came first |
| `Bad_Image` | -7 | The program breaks a rule in 5 |

## 5 Programs

- **5.1** A PE image with sections only, linked for `0x400000000000`: no imports, no relocations, and no section that is writable and executable. Sections lie in rising order and do not overlap.
- **5.2** It begins at its entry, `program_main`, with one argument: the address of the region from `task_new`, or 0. Everything else a program knows at its start is in that region.

| Address | Holds |
|---|---|
| `0x400000000000` | The image. Its headers are not mapped |
| 1 GiB behind it | The stack, as large as the image asks for |
| 2 GiB behind it | The region from `task_new` |
| from 4 GiB behind it | What `region_map` places by itself |

- **5.3** What lies between is not mapped, so running over an end faults.
- **5.4** The x87 and SSE registers are kept across switches, and no program sees those of another. AVX is off.
