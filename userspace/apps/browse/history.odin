package browse

import "lib:dsa"
import "lib:encoding/ini"
import "lib:fmt"
import "lib:strconv"
import "lib:strings"
import "lib:text/utf8"
import lib_time "lib:time"

/*
Where the user was, with the titles, how large each site is shown, and which of them run their scripts. Nothing here knows
files: keep.odin has them. What comes from there is believed as little as what a server says.
[doc:services/65-browse#65] (65.18), [doc:security#3] (3.22)
*/

VISITS_MOST        :: 1500 // our choice: then the oldest goes
VISIT_ADDRESS_MOST :: 512 // our choice: a longer address is seldom for people, and not kept
SITES_MOST         :: 100 // our choice: sites with a size of their own, and as many with scripts
SITE_BYTES         :: 128
ZOOM_LEAST         :: 50
ZOOM_MOST          :: 300
HISTORY_BYTES      :: 2 << 20 // of the file: more than all of it can take

Visit :: struct {
	hash:          u64, // of the address
	last:          i64, // Unix time
	count:         int,
	fresh:         int, // how many of these the file does not know of
	renamed:       bool, // nor of this title
	is_there:      bool, // in the file, while that is read
	address_count: int,
	title_count:   int,
	address:       [VISIT_ADDRESS_MOST]u8,
	title:         [TITLE_BYTES]u8,
}

// What the user has set for a site
@(private = "file")
Site :: struct {
	value:      int, // the usual one: the file is to forget it
	fresh:      bool,
	is_there:   bool,
	site_count: int,
	site:       [SITE_BYTES]u8,
}

@(private = "file")
Sites :: struct {
	list:  [SITES_MOST]Site, // the last one that was changed first
	count: int,
	usual: int, // of all that are not here
}

g_visits: [^]Visit // the last one first
g_visit_count: int
@(private = "file")
g_zooms := Sites{usual = 100}
@(private = "file")
g_scripted: Sites // 1: they run

visit_address :: proc "contextless" (v: ^Visit) -> string {
	return string(v.address[:v.address_count])
}

visit_title :: proc "contextless" (v: ^Visit) -> string {
	return string(v.title[:v.title_count])
}

// -- What comes from outside, made harmless --

/*
The address as it is kept: without a name and a password in front of the host, and without a fragment, where some sites
hand over what logs one in. Not ok if it is not for the web, too long, or has what no address has.
*/
address_clean :: proc "contextless" (into: []u8, address: string) -> (text: string, ok: bool) {
	start := 7 if strings.starts_fold(address, "http://") else 8 if strings.starts_fold(address, "https://") else 0
	if start == 0 {
		return
	}
	end := len(address)
	for i in start ..< len(address) {
		c := address[i]
		if c == '#' {
			end = i
			break
		}
		if c <= ' ' || c > '~' {
			return
		}
	}
	host, host_end := start, start
	for host_end < end && address[host_end] != '/' && address[host_end] != '?' {
		if address[host_end] == '@' {
			host = host_end + 1
		}
		if address[host_end] == '\\' { // some read that as a slash, and then it is not clear what the host is
			return
		}
		host_end += 1
	}
	if host == host_end || start + end - host > len(into) {
		return
	}
	count := copy(into, address[:start])
	count += copy(into[count:], address[host:end])
	return string(into[:count]), true
}

// The site that an address belongs to, in small letters: its scheme and host. Pages of our own are one, and so is the
// page from the disk.
site_of :: proc "contextless" (into: ^[SITE_BYTES]u8, address: string) -> string {
	buffer: [2048]u8 // the longest that this program goes to
	end := 0
	text, is_web := address_clean(buffer[:], address)
	if is_web {
		end = 8
		for end < len(text) && text[end] != '/' && text[end] != '?' {
			end += 1
		}
	} else {
		text = address
		for end < len(text) && text[end] != ':' {
			end += 1
		}
	}
	if end > len(into) {
		return ""
	}
	for c, i in transmute([]u8)text[:end] {
		if c <= ' ' || c > '~' {
			return ""
		}
		into[i] = strings.lower(c)
	}
	return string(into[:end])
}

// Copies a title without what is no text, or would turn the line around it, and no more than one space at a time.
title_clean :: proc "contextless" (into: []u8, title: string) -> (count: int) {
	for at := 0; at < len(title); {
		c, size := utf8.decode_rune(transmute([]u8)title[at:])
		if size == 0 {
			at += 1
			continue
		}
		at += size
		switch c {
		case 0 ..= ' ', 0x7F ..= 0xA0:
			if count == 0 || into[count - 1] == ' ' {
				continue
			}
			c = ' '
		case 0x200B ..= 0x200F, 0x2028 ..= 0x202E, 0x2060 ..= 0x206F, 0xFEFF, 0xFFFD: continue
		}
		bytes, length := utf8.encode_rune(c)
		if count + length > len(into) {
			break
		}
		count += copy(into[count:], bytes[:length])
	}
	for count > 0 && into[count - 1] == ' ' {
		count -= 1
	}
	return
}

