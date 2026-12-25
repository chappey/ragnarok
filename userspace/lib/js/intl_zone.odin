#+vet !unused-procedures
package js

import "lib:time"

/*
The names of time zones in American English, for Intl.DateTimeFormat. Most zones have none of their own, but share that of all places
whose clocks do the same: a metazone. https://www.unicode.org/reports/tr35/tr35-dates.html#Using_Time_Zone_Names

What is known is the metazone of today, so a date from before a place changed to another one has the name of now. A name for a
place, such as "France Time" of "shortGeneric", is made from its city here, as nothing says which country a zone is in.
*/

/*
All metazones that zones use today: "metazone" of cldr-dates-full/main/en/timeZoneNames.json, and "metazoneInfo" of
cldr-core/supplemental/metaZones.json. First is what follows the name:
- D: Standard Time, Daylight Time or, for both, Time
- S: Standard Time, Summer Time or Time
- T: only Standard Time
- N: only Time
Behind a comma is what is short for it, before ST, DT and T; GMT is all of it. The zones follow, by the first part of their name.
*/
@(private="file")
METAZONES :: string(
	"SAcre|America/Eirunepe,Rio_Branco;NAfghanistan|Asia/Kabul;DAlaska,AK|America/Anchorage,Juneau,Metlakatla,Nome,Sitka," +
	"Yakutat;SAmazon|America/Boa_Vista,Campo_Grande,Cuiaba,Manaus,Porto_Velho;DAmerican Samoa|Pacific/Midway,Pago_Pago;" +
	"DArabian|Asia/Aden,Baghdad,Bahrain,Kuwait,Qatar,Riyadh;SArgentina|America/Argentina/La_Rioja,Argentina/Rio_Gallegos," +
	"Argentina/Salta,Argentina/San_Juan,Argentina/San_Luis,Argentina/Tucuman,Argentina/Ushuaia,Argentina/Buenos_Aires," +
	"Argentina/Catamarca,Argentina/Cordoba,Argentina/Jujuy,Argentina/Mendoza;SArmenia|Asia/Yerevan;DAtlantic,A|America/" +
	"Anguilla,Antigua,Aruba,Barbados,Blanc-Sablon,Curacao,Dominica,Glace_Bay,Goose_Bay,Grenada,Guadeloupe,Halifax,Kralendijk," +
	"Lower_Princes,Marigot,Martinique,Moncton,Montserrat,Port_of_Spain,Puerto_Rico,Santo_Domingo,St_Barthelemy,St_Kitts," +
	"St_Lucia,St_Thomas,St_Vincent,Thule,Tortola|Atlantic/Bermuda;DAustralian Central Western|Australia/Eucla;" +
	"DAustralian Central|Australia/Adelaide,Broken_Hill,Darwin;DAustralian Eastern|Antarctica/Macquarie|Australia/Brisbane," +
	"Hobart,Lindeman,Melbourne,Sydney;DAustralian Western|Antarctica/Casey|Australia/Perth;SAzerbaijan|Asia/Baku;SAzores|" +
	"Atlantic/Azores;SBangladesh|Asia/Dhaka;NBhutan|Asia/Thimphu;NBolivia|America/La_Paz;SBrasilia|America/Araguaina,Bahia," +
	"Belem,Fortaleza,Maceio,Recife,Santarem,Sao_Paulo;NBrunei|Asia/Brunei;SCape Verde|Atlantic/Cape_Verde;NCentral Africa|" +
	"Africa/Blantyre,Bujumbura,Gaborone,Harare,Juba,Khartoum,Kigali,Lubumbashi,Lusaka,Maputo,Windhoek;SCentral European|" +
	"Africa/Algiers,Ceuta,Tunis|Arctic/Longyearbyen|Europe/Amsterdam,Andorra,Belgrade,Berlin,Bratislava,Brussels,Budapest," +
	"Busingen,Copenhagen,Gibraltar,Ljubljana,Luxembourg,Madrid,Malta,Monaco,Oslo,Paris,Podgorica,Prague,Rome,San_Marino," +
	"Sarajevo,Skopje,Stockholm,Tirane,Vaduz,Vatican,Vienna,Warsaw,Zagreb,Zurich;NCentral Indonesia|Asia/Makassar;DCentral,C|" +
	"America/Bahia_Banderas,Belize,Chicago,Chihuahua,Costa_Rica,El_Salvador,Guatemala,Indiana/Knox,Indiana/Tell_City,Managua," +
	"Matamoros,Menominee,Merida,Mexico_City,Monterrey,North_Dakota/Beulah,North_Dakota/Center,North_Dakota/New_Salem,Ojinaga," +
	"Rankin_Inlet,Regina,Resolute,Swift_Current,Tegucigalpa,Winnipeg;TChamorro|Pacific/Guam,Saipan;DChatham|Pacific/Chatham;" +
	"SChile|America/Santiago;DChina|Asia/Macau,Shanghai;NChristmas Island|Indian/Christmas;NChuuk|Pacific/Chuuk;" +
	"NCocos Islands|Indian/Cocos;SColombia|America/Bogota;SCook Islands|Pacific/Rarotonga;DCuba|America/Havana;NDavis|" +
	"Antarctica/Davis;NDumont d’Urville|Antarctica/DumontDUrville;NEast Africa|Africa/Addis_Ababa,Asmara,Dar_es_Salaam," +
	"Djibouti,Kampala,Mogadishu,Nairobi|Indian/Antananarivo,Comoro,Mayotte;SEaster Island|Pacific/Easter;SEastern European|" +
	"Africa/Cairo,Tripoli|Asia/Beirut,Famagusta,Gaza,Hebron,Nicosia|Europe/Athens,Bucharest,Chisinau,Helsinki,Kaliningrad," +
	"Kyiv,Mariehamn,Riga,Sofia,Tallinn,Vilnius;NEastern Indonesia|Asia/Jayapura;DEastern,E|America/Cancun,Cayman,Atikokan," +
	"Detroit,Grand_Turk,Indiana/Marengo,Indiana/Petersburg,Indiana/Vevay,Indiana/Vincennes,Indiana/Winamac,Indiana/" +
	"Indianapolis,Iqaluit,Jamaica,Kentucky/Monticello,Kentucky/Louisville,Nassau,New_York,Panama,Port-au-Prince,Toronto;" +
	"NEcuador|America/Guayaquil;SFalkland Islands|Atlantic/Stanley;SFernando de Noronha|America/Noronha;SFiji|Pacific/Fiji;" +
	"NFrench Guiana|America/Cayenne;NFrench Southern & Antarctic|Indian/Kerguelen;NGalapagos|Pacific/Galapagos;NGambier|" +
	"Pacific/Gambier;SGeorgia|Asia/Tbilisi;NGilbert Islands|Pacific/Tarawa;SGreenland|America/Nuuk,Scoresbysund;" +
	"NGreenwich Mean,GMT|Africa/Abidjan,Accra,Bamako,Banjul,Bissau,Conakry,Dakar,Freetown,Lome,Monrovia,Nouakchott," +
	"Ouagadougou,Sao_Tome|America/Danmarkshavn|Antarctica/Troll|Atlantic/Reykjavik,St_Helena|Europe/Dublin,Guernsey," +
	"Isle_of_Man,Jersey,London;TGulf|Asia/Dubai,Muscat;NGuyana|America/Guyana;DHawaii-Aleutian,HA|America/Adak;" +
	"THawaii-Aleutian,H|Pacific/Honolulu;SHong Kong|Asia/Hong_Kong;NIndian Ocean|Indian/Chagos;TIndia|Asia/Kolkata,Colombo;" +
	"NIndochina|Asia/Bangkok,Phnom_Penh,Ho_Chi_Minh,Vientiane;DIran|Asia/Tehran;SIrkutsk|Asia/Irkutsk;DIsrael|Asia/Jerusalem;" +
	"DJapan|Asia/Tokyo;SKamchatka|Asia/Anadyr,Kamchatka;NKazakhstan|Asia/Almaty,Aqtau,Aqtobe,Atyrau,Oral,Qostanay,Qyzylorda;" +
	"SKhovd|Asia/Hovd;DKorean|Asia/Pyongyang,Seoul;NKosrae|Pacific/Kosrae;SKrasnoyarsk|Asia/Barnaul,Krasnoyarsk,Novokuznetsk," +
	"Novosibirsk,Tomsk;NKyrgyzstan|Asia/Bishkek;NLine Islands|Pacific/Kiritimati;DLord Howe|Australia/Lord_Howe;SMagadan|" +
	"Asia/Magadan,Sakhalin,Srednekolymsk;NMalaysia|Asia/Kuala_Lumpur,Kuching;NMaldives|Indian/Maldives;NMarquesas|Pacific/" +
	"Marquesas;NMarshall Islands|Pacific/Kwajalein,Majuro;SMauritius|Indian/Mauritius;NMawson|Antarctica/Mawson;" +
	"DMexican Pacific|America/Hermosillo,Mazatlan;SMoscow|Europe/Kirov,Minsk,Moscow,Simferopol,Volgograd;DMountain,M|America/" +
	"Boise,Cambridge_Bay,Ciudad_Juarez,Creston,Dawson_Creek,Denver,Edmonton,Fort_Nelson,Inuvik,Phoenix;NMyanmar|Asia/Yangon;" +
	"NNauru|Pacific/Nauru;NNepal|Asia/Kathmandu;SNew Caledonia|Pacific/Noumea;DNew Zealand|Antarctica/McMurdo|Pacific/" +
	"Auckland;DNewfoundland|America/St_Johns;NNiue|Pacific/Niue;DNorfolk Island|Pacific/Norfolk;SOmsk|Asia/Omsk;DPacific,P|" +
	"America/Los_Angeles,Tijuana,Vancouver;SPakistan|Asia/Karachi;NPalau|Pacific/Palau;NPapua New Guinea|Pacific/" +
	"Port_Moresby;SParaguay|America/Asuncion;SPeru|America/Lima;SPhilippine|Asia/Manila;NPhoenix Islands|Pacific/Kanton;" +
	"NPitcairn|Pacific/Pitcairn;NPohnpei|Pacific/Pohnpei;NRothera|Antarctica/Rothera;NRéunion|Indian/Reunion;SSamara|Europe/" +
	"Astrakhan,Samara,Saratov,Ulyanovsk;DSamoa|Pacific/Apia;NSeychelles|Indian/Mahe;TSingapore|Asia/Singapore;" +
	"NSolomon Islands|Pacific/Guadalcanal;TSouth Africa|Africa/Johannesburg,Maseru,Mbabane;NSouth Georgia|Atlantic/" +
	"South_Georgia;DSt. Pierre & Miquelon|America/Miquelon;NSuriname|America/Paramaribo;NSyowa|Antarctica/Syowa;NTahiti|" +
	"Pacific/Tahiti;DTaiwan|Asia/Taipei;NTajikistan|Asia/Dushanbe;NTimor-Leste|Asia/Dili;NTokelau|Pacific/Fakaofo;STonga|" +
	"Pacific/Tongatapu;STurkmenistan|Asia/Ashgabat;NTuvalu|Pacific/Funafuti;STürkiye|Europe/Istanbul;SUlaanbaatar|Asia/" +
	"Ulaanbaatar;SUruguay|America/Montevideo;SUzbekistan|Asia/Samarkand,Tashkent;SVanuatu|Pacific/Efate;NVenezuela|America/" +
	"Caracas;SVladivostok|Asia/Ust-Nera,Vladivostok;NVostok|Antarctica/Vostok;NWake Island|Pacific/Wake;NWallis & Futuna|" +
	"Pacific/Wallis;NWest Africa|Africa/Bangui,Brazzaville,Douala,Kinshasa,Lagos,Libreville,Luanda,Malabo,Ndjamena,Niamey," +
	"Porto-Novo;SWestern European|Atlantic/Canary,Faroe,Madeira|Europe/Lisbon;NWestern Indonesia|Asia/Jakarta,Pontianak;" +
	"SYakutsk|Asia/Chita,Khandyga,Yakutsk;SYekaterinburg|Asia/Yekaterinburg;NYukon|America/Dawson,Whitehorse;")

