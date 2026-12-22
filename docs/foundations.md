# Foundations

How the kernel uses memory, and the few data structures everything else is built from. Code cites this page as it cites a hardware specification: `// Foundations 4.2`.

**Status:** `Arena`, `Reader`, `Ring` and `Lock` exist, in `kernel/base`; section 11 is `kernel/thread`. The rest is a design. A section number never changes meaning; a change to a rule here comes before the code that needs it.

## 1 Memory

### 1.1 Lifetimes

There is no general-purpose allocator. Memory is grouped by when it dies, and each group is one linear arena:

| Lifetime | Arena | Holds |
|---|---|---|
| Forever | Boot | Device queues, tables, the storage of every pool |
| One system call or interrupt | Scratch, one per core, rewound on exit | Copied paths, temporary lists |
| One process | Process, dropped whole at exit | Its address ranges, its handles, its threads' kernel state |

Something whose death cannot be predicted gets a row in a pool (section 4), and the pool's storage comes from an arena.

### 1.2 Pages

Physical pages are the one exception, because programs return them in any order. Until there are programs, nothing is returned and the boot arena holds the longest run of free memory. After that, `memory` tracks pages in a bitmap (section 6). Each core keeps a small stack of free pages, so the common case touches nothing shared. Every later arena gets its memory from here.

### 1.3 Capacity

Capacities are set once at boot and never change. Boot runs in this order:

1. Discover the RAM, cores and devices.
2. Compute every capacity from what was found.
3. Carve the storage from the boot arena.

A capacity guessed in the source is wrong on the next machine. A table that grows needs a heap, and moves rows that others point to.

### 1.4 Full

Every insertion can fail, and reports it to its caller. The kernel never ends one program to make room for another. A process pays for its own kernel objects from its own arena, so running out harms only that process.

### 1.5 Programs

The kernel gives programs whole regions of pages and nothing smaller. Our own user library follows the same lifetimes and has no `malloc`.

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

Rows that come and go one at a time: processes, threads, open files, devices.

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
| Balanced tree | Address ranges are a sorted array per process, searched by halves. If real programs need thousands of ranges, use a B-tree with wide nodes. |
| Timer heap | A small array of deadlines per core |
| Hash table | Added with the page cache, its first user |
| Growable array | Section 1.3 |
| Reference count | Handles go stale safely. Memory shared between processes will need a count. |

A structure starts inside its first user and moves to `base` when a second one needs it. Then it gets a section here.

## 11 Threads

- **11.1 Order:** the most urgent ready thread runs. Equal ones take turns of 10 ms; there is no tick otherwise. One that gives way to more urgent work goes on with its turn afterwards. A thread can lose its core between any two instructions, unless it holds a lock.
- **11.2 Cores:** a ready thread goes to the core it ran on last if that is idle, then to any idle core, then to one that does less urgent work. One lock guards all of it.
- **11.3 Signal:** says that something may have happened, and is remembered until somebody waits. One waiter wakes for each. The waiter looks for itself, waits, and looks again.
- **11.4 Mutex:** keeps other threads out across a wait for a device, where a lock (section 9) may not be held. It is handed over in order.
- **11.5 Interrupts:** a handler raises a signal and does nothing else. The work is done by a thread.
- **11.6 Lifetime:** threads of the kernel never end. Their stacks come from the boot arena.

## 12 Sources

We write our own, but others got here first:

- [sds](https://github.com/jakubtomsu/sds): fixed-capacity structures in Odin, and the shape of the pool and the ring
- [core:container/handle_map](https://pkg.odin-lang.org/core/container/handle_map/): checking that a row is in use as well as its generation
- [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md): all memory set aside at startup, and a limit on everything
- [seL4](https://github.com/seL4/seL4): a process pays for its kernel objects, from memory used linearly
- [Tina](https://github.com/pmbanugo/tina): one core, one owner, and rings between them
- [Linux's maple tree](https://docs.kernel.org/core-api/maple_tree.html): wide nodes for address ranges
