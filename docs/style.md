# Style

How code and commits are written here. The shape of the kernel is in [architecture.md](architecture.md).

Older files predate this page. Bring a file into line when you change it for another reason, in a commit of its own.

## Memory and data

- **No heap.** The kernel builds with an allocator that panics, so a hidden allocation stops it.
- **Capacities are computed at boot** from the machine and never change. Say where each number comes from, and decide what "full" means.
- How memory is grouped and which data structures exist is in [foundations.md](foundations.md).
- Refer to a pool's rows by index and generation, never by a pointer that can go stale.
- Zero is a valid start for every struct, and index 0 means none.

## Hardware

- Every wait on a device has a bound in time, not in loop turns, and says so in the log when it passes it.
- Device registers go through the `mmio_*` procedures. Name a register or bit when it is used more than once.
- Trust nothing a device or the firmware reports: check lengths, counts and indexes before use.
- Cite the specification for every register block, structure and procedure that follows one, in one line above it. Do not cite each bit.
  - Link to the section where the text is on the web: `// https://uefi.org/specs/UEFI/2.11/...#efi-table-header`.
  - Otherwise give the name, version and section: `// NVMe Base 2.4, 3.5.1`.
  - Say why in the same comment when the code would look odd without it.
  - Open the text before citing it. If it is not public, say so instead of guessing a number.

## Procedures

- Kernel procedures are `proc "contextless"`; interrupt and firmware entry points are `proc "c"`.
- Names are `snake_case` procedures, `Ada_Case` types and `SCREAMING_CASE` constants. A procedure is `subject_verb`: `page_map`, `queue_submit`.
- The build runs the compiler's vet checks. An unused procedure fails it.

## Comments

- A file header is at most three lines and states purpose and ownership.
- Say why, not what. Put an invariant in one line where the code relies on it.
- Use `/* ... */` for three lines or more.

## Correctness

- State what a specification fixes with `#assert`: the size of a structure, the offset of a field.
- A global may start only with constants. The kernel does not run the code Odin generates for any other initial value, so the global silently stays zero; set it in `init`.
- There are no test suites or self-test commands here. Try a change as hard as it deserves before committing it, then commit the result and not the scratch work.

## Commits

The history is linear, and every commit builds, boots and makes one logical change.

```text
Kernel: Map every page of RAM

Why the change exists or what it trades, wrapped at 72 columns. The diff
already shows what changed.
```

- **Subject:** `Category: Summary`, at most 72 characters, starting with a capitalized imperative verb and with no full stop. The category is `Kernel`, `Nuggets`, `Tools`, `Documentation` or `Meta`, or several joined with `+`.
- **Body:** optional, after a blank line, at most 72 columns. No `Signed-off-by:` lines.
- **No merge commits.** Rebase onto `master` and fast-forward.
- **No commits that fix your own unpushed ones.** Amend, or use `git commit --fixup` and `git rebase --autosquash`.

A hook checks the message. Enable it once per clone:

```
git config core.hooksPath .githooks
```
