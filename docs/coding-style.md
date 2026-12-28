# Coding Style

How code in this repository is written. How a change gets in is in [CONTRIBUTING.md](../CONTRIBUTING.md), the data structures and their rules are in [foundations.md](foundations.md), and package boundaries are in [architecture.md](architecture.md#boundaries-between-packages).

Code is read far more often than it is written, mostly by someone skimming for the part that matters. When a rule here makes a piece of code harder to read, the rule is wrong there.

## Names

| Kind | Form | Example |
|---|---|---|
| Procedure | `snake_case`, subject before verb | `region_map`, `queue_submit` |
| Type | `Ada_Case` | `Interrupt_Frame` |
| Constant | `SCREAMING_CASE` | `PAGE_SIZE` |
| Global variable | `g_` in front | `g_pages_free` |
| Limit | `_MOST` or `_LEAST` behind | `TASKS_MOST` |
| Quantity with a unit | the unit behind | `deadline_us`, `memory_bytes` |

- Use the terms of operating systems literature and of the specifications: URL, buffer, cache, socket. Don't invent others.
- Avoid words that fit anything, such as `Step`, `Place`, `Kind`, or `kept`, where a precise one exists.
- The same goes for log lines and messages to the user: `Invalid URL`, not `That is no address of a page`.

## Comments

Write for someone who knows operating systems but not this file.

- **Say why.** Also usage, units, and invariants. Never what the signature or the next line already says.
- **Be direct.** Start with a verb or the thing itself, and use the technical term.
- **Name what you refer to.** If `it`, `that`, or `the other one` only makes sense after reading the code below, use the name.
- **Point, don't repeat.** Give the short reason here and cite the longer one: `Foundations 9.3`, `Drivers 8.4`.
- **Keep trailing comments to a phrase.** A comment that needs a second sentence goes above the line.
- Use `/* ... */` from three lines on.

```odin
// Right:
// Restarts the timer. 0 stops it. A wait longer than the counter can hold fires early.

// Wrong: vague, and in roundabout words
// Starts the timer over. 0 stops it. A wait too long for the counter ends early.
```

### File headers

At most three lines: what the file owns and how it fits into the package. One file of a package, the one with its public interface, may follow that with a list of the package's files, a line for each.

### `our choice`

This marks a number that no specification dictates, so that nobody searches for its source, and anybody may change it. Add the reason unless it is obvious:

```odin
STACK_PAGES :: 8 // our choice; the page below catches an overflow
START_US    :: u64(1_000_000) // our choice: a core takes well under a millisecond, but an emulator may not get to run it
```

### Citations

Cite once, above the register block, wire structure, or procedure that follows the specification, not on every field.

- **On the web:** the exact anchor, `// https://uefi.org/specs/UEFI/2.11/...#efi-table-header`.
- **As a document:** name, version, and section, `// NVMe Base 2.4, 3.5.1`.
- **An algorithm:** its name and a source, and where the code deviates from it.

Open the source before citing it, and never guess a section number. If a specification is not public, say so.

## Procedures and Types

- Kernel procedures are `proc "contextless"`. Those that hardware, firmware, or assembly calls are `proc "c"`.
- Return a small enum of the package (`Error :: enum u8`), not an error string, so that callers can `switch` over it.
- Prefer an iterator (`next(&it) -> (value, ok)`) or a buffer of the caller to a callback. Where a callback is needed, give it a `user_ptr: rawptr`.
- Mark what other packages must not use `@(private)`.
- Libraries opt out of the check for unused procedures with `#+vet !unused-procedures` on line 1.

## Data

[Foundations 2](foundations.md#2-data-structure-conventions) has the rules for data structures. Beyond those:

- **No hidden allocations.** The kernel and userspace build with `-default-to-panic-allocator`, so an accidental one fails loudly.
- **Bounds are explicit.** Every fixed capacity is a named constant, and running out is handled (Foundations 1.4).
- **Distinct types where a mix-up is silent:** handles, physical and virtual addresses, sectors.
- **Signed counts.** Use `int` or `i64` for counts, sizes, and offsets, so that a subtraction cannot wrap. Unsigned types are for bit masks, registers, and counters that wrap on purpose.
- **Constant globals only.** Freestanding builds do not run Odin's startup code, so a global with any other initial value silently stays zero. Set it in `init`.

## Hardware

- Every wait on a device has a limit in microseconds, never a loop count, and logs when it runs out.
- Access device registers through `arch.mmio_*`. Name each register, and each bit mask used more than once.
- Check every length, count, and index from firmware, a disk, or a device before using it.
- Check the size and the field offsets of every structure that a specification defines with `#assert`.
