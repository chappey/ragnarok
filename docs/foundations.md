# Foundations

How the kernel manages memory and the small set of data structures it builds on. Source comments cite sections here directly (`// Foundations 4.2`). Section numbers stay fixed; if a rule changes, update this document before changing the code.

**Where things live:** `Arena`, `Reader`, and `Ring` are in `kernel/dsa` (programs have the same `Arena` in `lib:dsa`); the pool (4) is in `kernel/block`; the page bitmap (6) is in `kernel/memory`; queues (7) and threads (11) are in `kernel/thread`; locks (9) are in `kernel/arch`; tasks (13) are in `kernel/task`.

## 1 Memory

### 1.1 Lifetimes

The kernel has no general-purpose heap (`malloc`/`free`). Instead of managing millions of individual object lifetimes, memory is grouped by when the whole group dies, with one linear arena per lifetime:

| Lifetime | Backing | Holds |
|---|---|---|
| Boot to power-off | Boot arena | Device queues, kernel tables, storage for all fixed pools |
| One USB device | Two arenas, reset on unplug | DMA rings/buffers (device-writable) and driver state (separate) |
| One task (section 13) | Page quota | PE image, stack, page tables, and mapped `Region`s (all reclaimed together on exit) |

Objects whose individual lifetimes cannot be predicted (disks, tasks, handles) get slots in a fixed-capacity pool (section 4) whose backing array comes from the boot arena.

*Trade-off:* Grouping lifetimes eliminates fragmentation, leaks, and use-after-free across the kernel. The cost is that every pool needs an explicit capacity bound decided up front, and any subsystem that genuinely needs arbitrary-size dynamic allocations later would need a dedicated allocator rather than pretending an arena fits.

### 1.2 Pages

All usable physical RAM reported by UEFI is tracked by a page bitmap (section 6), one bitmap per contiguous RAM run. `pages_free` returns pages to the bitmap.

- **Device and kernel tables:** `pages_alloc` and `boot_push_pages` allocate physically contiguous runs.
- **User tasks:** `region_fill` allocates individual 4 KiB pages from anywhere in RAM and records them in a page list, so user memory never fails due to physical fragmentation.

Every allocated page is zeroed before handover. Double allocation or double free halts the kernel immediately.

In the largest free RAM run, the boot arena grows upward from the bottom while the page allocator hands out pages downward from the top; they share the region without needing a hardcoded split.

A page is never returned to the free bitmap until nothing can touch it: no page table entry, no active DMA transfer, and no core's TLB.

### 1.3 Capacity

All kernel capacities are fixed at boot and never reallocated at runtime.

- Hardware-dependent sizes (core count, PCI devices, controller slots) are read from the machine before carving space from the boot arena, rather than guessing constants in source.
- Policy limits (`TASKS_MOST`, `HANDLES_MOST`, etc.) are explicit named constants.

Fixed arrays avoid hidden reallocations and pointer invalidation when tables grow. The downside is hard ceilings: pick limits generously enough that normal workloads do not trip them, and treat exhaustion as a normal error path everywhere.

### 1.4 Handling Full

Every insertion into a fixed structure can fail and reports failure to its caller. Exhaustion on a user request returns an error (`No_Memory` or `Full`). The kernel never panics on user OOM and never kills one task to make room for another. A task cannot force the kernel to spend memory beyond that task's page limit.

### 1.5 Programs

A user program is a task (section 13). It allocates whole 4 KiB pages through `region_new` up to its page limit. There is no kernel-supplied heap. Userspace mostly uses static globals, and whole regions through `ipc.memory_new` and `ipc.memory_free`. Things that die together share one region behind an `Arena` (section 3; `lib:dsa` has its own copy). Every page is committed when it is asked for; reserving address space first would need a change to the ABI ([interfaces.md](interfaces.md) 6.2).

## 2 Data Structure Conventions

Every structure in this document follows six rules:

- **2.1 Indices over pointers.** Reference pool rows by 32-bit index rather than raw pointer, except where a row is guaranteed pinned for the lifetime of the reference (13.1). Indices are half the size, survive copies, and can be bounds-checked. Index `0` means none.
- **2.2 Make the zero value useful.** All-bytes-zero is a valid, empty instance whenever practical. Because fresh pages and boot-arena allocations are already zeroed, initialization is often free.
- **2.3 Split hot and cold data.** Keep scheduler-hot thread fields in one dense array and cold saved register contexts in a separate array.
- **2.4 Avoid false sharing.** Two cores never write to the same 64-byte cache line. Enforce alignment with `#assert` where it matters.
- **2.5 Power-of-two rings.** Ring capacities are powers of two so index wrapping is a bitmask.
- **2.6 Caller-owned storage.** Data structures take a backing slice instead of allocating their own memory, so the same code works on the boot arena, a device arena, or static arrays.

