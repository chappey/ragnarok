# git

Shows the history of a repository and what has changed in it, and makes commits.

## Description

`git` works on the nearest folder with a `.git`, from the current one up. It never changes the working files: it cannot check out, merge or push.

A revision is a branch, a tag, `HEAD`, or the first 4 or more digits of a commit. `~3` behind it goes three commits back, `^2` is the second parent, and `:path` a file as it was. `main..HEAD` is what `HEAD` has and `main` does not. Any other word is a path, and so is each one behind `--`.

A repository at the top of a volume can only be read, as no program gets a whole volume to write.

Nothing that a repository holds is ever run: no hook, filter or alias.

## Examples

```
git status
git log -n 5 --oneline
git show HEAD~3:docs/abi.md
git add notes.md
git commit -m "Add the notes"
```

## Files

- `1:/.gitconfig`: your name and address for commits, under `[user]`

## See also

`diff`, `patch`