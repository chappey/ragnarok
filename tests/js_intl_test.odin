package tests

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:js"

// Intl of lib:js, against what V8 gives for the same script in American English, but where a comment says otherwise

@(private="file")
vm: js.VM
@(private="file")
memory: [4 << 20]u8
@(private="file")
printed: strings.Builder

@(private="file")
print :: proc "contextless" (user_ptr: rawptr, level: js.Console_Level, text: string) {
	context = runtime.default_context()
	fmt.sbprintf(&printed, "%s;", text)
}

@(private="file")
prints :: proc(t: ^testing.T, source, expected: string, loc := #caller_location) {
	testing.expect(t, js.vm_init(&vm, memory[:], 1), loc = loc)
	printed = strings.builder_make(context.temp_allocator)
	vm.console = print
	_, error := js.vm_eval(&vm, source)
	if error != .None {
		text := js.vm_error_text(&vm, make([]u8, 256, context.temp_allocator))
		fmt.sbprint(&printed, text if error == .Thrown else fmt.tprint(error))
	}
	result := strings.to_string(printed)
	testing.expectf(t, result == expected, "%s\n  gave %q\n  not  %q", source, result, expected, loc = loc)
}

@(private="file")
SAY :: "var e = f => { try { return f() } catch (e) { return e.name } }, f = (o, ...v) => console.log(v.map(x => e(() => new Intl.NumberFormat('en-US', o).format(x))).join('|')); "

// All but American English falls back to it and says so. Browsers have other languages, so here is what we want instead.
@(test)
js_intl_locales :: proc(t: ^testing.T) {
	prints(t, SAY + "var l = (...a) => new Intl.NumberFormat(...a).resolvedOptions().locale; console.log(l(), l('en'), l('de-DE'), l('en-GB'), l(['fr', 'en']), l('en-Latn-US-u-ca-buddhist'), l('en-u-nu-thai'), l('en-u-nu-nope'), l('en-u-nu-thai', {numberingSystem: 'arab'}), l('en-GB', {localeMatcher: 'lookup'}))",
		"en-US en en-US en-US en en-US en-u-nu-thai en en en;")
	prints(t, SAY + "console.log(Intl.NumberFormat.supportedLocalesOf(['de', 'en-us', 'en-GB', 'EN', 'en-US']).join(), [undefined, 'de', 'en_US', 'e', 'en-u', 'en-a', 'de-de-de', 'x-a', 'en-u-ca-u-nu', 'en-0abc-0abc', '', null, 5, [5], [{toString: () => 'en'}], 'a'.repeat(300)].map(x => e(() => Intl.getCanonicalLocales(x).join('+'))).join())",
		"en-US,en ,de,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,RangeError,TypeError,,TypeError,en,RangeError;")
	prints(t, "console.log(Intl.getCanonicalLocales(['EN-latn-us-U-NU-LATN-ca-islamicc-kn-true-kf-upper-B-aa', 'sl-ROZAJ-solba-1994', 'en-us', 'de-t-EN-us-m0-abc-X-Foo', 'EN-US', 'und-u-ca-ethiopic-amete-alem-ks-primary']).join())",
		"en-Latn-US-b-aa-u-ca-islamic-civil-kf-upper-kn-nu-latn,sl-1994-rozaj-solba,en-US,de-t-en-us-m0-abc-x-foo,und-u-ca-ethioaa-ks-level1;")
}

