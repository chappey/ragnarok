#+vet !unused-procedures
package url

// Names in all languages as letters of ASCII, without the xn-- in front.
// https://www.rfc-editor.org/rfc/rfc3492.html#section-5

@(private="file")
BASE :: 36
@(private="file")
T_MIN :: 1
@(private="file")
T_MAX :: 26
@(private="file")
SKEW :: 38
@(private="file")
DAMP :: 700
@(private="file")
FIRST_BIAS :: 72
@(private="file")
FIRST :: 0x80

LABEL_BYTES :: 63 // the most between two dots, https://www.rfc-editor.org/rfc/rfc1035.html#section-2.3.4

// 6.2. The letters are small ones. False if this is not what punycode_write makes.
@(private)
punycode_read :: proc "contextless" (into: []u32, text: string) -> (count: int, ok: bool) {
	rest := text
	for i := len(text) - 1; i >= 0; i -= 1 {
		if text[i] == '-' {
			if i == 0 { // there would be no need for it
				return
			}
			for c in transmute([]u8)text[:i] {
				if c >= FIRST || count == len(into) {
					return
				}
				into[count] = u32(c)
				count += 1
			}
			rest = text[i + 1:]
			break
		}
	}
	n, i, bias := u64(FIRST), u64(0), FIRST_BIAS
	for rest != "" {
		before, weight := i, u64(1)
		for k := BASE; ; k += BASE {
			if rest == "" {
				return
			}
			digit: u64
			switch c := rest[0]; c {
			case 'a' ..= 'z': digit = u64(c - 'a')
			case '0' ..= '9': digit = u64(c - '0') + 26
			case:             return
			}
			rest = rest[1:]
			i += digit * weight
			t := u64(clamp(k - bias, T_MIN, T_MAX))
			if digit < t {
				break
			}
			weight *= BASE - t
			if i > u64(max(u32)) || weight > u64(max(u32)) { // 6.4: so much is in no name
				return
			}
		}
		if count == len(into) {
			return
		}
		count += 1
		bias = adapt(int(i - before), count, before == 0)
		n += i / u64(count)
		i %= u64(count)
		if n > 0x10FFFF || n >= 0xD800 && n < 0xE000 {
			return
		}
		copy(into[i + 1:count], into[i:count - 1])
		into[i] = u32(n)
		i += 1
	}
	return count, true
}

// 6.3. False if it does not fit.
@(private)
punycode_write :: proc "contextless" (into: []u8, runes: []u32) -> (text: string, ok: bool) {
	put :: proc "contextless" (into: []u8, count: ^int, digit: int) -> bool {
		if count^ == len(into) {
			return false
		}
		into[count^] = 'a' + u8(digit) if digit < 26 else '0' + u8(digit - 26)
		count^ += 1
		return true
	}
	if len(runes) > len(into) { // each takes a letter at least
		return
	}
	count := 0
	for r in runes {
		if r < FIRST {
			into[count] = u8(r)
			count += 1
		}
	}
	plain, done := count, count
	if plain > 0 {
		if count == len(into) {
			return
		}
		into[count] = '-'
		count += 1
	}
	n, bias := u32(FIRST), FIRST_BIAS
	delta := 0 // It cannot get too large: that would take more characters than there can be here.
	for done < len(runes) {
		next := max(u32)
		for r in runes {
			next = min(next, r) if r >= n else next
		}
		delta += int(next - n) * (done + 1)
		n = next
		for r in runes {
			if r < n {
				delta += 1
			} else if r == n {
				q := delta
				for k := BASE; ; k += BASE {
					t := clamp(k - bias, T_MIN, T_MAX)
					if q < t {
						break
					}
					put(into, &count, t + (q - t) % (BASE - t)) or_return
					q = (q - t) / (BASE - t)
				}
				put(into, &count, q) or_return
				done += 1
				bias = adapt(delta, done, done == plain + 1)
				delta = 0
			}
		}
		delta += 1
		n += 1
	}
	return string(into[:count]), true
}

// 6.1
@(private="file")
adapt :: proc "contextless" (delta, count: int, first: bool) -> int {
	d := delta / DAMP if first else delta / 2
	d += d / count
	k := 0
	for d > (BASE - T_MIN) * T_MAX / 2 {
		d /= BASE - T_MIN
		k += BASE
	}
	return k + (BASE - T_MIN + 1) * d / (d + SKEW)
}
