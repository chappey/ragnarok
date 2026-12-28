## 38 INI Files: `userspace/lib/encoding/ini`

- **38.1 Text:** UTF-8 of at most 64 KiB, or what the caller allows, as `lib:media/song` does (88.4); a larger text reads as empty. Lines end with LF or CRLF. Spaces and tabs at both ends of a line, a title, a key, and a value do not count.
- **38.2 Comments:** Only whole lines, with `#` as the first character. There are none behind a value, so a color such as `#89b4fa` needs no quotes.
- **38.3 Sections:** `[title]`, without brackets inside. They do not nest. Keys above the first title are in the section `""`.
- **38.4 Keys:** `key = value`, split at the first `=`. The value is what stands there: no quotes, no escapes, and it may be empty. If a key is there twice, the last one counts. Callers ignore what they do not know.
- **38.5 Damage:** A line that is none of these, has control characters, or is not UTF-8 is passed over. Below a title that cannot be read all keys are passed over up to the next title, as nobody knows whose they are.
- **38.6 Writing:** `put` refuses whatever `next` would not give back exactly as it was, such as a value with spaces at its ends. `value_fit` makes of a name that somebody typed one that it takes.
- **38.7 Files that several programs write:** `keep.change` (`userspace/lib/system/config`) takes the right to write the file with `Create` (3.3), and only then reads it, so nobody loses what another has written in between. It waits up to 0.1 s for whoever is writing there, and writes nothing if nothing is new. `ini.put_merged` changes values in a text and leaves all other lines as they are; `ini.put_others` leaves out one section, which the program then writes behind the others. A file of more than 64 KiB is never written over.

```
reader  :: proc(text: string) -> Reader
next    :: proc(r: ^Reader) -> (section, key, value: string, ok: bool)
parse_i64   :: proc(text: string) -> (value: i64, ok: bool)
parse_bool  :: proc(text: string) -> (value, ok: bool)      // true, false
parse_color :: proc(text: string) -> (color: u32, ok: bool) // #RRGGBB
Writer      :: struct {into: []u8, count: int, ..}
put         :: proc(w: ^Writer, section, key, value: string) -> Error
put_comment :: proc(w: ^Writer, text: string) -> Error
```