@(private = "file")
title_set :: proc "contextless" (v: ^Visit, title: string) -> (is_new: bool) {
	text: [TITLE_BYTES]u8
	// Without a title the address stands in for it, and that is there anyway.
	count := title_clean(text[:], title) if !strings.starts_fold(title, "http://") && !strings.starts_fold(title, "https://") else 0
	if count == 0 || string(text[:count]) == visit_title(v) {
		return false
	}
	v.title, v.title_count = text, count
	return true
}

// -- While pages are shown --

visit_find :: proc "contextless" (address: string) -> (number: int, ok: bool) {
	hash := address_hash(address)
	for i in 0 ..< g_visit_count {
		if g_visits[i].hash == hash && visit_address(&g_visits[i]) == address {
			return i, true
		}
	}
	return
}

// A page was opened. `again`: only its bytes came anew. True if there is something to write.
visit_add :: proc "contextless" (address, title: string, now: i64, again := false) -> bool {
	buffer: [VISIT_ADDRESS_MOST]u8
	text, ok := address_clean(buffer[:], address)
	if !ok || g_visits == nil {
		return false
	}
	number, is_known := visit_find(text)
	if is_known && again {
		return false
	}
	v: Visit
	if is_known {
		v = g_visits[number]
	} else {
		number = min(g_visit_count, VISITS_MOST - 1)
		g_visit_count = number + 1
		v.hash, v.address_count = address_hash(text), copy(v.address[:], text)
	}
	v.last, v.count, v.fresh = clamp(now, 0, lib_time.LAST), v.count + 1, v.fresh + 1
	v.renamed |= title_set(&v, title)
	copy(g_visits[1:number + 1], g_visits[:number])
	g_visits[0] = v
	return true
}

// The title of a page that was opened is known better now.
visit_rename :: proc "contextless" (address, title: string) -> bool {
	buffer: [VISIT_ADDRESS_MOST]u8
	text, ok := address_clean(buffer[:], address)
	if !ok {
		return false
	}
	number, is_known := visit_find(text)
	if !is_known || !title_set(&g_visits[number], title) {
		return false
	}
	g_visits[number].renamed = true
	return true
}

visit_remove :: proc "contextless" (hash: u64) {
	left := 0
	for i in 0 ..< g_visit_count {
		if g_visits[i].hash != hash {
			if left != i {
				g_visits[left] = g_visits[i]
			}
			left += 1
		}
	}
	g_visit_count = left
}

// All of it, also what is set for sites.
history_clear :: proc "contextless" () {
	g_visit_count, g_zooms.count, g_scripted.count = 0, 0, 0
}

@(private = "file")
site_find :: proc "contextless" (s: ^Sites, site: string) -> (number: int, ok: bool) {
	for &one, i in s.list[:s.count] {
		if string(one.site[:one.site_count]) == site {
			return i, true
		}
	}
	return
}

@(private = "file")
site_value :: proc "contextless" (s: ^Sites, site: string) -> int {
	number, ok := site_find(s, site)
	return s.list[number].value if ok else s.usual
}

@(private = "file")
site_keep :: proc "contextless" (s: ^Sites, site: string, value: int) {
	number, ok := site_find(s, site)
	if site == "" || !ok && value == s.usual {
		return
	}
	if !ok {
		number = min(s.count, SITES_MOST - 1)
		s.count = number + 1
	}
	copy(s.list[1:number + 1], s.list[:number])
	one := &s.list[0]
	one^ = {value = value, fresh = true}
	one.site_count = copy(one.site[:], site)
}

zoom_of :: proc "contextless" (site: string) -> int {
	return site_value(&g_zooms, site)
}

zoom_keep :: proc "contextless" (site: string, percent: int) {
	site_keep(&g_zooms, site, clamp(percent, ZOOM_LEAST, ZOOM_MOST))
}

// Whether the user lets this site run its scripts.
has_scripts :: proc "contextless" (site: string) -> bool {
	return site_value(&g_scripted, site) != 0
}

scripts_keep :: proc "contextless" (site: string, on: bool) {
	site_keep(&g_scripted, site, int(on))
}

// -- The file --

/*
Takes in what the file has. Several windows can write it, so what this one has seen since the last time is added to that,
and what the file does not know any more, though this window did not find it just now, was removed by another one.
*/
history_merge :: proc "contextless" (text: string) {
	for &v in g_visits[:g_visit_count] {
		v.is_there = false
	}
	for s in ([2]^Sites{&g_zooms, &g_scripted}) {
		for &one in s.list[:s.count] {
			one.is_there = false
		}
	}
	for rest := text; rest != ""; { // lib:encoding/ini reads no more than so much at once
		end := len(rest)
		if end > ini.BYTES_MOST {
			end = ini.BYTES_MOST
			for end > 0 && rest[end - 1] != '\n' {
				end -= 1
			}
			end = end if end > 0 else ini.BYTES_MOST
		}
		r := ini.reader(rest[:end])
		for section, key, value in ini.next(&r) {
			if section != "" {
				continue
			}
			switch key {
			case "visit": visit_read(value)
			case "zoom":
				site := value
				if percent, ok := number_take(&site); ok && percent >= ZOOM_LEAST && percent <= ZOOM_MOST {
					site_read(&g_zooms, site, int(percent))
				}
			case "scripts": site_read(&g_scripted, value, 1)
			}
		}
		rest = rest[end:]
	}
	left := 0
	for i in 0 ..< g_visit_count {
		if v := &g_visits[i]; v.is_there || v.fresh > 0 {
			if left != i {
				g_visits[left] = v^
			}
			left += 1
		}
	}
	g_visit_count = left
	for s in ([2]^Sites{&g_zooms, &g_scripted}) {
		left = 0
		for &one, i in s.list[:s.count] {
			if one.value != s.usual && (one.is_there || one.fresh) {
				if left != i {
					s.list[left] = one
				}
				left += 1
			}
		}
		s.count = left
	}
	dsa.sort(g_visits[:g_visit_count], proc "contextless" (a, b: ^Visit) -> bool {
		return a.last > b.last if a.last != b.last else a.hash > b.hash
	})
}