## 3 Arena

Linear bump allocator for grouped lifetimes.

- **3.1 Layout:** base pointer/slice, capacity, current offset.
- **3.2 Operations:** `arena_push` returns zeroed aligned bytes; `arena_reserve` skips zeroing when the caller overwrites immediately.
- **3.3 Concurrency:** single-owner, lock-free. Only the global boot arena is shared across cores, protected by the page-allocator lock.
- **3.4 Cost:** O(1) bump plus zeroing.
- **3.5 Full:** returns `nil`. Exhausting the boot arena during boot panics.

## 4 Pool

Fixed-capacity slot table for objects that appear and disappear in arbitrary order. Currently used for disks (`kernel/block`); with few entries it scans linearly for a free slot, deferring the free-list optimization (4.5) until a second, larger caller needs it.

- **4.1 Handle:** 32-bit slot index + 32-bit generation. Anything that outlives a call or crosses into userspace uses a generational handle, never a bare index.
- **4.2 Generation:** odd when occupied, even when free. Both insert and remove increment by 1, so zero is always free and the zero handle is always invalid.
- **4.3 Validation:** every lookup (including removal) verifies bounds, odd generation, and exact generation match.
- **4.4 Wrap:** if a slot's generation would wrap around `u32`, that slot is retired permanently.
- **4.5 Layout:** generations live in a parallel array separate from the payload rows; free-list indices can reuse the same array once needed.
- **4.6 Concurrency:** guarded by the owning subsystem's lock.
- **4.7 Cost:** O(1) lookup (one generation check, one row load).
- **4.8 Full:** returns the zero handle.

## 5 Ring

Lock-free single-producer, single-consumer queue (ISR to thread, or core to core).

- **5.1 Layout:** producer counter and consumer counter sit on separate 64-byte cache lines. Each side caches the last value it observed from the other side on its own cache line.
- **5.2 Counters:** monotonic 64-bit counters that never wrap back to 0 in practice; slot index is `counter & mask`.
- **5.3 Concurrency:** strictly one producer and one consumer. Multiple producers use one ring each.
- **5.4 Cost:** O(1), wait-free. Cross-core cache lines are only read when the cached count says the ring might be full or empty.
- **5.5 Full:** `ring_push` returns `false`; the caller decides whether to drop or retain the item.

Across the kernel/userspace boundary, counters live in shared memory, but the kernel keeps private shadow copies and validates untrusted user counters against them (Drivers 11.3).

Two structures look similar and stay separate on purpose: the kernel log ring overwrites oldest bytes on wrap, and NVMe/xHCI hardware rings use device-defined phase/cycle bits.

## 6 Bitmap

Dense bitset for tracking free physical page frames.

- **6.1 Layout:** array of `u64` words, one bit per page (`1` = allocated).
- **6.2 Operations:** allocate one page, allocate many non-contiguous pages, allocate a contiguous run, free.
- **6.3 Concurrency:** guarded by the page-allocator lock.
- **6.4 Cost:** scans 64 pages per word.
- **6.5 Full:** returns failure; never panics on user allocation paths.

## 7 Queue

Intrusive doubly-linked list over pool indices: used for ready threads, mutex wait queues, and event wait entries (wait entries live in their own pool since one thread can wait on up to 64 events simultaneously).

- **7.1 Layout:** head and tail indices; each row stores `next`/`prev` indices in its hot array.
- **7.2 Why intrusive links:** a thread must be removable from the middle of a wait queue in O(1) on cancellation, timeout, or another event firing first, and enqueuing must never fail or allocate.
- **7.3 Membership:** one link pair per row, so a row belongs to at most one queue at a time.
- **7.4 Priorities:** ready threads use one queue per priority level, shared across all cores.
- **7.5 Concurrency:** guarded by the owning subsystem's lock.
- **7.6 Cost:** O(1) push, pop, and middle-unlink.

## 8 Reader

Bounds-checked binary cursor for parsing untrusted external bytes (ACPI tables, USB descriptors, GPT headers).

- **8.1 Layout:** byte slice, current offset, sticky `failed` flag.
- **8.2 Operations:** read little-endian integers or advance offset; seeking sets the offset and defers bounds checking to the next read.
- **8.3 Sticky failure:** reading past the end returns `0` and latches `failed = true`. Parsers read an entire struct and check `failed` once at the end instead of branching after every field.
- **8.4 Cost:** one bounds check per read.

## 9 Lock

