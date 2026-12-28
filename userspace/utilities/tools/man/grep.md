# grep

Prints the lines that match a pattern.

## Description

`grep` reads the files that are named, or what comes through a pipe. With more than one file, each line has the name of its file in front. Of a file with zero bytes in it, it only says that it matches.

There is one kind of pattern in the whole system, the extended one: `.` is any character, `*`, `+` and `?` repeat what is before them, `[a-z]` is one of a set, `^` and `$` are the ends of a line, and `a|b` is either. `-F` takes the pattern as it is.

The exit status is 0 if a line was found, and 1 if not.

## Examples

```
grep -n error 1:/boot.log
grep -ri "raven|crow" 1:/notes
log | grep -C 2 NVMe
```

## See also

`find -grep` for the names of files, `sed` to change lines