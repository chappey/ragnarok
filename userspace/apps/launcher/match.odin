package launcher

import "lib:strings"

/*
How well a name fits what was typed: the letters have to be in it in that order, and count for more side by side or
where a word begins. The best way to lay them over the name is found exactly, by the usual table of one row for each
letter, as the first one that fits is often not the one that a person sees.
*/

TEXT_MOST  :: 128 // our choice: bytes of a name that are looked at
QUERY_MOST :: 32 // our choice: longer ones have to be in it as they are

// Our choice, points
LETTER      :: 4
FIRST       :: 10 // more where the name begins
WORD        :: 8 // more where a word does
NEIGHBOR    :: 6 // more right behind the letter before
SKIPPED     :: 1 // less for each letter between two

Marks :: bit_set[0 ..< TEXT_MOST; u128] // bytes of a name

Tier :: enum {
	None,
	Spread, // the letters are in the name
	Elsewhere, // it is in what the thing does, or in what is in it
	Inside, // it is in the name as it is
	Begins,
}
TIER_SCORES :: 256
SCORES      :: len(Tier) * TIER_SCORES

// Whether a letter in front of this one makes it the first of a word
@(private = "file")
word_begins :: proc "contextless" (text: string, at: int) -> bool {
	before, c := text[at - 1], text[at]
	switch before {
	case ' ', '_', '-', '.', '/', '(', '[': return true
	}
	return before >= 'a' && before <= 'z' && c >= 'A' && c <= 'Z'
}

fuzzy :: proc "contextless" (text, query: string) -> (points: int, marks: Marks, ok: bool) {
	count := min(len(text), TEXT_MOST)
	at := 0
	for i := 0; i < count && at < len(query); i += 1 { // most names end here
		at += 1 if strings.lower(text[i]) == strings.lower(query[at]) else 0
	}
	if at < len(query) || len(query) > QUERY_MOST {
		first := strings.find_fold(text[:count], query)
		if first < 0 {
			return
		}
		return 0, range_marks(first, len(query)), true
	}
	if query == "" {
		return 0, {}, true
	}
	NOTHING :: -10_000
	@(static) best: [QUERY_MOST][TEXT_MOST]i16 // with this letter of the query at that one of the text
	@(static) from: [QUERY_MOST][TEXT_MOST]u8 // where the letter before is then
	for i in 0 ..< len(query) {
		wanted := strings.lower(query[i])
		far, far_at := i16(NOTHING), 0 // the best for the letter before, if others lie between
		for j in 0 ..< count {
			if i > 0 && j >= 2 {
				if new := best[i - 1][j - 2]; new > far {
					far, far_at = new, j - 2
				}
				far -= SKIPPED if far > NOTHING else 0
			}
			best[i][j] = NOTHING
			if strings.lower(text[j]) != wanted {
				continue
			}
			own := i16(LETTER)
			own += FIRST if j == 0 else WORD if word_begins(text, j) else 0
			if i == 0 {
				best[i][j] = own
				continue
			}
			before, before_at := far, far_at
			if j > 0 && best[i - 1][j - 1] > NOTHING && best[i - 1][j - 1] + NEIGHBOR >= before {
				before, before_at = best[i - 1][j - 1] + NEIGHBOR, j - 1
			}
			if before > NOTHING {
				best[i][j], from[i][j] = before + own, u8(before_at)
			}
		}
	}
	last := len(query) - 1
	place := -1
	for j in 0 ..< count {
		if best[last][j] > NOTHING && (place < 0 || best[last][j] > best[last][place]) {
			place = j
		}
	}
	points = int(best[last][place])
	for i := last; i >= 0; i -= 1 {
		marks += {place}
		place = int(from[i][place])
	}
	return points, marks, true
}

range_marks :: proc "contextless" (first, count: int) -> (marks: Marks) {
	for i in max(first, 0) ..< min(first + count, TEXT_MOST) {
		marks += {i}
	}
	return
}

tier_of :: proc "contextless" (marks: Marks, count: int) -> Tier {
	for i in 0 ..< TEXT_MOST {
		if i in marks {
			if range_marks(i, count) != marks {
				return .Spread
			}
			return .Begins if i == 0 else .Inside
		}
	}
	return .Begins // nothing was typed
}

score_make :: proc "contextless" (tier: Tier, points: int) -> i16 {
	return i16(int(tier) * TIER_SCORES + clamp(points, 0, TIER_SCORES - 1)) if tier != .None else 0
}

// Puts the numbers of the best into `into`, and leaves those that are alike in their order. What has 0 does not count.
// A counting sort, as there can be many and only few are wanted. `found` is how many there are.
best_find :: proc "contextless" (scores: []i16, into: []int) -> (found: int) {
	@(static) place: [SCORES]int
	place = {}
	for score in scores {
		place[score] += 1
	}
	for score := SCORES - 1; score > 0; score -= 1 {
		count := place[score]
		place[score] = found
		found += count
	}
	for score, i in scores {
		if score > 0 {
			if place[score] < len(into) {
				into[place[score]] = i
			}
			place[score] += 1
		}
	}
	return
}
