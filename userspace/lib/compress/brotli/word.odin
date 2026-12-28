package brotli

// The words that a stream may take without having written them. https://www.rfc-editor.org/rfc/rfc7932.html#section-8

// Appendix A, 122784 bytes: all of 4 letters behind each other, then those of 5, and so on.
@(rodata)
@(private)
DICTIONARY := #load("dictionary.bin")

@(rodata)
@(private)
INDEX_BITS := [25]u8{0, 0, 0, 0, 10, 10, 11, 11, 10, 10, 10, 10, 10, 9, 9, 8, 7, 7, 8, 7, 7, 6, 6, 5, 5}

@(private)
WORD_MOST :: 24 + 13

@(private)
Change :: enum u8 {Identity, Ferment_First, Ferment_All, Omit_First, Omit_Last}

@(private)
Transform :: struct {
	prefix: string,
	change: Change,
	count:  u8, // bytes that are left out
	suffix: string,
}

// Makes the word of `length` bytes with that number. False if there is none.
@(private)
word_make :: proc "contextless" (d: ^Decoder, length, number: int) -> bool {
	d.word_count = 0
	if length < 4 || length > 24 {
		return false
	}
	bits := uint(INDEX_BITS[length])
	index, which := number & (1 << bits - 1), number >> bits
	if which >= len(TRANSFORMS) {
		return false
	}
	at := 0
	for i in 4 ..< length {
		at += i << INDEX_BITS[i]
	}
	word := DICTIONARY[at + index * length:][:length]
	t := &TRANSFORMS[which]
	#partial switch t.change {
	case .Omit_First: word = word[min(int(t.count), length):]
	case .Omit_Last:  word = word[:max(length - int(t.count), 0)]
	}
	from := copy(d.word[:], t.prefix)
	count := from + copy(d.word[from:], word)
	#partial switch t.change {
	case .Ferment_First: ferment(d.word[from:count])
	case .Ferment_All:
		for i := from; i < count; {
			i += ferment(d.word[i:count])
		}
	}
	d.word_count = count + copy(d.word[count:], t.suffix)
	return true
}

// Makes the first letter a capital, more or less, and says how many bytes it has.
@(private)
ferment :: proc "contextless" (word: []u8) -> int {
	switch {
	case word[0] < 192:
		if word[0] >= 'a' && word[0] <= 'z' {
			word[0] ~= 32
		}
		return 1
	case word[0] < 224:
		if len(word) > 1 {
			word[1] ~= 32
		}
		return 2
	}
	if len(word) > 2 {
		word[2] ~= 5
	}
	return 3
}

