## 16 Regular Expressions: `userspace/lib/text/regex`

- **16.1 Syntax:** POSIX.1-2024 Extended Regular Expressions plus `\w`, `\d`, `\s`, `\b`, `\<` and `\>` (start and end of a word). Leftmost-longest match semantics. `\` escapes inside brackets too, unlike POSIX. Groups follow the first alternative that gives the longest match, not the POSIX rule for submatches.
- **16.2 Linear-time NFA:** Thompson-style lockstep simulation guarantees $O(\text{text} \times \text{pattern})$ worst-case time, avoiding catastrophic backtracking. The bound is for one search: finding all matches of a line can take the square of its length.
- **16.3 UTF-8:** Decodes UTF-8 code points; ASCII-only case folding; all non-ASCII bytes count as word characters for `\b`/`\w`.
- **16.4 Limits:** Up to 1024 compiled instructions after expanding bounded repeats, 512 character ranges in all sets together, 255 repeats in `{ }`, groups `\1` to `\9` (more are matched but not kept), and 32 groups or choices within each other; backreferences are omitted because they break linear-time guarantees. Shortest matches (`*?`), collating symbols (`[.a.]`) and equivalence classes (`[=a=]`) are refused.
