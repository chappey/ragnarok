# Foundations

How the kernel uses memory, and the few data structures everything else is built from. Code cites this page as it cites a hardware specification: `// Foundations 4.2`.

**Status:** `Arena`, `Reader`, `Ring` and `Lock` exist, in `kernel/base`; section 11 is `kernel/thread`, and section 13 is `kernel/nugget`. The rest is a design. A section number never changes meaning; a change to a rule here comes before the code that needs it.

## 1 Memory

### 1.1 Lifetimes

There is no general-purpose allocator. Memory is grouped by when it dies, and each group is one linear arena:

| Lifetime | Arena | Holds |
|---|---|---|
| Forever | Boot | Device queues, tables, the storage of every pool |
| One system call or interrupt | Scratch, one per core, rewound on exit | Copied paths, temporary lists |
| One USB device | Device, one a row, empty again when it is unplugged | Its rings, buffers and drivers |
| One nugget (section 13) | None: its memory is fixed at its start, but for its page tables, which are single pages up to a limit | Its image, its stack, what it shares |

Something whose death cannot be predicted gets a row in a pool (section 4), and the pool's storage comes from an arena.

### 1.2 Pages

Every page of RAM that the firmware leaves is tracked by a bit (section 6), in one bitmap for each run of memory. `pages_alloc` returns zeroed pages that follow one another, and `pages_free` takes them back. Taking or freeing a page twice is an error of the kernel and stops it.

The boot arena grows up from the bottom of the longest run, and other pages are handed out from the top down. Neither has a size of its own: they share what is there until they meet.

Pages are freed only once nothing can reach them: no page table, no device, and no core's TLB.

### 1.3 Capacity

Capacities are set once at boot and never change. Boot runs in this order:

1. Discover the RAM, cores and devices.
2. Compute every capacity from what was found.
3. Carve the storage from the boot arena.

A capacity guessed in the source is wrong on the next machine. A table that grows needs a heap, and moves rows that others point to.

### 1.4 Full

Every insertion can fail, and reports it to its caller. The kernel never ends one nugget to make room for another, and a nugget cannot make the kernel spend memory.

### 1.5 Programs

A program is a nugget (section 13). It never grows: there is no call for memory and no `malloc`.

## 2 Layout

These hold for every structure below.

- **2.1** Refer to a row by a 32-bit index, not a pointer. It is half the size, survives a copy, and can be checked. Index 0 means none.
- **2.2** All bytes zero is a valid, empty structure.
- **2.3** Split a row by how often it is used. What the scheduler reads for every thread is one array; saved registers are another.
- **2.4** Two cores never write to the same 64-byte cache line. `#assert` it where it matters.
- **2.5** Capacities of rings are powers of two, so wrapping is a mask.
- **2.6** A structure does not own its storage. It takes a slice, so the same code serves a boot arena and a process arena.

## 3 Arena

- **3.1 Layout:** a base, a size and an offset.
- **3.2 Operations:** `arena_push` returns zeroed, aligned memory. `arena_mark` and `arena_rewind`, which free everything pushed after the mark, come with the scratch arena.
- **3.3 Callers:** one owner. It takes no lock, and an arena is never shared between cores.
- **3.4 Cost:** constant, plus zeroing.
- **3.5 Full:** returns nil. During boot that is a panic.

## 4 Pool

Rows that come and go one at a time. Disks are the only ones so far, in `kernel/block`, few enough that a free row is found by looking at each. Everything below is for the second user.

- **4.1 Handle:** a 32-bit index and a 32-bit generation. Anything that outlives a procedure, or crosses into a program, is a handle and not a bare index.
- **4.2 Generation:** odd while the row is in use, even while it is free. Adding and removing each raise it by one. Zero is therefore free, and the zero handle is invalid.
- **4.3 Lookup:** succeeds only if the index is in range, the generation matches, and it is odd. Handles come from programs, so all three are checked for every operation, removal included.
- **4.4 Wrap:** a row whose generation would wrap is never used again.
- **4.5 Layout:** generations sit in an array of their own, apart from the rows. A free row's place in the free list is stored there too.
- **4.6 Callers:** the owner's lock covers adding and removing.
- **4.7 Cost:** constant. A lookup reads one generation and one row.
- **4.8 Full:** returns the zero handle.

## 5 Ring

One producer handing items to one consumer: an interrupt to a thread, or one core to another.

- **5.1 Layout:** the producer's counter and the consumer's counter on separate cache lines. Each side also keeps, on its own line, the last value it saw of the other's.
- **5.2 Counters:** 64-bit, and they only rise. The slot is `counter & mask`.
- **5.3 Callers:** exactly one producer and one consumer. Several producers get a ring each.
- **5.4 Cost:** constant. It never waits. The other side's line is read only when the ring looks full or empty.
- **5.5 Full:** `ring_push` returns false, and the new item is lost unless the caller keeps it.

Between the kernel and a nugget, each side's count is in shared memory, but the kernel keeps its own and checks the other's (Drivers 11.3).

Two things that look like this are not. The log overwrites its oldest bytes. NVMe and xHCI queues mark entries with a phase or cycle bit, so they stay with their drivers.

## 6 Bitmap

Claiming numbers from a fixed range: pages, interrupt vectors, controller slots.