// The name of a zone, or how far it is from Greenwich if it has none. It is ASCII but for that of Türkiye and two others.
@(private)
zone_name_put :: proc "contextless" (b: ^Builder, zone: Zone, ns: i128, look: Look) {
	name := ""
	if zone == .Utc {
		name = "UTC"
	} else if zone >= .Named {
		name = time.zone_name(time.zone_primary(int(zone - .Named)))
	}
	is_long := look == .Long || look == .Long_Offset || look == .Long_Generic
	is_generic := look == .Short_Generic || look == .Long_Generic
	if look == .Short_Offset || look == .Long_Offset || name == "" || name == "UTC" && is_generic {
		zone_offset_put(b, zone_offset(zone, ns), is_long, true)
		return
	}
	if name == "UTC" {
		put_text(b, "Coordinated Universal Time" if is_long else "UTC")
		return
	}

	record, has_record := metazone_of(name)
	is_daylight, is_changing := zone_saving(zone, ns)
	if !has_record {
		if is_generic && name[:4] != "Etc/" {
			zone_city_put(b, name)
		} else {
			zone_offset_put(b, zone_offset(zone, ns), is_long, false)
		}
		return
	}
	names := record_next(&record, '|')
	kind := names[0]
	names = names[1:]
	text := record_next(&names, ',')
	short := names
	if !is_long {
		switch {
		case short == "":
			if is_generic {
				zone_city_put(b, name)
			} else {
				zone_offset_put(b, zone_offset(zone, ns), false, false)
			}
		case kind == 'N' && is_changing && is_generic:
			zone_city_put(b, name)
		case kind == 'N' && is_daylight: // London and Dublin have a summer time, but no letters for it.
			zone_offset_put(b, zone_offset(zone, ns), false, false)
		case kind == 'N':
			put_text(b, short)
		case:
			put_text(b, short)
			put_text(b, "T" if is_generic && is_changing else "DT" if is_daylight else "ST")
		}
		return
	}
	if kind == 'N' && is_changing && (is_generic || is_daylight) {
		switch {
		case is_generic:              zone_city_put(b, name)
		case name == "Europe/Dublin": put_text(b, "Irish Standard Time")
		case:                         put_text(b, "British Summer Time")
		}
		return
	}
	put_text(b, text)
	switch {
	case kind == 'N' || is_generic && is_changing: put_text(b, " Time")
	case !is_daylight || kind == 'T':              put_text(b, " Standard Time")
	case:                                          put_text(b, " Summer Time" if kind == 'S' else " Daylight Time")
	}
}