@(test)
js_intl_number :: proc(t: ^testing.T) {
	prints(t, SAY + "f({}, 0, -0, 1234.5678, -1e21, 1e-7, NaN, -Infinity, 1.0005, '123456789012345678.905', '0x10', 'x', 10n ** 24n); f({style: 'currency', currency: 'usd'}, 1234.5, -0.005, 1.005, '1.005'); f({style: 'percent', maximumFractionDigits: 1}, 0.4567, -2)",
		"0|-0|1,234.568|-1,000,000,000,000,000,000,000|0|NaN|-∞|1.001|123,456,789,012,345,678.905|16|NaN|1,000,000,000,000,000,000,000,000;$1,234.50|-$0.01|$1.01|$1.01;45.7%|-200%;")
	prints(t, SAY + "for (var d of ['code', 'symbol', 'narrowSymbol', 'name']) f({style: 'currency', currency: 'CAD', currencyDisplay: d, currencySign: 'accounting'}, -1, 1); f({style: 'currency', currency: 'JPY'}, 1.5); f({style: 'currency', currency: 'ABC'}, 2)",
		"(CAD\u00a01.00)|CAD\u00a01.00;(CA$1.00)|CA$1.00;($1.00)|$1.00;-1.00 Canadian dollars|1.00 Canadian dollars;¥2;ABC\u00a02.00;")
	prints(t, SAY + "for (var d of ['short', 'narrow', 'long']) f({style: 'unit', unit: 'kilometer-per-hour', unitDisplay: d}, 1, 2); f({style: 'unit', unit: 'celsius'}, 5); f({style: 'unit', unit: 'inch', unitDisplay: 'long'}, 1, 2); f({style: 'unit', unit: 'mile-per-gallon'}, 5); f({style: 'unit', unit: 'parsec'}, 1)",
		"1 km/h|2 km/h;1km/h|2km/h;1 kilometer per hour|2 kilometers per hour;5°C;1 inch|2 inches;5 mpg;RangeError;")
	prints(t, SAY + "f({notation: 'compact'}, 999, 1234, 999499, 999500, 15e6, 1e16, -5.55); f({notation: 'compact', compactDisplay: 'long'}, 1200, 2e9); f({notation: 'scientific'}, 12345, 0.00012, 0); f({notation: 'engineering'}, 12345, 0.00012); f({notation: 'compact', style: 'currency', currency: 'USD', currencySign: 'accounting'}, -5, -5e3)",
		"999|1.2K|999K|1M|15M|10,000T|-5.6;1.2 thousand|2 billion;1.235E4|1.2E-4|0E0;12.345E3|120E-6;($5)|-$5K;")
	prints(t, SAY + "f({maximumSignificantDigits: 3}, 123456, 0.0012345); f({minimumFractionDigits: 2, maximumFractionDigits: 2, roundingIncrement: 5}, 1.02, 1.03, 1.125); for (var m of ['ceil', 'floor', 'expand', 'trunc', 'halfCeil', 'halfFloor', 'halfExpand', 'halfTrunc', 'halfEven']) f({maximumFractionDigits: 0, roundingMode: m}, 2.5, -2.5, 3.5, 2.4)",
		"123,000|0.00123;1.00|1.05|1.15;3|-2|4|3;2|-3|3|2;3|-3|4|3;2|-2|3|2;3|-2|4|2;2|-3|3|2;3|-3|4|2;2|-2|3|2;2|-2|4|2;")
	prints(t, SAY + "for (var s of ['auto', 'never', 'always', 'exceptZero', 'negative']) f({signDisplay: s}, 1, 0, -0, -1); f({useGrouping: 'min2'}, 1234, 12345); f({useGrouping: false}, 12345); f({minimumIntegerDigits: 5}, 12); f({minimumFractionDigits: 2, trailingZeroDisplay: 'stripIfInteger'}, 5, 5.5); f({numberingSystem: 'thai'}, 1234); f({numberingSystem: 'hanidec'}, 10)",
		"1|0|-0|-1;1|0|0|1;+1|+0|-0|-1;+1|0|0|-1;1|0|0|-1;1234|12,345;12345;00,012;5|5.50;๑,๒๓๔;一〇;")
	prints(t, SAY + "f({minimumFractionDigits: 5, maximumFractionDigits: 2}, 1); f({style: 'currency'}, 1); f({style: 'currency', currency: 'US'}, 1); f({roundingIncrement: 3}, 1); f({roundingIncrement: 5, maximumSignificantDigits: 2}, 1); f(null, 1); f({style: 'nope'}, 1); f({}, Symbol())",
		"RangeError;TypeError;RangeError;RangeError;TypeError;TypeError;RangeError;TypeError;")
}

@(test)
js_intl_number_parts :: proc(t: ^testing.T) {
	prints(t, "var p = (o, x, y) => { var n = new Intl.NumberFormat('en', o); console.log((y === undefined ? n.formatToParts(x) : n.formatRangeToParts(x, y)).map(p => [p.type, p.value, p.source].join(':')).join('|')) }; p({style: 'currency', currency: 'EUR'}, -1234.5); p({style: 'unit', unit: 'liter'}, 3, 5); p({}, 3, 3)",
		"minusSign:-:|currency:€:|integer:1:|group:,:|integer:234:|decimal:.:|fraction:50:;integer:3:startRange|literal:–:shared|integer:5:endRange|literal: :shared|unit:L:shared;approximatelySign:~:shared|integer:3:shared;")
	prints(t, "var r = (o, x, y) => { try { console.log(new Intl.NumberFormat('en', o).formatRange(x, y)) } catch (e) { console.log(e.name) } }, u = {style: 'currency', currency: 'USD', maximumFractionDigits: 0}; r(u, 3, 5); r(u, 2.9, 3.1); r({...u, signDisplay: 'always'}, 3, 5); r({}, '987654321987654321', '987654321987654322'); r({}, -5, 3); r({}, 1, NaN); r({}, undefined, 1); r({notation: 'compact'}, 1e3, 1e6)",
		"$3 – $5;~$3;+$3–5;987,654,321,987,654,321–987,654,321,987,654,322;-5 – 3;RangeError;TypeError;1K – 1M;")
}