- **6.1 Layout:** 64-bit words, one bit per number, set when taken. Large ones add a summary with one bit per full word.
- **6.2 Operations:** claim any, claim a contiguous run, release.
- **6.3 Callers:** the owner's lock.
- **6.4 Cost:** one word scanned per 64 numbers, or per 4,096 with a summary.
- **6.5 Full:** the claim fails.

## 7 Queue

Rows of a pool waiting in order: ready threads, threads waiting for an event.

- **7.1 Layout:** a first and a last index. Each row stores the next and previous index in its frequently used array.
- **7.2 Why links:** a thread must leave the middle of a queue when it is ended or its priority changes, and joining one must never fail.
- **7.3 One at a time:** a row has one pair of links, so it is in at most one queue.
- **7.4 Priorities:** the ready threads are one queue per priority, for all cores together.
- **7.5 Callers:** the owner's lock.
- **7.6 Cost:** constant.

## 8 Reader

Bytes the kernel did not write: ACPI tables, USB descriptors, partition tables.

- **8.1 Layout:** a slice, an offset and a failed flag.
- **8.2 Operations:** read a little-endian integer, or skip. To move elsewhere, set the offset; the next read checks it.
- **8.3 Failure sticks:** a read past the end returns zero and sets the flag. A parser reads a whole structure, then checks once.
- **8.4 Cost:** one comparison per read.

## 9 Lock

- **9.1 Kind:** a ticket spinlock, so waiting cores are served in order.
- **9.2 Interrupts:** off while it is held.
- **9.3 Rank:** every lock has a number, and a core takes them only in rising order. Breaking the order is a panic.
- **9.4 Length:** never held across a wait for a device.

## 10 Not included

| Structure | Instead |
|---|---|
| Balanced tree | Not needed: a nugget has three address ranges, fixed at its start. |
| Timer heap | A small array of deadlines per core |
| Hash table | Added with the page cache, its first user |
| Growable array | Section 1.3 |
| Reference count | Handles go stale safely. Memory shared between processes will need a count. |

A structure starts inside its first user and moves to `base` when a second one needs it. Then it gets a section here.

## 11 Threads

- **11.1 Order:** the most urgent ready thread runs. Equal ones take turns of 10 ms; there is no tick otherwise. One that gives way to more urgent work goes on with its turn afterwards. A thread can lose its core between any two instructions, unless it holds a lock.
- **11.2 Cores:** a ready thread goes to the core it ran on last if that is idle, then to any idle core, then to one that does less urgent work. One lock guards all of it.
- **11.3 Event:** says that something may have happened, and is remembered until somebody waits. One waiter wakes for each. A thread can wait for up to 64 at once, and learns which one it was. The waiter looks for itself, waits, and looks again.
- **11.4 Mutex:** keeps other threads out across a wait for a device, where a lock (section 9) may not be held. It is handed over in order.
- **11.5 Interrupts:** a handler raises an event and does nothing else. The work is done by a thread.
- **11.6 Lifetime:** threads of the kernel never end. Their stacks come from the boot arena.

## 12 Sources

We write our own, but others got here first:

- [sds](https://github.com/jakubtomsu/sds): fixed-capacity structures in Odin, and the shape of the pool and the ring
- [core:container/handle_map](https://pkg.odin-lang.org/core/container/handle_map/): checking that a row is in use as well as its generation
- [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md): all memory set aside at startup, and a limit on everything
- [seL4](https://github.com/seL4/seL4): a process pays for its kernel objects, from memory used linearly
- [Tina](https://github.com/pmbanugo/tina): one core, one owner, and rings between them
- [Linux's maple tree](https://docs.kernel.org/core-api/maple_tree.html): wide nodes for address ranges

## 13 Nuggets

A nugget is one isolated program: Ring 3, one thread, and page tables of its own. The kernel gains a mechanism only if the processor provides it, a specification defines it, or a nugget that exists cannot work without it.

- **13.1 Image:** PE, sections only, built into the kernel. No imports, no relocations.
- **13.2 Memory:** the image, a stack of the size the image asks for, and the pages it shares with whoever uses it. All of it is fixed at the start. The shared parts lie one behind the other, and their address is the argument of `nugget_main`.
- **13.3 Calls:** two, by `SYSCALL`, with the number in `eax` and a handle in `r10`. `0` waits for an event, until the time in `r8` if that is not 0; `1` raises one. `rcx`, `r11` and the registers a procedure may change are lost.
- **13.4 Handles:** indexes into a small table of events that is filled at the start. There is nothing else a nugget can name.
- **13.5 Talking:** through the shared memory. An event passes the turn, and only the side whose turn it is touches the memory. The kernel still checks every value it takes from there, once, and keeps its own state elsewhere.
- **13.6 End:** whatever the processor refuses ends the nugget, as does a wrong call. Its events are raised, so whoever waits for it finds out. There is no call to exit. The kernel can also stop one from outside: a busy one ends at its next interrupt.
- **13.7 Registers:** the x87 and SSE registers are kept across switches, and no nugget sees those of another. AVX is off.
- **13.8 Restart:** an ended nugget can start again from the beginning, in the same memory. Whoever uses it decides so, and first clears the events they share.
