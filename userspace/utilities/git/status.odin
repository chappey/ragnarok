package git_tool

import "lib:git"
import "lib:system/utility"

g_status: git.Status

// As "git status --short --branch"
status_put :: proc "contextless" () {
	paths := g_paths[:g_path_count]
	target, error := git.ref_target(&g_store, "HEAD", &g_head_buffer)
	check(error, "HEAD")
	put("## ")
	head, wrong := git.revision_read(&g_store, "HEAD")
	if wrong == .Missing {
		put("No commits yet on ")
	} else {
		check(wrong, "HEAD")
	}
	color_put(.New if target != "" else .Gone)
	text_put(name_short(target) if target != "" else "HEAD (no branch)")
	color_put(.None)
	put("\n")
	utility.flush()

	check(git.status_open(&g_status, &g_store), "the index")
	check(git.status_scan(&g_status, paths, new_ones = true), "the working files")
	lines := lines_begin(&head if wrong == .None else nil)
	for {
		line, more, bad := git.status_next(&lines)
		check(bad, "HEAD")
		if !more {
			break
		}
		color_put(.New)
		utility.put_bytes({line.index})
		color_put(.Gone)
		utility.put_bytes({line.work})
		color_put(.None)
		put(" ")
		path_put("", line.path, with_blanks = true)
		put("\n")
	}
	for u in g_status.untracked[:g_status.untracked_count] {
		if !git.untracked_counts(u) {
			continue
		}
		color_put(.Gone)
		put("??")
		color_put(.None)
		put(" ")
		path_put("", u.path, with_blanks = true)
		put("/\n" if u.is_folder else "\n")
	}
}

// Begins to compare the index with a commit, or with nothing.
lines_begin :: proc "contextless" (commit: ^git.Id, needs_all := false) -> git.Status_Lines {
	lines := git.Status_Lines{status = &g_status, head = &g_tree_diff, paths = g_paths[:g_path_count]}
	tree: git.Id
	if commit != nil {
		id, _, error := git.peel(&g_store, commit^, .Tree)
		check(error, "that commit")
		tree = id
		lines.is_same = !needs_all && g_status.index.has_tree && g_status.index.tree == tree
	}
	if !lines.is_same {
		check(git.tree_diff_begin(&g_tree_diff, &g_store, nil, &tree if commit != nil else nil, g_paths[:g_path_count]), "that commit")
	}
	return lines
}

// Two commits, or one and the working files or with --cached the index. Without any, the index and the working files.
diff_put :: proc "contextless" () {
	_, only_names := utility.option("name-status")
	_, is_cached := utility.option("cached")
	if g_revision_count > 2 || (g_revision_count == 2 && is_cached) {
		utility.fail("it compares two commits, and not more" if !is_cached else "--cached compares the index with one commit")
	}
	if g_revision_count == 2 {
		trees: [2]git.Id
		for &tree, i in trees {
			id, _, error := git.peel(&g_store, g_revisions[i].id, .Tree)
			check(error, "that revision")
			tree = id
		}
		trees_put(&trees[0], &trees[1], only_names, false)
		return
	}
	check(git.status_open(&g_status, &g_store), "the index")
	if !is_cached {
		check(git.status_scan(&g_status, g_paths[:g_path_count], new_ones = false), "the working files")
	}
	commit: ^git.Id
	head, error := git.revision_read(&g_store, "HEAD")
	if g_revision_count == 1 {
		commit = &g_revisions[0].id
	} else if is_cached && error != .Missing {
		check(error, "HEAD")
		commit = &head
	}
	lines := git.Status_Lines{status = &g_status, paths = g_paths[:g_path_count], is_same = true}
	if is_cached || commit != nil {
		lines = lines_begin(commit, needs_all = !is_cached)
	}
	for {
		line, more, wrong := git.status_next(&lines)
		check(wrong, "that commit")
		if !more {
			break
		}
		old, new: Side
		if line.entry >= 0 {
			e := &g_status.index.entries[line.entry]
			if e.stage != 0 {
				put("U\t" if only_names else "* Unmerged path ")
				path_put("", line.path)
				put("\n")
				continue
			}
			if !e.is_empty {
				new = {mode = e.mode, id = e.id}
			}
			if is_cached {
				if line.index == ' ' {
					continue
				}
			} else if line.work != ' ' {
				old = new
				new = {mode = e.mode, is_work = true} if line.work != 'D' else {}
			} else if commit == nil {
				continue
			}
		}
		if commit != nil || is_cached {
			old = {mode = line.head.mode, id = line.head.id}
		}
		if old.mode != 0 || new.mode != 0 {
			change_put(line.path, old, new, only_names)
		}
	}
}