@(test)
js_intl_number_class :: proc(t: ^testing.T) {
	prints(t, "var N = Intl.NumberFormat, n = N(); console.log(String(Intl), String(n), n instanceof N, N.length, n.format === n.format, [1e3, 2e3].map(n.format).join('|'), n.format.length, JSON.stringify(n.resolvedOptions()))",
		"[object Intl] [object Intl.NumberFormat] true 0 true 1,000|2,000 1 {\"locale\":\"en-US\",\"numberingSystem\":\"latn\",\"style\":\"decimal\",\"minimumIntegerDigits\":1,\"minimumFractionDigits\":0,\"maximumFractionDigits\":3,\"useGrouping\":\"auto\",\"notation\":\"standard\",\"signDisplay\":\"auto\",\"roundingIncrement\":1,\"roundingMode\":\"halfExpand\",\"roundingPriority\":\"auto\",\"trailingZeroDisplay\":\"auto\"};")
	prints(t, "var o = Object.create(Intl.NumberFormat.prototype), s = Intl.NumberFormat.call(o, 'en', {minimumFractionDigits: 1}); console.log(s === o, o.format(5), Object.getOwnPropertySymbols(o).map(String).join()); class M extends Intl.NumberFormat {}; console.log(new M() instanceof M, new M().format(1e3)); try { Intl.NumberFormat.prototype.formatToParts.call({}) } catch (e) { console.log(e.name) }",
		"true 5.0 Symbol(IntlLegacyConstructedSymbol);true 1,000;TypeError;")
}

@(test)
js_intl_to_locale_string :: proc(t: ^testing.T) {
	prints(t, "console.log((1234.5).toLocaleString(), (-0).toLocaleString(), (1e21).toLocaleString(), Infinity.toLocaleString(), (0.5).toLocaleString('de', {style: 'percent'}), (12345n).toLocaleString('en', {notation: 'compact'}), (10n ** 21n).toLocaleString(), [1.5, 1e3, null, 5n].toLocaleString('en', {minimumFractionDigits: 2}), new Float32Array([1.5, 1e3]).toLocaleString('en', {style: 'currency', currency: 'USD'}))",
		"1,234.5 -0 1,000,000,000,000,000,000,000 ∞ 50% 12K 1,000,000,000,000,000,000,000 1.50,1,000.00,,5.00 $1.50,$1,000.00;")
	prints(t, "try { (1).toLocaleString('en_US') } catch (e) { console.log(e.name) }; Intl.NumberFormat = null; console.log((1e3).toLocaleString('en', {}))", "RangeError;1,000;")
}

// A long number costs what it takes.
@(test)
js_intl_limits :: proc(t: ^testing.T) {
	prints(t, "var s = '1' + '23'.repeat(200000), n = new Intl.NumberFormat('en', {maximumSignificantDigits: 3}); console.log(n.format('1' + '2'.repeat(300)).length, (0.1).toLocaleString('en', {minimumFractionDigits: 100}).length); for (;;) n.format(s)", "401 102;Timeout")
}

@(test)
js_intl_plural_rules :: proc(t: ^testing.T) {
	SELECT :: "var e = f => { try { return f() } catch (e) { return e.name } }, s = (o, ...v) => { var p = new Intl.PluralRules('en', o); console.log(v.map(x => e(() => Array.isArray(x) ? p.selectRange(...x) : p.select(x))).join()) }; "
	prints(t, SELECT + "s({}, 0, 1, -1, 1.5, 2, NaN, 1e21, '1', '1.0000000000000000001', 1n); s({minimumFractionDigits: 1}, 1); s({maximumFractionDigits: 0}, 1.4); s({type: 'ordinal'}, 0, 1, 2, 3, 4, 11, 12, 13, 21, 102, 113, 1003, 1.5, -1, 30, 1e3); s({type: 'ordinal', notation: 'compact'}, 1001)",
		"other,one,one,other,other,other,other,one,one,one;other;one;other,one,two,few,other,other,other,other,one,two,other,few,other,one,other,other;other;")
	// The specification wants the form of the number if both are the same, where V8 says "other".
	prints(t, SELECT + "s({}, [1, 1], [0, 1], [1, 1.0001], [1, NaN], [undefined, 1], [1, Infinity]); s({type: 'ordinal'}, [2, 2], [1, 2])",
		"one,other,one,RangeError,TypeError,other;two,other;")
	prints(t, SELECT + "console.log(e(() => Intl.PluralRules()), e(() => new Intl.PluralRules('en', {type: 'x'})), e(() => Intl.PluralRules.prototype.select.call({}, 1)), String(new Intl.PluralRules()), JSON.stringify(new Intl.PluralRules('de', {type: 'ordinal'}).resolvedOptions()))",
		"TypeError RangeError TypeError [object Intl.PluralRules] {\"locale\":\"en-US\",\"type\":\"ordinal\",\"notation\":\"standard\",\"minimumIntegerDigits\":1,\"minimumFractionDigits\":0,\"maximumFractionDigits\":3,\"pluralCategories\":[\"one\",\"two\",\"few\",\"other\"],\"roundingIncrement\":1,\"roundingMode\":\"halfExpand\",\"roundingPriority\":\"auto\",\"trailingZeroDisplay\":\"auto\"};")
}

