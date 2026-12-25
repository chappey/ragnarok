package js

/*
What Intl.DisplayNames has names for, from the files of CLDR 48 in cldr-localenames-full/main/en. Its licence is in NOTICE.txt.
Those of currencies are in intl_data.odin.
*/

// languages.json: languages with two letters and some with three. The short name follows if there is one.
@(private)
LANGUAGE_NAMES :: "aa Afar;ab Abkhazian;ae Avestan;af Afrikaans;ak Akan;am Amharic;an Aragonese;ar Arabic;ar-001 Modern Standard Arabic;" +
	"as Assamese;ast Asturian;av Avaric;ay Aymara;az Azerbaijani|Azeri;ba Bashkir;be Belarusian;bg Bulgarian;bho Bhojpuri;" +
	"bi Bislama;bm Bambara;bn Bangla;bo Tibetan;br Breton;bs Bosnian;ca Catalan;ce Chechen;ceb Cebuano;ch Chamorro;" +
	"chr Cherokee;ckb Central Kurdish;co Corsican;cr Cree;cs Czech;cu Church Slavic;cv Chuvash;cy Welsh;da Danish;" +
	"de German;de-AT Austrian German;de-CH Swiss High German;doi Dogri;dsb Lower Sorbian;dv Divehi;dz Dzongkha;ee Ewe;" +
	"el Greek;en English;en-AU Australian English;en-CA Canadian English;en-GB British English|UK English;" +
	"en-US American English|US English;eo Esperanto;es Spanish;es-419 Latin American Spanish;es-ES European Spanish;" +
	"es-MX Mexican Spanish;et Estonian;eu Basque;fa Persian;fa-AF Dari;ff Fula;fi Finnish;fil Filipino;fj Fijian;" +
	"fo Faroese;fr French;fr-CA Canadian French;fr-CH Swiss French;fy Western Frisian;ga Irish;gd Scottish Gaelic;" +
	"gl Galician;gn Guarani;gsw Swiss German;gu Gujarati;gv Manx;ha Hausa;haw Hawaiian;he Hebrew;hi Hindi;" +
	"hi-Latn Hindi (Latin);ho Hiri Motu;hr Croatian;hsb Upper Sorbian;ht Haitian Creole;hu Hungarian;hy Armenian;hz Herero;" +
	"ia Interlingua;id Indonesian;ie Interlingue;ig Igbo;ii Sichuan Yi;ik Inupiaq;io Ido;is Icelandic;it Italian;" +
	"iu Inuktitut;ja Japanese;jv Javanese;ka Georgian;kg Kongo;ki Kikuyu;kj Kuanyama;kk Kazakh;kl Kalaallisut;km Khmer;" +
	"kn Kannada;ko Korean;kok Konkani;kr Kanuri;ks Kashmiri;ku Kurdish;kv Komi;kw Cornish;ky Kyrgyz;la Latin;" +
	"lb Luxembourgish;lg Ganda;li Limburgish;ln Lingala;lo Lao;lt Lithuanian;lu Luba-Katanga;lv Latvian;mai Maithili;" +
	"mg Malagasy;mh Marshallese;mi Māori;mk Macedonian;ml Malayalam;mn Mongolian;mni Manipuri;mr Marathi;ms Malay;" +
	"mt Maltese;mul Multiple languages;my Burmese;na Nauru;nb Norwegian Bokmål;nd North Ndebele;nds Low German;ne Nepali;" +
	"ng Ndonga;nl Dutch;nl-BE Flemish;nn Norwegian Nynorsk;no Norwegian;nr South Ndebele;nso Northern Sotho;nv Navajo;" +
	"ny Nyanja;oc Occitan;oj Ojibwa;om Oromo;or Odia;os Ossetic;pa Punjabi;pi Pali;pl Polish;ps Pashto;pt Portuguese;" +
	"pt-BR Brazilian Portuguese;pt-PT European Portuguese;qu Quechua;rm Romansh;rn Rundi;ro Romanian;ro-MD Moldavian;" +
	"ru Russian;rw Kinyarwanda;sa Sanskrit;sat Santali;sc Sardinian;sd Sindhi;se Northern Sami;sg Sango;sh Serbo-Croatian;" +
	"si Sinhala;sk Slovak;sl Slovenian;sm Samoan;sn Shona;so Somali;sq Albanian;sr Serbian;sr-ME Montenegrin;ss Swati;" +
	"st Southern Sotho;su Sundanese;sv Swedish;sw Swahili;sw-CD Congo Swahili;ta Tamil;te Telugu;tg Tajik;th Thai;" +
	"ti Tigrinya;tk Turkmen;tl Tagalog;tn Tswana;to Tongan;tr Turkish;ts Tsonga;tt Tatar;tw Twi;ty Tahitian;ug Uyghur;" +
	"uk Ukrainian;und Unknown language;ur Urdu;uz Uzbek;ve Venda;vi Vietnamese;vo Volapük;wa Walloon;wo Wolof;xh Xhosa;" +
	"yi Yiddish;yo Yoruba;yue Cantonese;za Zhuang;zgh Standard Moroccan Tamazight;zh Chinese;zh-Hans Simplified Chinese;" +
	"zh-Hant Traditional Chinese;zu Zulu;zxx No linguistic content;"

