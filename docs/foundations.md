# Foundations

How the kernel uses memory, and the few data structures everything else is built from. Code cites this page as it cites a hardware specification: `// Foundations 4.2`.

**Status:** `Arena`, `Reader` and `Ring` are in `kernel/dsa`, the pool (4) in `kernel/block`, the bitmap (6) in `kernel/memory`, the queue (7) and threads (11) in `kernel/thread`, locks (9) in `kernel/arch`, and tasks (13) in `kernel/task`. A section number never changes meaning; a change to a rule here comes before the code that needs it.

## 1 Memory

### 1.1 Lifetimes

There is no general-purpose allocator. Memory is grouped by when it dies, and each group is one linear arena:

| Lifetime | Arena | Holds |
|---|---|---|
| Forever | Boot | Device queues, tables, the storage of every pool |
| One USB device | Two, empty again when it is unplugged | Its rings and buffers, and apart from them its drivers |
| One task (section 13) | None: pages up to its limit, all given back when it ends | Its image, its stack, its page tables, its regions |

Something whose death cannot be predicted gets a row in a pool (section 4), and the pool's storage comes from an arena.

### 1.2 Pages

Every page of RAM that the firmware leaves is tracked by a bit (section 6), in one bitmap for each run of memory. `pages_free` takes them back.

- **For devices and tables**, `pages_alloc` and `boot_push_pages` return pages that follow one another.
- **For programs**, `region_fill` takes single pages from wherever they are, and keeps a list of them. So a program never fails for want of a large hole, however long the machine has run.

All of them are zeroed. Taking or freeing a page twice is an error of the kernel and stops it.

The boot arena grows up from the bottom of the longest run, and other pages are handed out from the top down. Neither has a size of its own: they share what is there until they meet.

Pages are freed only once nothing can reach them: no page table, no device, and no core's TLB.

### 1.3 Capacity

Capacities are set once at boot and never change. What follows the machine, such as cores, PCI devices and the slots of a controller, is counted before its storage is carved from the boot arena, as a number guessed in the source is wrong on the next machine. The rest are limits of our own, each a named constant. A table that grows needs a heap, and moves rows that others point to.

### 1.4 Full

Every insertion can fail, and reports it to its caller. The kernel never ends one task to make room for another, and a task cannot make the kernel spend memory beyond its own limit.

### 1.5 Programs

A program is a task (section 13). It can ask for whole regions up to its limit and uses each linearly. There is no `malloc`.

## 2 Layout

These hold for every structure below.

- **2.1** Refer to a row by a 32-bit index, not a pointer, unless the row stays while somebody refers to it (13.1). It is half the size, survives a copy, and can be checked. Index 0 means none.
- **2.2** All bytes zero is a valid, empty structure.
- **2.3** Split a row by how often it is used. What the scheduler reads for every thread is one array; saved registers are another.
- **2.4** Two cores never write to the same 64-byte cache line. `#assert` it where it matters.
- **2.5** Capacities of rings are powers of two, so wrapping is a mask.
- **2.6** A structure does not own its storage. It takes a slice, so the same code serves the boot arena and that of a device.

## 3 Arena

- **3.1 Layout:** a base, a size and an offset.
- **3.2 Operations:** `arena_push` returns zeroed, aligned memory, and `arena_reserve` the same without zeroing it.
- **3.3 Callers:** one owner. It takes no lock. Only the boot arena is shared between cores, under the lock of the pages.
- **3.4 Cost:** constant, plus zeroing.
- **3.5 Full:** returns nil. During boot that is a panic.

## 4 Pool

Rows that come and go one at a time. Disks are the only ones so far that others name by a number with a generation. They are few enough that a free row is found by looking at each, so 4.5 is for the second user.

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

Between the kernel and a program, each side's count is in shared memory, but the kernel keeps its own and checks the other's (Drivers 11.3).

Two things that look like this are not. The log overwrites its oldest bytes. NVMe and xHCI queues mark entries with a phase or cycle bit, so they stay with their drivers.

## 6 Bitmap

Claiming numbers from a fixed range: pages.

