package gen

import "core:fmt"
import "core:os"

// One-time data table generators: odin run meta/gen -- <command> <path>

USAGE :: `Commands:
  roots <file>     remake the list of trusted authorities from a PEM bundle
  unicode <folder> remake what lib:text/unicode knows of characters from the Unicode Character Database
  forms <folder>   remake what it needs to normalize a text, from the same
  zones <folder>   remake the time zones of lib:time from the source of the tz database
  names <folder>   remake what lib:net/url needs for names of sites in all languages (see meta/gen/names.odin)
  euc-kr <file>    remake what lib:encoding/charset needs for Korean from index-euc-kr.txt (see meta/gen/charset.odin)
  big5 <file>      remake what it needs for traditional Chinese from index-big5.txt
  jis <folder>     remake what it needs for Japanese from index-jis0208.txt and index-jis0212.txt
`

main :: proc() {
	context.allocator = context.temp_allocator // short-lived process: never free
	if err := os.set_working_directory(#directory + "/../.."); err != nil {
		fail("cannot enter the repository root: %v", err)
	}
	command := os.args[1] if len(os.args) > 1 else ""
	argument := os.args[2] if len(os.args) > 2 else ""
	switch command {
	case "roots":   roots_make(argument)
	case "unicode": unicode_make(argument)
	case "forms":   forms_make(argument)
	case "zones":   zones_make(argument)
	case "names":   names_make(argument)
	case "euc-kr":  euc_kr_make(argument)
	case "big5":    big5_make(argument)
	case "jis":     jis_make(argument)
	case "help", "":
		fmt.print(USAGE)
	case:
		fail("unknown command '%s'\n%s", command, USAGE)
	}
}

read_file :: proc(path: string) -> []u8 {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail("cannot read %s: %v", path, err)
	}
	return data
}

write_file :: proc(path: string, data: []u8) {
	if err := os.write_entire_file(path, data); err != nil {
		fail("cannot write %s: %v", path, err)
	}
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprint("Error: ")
	fmt.eprintfln(format, ..args)
	os.exit(1)
}
