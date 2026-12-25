# Style

Practical conventions for code and commits in this repository. For system layout, see [architecture.md](architecture.md); for memory and data structures, see [foundations.md](foundations.md).

Optimize for scannability and coherence over mechanical consistency. Most of the time you are skimming code to find what matters, not reading token by token.

## Memory and Data

- **No hidden heap allocations.** The kernel and userspace build with `-default-to-panic-allocator`, so any accidental dynamic allocation fails loudly instead of sneaking in.
- **Make the zero value useful.** Design structs so all-bytes-zero is a valid empty state wherever practical; fresh pages and arena allocations are already zeroed.
- **Explicit bounds.** Capacities are fixed at boot (Foundations 1.3). Document where each constant comes from and define what happens when a structure fills up.
- **Distinct types at dangerous seams.** Use `distinct` types where mixing integers causes silent bugs (handles, physical vs. virtual addresses, sectors). Prefer signed `int`/`i64` for counts, sizes, and offsets so intermediate subtractions do not silently underflow; keep unsigned types for bitmasks, hardware registers, and modular ring counters.

## Hardware

- Every device wait uses a real time bound (TSC/microseconds), never an arbitrary loop count, and logs when it times out.
- Access device registers through `mmio_*` helpers. Name any register or bitmask used more than once.
- Validate every length, count, and index arriving from firmware, disks, or hardware before using it.
- Cite the specification once above each register block, wire struct, or spec-driven procedure, not on every bitfield:
  - Public web spec: link the exact anchor (`// https://uefi.org/specs/UEFI/2.11/...#efi-table-header`).
  - Document spec: name, version, and section (`// NVMe Base 2.4, 3.5.1`).
  - Actually open and read the spec before citing it. Never guess section numbers; if a spec isn't public, say so.

## Procedures, Visibility, and Naming

- Kernel procedures are `proc "contextless"`; interrupt and UEFI entry points are `proc "c"`.
- Naming: `snake_case` procedures (`subject_verb`, e.g., `region_map`, `queue_submit`), `Ada_Case` types, `SCREAMING_CASE` constants.
- **Internal is not private.** Use a leading `_` for internal helpers that are not part of a package's advertised interface. Reserve `@(private)` / `#+private` for code that protects real invariants (hardware/page-table safety, unsafe internals) or platform backends. *(Existing packages currently use `@(private)` heavily; don't churn them unnecessarily, just stop treating privacy as a reflex.)*
- **Typed errors over strings.** Prefer small package-local error enums (`Error :: enum u8`) over free-form error strings, so callers can `switch` exhaustively and handle errors locally instead of blindly propagating them across package boundaries.
- **Callbacks.** Avoid callbacks when a pull iterator (`next(&it) -> (val, ok)`) or caller buffer works cleanly. When a callback is genuinely needed in `"contextless"` code, take a `user_ptr: rawptr` instead of forcing callers into globals.
- The build runs `-vet` and `-vet-unused-procedures` across `kernel/` and `userspace/`. Libraries opt out of unused-procedure checks with `#+vet !unused-procedures` on line 1.

## Naming Lexicon

Use the standard terms from OS literature and hardware specifications: URL, buffer, cache, error, directory, socket. This goes for comments, documentation, and messages to the user as much as for names. `Invalid URL` is better than `That is no address of a page`. Don't invent cute slang, and don't overload vague words (`Step`, `Place`, `Text`, `Space`, `Kind`) for unrelated concepts.

Retired names on the left should not creep back in:

| Retired | Use instead |
|---|---|
| `nugget` / `nugget_main` / `kernel/nugget` | `program` (`userspace/programs/`, entry `program_main`) and `Task` (`kernel/task`) |
| `door` (`door.wait`, `door.raise`) | `sys` (`userspace/lib/sys`: `sys.event_wait`, `sys.event_raise`, `sys.region_*`, `sys.task_*`) |
| `kernel/base`, `kernel/klib` | `kernel/dsa` for data structures, `kernel/log` for logging (name packages for what they do) |
| Relative imports (`../arch`, `../../lib/sys`) | `kernel:` and `lib:` collections (except in `meta/` and libraries shared with it) |
| `lib:proto` | `lib:ipc` |
| `tools/` (host) | `meta/` (`odin run meta -- ...`) |
| `kernel/screen` / `nuggets/desktop` / `docs/nuggets.md` | `kernel/display` / `userspace/programs/wm` / `docs/services.md` |
| `Signal` (handle) / `nugget.Part` | `Event` (`kernel/thread`) / `Region` (`kernel/memory`) |
| `memory.space_*` | `memory.vspace_*` (`workspace` belongs to `wm`) |
| `Step` (RPC / regex opcode) | `Op` (`Fs_Op`, `Net_Op`) / `Inst` (`pattern`) |
| `Shared` / `Answer` / `Talk` / `Words` | `Fs_Channel`/`Net_Channel` / `Response` / `Pipe` / `Start` arguments |
| `ask` / `asked` / `piece` / `missing_is_good` / `files_good` | `request`/`notify`/`call` / `chunk` / `allow_missing` / `check_status` |
| `say` / `complain` / `tool_lied` | `status_set` / `error_write` / `protocol_invalid` |
| `answer` (IPC) | `response`; requests are `handled`, turns are `Responded` |
| `virtio.give` / `take`, `virtio_net.give` / `take` | `queue_submit` / `queue_reap`, `submit` / `reap` |
| `audio.push` / `take` / `room_wait` / `samples_wait` | `audio_write` (programs) / `read` / `wait_readable` |
| `usb.Place` / `exfat.Place` | `usb.Route` / `exfat.Dir_Slot` |
| `font.Picture` / `Work` / `Text` | `font.Bitmap` / `font.Scratch` / `font.Renderer` |
| `wm.ours` / `the_window` / `g_space` / `space_show` | `handle_keybind` / `window_at` / `g_workspace` / `workspace_switch` |
| `tls.Take` / `later_in` | `Reader` / `handle_post_handshake` |