Short-duration mutual exclusion between CPU cores.

- **9.1 Kind:** fair FIFO ticket spinlock so waiting cores acquire in arrival order.
- **9.2 Interrupts:** local interrupts are disabled for the entire time a spinlock is held, preventing ISR deadlock on the same core.
- **9.3 Lock ranking:** every spinlock has a static rank and must be acquired in strictly ascending order. Out-of-order acquisition panics immediately.
- **9.4 Scope:** never held across a blocking wait or device I/O.

## 10 What Is Left Out (For Now)

| Structure | Why it is not here yet |
|---|---|
| Balanced tree / maple tree | A task has at most 64 mappings; a linear scan over 64 entries is faster and simpler than a tree. |
| Timer heap | Each core keeps a short list of sleeping threads; `N` is small. |
| Growable dynamic array | Fixed boot capacities (1.3). |

A data structure starts private inside its first consumer and moves to `kernel/dsa` only when a second package actually needs it.

## 11 Threads

- **11.1 Scheduling:** highest-priority ready thread runs. Equal-priority threads share time in 10 ms slices; there is no periodic tick otherwise. A thread preempted by higher-priority work resumes with its remaining slice. Preemption can occur between any two instructions unless a spinlock is held.
- **11.2 Core placement:** a woken thread prefers its previous core if idle, then any idle core, then preempting lower-priority work. One scheduler lock guards the ready queues.
- **11.3 Event:** sticky binary signal. It stays raised until one waiter consumes it, waking one waiter. A thread can wait on up to 64 events at once and gets back the index of the first raised one. Pattern: check state, wait, check again.
- **11.4 Mutex:** blocking lock for critical sections that may sleep on device I/O (where spinlocks are forbidden). Unlock wakes the first waiter; if a latecomer races and loses, it stays at the head so no thread starves.
- **11.5 Interrupts:** device ISRs raise an `Event` and return. All device handling runs in threads.
- **11.6 Lifetimes:** kernel threads run forever; program threads come and go in a dedicated table. Every kernel stack is carved from the boot arena so kernel page tables never change after boot.
- **11.7 TLB shootdown:** unmapping a region interrupts every core that currently has that `vspace` loaded in `CR3`, waiting for acknowledgement with interrupts enabled and no spinlock held (so simultaneous shootdowns between cores cannot deadlock). Page tables are freed only after every core has switched off them (`vspace_leave`).

## 12 Influences

All code here is written from scratch, drawing ideas from:

- [sds](https://github.com/jakubtomsu/sds): fixed-capacity Odin structures and pool/ring layout
- [core:container/handle_map](https://pkg.odin-lang.org/core/container/handle_map/): occupied-bit + generation validation
- [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md): static upfront allocation and explicit bounds on every loop/table
- [seL4](https://sel4.systems): per-task accounting for kernel memory
- [Tina](https://github.com/pmbanugo/tina): single-owner cores connected by SPSC rings
- [Linux maple tree](https://docs.kernel.org/core-api/maple_tree.html): reference for when/if mapping counts ever outgrow linear scans

## 13 Tasks

The external interface is in [abi.md](abi.md). Internally:

- **13.1 Objects:** events, regions, and tasks live in fixed kernel tables with reference counts tracking handles, mappings, and active waits. Event and region pools are sized to cover the worst-case sum of all task handle tables (64 tasks total, 256 slots each, and 1024 for the first one, `init`, which holds one for each connection between two others), so global exhaustion cannot happen before a task's own table fills. Handles point directly at rows, which stay pinned until their reference count reaches zero.
- **13.2 Locking:** one global spinlock guards handle tables and refcounts for a few instructions at a time. Per-task mappings need no lock: a task has one thread, and only that thread changes them once it runs (before that, only its creator does). Unmapping still waits for a TLB shootdown (11.7), because an idle core, or one running a kernel thread, keeps the last task's page tables loaded. Unmapping clears page table entries but keeps the tables themselves until the task ends. They count against its limit, and later mappings at the same addresses reuse them.
- **13.3 Untrusted user pointers:** syscalls copy arguments via physical addresses looked up through the task's page tables so SMAP stays active throughout. PE images are read single-pass from start to finish in case another mapping mutates the file concurrently.
- **13.4 Termination:** a stopped thread exits on return to userspace, never mid-syscall inside the kernel. User-initiated `event_wait` calls are cancellable; internal kernel waits are not. When the task's thread exits, it leaves the `vspace`, frees page tables, drops all mappings and handles, marks the task gone, and raises `ended`.
- **13.5 Kernel/userspace shared memory:** see Drivers 11.3, Drivers 12.3, and Kernel ABI 6.6.