- **6.1 Layout:** 64-bit words, one bit per number, set when taken.
- **6.2 Operations:** claim any, claim many from anywhere, claim a contiguous run, release.
- **6.3 Callers:** the owner's lock.
- **6.4 Cost:** one word scanned per 64 numbers.
- **6.5 Full:** the claim fails.

## 7 Queue

Rows waiting in order: ready threads, and threads that wait for a mutex. The waits for an event are linked in the same way, in rows of their own, as one thread can have 64.

- **7.1 Layout:** a first and a last index. Each row stores the next and previous index in its frequently used array.
- **7.2 Why links:** a thread must leave the middle of a queue when it is ended, when its time is up, or when another of its events came first, and joining one must never fail.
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
| Balanced tree | Not needed: a task has at most 64 mappings, few enough to look at each. |
| Timer heap | A short list of the threads that sleep, for each core |
| Growable array | Section 1.3 |

A structure starts inside its first user and moves to `kernel/dsa` when a second one needs it. Then it gets a section here.

## 11 Threads

- **11.1 Order:** the most urgent ready thread runs. Equal ones take turns of 10 ms; there is no tick otherwise. One that gives way to more urgent work goes on with its turn afterwards. A thread can lose its core between any two instructions, unless it holds a lock.
- **11.2 Cores:** a ready thread goes to the core it ran on last if that is idle, then to any idle core, then to one that does less urgent work. One lock guards all of it.
- **11.3 Event:** says that something may have happened, and is remembered until somebody waits. One waiter wakes for each. A thread can wait for up to 64 at once, and learns which one it was. The waiter looks for itself, waits, and looks again.
- **11.4 Mutex:** keeps other threads out across a wait for a device, where a lock (section 9) may not be held. Unlocking wakes the first that waits, and whoever comes first gets it. A thread that was woken and came too late is handed it next, so nobody waits for ever.
- **11.5 Interrupts:** the handler of a device raises an event and does nothing else. The work is done by a thread.
- **11.6 Lifetime:** threads of the kernel never end. Those of programs come and go in rows of their own. Every stack in the kernel comes from the boot arena, so its page tables never change after the boot.
- **11.7 TLB:** whoever takes a mapping away asks each core that has those page tables loaded to load them again, and waits until it has. No lock is held meanwhile and interrupts are on, as two cores may ask each other. Page tables are freed only after every core has left them.

## 12 Sources

We write our own, but others got here first:

- [sds](https://github.com/jakubtomsu/sds): fixed-capacity structures in Odin, and the shape of the pool and the ring
- [core:container/handle_map](https://pkg.odin-lang.org/core/container/handle_map/): checking that a row is in use as well as its generation
- [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md): all memory set aside at startup, and a limit on everything
- [seL4](https://github.com/seL4/seL4): a process pays for its kernel objects, from memory used linearly
- [Tina](https://github.com/pmbanugo/tina): one core, one owner, and rings between them
- [Linux's maple tree](https://docs.kernel.org/core-api/maple_tree.html): wide nodes for address ranges

## 13 Tasks

What a program can do is in [abi.md](abi.md). This is how the kernel keeps it.

- **13.1 Objects:** events, regions and tasks have a row each, with a count of the handles, mappings and waits that hold it. Of events and regions there are as many rows as every task together could hold, so only a task's own table can be full; there are 64 tasks. Handles point at the rows, which are not used again while somebody holds them.
- **13.2 Locks:** one lock guards all handle tables and counts, and is held for a few instructions. Mappings have a mutex in each task, as changing them waits for other cores.
- **13.3 Values from outside:** the kernel copies what a call points to before it looks at it, and reads it by its physical address, so SMAP stays on throughout. A program's image is read once, front to back, while someone may be changing it.
- **13.4 Ending:** a stopped thread ends when it is about to go back to its program, never inside the kernel. A wait that a program asked for is cut short for this; the kernel's own waits are not. The last thread leaves the page tables, frees them, lets go of everything, and only then does the row say that the task is gone.
- **13.5 Memory shared with the kernel:** Drivers 11.3 and 12.3, and Kernel ABI 6.6.
