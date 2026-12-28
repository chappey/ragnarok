# Library Design

What belongs into `userspace/lib`, and what its packages have in common. How code looks is in [coding-style.md](coding-style.md), and which package may import which is in [architecture.md](architecture.md#boundaries-between-packages).

## Questions

Each package is held against these, and against the same part of the systems below.

1. **Boundary:** Does one package own the job? A second copy is allowed only for a reason that is written beside it, as with keys that must be read in constant time.
2. **Names:** Does a call have the name that Go or Odin gives it, if they have it?
3. **Shape:** Do packages that do similar things look alike? The destination comes first: `encode(into, bytes)`, `decode(into, text)`.
4. **Errors:** An enum if a caller can do something about the kind of failure, otherwise `ok`. Never a text.
5. **Memory:** Who owns the buffer, and what happens if it is too small? Libraries don't allocate unless that is their purpose.
6. **Limits:** Is each one a named constant, and written down?
7. **Features:** Does a program of ours need it? A feature comes with the program that uses it, in one commit.

## References

| Part | Compared with |
|---|---|
| Text, encodings, compression, time, cryptography | Go's [`std`](https://pkg.go.dev/std), Odin's [`core`](https://pkg.odin-lang.org/core/), then Zig's |
| Files, processes, services | Go's `os` and `io`, then Plan 9 |
| User interface, drawing, settings, system | SerenityOS |
| Media, documents, web | The specification, then SerenityOS |

## What is left out

Something that others have and we may want one day is a comment below the package's header, not an empty procedure:

```odin
// Later: decoding piece by piece (Go encoding/base64.NewDecoder). When: a text does not fit into memory as a whole.
```

It names the feature, where to see it done, and what would make us need it. `odin run meta -- later` lists all of them. Only where a caller can already ask for the feature is there code, which returns an error such as `.Unsupported`.

Left out for good: reflection, an allocator interface, and an async runtime.

## What `check` sees to

`odin run meta -- check` fails if a table of base64 or hexadecimal digits or an `is_digit` appears outside its owner, or if a `Later` comment lacks its `When`. A new rule goes into `OWNERS` in `meta/build/library.odin`.