@(test)
js_intl_collator :: proc(t: ^testing.T) {
	SORT :: "var s = (o, ...v) => console.log(v.sort(new Intl.Collator('en', o).compare).join()); "
	prints(t, SORT + "s({}, 'b', 'A', 'a', '\\u00e1', 'z', '\\u00c1', 'ab', '10', '2', '_', '$', '\\u00f8', 'p', 'o', '\\u03b1', '\\u4e00', '\\u2192', 'a b'); s({caseFirst: 'upper'}, 'a', 'A', 'b', 'B'); s({numeric: true}, 'a10', 'a2', 'a02', 'a1.5', 'a')",
		"_,\u2192,$,10,2,a,A,\u00e1,\u00c1,a b,ab,b,o,\u00f8,p,z,\u03b1,\u4e00;A,a,B,b;a,a1.5,a2,a02,a10;")
	prints(t, "for (var sensitivity of ['base', 'accent', 'case', 'variant']) { var c = new Intl.Collator('en', {sensitivity}).compare; console.log(c('a', 'A'), c('a', '\\u00e1'), c('a', 'b'), c('\\u00e1', 'a\\u0301')) }",
		"0 0 -1 0;0 -1 -1 0;-1 0 -1 0;-1 -1 -1 0;")
	prints(t, "var c = new Intl.Collator('en-u-kn-kf-upper', {caseFirst: 'lower', ignorePunctuation: true, usage: 'search'}); console.log(c.compare('co-op', 'coop'), c.compare === c.compare, c.compare.length, String(c), JSON.stringify(c.resolvedOptions()))",
		"0 true 2 [object Intl.Collator] {\"locale\":\"en-u-kn\",\"usage\":\"search\",\"sensitivity\":\"variant\",\"ignorePunctuation\":true,\"collation\":\"default\",\"numeric\":true,\"caseFirst\":\"lower\"};")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }; console.log('a'.localeCompare('B'), 'a'.localeCompare('A', 'en', {sensitivity: 'base'}), '2'.localeCompare('10', undefined, {numeric: true}), e(() => 'a'.localeCompare('b', 'x-')), e(() => 'a'.toLocaleUpperCase('x-')), 'a'.toLocaleUpperCase('en'), e(() => new Intl.Collator('en', {sensitivity: 'x'})))",
		"-1 0 -1 RangeError RangeError A RangeError;")
	// Zeros that count for nothing, and a long text that is only looked at as far as it matters
	prints(t, "console.log(new Intl.Collator('en', {numeric: true}).compare('0'.repeat(1e5) + '1', '1'), 'x'.repeat(1e5).localeCompare('x'.repeat(1e5) + '\\u00e9'))", "0 -1;")
}

@(test)
js_intl_date_time_format :: proc(t: ^testing.T) {
	FORMAT :: "var e = f => { try { return f() } catch (e) { return e.name } }, d = Date.UTC(2020, 11, 5, 18, 4, 5, 678), f = (o, v = d) => console.log(e(() => new Intl.DateTimeFormat('en', {timeZone: 'America/New_York', ...o}).format(v))); "
	prints(t, FORMAT + "f(); for (var s of ['full', 'long', 'medium', 'short']) f({dateStyle: s, timeStyle: s}); f({dateStyle: 'full'}); f({timeStyle: 'short', hour12: false}); f({timeStyle: 'short', hourCycle: 'h11'}, d - 3600e3)",
		"12/5/2020;Saturday, December 5, 2020 at 1:04:05 PM Eastern Standard Time;December 5, 2020 at 1:04:05 PM EST;Dec 5, 2020, 1:04:05 PM;12/5/20, 1:04 PM;Saturday, December 5, 2020;13:04;0:04 PM;")
	prints(t, FORMAT + "f({weekday: 'short', month: 'short', day: 'numeric'}); f({year: 'numeric', month: 'long'}); f({month: '2-digit', day: '2-digit', year: 'numeric'}); f({era: 'long'}); f({hour: 'numeric', dayPeriod: 'long'}); f({minute: 'numeric', second: 'numeric', fractionalSecondDigits: 2}); f({hour: 'numeric', timeZoneName: 'longGeneric'}); f({calendar: 'iso8601'}); f({year: 'numeric', era: 'short'}, Date.UTC(-43, 2, 15)); f({}, NaN); f({}, 8.64e15 + 1); f({dateStyle: 'full', day: 'numeric'}); f({timeZone: 'Mars/Base'}); f({timeZone: '+05:30', timeStyle: 'long'})",
		"Sat, Dec 5;December 2020;12/05/2020;12/5/2020 Anno Domini;1 in the afternoon;04:05.67;1 PM Eastern Time;2020-12-05;44 BC;RangeError;RangeError;TypeError;RangeError;11:34:05 PM GMT+5:30;")
	prints(t, FORMAT + "f({timeZoneName: 'short', hour: 'numeric', timeZone: 'Europe/London'}, Date.UTC(2020, 6, 5)); f({timeZoneName: 'long', hour: 'numeric', timeZone: 'Europe/Berlin'}, Date.UTC(2020, 6, 5)); f({timeZoneName: 'longOffset', hour: 'numeric', timeZone: 'Asia/Tokyo'})",
		"1 AM GMT+1;2 AM Central European Summer Time;3 AM GMT+09:00;")
	prints(t, "var f = new Intl.DateTimeFormat('de-u-hc-h23', {timeStyle: 'short', timeZone: 'utc'}); console.log(f.format === f.format, f.format.length, String(f), Intl.DateTimeFormat() instanceof Intl.DateTimeFormat, JSON.stringify(f.resolvedOptions()), f.formatToParts(0).map(p => p.type + '=' + p.value).join('|'))",
		"true 1 [object Intl.DateTimeFormat] true {\"locale\":\"en-US\",\"calendar\":\"gregory\",\"numberingSystem\":\"latn\",\"timeZone\":\"UTC\",\"hourCycle\":\"h12\",\"hour12\":true,\"timeStyle\":\"short\"} hour=12|literal=:|minute=00|literal= |dayPeriod=AM;")
}

