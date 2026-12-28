# doc

Finds and shows what the documents of the system say.

## Description

Without words, `doc` lists the documents, and with the name of one, its sections. `doc services 22.13` shows a section by its number, which is how comments in the code name one. Any other words are looked for in all documents, titles first.

The documents are about how the system is made. How to use a program is in `man`.

## Examples

```
doc
doc services
doc services 22.13
doc page cache
```

## Files

- `0:/docs`: the documents, which `read` opens too

## See also

`man`, `help`