## 26 Diff & Patch: `userspace/lib/text/diff`

- **26.1 Algorithm:** Line-based linear-space Myers diff (Myers 1986, section 4b), including trailing newlines as part of line identity.
- **26.2 Step budget:** Worst-case runtime is $O(D^2)$, so callers supply a `steps` budget; if exhausted, the remaining open box is emitted as changed (valid diff, just non-minimal).
- **26.3 Unified format:** 3 lines of context; filenames containing spaces get a trailing tab. With `heads`, the last line above that begins with a letter stands behind `@@`, as in git.
- **26.4 Streaming apply:** `unified_apply` streams both input and patch line-by-line (no full-file buffering), skipping preamble lines before `---`, refusing patches missing a final newline, and requiring exact matches. A `Read` that is not `ok` means the end of the text; one that fails has to end the program instead.
- **26.5 Memory:** All buffers come from the caller.
- **26.6 Where a change stands:** Often the same lines can be added or removed at several places, as when a procedure is put behind another one that ends alike. `settle` moves each change, by 1000 lines at most, to where the other text changes too, or else to where it begins with the line that is indented least, best behind an empty line and not at a closing bracket. What the difference says stays the same, and so does its length.

```
Line :: struct {...}
Text :: struct {bytes: []u8, lines: []Line, count: int}
text_split    :: proc(bytes: []u8, lines: []Line) -> (text: Text, ok: bool)
work_count    :: proc(a, b: ^Text) -> int
compare       :: proc(a, b: ^Text, work: []i32, steps: int)
settle        :: proc(a, b: ^Text)
Error         :: enum u8 {None, Not_A_Diff, Malformed, Cut_Off, Several_Files, Mismatch}
error_text    :: proc(error: Error) -> string
unified_write :: proc(a, b: ^Text, name_a, name_b: string, put: proc(bytes: []u8), heads := false)
unified_apply :: proc(old, patch: proc() -> (line: []u8, whole, ok: bool), put: proc(bytes: []u8)) -> Report
```