@(test)
js_intl_date_ranges :: proc(t: ^testing.T) {
	prints(t, "var a = Date.UTC(2020, 0, 5, 9, 30), r = (o, ...b) => console.log(b.map(b => new Intl.DateTimeFormat('en', {timeZone: 'UTC', ...o}).formatRange(a, b)).join('; ')), h = 3600e3; r({dateStyle: 'medium'}, a, a + 72 * h, a + 1500 * h, a + 9000 * h); r({}, a + 72 * h); r({hour: 'numeric', minute: 'numeric'}, a + h, a + 4 * h, a + 24 * h); r({dateStyle: 'medium', timeStyle: 'short'}, a + h); console.log(new Intl.DateTimeFormat('en', {timeZone: 'UTC', month: 'short', day: 'numeric'}).formatRangeToParts(a, a + 72 * h).map(p => p.source[0] + ':' + p.value).join('|'))",
		"Jan 5, 2020; Jan 5 \u2013 8, 2020; Jan 5 \u2013 Mar 7, 2020; Jan 5, 2020 \u2013 Jan 14, 2021;1/5/2020 \u2013 1/8/2020;9:30 \u2013 10:30 AM; 9:30 AM \u2013 1:30 PM; 1/5/2020, 9:30 AM \u2013 1/6/2020, 9:30 AM;Jan 5, 2020, 9:30 \u2013 10:30 AM;s:Jan|s: |s:5|s: \u2013 |e:8;")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }, f = new Intl.DateTimeFormat('en'), P = Temporal.PlainDate; console.log(e(() => f.formatRange(0)), e(() => f.formatRange(0, NaN)), e(() => f.formatRange(new P(2020, 1, 1), 0)), f.formatRange(new P(2020, 1, 1), new P(2020, 1, 2)))",
		"TypeError RangeError TypeError 1/1/2020 \u2013 1/2/2020;")
}

@(test)
js_intl_dates_to_locale_string :: proc(t: ^testing.T) {
	prints(t, "var d = new Date(2020, 11, 5, 13, 4, 5); console.log(d.toLocaleString(), '|', d.toLocaleDateString(), '|', d.toLocaleTimeString(), '|', d.toLocaleDateString('en', {month: 'long', day: 'numeric'}), '|', d.toLocaleTimeString([], {hour: '2-digit', minute: '2-digit'}), '|', d.toLocaleTimeString('en', {month: 'short'}), '|', new Date(NaN).toLocaleString()); try { d.toLocaleDateString('en', {timeStyle: 'short'}) } catch (e) { console.log(e.name) }",
		"12/5/2020, 1:04:05 PM | 12/5/2020 | 1:04:05 PM | December 5 | 01:04 PM | Dec, 1:04:05 PM | Invalid Date;TypeError;")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }, T = Temporal, d = new T.PlainDateTime(2020, 12, 5, 13, 4, 5); console.log([d, d.toPlainDate(), d.toPlainTime(), d.toZonedDateTime('Asia/Tokyo'), new T.PlainYearMonth(2020, 12), T.Instant.from('2020-12-05T13:04:05Z')].map(v => e(() => v.toLocaleString('en', v instanceof T.Instant ? {timeZone: 'UTC'} : {}))).join(' | '), e(() => d.toPlainTime().toLocaleString('en', {dateStyle: 'full'})), e(() => new Intl.DateTimeFormat().format(d.toZonedDateTime('UTC'))), d.toPlainDate().toLocaleString('en', {dateStyle: 'long'}), new T.PlainYearMonth(2020, 12).toLocaleString('en-u-ca-iso8601'))",
		"12/5/2020, 1:04:05 PM | 12/5/2020 | 1:04:05 PM | 12/5/2020, 1:04:05 PM GMT+9 | RangeError | 12/5/2020, 1:04:05 PM TypeError TypeError December 5, 2020 2020-12;")
}