// Appendix B
@(rodata)
@(private)
TRANSFORMS := [121]Transform{
	{"", .Identity, 0, ""}, {"", .Identity, 0, " "}, {" ", .Identity, 0, " "}, {"", .Omit_First, 1, ""},
	{"", .Ferment_First, 0, " "}, {"", .Identity, 0, " the "}, {" ", .Identity, 0, ""}, {"s ", .Identity, 0, " "},
	{"", .Identity, 0, " of "}, {"", .Ferment_First, 0, ""}, {"", .Identity, 0, " and "}, {"", .Omit_First, 2, ""},
	{"", .Omit_Last, 1, ""}, {", ", .Identity, 0, " "}, {"", .Identity, 0, ", "}, {" ", .Ferment_First, 0, " "},
	{"", .Identity, 0, " in "}, {"", .Identity, 0, " to "}, {"e ", .Identity, 0, " "}, {"", .Identity, 0, "\""},
	{"", .Identity, 0, "."}, {"", .Identity, 0, "\">"}, {"", .Identity, 0, "\n"}, {"", .Omit_Last, 3, ""},
	{"", .Identity, 0, "]"}, {"", .Identity, 0, " for "}, {"", .Omit_First, 3, ""}, {"", .Omit_Last, 2, ""},
	{"", .Identity, 0, " a "}, {"", .Identity, 0, " that "}, {" ", .Ferment_First, 0, ""}, {"", .Identity, 0, ". "},
	{".", .Identity, 0, ""}, {" ", .Identity, 0, ", "}, {"", .Omit_First, 4, ""}, {"", .Identity, 0, " with "},
	{"", .Identity, 0, "'"}, {"", .Identity, 0, " from "}, {"", .Identity, 0, " by "}, {"", .Omit_First, 5, ""},
	{"", .Omit_First, 6, ""}, {" the ", .Identity, 0, ""}, {"", .Omit_Last, 4, ""}, {"", .Identity, 0, ". The "},
	{"", .Ferment_All, 0, ""}, {"", .Identity, 0, " on "}, {"", .Identity, 0, " as "}, {"", .Identity, 0, " is "},
	{"", .Omit_Last, 7, ""}, {"", .Omit_Last, 1, "ing "}, {"", .Identity, 0, "\n\t"}, {"", .Identity, 0, ":"},
	{" ", .Identity, 0, ". "}, {"", .Identity, 0, "ed "}, {"", .Omit_First, 9, ""}, {"", .Omit_First, 7, ""},
	{"", .Omit_Last, 6, ""}, {"", .Identity, 0, "("}, {"", .Ferment_First, 0, ", "}, {"", .Omit_Last, 8, ""},
	{"", .Identity, 0, " at "}, {"", .Identity, 0, "ly "}, {" the ", .Identity, 0, " of "}, {"", .Omit_Last, 5, ""},
	{"", .Omit_Last, 9, ""}, {" ", .Ferment_First, 0, ", "}, {"", .Ferment_First, 0, "\""}, {".", .Identity, 0, "("},
	{"", .Ferment_All, 0, " "}, {"", .Ferment_First, 0, "\">"}, {"", .Identity, 0, "=\""}, {" ", .Identity, 0, "."},
	{".com/", .Identity, 0, ""}, {" the ", .Identity, 0, " of the "}, {"", .Ferment_First, 0, "'"},
	{"", .Identity, 0, ". This "}, {"", .Identity, 0, ","}, {".", .Identity, 0, " "}, {"", .Ferment_First, 0, "("},
	{"", .Ferment_First, 0, "."}, {"", .Identity, 0, " not "}, {" ", .Identity, 0, "=\""}, {"", .Identity, 0, "er "},
	{" ", .Ferment_All, 0, " "}, {"", .Identity, 0, "al "}, {" ", .Ferment_All, 0, ""}, {"", .Identity, 0, "='"},
	{"", .Ferment_All, 0, "\""}, {"", .Ferment_First, 0, ". "}, {" ", .Identity, 0, "("}, {"", .Identity, 0, "ful "},
	{" ", .Ferment_First, 0, ". "}, {"", .Identity, 0, "ive "}, {"", .Identity, 0, "less "}, {"", .Ferment_All, 0, "'"},
	{"", .Identity, 0, "est "}, {" ", .Ferment_First, 0, "."}, {"", .Ferment_All, 0, "\">"}, {" ", .Identity, 0, "='"},
	{"", .Ferment_First, 0, ","}, {"", .Identity, 0, "ize "}, {"", .Ferment_All, 0, "."}, {"\xc2\xa0", .Identity, 0, ""},
	{" ", .Identity, 0, ","}, {"", .Ferment_First, 0, "=\""}, {"", .Ferment_All, 0, "=\""}, {"", .Identity, 0, "ous "},
	{"", .Ferment_All, 0, ", "}, {"", .Ferment_First, 0, "='"}, {" ", .Ferment_First, 0, ","},
	{" ", .Ferment_All, 0, "=\""}, {" ", .Ferment_All, 0, ", "}, {"", .Ferment_All, 0, ","}, {"", .Ferment_All, 0, "("},
	{"", .Ferment_All, 0, ". "}, {" ", .Ferment_All, 0, "."}, {"", .Ferment_All, 0, "='"}, {" ", .Ferment_All, 0, ". "},
	{" ", .Ferment_First, 0, "=\""}, {" ", .Ferment_All, 0, "='"}, {" ", .Ferment_First, 0, "='"},
}