@(private="file")
metazone_of :: proc "contextless" (name: string) -> (record: string, found: bool) {
	slash := 0
	for slash < len(name) && name[slash] != '/' {
		slash += 1
	}
	if slash == len(name) {
		return
	}
	area, city := name[:slash], name[slash + 1:]
	for rest := string(METAZONES); rest != ""; {
		record = record_next(&rest)
		places := record
		record_next(&places, '|')
		for places != "" {
			cities := record_next(&places, '|')
			if len(cities) <= slash || cities[:slash] != area || cities[slash] != '/' {
				continue
			}
			for cities = cities[slash + 1:]; cities != ""; {
				if record_next(&cities, ',') == city {
					return record, true
				}
			}
		}
	}
	return "", false
}

/*
Whether the clocks are ahead of what they usually show, and whether they are at some other time within half a year, as in
https://www.unicode.org/reports/tr35/tr35-dates.html#Time_Zone_Format_Terminology
*/
@(private="file")
zone_saving :: proc "contextless" (zone: Zone, ns: i128) -> (is_daylight, is_changing: bool) {
	YEAR :: 366 * 24 * 60 * 60
	HALF :: 184 * 24 * 60 * 60
	if zone < .Named {
		return
	}
	index := int(zone - .Named)
	now := i64(ns_floor(ns, i128(UNIT_NS[.Second])))
	offset := time.zone_offset(index, now)
	if next, has_next := time.zone_next(index, now); has_next && next - now < YEAR {
		other := time.zone_offset(index, next)
		is_daylight = offset > other
		is_changing = next - now < HALF && other != offset
	}
	if last, has_last := time.zone_previous(index, now + 1); has_last && now - last < YEAR {
		other := time.zone_offset(index, last - 1)
		// If the clocks were only put forward for good, there is no change that puts them back.
		_, has_next := time.zone_next(index, now)
		is_daylight |= offset > other && has_next
		is_changing |= now - last < HALF && other != offset && has_next
	}
	return
}

// GMT-5, or GMT-05:00 if it is long. Nothing follows it for zero, unless `has_zero`.
@(private="file")
zone_offset_put :: proc "contextless" (b: ^Builder, offset: i64, is_long, has_zero: bool) {
	put_text(b, "GMT")
	seconds := u64(abs(offset) / UNIT_NS[.Second])
	if seconds == 0 && !has_zero {
		return
	}
	put_unit(b, '-' if offset < 0 else '+')
	put_whole(b, seconds / 3600, 2 if is_long else 1)
	if minutes := seconds / 60 % 60; is_long || minutes != 0 || seconds % 60 != 0 {
		put_unit(b, ':')
		put_whole(b, minutes, 2)
	}
	if seconds % 60 != 0 {
		put_unit(b, ':')
		put_whole(b, seconds % 60, 2)
	}
}

@(private="file")
zone_city_put :: proc "contextless" (b: ^Builder, name: string) {
	from := 0
	for c, i in transmute([]u8)name {
		if c == '/' {
			from = i + 1
		}
	}
	for c in transmute([]u8)name[from:] {
		put_unit(b, u16(' ' if c == '_' else c))
	}
	put_text(b, " Time")
}