// territories.json: a region, and its short name if there is one
@(private)
REGION_NAMES :: "142 Asia;143 Central Asia;145 Western Asia;150 Europe;151 Eastern Europe;154 Northern Europe;155 Western Europe;" +
	"202 Sub-Saharan Africa;419 Latin America;001 world;002 Africa;003 North America;005 South America;009 Oceania;" +
	"011 Western Africa;013 Central America;014 Eastern Africa;015 Northern Africa;017 Middle Africa;018 Southern Africa;" +
	"019 Americas;021 Northern America;029 Caribbean;030 Eastern Asia;034 Southern Asia;035 Southeast Asia;" +
	"039 Southern Europe;053 Australasia;054 Melanesia;057 Micronesian Region;061 Polynesia;AC Ascension Island;AD Andorra;" +
	"AE United Arab Emirates;AF Afghanistan;AG Antigua & Barbuda;AI Anguilla;AL Albania;AM Armenia;AO Angola;AQ Antarctica;" +
	"AR Argentina;AS American Samoa;AT Austria;AU Australia;AW Aruba;AX Åland Islands;AZ Azerbaijan;" +
	"BA Bosnia & Herzegovina|Bosnia;BB Barbados;BD Bangladesh;BE Belgium;BF Burkina Faso;BG Bulgaria;BH Bahrain;BI Burundi;" +
	"BJ Benin;BL St. Barthélemy;BM Bermuda;BN Brunei;BO Bolivia;BQ Caribbean Netherlands;BR Brazil;BS Bahamas;BT Bhutan;" +
	"BV Bouvet Island;BW Botswana;BY Belarus;BZ Belize;CA Canada;CC Cocos (Keeling) Islands|Cocos Islands;" +
	"CD Congo - Kinshasa;CF Central African Republic;CG Congo - Brazzaville;CH Switzerland;CI Côte d’Ivoire;" +
	"CK Cook Islands;CL Chile;CM Cameroon;CN China;CO Colombia;CP Clipperton Island;CQ Sark;CR Costa Rica;CU Cuba;" +
	"CV Cape Verde;CW Curaçao;CX Christmas Island;CY Cyprus;CZ Czechia;DE Germany;DG Diego Garcia;DJ Djibouti;DK Denmark;" +
	"DM Dominica;DO Dominican Republic;DZ Algeria;EA Ceuta & Melilla;EC Ecuador;EE Estonia;EG Egypt;EH Western Sahara;" +
	"ER Eritrea;ES Spain;ET Ethiopia;EU European Union;EZ Eurozone;FI Finland;FJ Fiji;FK Falkland Islands;FM Micronesia;" +
	"FO Faroe Islands;FR France;GA Gabon;GB United Kingdom|UK;GD Grenada;GE Georgia;GF French Guiana;GG Guernsey;GH Ghana;" +
	"GI Gibraltar;GL Greenland;GM Gambia;GN Guinea;GP Guadeloupe;GQ Equatorial Guinea;GR Greece;" +
	"GS South Georgia & South Sandwich Islands;GT Guatemala;GU Guam;GW Guinea-Bissau;GY Guyana;" +
	"HK Hong Kong SAR China|Hong Kong;HM Heard & McDonald Islands;HN Honduras;HR Croatia;HT Haiti;HU Hungary;" +
	"IC Canary Islands;ID Indonesia;IE Ireland;IL Israel;IM Isle of Man;IN India;IO British Indian Ocean Territory;IQ Iraq;" +
	"IR Iran;IS Iceland;IT Italy;JE Jersey;JM Jamaica;JO Jordan;JP Japan;KE Kenya;KG Kyrgyzstan;KH Cambodia;KI Kiribati;" +
	"KM Comoros;KN St. Kitts & Nevis;KP North Korea;KR South Korea;KW Kuwait;KY Cayman Islands;KZ Kazakhstan;LA Laos;" +
	"LB Lebanon;LC St. Lucia;LI Liechtenstein;LK Sri Lanka;LR Liberia;LS Lesotho;LT Lithuania;LU Luxembourg;LV Latvia;" +
	"LY Libya;MA Morocco;MC Monaco;MD Moldova;ME Montenegro;MF St. Martin;MG Madagascar;MH Marshall Islands;" +
	"MK North Macedonia;ML Mali;MM Myanmar (Burma)|Myanmar;MN Mongolia;MO Macao SAR China|Macao;" +
	"MP Northern Mariana Islands;MQ Martinique;MR Mauritania;MS Montserrat;MT Malta;MU Mauritius;MV Maldives;MW Malawi;" +
	"MX Mexico;MY Malaysia;MZ Mozambique;NA Namibia;NC New Caledonia;NE Niger;NF Norfolk Island;NG Nigeria;NI Nicaragua;" +
	"NL Netherlands;NO Norway;NP Nepal;NR Nauru;NU Niue;NZ New Zealand;OM Oman;PA Panama;PE Peru;PF French Polynesia;" +
	"PG Papua New Guinea;PH Philippines;PK Pakistan;PL Poland;PM St. Pierre & Miquelon;PN Pitcairn Islands|Pitcairn;" +
	"PR Puerto Rico;PS Palestinian Territories|Palestine;PT Portugal;PW Palau;PY Paraguay;QA Qatar;QO Outlying Oceania;" +
	"RE Réunion;RO Romania;RS Serbia;RU Russia;RW Rwanda;SA Saudi Arabia;SB Solomon Islands;SC Seychelles;SD Sudan;" +
	"SE Sweden;SG Singapore;SH St. Helena;SI Slovenia;SJ Svalbard & Jan Mayen;SK Slovakia;SL Sierra Leone;SM San Marino;" +
	"SN Senegal;SO Somalia;SR Suriname;SS South Sudan;ST São Tomé & Príncipe;SV El Salvador;SX Sint Maarten;SY Syria;" +
	"SZ Eswatini;TA Tristan da Cunha;TC Turks & Caicos Islands;TD Chad;TF French Southern Territories;TG Togo;TH Thailand;" +
	"TJ Tajikistan;TK Tokelau;TL Timor-Leste;TM Turkmenistan;TN Tunisia;TO Tonga;TR Türkiye;TT Trinidad & Tobago;TV Tuvalu;" +
	"TW Taiwan;TZ Tanzania;UA Ukraine;UG Uganda;UM U.S. Outlying Islands;UN United Nations|UN;US United States|US;" +
	"UY Uruguay;UZ Uzbekistan;VA Vatican City;VC St. Vincent & Grenadines;VE Venezuela;VG British Virgin Islands;" +
	"VI U.S. Virgin Islands;VN Vietnam;VU Vanuatu;WF Wallis & Futuna;WS Samoa;XA Pseudo-Accents;XB Pseudo-Bidi;XK Kosovo;" +
	"YE Yemen;YT Mayotte;ZA South Africa;ZM Zambia;ZW Zimbabwe;ZZ Unknown Region;"

