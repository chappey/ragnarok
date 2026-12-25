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
