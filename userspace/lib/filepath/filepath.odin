#+vet !unused-procedures
// Parts of a path, whose names have a / between them. lib:ipc has the rules for paths that come from other programs.
package lib_filepath // not filepath: meta/ also uses core:path/filepath, and package names must be unique

// The last name of a path: all of it without a /, and "" after a / at the end
base :: proc "contextless" (path: string) -> string {
	return path[slash_last(path) + 1:]
}

// The folder that a path is in, without the / at its end. "" at the top
dir :: proc "contextless" (path: string) -> string {
	return path[:max(slash_last(path), 0)]
}

// The ending of the last name with its point, such as .txt, or "". Unlike in Go, the name of a hidden file is no ending: .ini
ext :: proc "contextless" (path: string) -> string {
	name := base(path)
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			return name[i:]
		}
	}
	return ""
}

@(private)
slash_last :: proc "contextless" (path: string) -> int {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' {
			return i
		}
	}
	return -1
}