// scripts.json: the scripts of those languages and some others.
@(private)
SCRIPT_NAMES :: "Adlm Adlam;Arab Arabic;Aran Nastaliq;Armn Armenian;Avst Avestan;Beng Bangla;Bopo Bopomofo;Brai Braille;" +
	"Cans Unified Canadian Aboriginal Syllabics;Cher Cherokee;Cyrl Cyrillic;Deva Devanagari;Ethi Ethiopic;Geor Georgian;" +
	"Glag Glagolitic;Grek Greek;Gujr Gujarati;Guru Gurmukhi;Hanb Han with Bopomofo;Hang Hangul;Hani Han;Hans Simplified;" +
	"Hant Traditional;Hebr Hebrew;Hira Hiragana;Hrkt Japanese syllabaries;Jamo Jamo;Jpan Japanese;Kana Katakana;Khmr Khmer;" +
	"Khoj Khojki;Knda Kannada;Kore Korean;Laoo Lao;Latf Fraktur Latin;Latg Gaelic Latin;Latn Latin;Mlym Malayalam;" +
	"Mong Mongolian;Mymr Myanmar;Nkoo N’Ko;Orya Odia;Shaw Shavian;Sind Khudawadi;Sinh Sinhala;Syrc Syriac;Taml Tamil;" +
	"Telu Telugu;Tfng Tifinagh;Thaa Thaana;Thai Thai;Tibt Tibetan;Yezi Yezidi;Yiii Yi;Zinh Inherited;" +
	"Zmth Mathematical Notation;Zsye Emoji;Zsym Symbols;Zxxx Unwritten;Zyyy Common;Zzzz Unknown Script;"

// "calendar" of localeDisplayNames.json
@(private)
CALENDAR_NAMES :: "buddhist Buddhist Calendar;chinese Chinese Calendar;coptic Coptic Calendar;dangi Dangi Calendar;" +
	"ethiopic Ethiopic Calendar;ethioaa Ethiopic Amete Alem Calendar;gregory Gregorian Calendar;hebrew Hebrew Calendar;" +
	"indian Indian National Calendar;islamic Hijri Calendar;islamic-civil Hijri Calendar (tabular, civil epoch);" +
	"islamic-rgsa Hijri Calendar (Saudi Arabia, sighting);islamic-tbla Hijri Calendar (tabular, astronomical epoch);" +
	"islamic-umalqura Hijri Calendar (Umm al-Qura);iso8601 Gregorian Calendar (ISO 8601 Weeks);japanese Japanese Calendar;" +
	"persian Persian Calendar;roc Minguo Calendar;"

// "displayName" of cldr-dates-full/main/en/dateFields.json: long, short and narrow
@(private)
FIELD_NAMES :: "era era|era|era;year year|yr.|yr;quarter quarter|qtr.|qtr;month month|mo.|mo;weekOfYear week|wk.|wk;" +
	"weekday day of the week|day of wk.|day of wk.;day day|day|day;dayPeriod AM/PM|AM/PM|AM/PM;hour hour|hr.|hr;" +
	"minute minute|min.|min;second second|sec.|sec;timeZoneName time zone|zone|zone;"
