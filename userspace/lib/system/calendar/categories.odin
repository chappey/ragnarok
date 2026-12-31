#+vet !unused-procedures
package lib_calendar

import "lib:checksum"
import "lib:strings"

/*
Categories are words like `#work` in the titles, as in notes, so the file needs no list of them and older ones have
the same meaning as before. A name has its color from its letters, so that stays when other events come and go; only
if two would have the same one, the later name takes the next that is free. Services 41.1
*/
// [doc:services/41#41]

CATEGORIES_MOST      :: 32 // our choice. Events of others have none
CATEGORY_BYTES_MOST  :: 32
CATEGORY_COLORS      :: 6 // as many as calendar has

Category :: struct {
	bytes: [CATEGORY_BYTES_MOST]u8, // in small letters
	count: int,
	color: int,
}

// Those of one text, in the order in which it has them
Categories :: struct {
	items: [CATEGORIES_MOST]Category,
	count: int,
}

// The name of the first `#word` in a title, without the `#`. One of digits alone is a number: `Meeting #3`.
category_find :: proc "contextless" (title: string) -> string {
	for at := 0; at < len(title); at += 1 {
		if title[at] != '#' || at > 0 && !is_space(title[at - 1]) {
			continue
		}
		end, is_name := at + 1, false
		for ; end < len(title) && is_category(title[end]); end += 1 {
			is_name |= title[end] < '0' || title[end] > '9'
		}
		if is_name && end - at - 1 <= CATEGORY_BYTES_MOST {
			return title[at + 1:end]
		}
	}
	return ""
}

// The title without its category, if that is its last word: a color says the same where there is little room.
title_short :: proc "contextless" (title: string) -> string {
	name := category_find(title)
	if end := len(title) - len(name) - 1; name != "" && title[end + 1:] == name && end > 0 {
		return strings.trim(title[:end])
	}
	return title
}

// Its number from 1 on, which is new if the name is. 0 for none, or if there are too many.
category_of :: proc "contextless" (all: ^Categories, name: string) -> u8 {
	if name == "" {
		return 0
	}
	new: Category
	hash := checksum.fnv32a_fold(name[:min(len(name), CATEGORY_BYTES_MOST)])
	for i in 0 ..< min(len(name), CATEGORY_BYTES_MOST) {
		c := name[i]
		new.bytes[i] = c + 32 if c >= 'A' && c <= 'Z' else c
		new.count += 1
	}
	taken: [CATEGORY_COLORS]bool
	for &old, i in all.items[:all.count] {
		if old.count == new.count && old.bytes == new.bytes {
			return u8(i + 1)
		}
		taken[old.color] = true
	}
	if all.count == CATEGORIES_MOST {
		return 0
	}
	new.color = int((hash >> 8) % CATEGORY_COLORS)
	for step in 0 ..< CATEGORY_COLORS {
		if color := (new.color + step) % CATEGORY_COLORS; !taken[color] {
			new.color = color
			break
		}
	}
	all.items[all.count] = new
	all.count += 1
	return u8(all.count)
}

category_name :: proc "contextless" (all: ^Categories, number: u8) -> string {
	if number == 0 || int(number) > all.count {
		return ""
	}
	c := &all.items[number - 1]
	return string(c.bytes[:c.count])
}

@(private = "file")
is_category :: proc "contextless" (c: u8) -> bool {
	switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', '/', 0x80 ..= 0xFF: return true
	}
	return false
}