@(test)
js_intl_list_format :: proc(t: ^testing.T) {
	prints(t, "for (var type of ['conjunction', 'disjunction', 'unit']) for (var style of ['long', 'short', 'narrow']) { var f = new Intl.ListFormat('en', {type, style}); console.log([[], ['a'], ['a', 'b'], ['a', 'b', 'c', 'd']].map(l => f.format(l)).join('|')) }",
		"|a|a and b|a, b, c, and d;|a|a & b|a, b, c, & d;|a|a, b|a, b, c, d;|a|a or b|a, b, c, or d;|a|a or b|a, b, c, or d;|a|a or b|a, b, c, or d;|a|a, b|a, b, c, d;|a|a, b|a, b, c, d;|a|a b|a b c d;")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }, f = new Intl.ListFormat('en'), closed = 0; var it = {[Symbol.iterator]() { return {next: () => ({value: 1}), return() { closed++; return {} }} }}; console.log(JSON.stringify(f.formatToParts(new Set(['x', '\\u00e9']))), f.format('ab'), f.format(), e(() => f.format([1])), e(() => f.format(null)), e(() => f.format(it)), closed, e(() => Intl.ListFormat()), e(() => new Intl.ListFormat('en', 'x')), String(f), JSON.stringify(f.resolvedOptions()))",
		"[{\"type\":\"element\",\"value\":\"x\"},{\"type\":\"literal\",\"value\":\" and \"},{\"type\":\"element\",\"value\":\"\u00e9\"}] a and b  TypeError TypeError TypeError 1 TypeError TypeError [object Intl.ListFormat] {\"locale\":\"en\",\"type\":\"conjunction\",\"style\":\"long\"};")
}

@(test)
js_intl_relative_time_format :: proc(t: ^testing.T) {
	prints(t, "for (var style of ['long', 'short', 'narrow']) for (var numeric of ['always', 'auto']) { var f = new Intl.RelativeTimeFormat('en', {style, numeric}); console.log([[-1, 'day'], [0, 'days'], [1, 'month'], [-2, 'quarters'], [-0, 'second'], [1, 'hour'], [1234.5, 'years']].map(a => f.format(...a)).join('|')) }",
		"1 day ago|in 0 days|in 1 month|2 quarters ago|0 seconds ago|in 1 hour|in 1,234.5 years;yesterday|today|next month|2 quarters ago|now|in 1 hour|in 1,234.5 years;1 day ago|in 0 days|in 1 mo.|2 qtrs. ago|0 sec. ago|in 1 hr.|in 1,234.5 yr.;yesterday|today|next mo.|2 qtrs. ago|now|in 1 hr.|in 1,234.5 yr.;1d ago|in 0d|in 1mo|2q ago|0s ago|in 1h|in 1,234.5y;yesterday|today|next mo.|2q ago|now|in 1h|in 1,234.5y;")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }, f = new Intl.RelativeTimeFormat('en-u-nu-thai'); console.log(f.format(10, 'day'), e(() => f.format(1, 'x')), e(() => f.format(Infinity, 'day')), e(() => Intl.RelativeTimeFormat()), String(f), JSON.stringify(f.resolvedOptions()), JSON.stringify(new Intl.RelativeTimeFormat('en').formatToParts(12, 'days')))",
		"in \u0e51\u0e50 days RangeError RangeError TypeError [object Intl.RelativeTimeFormat] {\"locale\":\"en-u-nu-thai\",\"style\":\"long\",\"numeric\":\"always\",\"numberingSystem\":\"thai\"} [{\"type\":\"literal\",\"value\":\"in \"},{\"type\":\"integer\",\"value\":\"12\",\"unit\":\"day\"},{\"type\":\"literal\",\"value\":\" days\"}];")
}

