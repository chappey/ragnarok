# notes

Notes and tasks, in plain Markdown files.

## Description

`notes` shows the `.md` and `.txt` files of one folder, but not those in folders below it. Every change is saved at once, so there is no key for that. If another program has changed the note meanwhile, nothing is saved: the new text is shown, and the line that you were typing can be added to it.

A line `- [ ] text` is a task. `[[name]]` is a link to another note, and `#home` a tag, which is listed below the notes.

A note of more than 256 KiB is only shown.

## Keys

- `n`, `d`: make a note, delete one
- `a`, `o`, Enter: add lines at the end, below this one, or change this one
- Space: tick a task off, or on again
- `x`, `u`: cut a line out, take the last change back
- `/`, `#`: find a pattern, or show only one tag
- `f`, `b`: follow a link by its number, go back
- `p`, `Ctrl+P`: show the preview, save as a PDF
- `e`, `q`: open the note in `edit`, quit

## Examples

```
notes
notes 1:/lists
```

## Files

- `1:/notes`: the folder, if no other is named

## See also

`edit`, `read`, `convert`