## Comments

- Keep file headers to three lines at most: what the file owns and how it fits in the package.
- Explain **why** and document **usage** and **invariants**; never restate what a procedure signature already says.
- Use `/* ... */` for comments of three lines or more.
- Name standard algorithms and data structures, cite a source you actually read, and note any intentional deviations.

## Correctness and Verification

- Encode every spec-mandated struct size and field offset with `#assert`.
- Globals may only initialize with constants; freestanding builds do not run Odin's runtime init procedures, so non-constant global initializers silently stay zero. Initialize runtime state explicitly in `init`.
- **Before each commit:** `odin run meta -- ready` does all of what follows, and starts all scenarios at once. `check` compiles everything with all vet flags, for both hosts, without building it, and looks whether each section that a comment or a document cites is there (Services 90.5). `test` runs the tests in `tests/` on the host, and `test --vm` starts the built system in QEMU, several times at once, has each machine do what a scenario says, and powers it off.
- **Scenarios:** `tests/vm/` has a few short files that say what a machine does and what must come of it, one step in a line (`meta/scenario.odin` has all of them). They guard what everything else needs: tools and disks work, a file survives a restart, windows open and close. They wait for something to be there, such as `shows Saved` for a text in the window, and never for a time. Keep them few, as each commit pays for them. A scenario for one feature belongs in scratch: `test --vm <path>` runs it from anywhere. `{home}` in it is the address of a small web server for the files in `tests/vm/home/`, which the machine sees at an address at home. Its first line can say what machine it wants, such as `machine --memory=128M --screens=2 --disk=stick,free=64K` (Drivers 13.6), and it can cut the power, pull a disk out, change it, and put it back.
- **What belongs in `tests/`:** Libraries that need no system call, and parts of `exfat` and `net` that can do without, tested against something other than themselves: the examples of a specification, another implementation (`core:crypto`), or an invariant that holds for every input. Randomness has a fixed seed, so a failure repeats. All tests together take about a minute; what needs longer is run in scratch and not committed. They run on one thread, since the libraries fill their tables on first use and every program here has one thread.
- **One exception for pages:** `odin run meta -- conform web` runs [web-platform-tests](https://web-platform-tests.org/) against `lib:html` and `lib:page`, and compares with `meta/conform_web/results.txt`. The suite is not in the repository; without it the command says how to get it. A change to what pages look like runs it, and commits the results with `--update`.
- **The same for what scripts see of a page:** `odin run meta -- conform dom` runs the tests of that suite that judge themselves with its `testharness.js`, in `lib:js` with `lib:dom`, and compares with `meta/conform_web/scripts.txt`. A change to `lib:dom`, or to what it needs, runs it.
- **One exception for scripts:** `odin run meta -- conform js` runs the 54,000 files of [test262](https://github.com/tc39/test262) in `lib:js`. The runner and the list of what passes are in the repository, as only that list shows a regression; the suite is not, and stays optional. Run it after a change to `lib:js`, and commit the new list with the change that improves it.
- **What the tests do not cover:** The kernel, the drivers, and nearly all programs. `test --vm` shows that a boot works, not that each program does. `lib:ipc` and `lib:fmt` have no tests of their own yet. So still test a change as hard as it warrants: differential and fuzz harnesses in scratch, and its real callers in ephemeral VMs. The OS image itself ships no self-test commands.

## Commits

Keep history linear: every commit builds cleanly, boots, and makes one logical change.

```text
Kernel: Map every page of RAM

Explain why the change exists and what trade-off it makes, wrapped at
72 columns. The diff already shows what changed.
```

- **Subject:** `Category: Summary`, max 72 characters, capitalized imperative verb, no trailing period. Categories: `Kernel`, `Userspace`, `Documentation`, `Meta`, `Tests` (or joined with `+`).
- **Body:** optional, after a blank line, wrapped at 72 columns. No `Signed-off-by:` trailers.
- **No merge commits.** Rebase onto `master` and fast-forward.
- **No fixup noise.** Amend unpushed commits or squash with `git commit --fixup` + `git rebase --autosquash`.

Enable the commit-message hook once per clone:

```
git config core.hooksPath .githooks
```