@(test)
js_intl_locale :: proc(t: ^testing.T) {
	prints(t, "var l = new Intl.Locale('ZH-hant-tw-x-a', {calendar: 'roc', numeric: true, firstDayOfWeek: 1, hourCycle: 'h12'}); console.log(String(l), l.baseName, l.language, l.script, l.region, l.variants, l.calendar, l.collation, l.firstDayOfWeek, l.hourCycle, l.caseFirst, l.numeric, l.numberingSystem, Object.prototype.toString.call(l))",
		"zh-Hant-TW-u-ca-roc-fw-mon-hc-h12-kn-x-a zh-Hant-TW zh Hant TW undefined roc undefined mon h12 undefined true undefined [object Intl.Locale];")
	prints(t, "console.log(['en', 'zh-TW', 'pa-PK', 'und-Cyrl', 'und-419', 'sr-ME-u-ca-gregory', 'tlh', 'en-Latn-US', 'en-Shaw-GB'].map(t => new Intl.Locale(t)).map(l => l.maximize() + '=' + l.minimize()).join())",
		"en-Latn-US=en,zh-Hant-TW=zh-TW,pa-Arab-PK=pa-PK,ru-Cyrl-RU=ru,es-Latn-419=es-419,sr-Latn-ME-u-ca-gregory=sr-ME-u-ca-gregory,tlh=tlh,en-Latn-US=en,en-Shaw-GB=en-Shaw;")
	prints(t, "for (var t of ['en-US', 'de', 'ar-EG', 'fr-CA', 'en-u-rg-gbzzzz-fw-fri']) { var l = new Intl.Locale(t); console.log(JSON.stringify([l.getHourCycles(), l.getTextInfo().direction, l.getWeekInfo(), l.getCalendars(), l.getNumberingSystems()])) }",
		"[[\"h12\"],\"ltr\",{\"firstDay\":7,\"weekend\":[6,7]},[\"gregory\"],[\"latn\"]];[[\"h23\"],\"ltr\",{\"firstDay\":1,\"weekend\":[6,7]},[\"gregory\"],[\"latn\"]];[[\"h12\"],\"rtl\",{\"firstDay\":6,\"weekend\":[5,6]},[\"gregory\"],[\"latn\"]];[[\"h23\"],\"ltr\",{\"firstDay\":7,\"weekend\":[6,7]},[\"gregory\"],[\"latn\"]];[[\"h23\"],\"ltr\",{\"firstDay\":5,\"weekend\":[6,7]},[\"gregory\"],[\"latn\"]];")
	prints(t, "var e = f => { try { return String(f()) } catch (e) { return e.name } }, L = Intl.Locale; console.log(e(() => L('en')), e(() => new L()), e(() => new L('e')), e(() => new L('en', {region: 'USA'})), e(() => new L('en', {variants: '1996-1996'})), e(() => new L('en', {calendar: 'abcdefgh-'.repeat(40) + 'abc'})), e(() => new L('en', null)), e(() => new L(new L('de'), {region: 'AT'})), e(() => new L('en-a-bcd', {language: 'fr', calendar: 'islamicc'})), new Intl.NumberFormat(new L('en')).resolvedOptions().locale, Intl.getCanonicalLocales([new L('fr'), 'FR']).join())",
		"TypeError TypeError RangeError RangeError RangeError RangeError TypeError de-AT fr-a-bcd-u-ca-islamic-civil en fr;")
}

@(test)
js_intl_display_names :: proc(t: ^testing.T) {
	NAMES :: "var e = f => { try { return String(f()) } catch (e) { return e.name } }, n = (o, ...codes) => { var d = new Intl.DisplayNames('en', o); console.log(codes.map(c => e(() => d.of(c))).join('|')) }; "
	prints(t, NAMES + "for (var languageDisplay of ['dialect', 'standard']) n({type: 'language', languageDisplay}, 'en-US', 'EN-gb', 'zh-hant-hk', 'zh-Hans', 'fr', 'de-1996', 'en-MM', 'xx-US', 'en-u-ca-gregory'); n({type: 'language', style: 'short'}, 'en-GB', 'en-Latn-US'); n({type: 'region'}, 'us', '419', 'QX', 'USA'); n({type: 'region', style: 'narrow'}, 'US', 'FR')",
		"American English|British English|Chinese (Traditional, Hong Kong SAR China)|Simplified Chinese|French|German (1996)|English (Myanmar [Burma])|xx (United States)|RangeError;English (United States)|English (United Kingdom)|Chinese (Traditional, Hong Kong SAR China)|Chinese (Simplified)|French|German (1996)|English (Myanmar [Burma])|xx (United States)|RangeError;UK English|English (Latin, US);United States|Latin America|QX|RangeError;US|France;")
	prints(t, NAMES + "n({type: 'script'}, 'cyrl', 'Qaaa', 'La1n'); n({type: 'currency'}, 'usd', 'EUR', 'XYZ', 'U$D'); n({type: 'calendar'}, 'gregory', 'foo-bar', 'foo-'); n({type: 'dateTimeField', style: 'short'}, 'year', 'timeZoneName', 'years'); n({type: 'region', fallback: 'none'}, 'QX', 'DE'); console.log(e(() => new Intl.DisplayNames('en')), e(() => new Intl.DisplayNames('en', {})), e(() => new Intl.DisplayNames('en', {type: 'x'})), JSON.stringify(new Intl.DisplayNames('en', {type: 'language'}).resolvedOptions()))",
		"Cyrillic|Qaaa|RangeError;US Dollar|Euro|XYZ|RangeError;Gregorian Calendar|foo-bar|RangeError;yr.|zone|RangeError;undefined|Germany;TypeError TypeError RangeError {\"locale\":\"en\",\"style\":\"long\",\"type\":\"language\",\"fallback\":\"code\",\"languageDisplay\":\"dialect\"};")
}