// The number that a text begins with, and what comes behind the space after it
@(private = "file")
number_take :: proc "contextless" (text: ^string) -> (value: i64, ok: bool) {
	number, digits := strconv.read_u64(text^)
	if digits == 0 || digits == len(text) || text[digits] != ' ' {
		return
	}
	text^ = text[digits + 1:]
	return i64(min(number, u64(lib_time.LAST))), true
}

// "1766534400 3 https://example.org/ An example"
@(private = "file")
visit_read :: proc "contextless" (value: string) {
	rest := value
	last, has_last := number_take(&rest)
	count, has_count := number_take(&rest)
	if !has_last || !has_count {
		return
	}
	end := 0
	for end < len(rest) && rest[end] != ' ' {
		end += 1
	}
	buffer: [VISIT_ADDRESS_MOST]u8
	address, ok := address_clean(buffer[:], rest[:end])
	if !ok {
		return
	}
	visits := int(clamp(count, 1, 1_000_000))
	number, is_known := visit_find(address)
	if is_known {
		v := &g_visits[number]
		if !v.is_there {
			v.count = visits + v.fresh
		}
		v.is_there, v.last = true, max(v.last, last)
		if !v.renamed {
			title_set(v, rest[end:])
		}
		return
	}
	if g_visit_count == VISITS_MOST {
		number = 0
		for i in 1 ..< VISITS_MOST {
			number = i if g_visits[i].last < g_visits[number].last else number
		}
		if g_visits[number].last >= last {
			return
		}
	} else {
		number = g_visit_count
		g_visit_count += 1
	}
	v := &g_visits[number]
	v^ = {hash = address_hash(address), last = last, count = visits, is_there = true}
	v.address_count = copy(v.address[:], address)
	title_set(v, rest[end:])
}

// "zoom = 125 https://example.org" and "scripts = https://example.org"
@(private = "file")
site_read :: proc "contextless" (s: ^Sites, address: string, value: int) {
	buffer: [SITE_BYTES]u8
	site := site_of(&buffer, address)
	number, is_known := site_find(s, site)
	if site == "" || !is_known && s.count == SITES_MOST {
		return
	}
	if !is_known {
		number = s.count
		s.count += 1
		s.list[number] = {site_count = len(site), site = buffer}
	}
	one := &s.list[number]
	one.is_there = true
	if !one.fresh {
		one.value = value
	}
}

// All of it as a file. `into` has HISTORY_BYTES.
history_write :: proc "contextless" (into: []u8) -> (count: int) {
	w := ini.Writer{into = into}
	add :: proc "contextless" (w: ^ini.Writer, count: ^int, key, value: string) {
		if ini.put(w, "", key, value) == .Full { // a part of lib:encoding/ini is, but there is more room
			count^ += w.count
			w^ = {into = w.into[w.count:]}
			ini.put(w, "", key, value)
		}
	}
	ini.put_comment(&w, "Where you were with browse, which Ctrl+H shows and can forget")
	line: [VISIT_ADDRESS_MOST + TITLE_BYTES + 64]u8
	for &one in g_zooms.list[:g_zooms.count] {
		if one.value != g_zooms.usual {
			add(&w, &count, "zoom", fmt.bprintf(line[:], "%i %s", one.value, string(one.site[:one.site_count])))
		}
	}
	for &one in g_scripted.list[:g_scripted.count] {
		if one.value != g_scripted.usual {
			add(&w, &count, "scripts", string(one.site[:one.site_count]))
		}
	}
	for &v in g_visits[:g_visit_count] {
		add(&w, &count, "visit", fmt.bprintf(line[:], "%i %i %s%s%s", v.last, v.count, visit_address(&v), " " if v.title_count > 0 else "", visit_title(&v)))
	}
	return count + w.count
}

// The file has all of it now.
history_settle :: proc "contextless" () {
	for &v in g_visits[:g_visit_count] {
		v.fresh, v.renamed = 0, false
	}
	for s in ([2]^Sites{&g_zooms, &g_scripted}) {
		for &one in s.list[:s.count] {
			one.fresh = false
		}
	}
}
