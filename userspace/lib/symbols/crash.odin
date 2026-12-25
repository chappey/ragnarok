package symbols

ADDRESSES_MOST :: 17 // where it stopped, and the callers that the kernel names (kernel/panic.odin)

// A program that the processor has ended, as the log of the kernel has it.
Crash :: struct {
	program: string,
	reason:  string, // such as `[ 12.345] [WARN] #PF Page Fault`
	details: string, // the registers that have to do with it
	at:      [ADDRESSES_MOST]u64, // the first is where it stopped, and each other one is in a call
	count:   int,
}

/*
The next one in a log, which is three lines, and between them can be some of other cores:

	[  12.345] [WARN] #PF Page Fault at RIP=0x0000400000001234 CR2=0x... ERR=0x... RSP=0x...
	[  12.345] [WARN]   called from 0x0000400000005678 0x...
	[  12.345] [WARN] Task browse: ended by the processor
*/
crash_next :: proc "contextless" (log: ^string) -> (c: Crash, ok: bool) {
	AT, CALLED, TASK, ENDED :: " at RIP=", "  called from ", "Task ", ": ended by the processor"
	for len(log^) > 0 {
		end := 0
		for end < len(log^) && log[end] != '\n' {
			end += 1
		}
		line := log[:end]
		log^ = log[min(end + 1, len(log^)):]
		if len(line) > 0 && line[len(line) - 1] == '\r' {
			line = line[:len(line) - 1]
		}
		if at := text_find(line, AT); at >= 0 {
			c = {reason = line[:at]}
			rest := line[at + len(AT):]
			addresses_take(&c, &rest, 1)
			c.details = rest
		} else if from := text_find(line, CALLED); from >= 0 && c.count == 1 {
			rest := line[from + len(CALLED):]
			addresses_take(&c, &rest, ADDRESSES_MOST)
		} else if task, last := text_find(line, TASK), text_find(line, ENDED); task >= 0 && last >= task + len(TASK) && c.count > 0 {
			c.program = line[task + len(TASK):last]
			return c, true
		}
	}
	return
}

@(private)
addresses_take :: proc "contextless" (c: ^Crash, rest: ^string, most: int) {
	for c.count < most {
		value, digits := hex_read(rest^)
		if digits == 0 {
			return
		}
		c.at[c.count] = value
		c.count += 1
		rest^ = rest[digits:]
		if len(rest^) == 0 || rest[0] != ' ' {
			return
		}
		rest^ = rest[1:]
	}
}

// A number such as 0x00004000_00001234 or 1a2b, and how many characters it has. 0: it is none.
hex_read :: proc "contextless" (text: string) -> (value: u64, count: int) {
	from := 2 if len(text) > 2 && text[0] == '0' && (text[1] == 'x' || text[1] == 'X') else 0
	count = from
	digits := 0
	for count < len(text) {
		digit: u8
		switch text[count] {
		case '0' ..= '9': digit = text[count] - '0'
		case 'a' ..= 'f': digit = text[count] - 'a' + 10
		case 'A' ..= 'F': digit = text[count] - 'A' + 10
		case '_':         count += 1; continue
		case:             return value, count if digits > 0 else 0
		}
		digits += 1
		if digits > 16 {
			return 0, 0
		}
		value = value << 4 | u64(digit)
		count += 1
	}
	return value, count if digits > 0 else 0
}

@(private)
text_find :: proc "contextless" (text, part: string) -> int {
	for i in 0 ..= len(text) - len(part) {
		if text[i:i + len(part)] == part {
			return i
		}
	}
	return -1
}