@(test)
js_intl_segmenter :: proc(t: ^testing.T) {
	SHOW :: "var show = (granularity, s) => console.log([...new Intl.Segmenter('en', {granularity}).segment(s)].map(x => x.segment + (x.isWordLike ? '+' : '')).join('|')); "
	prints(t, SHOW + "show('grapheme', 'e\\u0301\\r\\na\\u{1F468}\\u200D\\u{1F469}\\u200D\\u{1F467}\\u{1F1E9}\\u{1F1EA}\\u{1F1EB}\\u{1F1F7}\\uD55C\\u0915\\u094D\\u0937!')",
		"e\u0301|\r\n|a|\U0001F468\u200D\U0001F469\u200D\U0001F467|\U0001F1E9\U0001F1EA|\U0001F1EB\U0001F1F7|\uD55C|\u0915\u094D\u0937|!;")
	prints(t, SHOW + "show('word', \"Hello, world! 3.14 can't  1,000 1,, \\u6F22\\u5B57 \\u30AB\\u30BF _\")",
		"Hello+|,| |world+|!| |3.14+| |can't+|  |1,000+| |1+|,|,| |\u6F22+|\u5B57+| |\u30AB\u30BF+| |_;")
	prints(t, SHOW + "show('sentence', 'Hello. World! \"Yes.\" (no.) etc. and Mr. Smith 3.5 U.S. a.b x.  Next\\nline'); show('sentence', '\\u4F60\\u3002\\u597D')",
		"Hello. |World! |\"Yes.\" (no.) etc. and Mr. |Smith 3.5 U.S. a.b x.  |Next\n|line;\u4F60\u3002|\u597D;")
	prints(t, "var s = new Intl.Segmenter('en', {granularity: 'word'}), x = s.segment('ab cd'), i = x[Symbol.iterator](); console.log(JSON.stringify([x.containing(4), x.containing(1.9), x.containing(5), x.containing(-1)]), JSON.stringify(s.resolvedOptions()), String(i), i.next().value.segment, i[Symbol.iterator]() === i, [...i].length, i.next().done); try { new Intl.Segmenter('en', {granularity: 'line'}) } catch (e) { console.log(e.name) }",
		"[{\"segment\":\"cd\",\"index\":3,\"input\":\"ab cd\",\"isWordLike\":true},{\"segment\":\"ab\",\"index\":0,\"input\":\"ab cd\",\"isWordLike\":true},null,null] {\"locale\":\"en\",\"granularity\":\"word\"} [object Segmenter String Iterator] ab true 2 true;RangeError;")
}

@(test)
js_intl_duration_format :: proc(t: ^testing.T) {
	ALL :: "var all = {years: 1, months: 2, weeks: 3, days: 4, hours: 5, minutes: 6, seconds: 7, milliseconds: 8, microseconds: 9, nanoseconds: 10}, show = (o, ...d) => console.log(d.map(d => new Intl.DurationFormat('en', o).format(d)).join(' | ')); "
	prints(t, ALL + "show({}, {hours: 1, minutes: 30}, {}.x ?? 'P1DT2H'); for (var style of ['long', 'short', 'narrow', 'digital']) show({style}, all)",
		"1 hr, 30 min | 1 day, 2 hr;1 year, 2 months, 3 weeks, 4 days, 5 hours, 6 minutes, 7 seconds, 8 milliseconds, 9 microseconds, 10 nanoseconds;1 yr, 2 mths, 3 wks, 4 days, 5 hr, 6 min, 7 sec, 8 ms, 9 \u03BCs, 10 ns;1y 2m 3w 4d 5h 6m 7s 8ms 9\u03BCs 10ns;1 yr, 2 mths, 3 wks, 4 days, 5:06:07.00800901;")
	// The sign is written once, even in front of 0, and minutes stay between hours and seconds.
	prints(t, ALL + "show({style: 'digital'}, {minutes: -5}, {hours: 1, seconds: 3}, {milliseconds: -5}); show({style: 'digital', fractionalDigits: 2, hoursDisplay: 'auto'}, {seconds: 59, milliseconds: 999}); show({hours: 'numeric', secondsDisplay: 'auto'}, {hours: 1, seconds: 3}, {minutes: 2}); show({milliseconds: 'numeric'}, {seconds: 9007199254740991, nanoseconds: 999999999})",
		"-0:05:00 | 1:00:03 | -0:00:00.005;00:59.99;1:00:03 | 0:02;9,007,199,254,740,991.999999999 sec;")
	prints(t, "var e = f => { try { return f() } catch (e) { return e.name } }, d = new Intl.DurationFormat('en', {style: 'digital', fractionalDigits: 3}); console.log(d.formatToParts({days: 1, hours: 2, seconds: 3}).map(p => p.type + ':' + p.value + (p.unit ? '@' + p.unit : '')).join('|')); console.log([{}, {hours: 1.5}, {hours: 1, minutes: -1}, 'x', 5].map(v => e(() => d.format(v))), e(() => new Intl.DurationFormat('en', {hours: 'numeric', minutes: 'long'})), Temporal.Duration.from('PT2H').toLocaleString('en', {style: 'long'}));  var r = d.resolvedOptions(); console.log(r.style, r.days, r.daysDisplay, r.hours, r.minutes, r.milliseconds, r.fractionalDigits)",
		"integer:1@day|literal: @day|unit:day@day|literal:, |integer:2@hour|literal::|integer:00@minute|literal::|integer:03@second|decimal:.@second|fraction:000@second;TypeError,RangeError,RangeError,RangeError,TypeError RangeError 2 hours;digital short auto numeric 2-digit numeric 3;")
}
