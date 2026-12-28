# man

Shows the manual page of a utility or an app.

## Description

How something is used, and what its options do, comes from the same table that the system itself goes by, so it always fits the program. Description, examples and files come from a page that somebody wrote.

`help` lists everything there is, and `help <name>` or `<name> --help` shows only the options.

## Examples

```
man grep
man git | grep -i branch
```

## Files

- `0:/man`: the pages, in Markdown

## See also

`help`, `doc`