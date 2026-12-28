package browse

import "lib:strings"

/*
How well a page fits what is being typed, for the list below the address and the search of the drawer. Letters of
ASCII count without regard to case, and all others byte by byte.
*/

WORDS_MOST :: 8 // our choice: that count, of what is typed

Words :: struct {
	texts: [WORDS_MOST]string,
	count: int,
}

// Takes a text apart at its spaces. A scheme in front, and www., tell nothing apart.
words_of :: proc "contextless" (text: string) -> (w: Words) {
	for at := 0; at < len(text) && w.count < WORDS_MOST; {
		for at < len(text) && text[at] == ' ' {
			at += 1
		}
		from := at
		for at < len(text) && text[at] != ' ' {
			at += 1
		}
		if word := address_plain(text[from:at]); word != "" {
			w.texts[w.count] = word
			w.count += 1
		}
	}
	return
}

// An address without what most of them begin with. Something behind that has to be left.
address_plain :: proc "contextless" (address: string) -> string {
	rest := address
	for start in ([3]string{"https://", "http://", "www."}) {
		if len(rest) > len(start) && strings.starts_fold(rest, start) {
			rest = rest[len(start):]
		}
	}
	return rest
}

// Only the host of it, with its port
address_host :: proc "contextless" (address: string) -> string {
	plain := address
	for start in ([2]string{"https://", "http://"}) {
		if strings.starts_fold(plain, start) {
			plain = plain[len(start):]
		}
	}
	for i in 0 ..< len(plain) {
		if plain[i] == '/' || plain[i] == '?' || plain[i] == '#' {
			return plain[:i]
		}
	}
	return plain
}

// 0: a word is not there at all. From 1 to 120: how well all of them fit.
match_quality :: proc "contextless" (words: ^Words, address, title: string, loosely := true) -> int {
	plain := address_plain(address)
	host := 0
	for host < len(plain) && plain[host] != '/' && plain[host] != '?' {
		host += 1
	}
	sum := 0
	for word in words.texts[:words.count] {
		quality := word_quality(word, plain, host, title, loosely)
		if quality == 0 {
			return 0
		}
		sum += quality
	}
	if words.count == 0 {
		return 0
	}
	is_front := len(plain) <= host + 1
	return sum / words.count + (20 if is_front && strings.starts_fold(plain, words.texts[0]) else 0)
}

@(private = "file")
is_word :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9' || strings.lower(c) >= 'a' && strings.lower(c) <= 'z' || c >= 0x80
}

// How well one word fits: our choice, all of these numbers.
@(private = "file")
word_quality :: proc "contextless" (word, plain: string, host: int, title: string, loosely: bool) -> int {
	if strings.starts_fold(plain, word) {
		return 100
	}
	best := 0
	for from := 0; from < len(plain); { // each place in the address that has it
		at := strings.find_fold(plain[from:], word)
		if at < 0 {
			break
		}
		at += from
		starts := at == 0 || !is_word(plain[at - 1])
		best = max(best, (85 if starts else 55) if at < host else (60 if starts else 40))
		if best >= 60 {
			break // what comes behind that is no better
		}
		from = at + 1
	}
	for from := 0; from < len(title); {
		at := strings.find_fold(title[from:], word)
		if at < 0 {
			break
		}
		at += from
		starts := at == 0 || !is_word(title[at - 1])
		best = max(best, 75 if starts else 45)
		if starts {
			break
		}
		from = at + 1
	}
	if best > 0 || !loosely {
		return best
	}
	if len(word) >= 2 && begins_words(word, title) {
		return 50
	}
	if len(word) >= 3 {
		return max(scattered(word, plain), scattered(word, title))
	}
	return 0
}

// Whether the letters begin words of a title that follow each other, as `hn` does for Hacker News.
@(private = "file")
begins_words :: proc "contextless" (letters, title: string) -> bool {
	next: for first in 0 ..< len(title) {
		if !is_word(title[first]) || first > 0 && is_word(title[first - 1]) {
			continue
		}
		at := first
		for i in 0 ..< len(letters) {
			if at >= len(title) || strings.lower(title[at]) != strings.lower(letters[i]) {
				continue next
			}
			for at < len(title) && is_word(title[at]) {
				at += 1
			}
			for at < len(title) && !is_word(title[at]) {
				at += 1
			}
		}
		return true
	}
	return false
}

// Whether all letters are there in their order: 0, or from 10 to 30, more if they are close to each other.
@(private = "file")
scattered :: proc "contextless" (word, text: string) -> int {
	best := 0
	for from := 0; from < len(text); {
		end, found := from, 0
		for end < len(text) && found < len(word) {
			found += int(strings.lower(text[end]) == strings.lower(word[found]))
			end += 1
		}
		if found < len(word) {
			break
		}
		start := end // and back, for the shortest that ends there
		for found > 0 {
			start -= 1
			found -= int(strings.lower(text[start]) == strings.lower(word[found - 1]))
		}
		if length := end - start; length <= 3 * len(word) { // our choice: or a long address would fit everything
			best = max(best, 10 + 20 * len(word) / length)
		}
		from = start + 1
	}
	return best
}

// The order in the list. How well it fits comes first; of those that fit alike, what is used often and lately.
match_rank :: proc "contextless" (quality, visits: int, age_s: i64, is_kept: bool) -> (rank: int) {
	rank = quality * 6
	for count := visits; count > 0 && rank < quality * 6 + 140; count /= 2 {
		rank += 20
	}
	switch {
	case visits == 0:
	case age_s < 3600:       rank += 100
	case age_s < 86400:      rank += 80
	case age_s < 7 * 86400:  rank += 50
	case age_s < 30 * 86400: rank += 20
	}
	return rank + (60 if is_kept else 0)
}
