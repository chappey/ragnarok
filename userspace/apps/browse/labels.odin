package browse

// The letters on what can be followed by the keyboard. Nothing here knows of pages.

LABEL_LETTERS :: "fjdkslagh" // of the home row, those below the strongest fingers first
LABEL_MOST    :: 8 // letters

/*
The label with that number, of `count`. None is the beginning of another, so the last letter of one can act at once, and
together they are as short as they can be: some have one letter less than the others, and those come first.
*/
label_make :: proc "contextless" (number, count: int, into: ^[LABEL_MOST]u8) -> (length: int) {
	letters := LABEL_LETTERS
	each := len(letters)
	all := each // that so many letters can tell apart
	length = 1
	for all < count && length < LABEL_MOST {
		all *= each
		length += 1
	}
	// One that is shorter takes the place of `each` long ones, and so makes room for one label less that many.
	short := (all - count) / (each - 1) if length > 1 else 0
	value := number
	if number < short {
		length -= 1
	} else {
		value = number - short + short * each
	}
	for i := length - 1; i >= 0; i -= 1 {
		into[i] = letters[value % each]
		value /= each
	}
	return
}
