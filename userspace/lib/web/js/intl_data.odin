package js

/*
What Intl knows of American English. All of it was typed from the Common Locale Data Repository, release 48, whose licence is
the one in NOTICE.txt: https://github.com/unicode-org/cldr-json/tree/48.0.0/cldr-json

Each table is one text, as that takes a third of the room of a list of strings. Its records end with a semicolon.
*/

// What stands for a currency instead of its code, where that is something else: cldr-numbers-full/main/en/currencies.json,
// "symbol"
@(private)
CURRENCY_SYMBOLS :: string(
	"AUDA$;BRLR$;CADCA$;CNYCN¥;EUR€;GBP£;HKDHK$;ILS₪;INR₹;JPY¥;KRW₩;MXNMX$;NZDNZ$;PHP₱;TWDNT$;USD$;VND₫;XAFFCFA;XCDEC$;" +
	"XCGCg.;XOFF CFA;XPFCFPF;XXX¤;")

// The same for narrowSymbol, where that is not the one above: "symbol-alt-narrow"
@(private)
CURRENCY_NARROW :: string(
	"AFN؋;AMD֏;AOAKz;ARS$;AUD$;AZN₼;BAMKM;BBD$;BDT৳;BMD$;BND$;BOBBs;BSD$;BWPP;BZD$;CAD$;CLP$;CNY¥;COP$;CRC₡;CUC$;CUP$;" +
	"CZKKč;DKKkr;DOP$;EGPE£;ESP₧;FJD$;FKP£;GEL₾;GHSGH₵;GIP£;GNFFG;GTQQ;GYD$;HKD$;HNLL;HRKkn;HUFFt;IDRRp;ISKkr;JMD$;KGS⃀;" +
	"KHR៛;KMFCF;KPW₩;KYD$;KZT₸;LAK₭;LBPL£;LKRRs;LRD$;LTLLt;LVLLs;MGAAr;MMKK;MNT₮;MURRs;MXN$;MYRRM;NAD$;NGN₦;NIOC$;NOKkr;" +
	"NPRRs;NZD$;PKRRs;PLNzł;PYG₲;RONlei;RUB₽;RWFRF;SBD$;SEKkr;SGD$;SHP£;SRD$;SSP£;STNDb;SYP£;THB฿;TOPT$;TRY₺;TTD$;TWD$;" +
	"UAH₴;UYU$;VEFBs;XCD$;ZARR;ZMWZK;")

// The names of those that are money somewhere today, for one and, behind a |, for others. A + is for an "s":
// "displayName-count-one" and "displayName-count-other". What is in use is in cldr-core/supplemental/currencyData.json,
// "region". For the others it is the code.
@(private)
CURRENCY_NAMES :: string(
	"AEDUAE dirham+;AFNAfghan Afghani+;ALLAlbanian lek|Albanian lekë;AMDArmenian dram+;AOAAngolan kwanza+;" +
	"ARSArgentine peso+;AUDAustralian dollar+;AWGAruban florin;AZNAzerbaijani manat+;" +
	"BAMBosnia-Herzegovina convertible mark+;BBDBarbadian dollar+;BDTBangladeshi taka+;BHDBahraini dinar+;" +
	"BIFBurundian franc+;BMDBermudan dollar+;BNDBrunei dollar+;BOBBolivian boliviano+;BRLBrazilian real+;" +
	"BSDBahamian dollar+;BTNBhutanese ngultrum+;BWPBotswanan pula+;BYNBelarusian ruble+;BZDBelize dollar+;" +
	"CADCanadian dollar+;CDFCongolese franc+;CHFSwiss franc+;CLPChilean peso+;CNYChinese yuan;COPColombian peso+;" +
	"CRCCosta Rican colón+;CUPCuban peso+;CVECape Verdean escudo+;CZKCzech koruna+;DJFDjiboutian franc+;" +
	"DKKDanish krone|Danish kroner;DOPDominican peso+;DZDAlgerian dinar+;EGPEgyptian pound+;ERNEritrean nakfa+;" +
	"ETBEthiopian birr+;EUReuro+;FJDFijian dollar+;FKPFalkland Islands pound+;GBPBritish pound+;GELGeorgian lari+;" +
	"GHSGhanaian cedi+;GIPGibraltar pound+;GMDGambian dalasi+;GNFGuinean franc+;GTQGuatemalan quetzal+;" +
	"GYDGuyanaese dollar+;HKDHong Kong dollar+;HNLHonduran lempira+;HTGHaitian gourde+;HUFHungarian forint+;" +
	"IDRIndonesian rupiah+;ILSIsraeli new shekel+;INRIndian rupee+;IQDIraqi dinar+;IRRIranian rial+;" +
	"ISKIcelandic króna|Icelandic krónur;JMDJamaican dollar+;JODJordanian dinar+;JPYJapanese yen;KESKenyan shilling+;" +
	"KGSKyrgyz som+;KHRCambodian riel+;KMFComorian franc+;KPWNorth Korean won;KRWSouth Korean won;KWDKuwaiti dinar+;" +
	"KYDCayman Islands dollar+;KZTKazakhstani tenge+;LAKLaotian kip+;LBPLebanese pound+;LKRSri Lankan rupee+;" +
	"LRDLiberian dollar+;LSLLesotho loti+;LYDLibyan dinar+;MADMoroccan dirham+;MDLMoldovan leu|Moldovan lei;" +
	"MGAMalagasy ariary|Malagasy ariaries;MKDMacedonian denar|Macedonian denari;MMKMyanmar kyat+;MNTMongolian tugrik+;" +
	"MOPMacanese pataca+;MRUMauritanian ouguiya+;MURMauritian rupee+;MVRMaldivian rufiyaa+;MWKMalawian kwacha+;" +
	"MXNMexican peso+;MYRMalaysian ringgit+;MZNMozambican metical+;NADNamibian dollar+;NGNNigerian naira+;" +
	"NIONicaraguan córdoba+;NOKNorwegian krone|Norwegian kroner;NPRNepalese rupee+;NZDNew Zealand dollar+;OMROmani rial+;" +
	"PABPanamanian balboa+;PENPeruvian sol|Peruvian soles;PGKPapua New Guinean kina;PHPPhilippine peso+;" +
	"PKRPakistani rupee+;PLNPolish zloty+;PYGParaguayan guarani+;QARQatari riyal+;RONRomanian leu|Romanian lei;" +
	"RSDSerbian dinar+;RUBRussian ruble+;RWFRwandan franc+;SARSaudi riyal+;SBDSolomon Islands dollar+;" +
	"SCRSeychellois rupee+;SDGSudanese pound+;SEKSwedish krona|Swedish kronor;SGDSingapore dollar+;SHPSt. Helena pound+;" +
	"SLESierra Leonean leone+;SOSSomali shilling+;SRDSurinamese dollar+;SSPSouth Sudanese pound+;" +
	"STNSão Tomé & Príncipe dobra+;SYPSyrian pound+;SZLSwazi lilangeni|Swazi emalangeni;THBThai baht;" +
	"TJSTajikistani somoni+;TMTTurkmenistani manat;TNDTunisian dinar+;TOPTongan paʻanga;TRYTurkish lira|Turkish Lira;" +
	"TTDTrinidad & Tobago dollar+;TWDNew Taiwan dollar+;TZSTanzanian shilling+;UAHUkrainian hryvnia+;UGXUgandan shilling+;" +
	"USDUS dollar+;UYUUruguayan peso+;UZSUzbekistani som;VESVenezuelan bolívar+;VNDVietnamese dong;VUVVanuatu vatu+;" +
	"WSTSamoan tala;XAFCentral African CFA franc+;XCDEast Caribbean dollar+;XCGCaribbean guilder+;" +
	"XOFWest African CFA franc+;XPFCFP franc+;YERYemeni rial+;ZARSouth African rand;ZMWZambian kwacha+;ZWGZimbabwean gold;")

// How many digits are behind the point, if not 2: currencyData.json, "fractions"
@(private, rodata)
CURRENCY_DIGITS := [?]struct {
	digits: int,
	codes:  string,
} {
	{0, "ADP;AFN;ALL;BIF;BYR;CLP;COP;DJF;ESP;GNF;HUF;IDR;IQD;IRR;ISK;ITL;JPY;KMF;KPW;KRW;LAK;LBP;LUF;MGA;MGF;MMK;MRO;" +
		"PKR;PYG;RSD;RWF;SLL;SOS;STD;SYP;TMM;TRL;UGX;UYI;VND;VUV;XAF;XOF;XPF;YER;ZMK;ZWD;"},
	{3, "BHD;JOD;KWD;LYD;OMR;TND;"},
	{4, "CLF;UYW;"},
}

// The units of https://402.ecma-international.org/12.0/#table-sanctioned-single-unit-identifiers, each with its long form
// for one and for others, its short one for one and for others, its narrow one, and what is behind the slash in a short
// one, if that is not the short one. The gallon has another narrow one there: cldr-units-full/main/en/units.json
@(private)
UNITS_OF_MEASURE :: string(
	"acre|acre|acres| ac| ac|ac|;" +
	"bit|bit|bits| bit| bit|bit|;" +
	"byte|byte|bytes| byte| byte|B|;" +
	"celsius|degree Celsius|degrees Celsius|°C|°C|°C|;" +
	"centimeter|centimeter|centimeters| cm| cm|cm|cm;" +
	"day|day|days| day| days|d|d;" +
	"degree|degree|degrees| deg| deg|°|;" +
	"fahrenheit|degree Fahrenheit|degrees Fahrenheit|°F|°F|°|;" +
	"fluid-ounce|fluid ounce|fluid ounces| fl oz| fl oz|fl oz|;" +
	"foot|foot|feet| ft| ft|′|ft;" +
	"gallon|gallon|gallons| gal| gal|gal|gal US|gal;" +
	"gigabit|gigabit|gigabits| Gb| Gb|Gb|;" +
	"gigabyte|gigabyte|gigabytes| GB| GB|GB|;" +
	"gram|gram|grams| g| g|g|g;" +
	"hectare|hectare|hectares| ha| ha|ha|;" +
	"hour|hour|hours| hr| hr|h|h;" +
	"inch|inch|inches| in| in|″|in;" +
	"kilobit|kilobit|kilobits| kb| kb|kb|;" +
	"kilobyte|kilobyte|kilobytes| kB| kB|kB|;" +
	"kilogram|kilogram|kilograms| kg| kg|kg|kg;" +
	"kilometer|kilometer|kilometers| km| km|km|km;" +
	"liter|liter|liters| L| L|L|L;" +
	"megabit|megabit|megabits| Mb| Mb|Mb|;" +
	"megabyte|megabyte|megabytes| MB| MB|MB|;" +
	"meter|meter|meters| m| m|m|m;" +
	"microsecond|microsecond|microseconds| μs| μs|μs|;" +
	"mile|mile|miles| mi| mi|mi|;" +
	"mile-scandinavian|mile-scandinavian|miles-scandinavian| smi| smi|smi|;" +
	"milliliter|milliliter|milliliters| mL| mL|mL|;" +
	"millimeter|millimeter|millimeters| mm| mm|mm|;" +
	"millisecond|millisecond|milliseconds| ms| ms|ms|;" +
	"minute|minute|minutes| min| min|m|min;" +
	"month|month|months| mth| mths|m|m;" +
	"nanosecond|nanosecond|nanoseconds| ns| ns|ns|;" +
	"ounce|ounce|ounces| oz| oz|oz|oz;" +
	"percent|percent|percent|%|%|%|;" +
	"petabyte|petabyte|petabytes| PB| PB|PB|;" +
	"pound|pound|pounds| lb| lb|#|lb;" +
	"second|second|seconds| sec| sec|s|s;" +
	"stone|stone|stones| st| st|st|;" +
	"terabit|terabit|terabits| Tb| Tb|Tb|;" +
	"terabyte|terabyte|terabytes| TB| TB|TB|;" +
	"week|week|weeks| wk| wks|w|w;" +
	"yard|yard|yards| yd| yd|yd|;" +
	"year|year|years| yr| yrs|y|y;")

// Those that are not only written as one per another, in the short and the narrow form
@(private, rodata)
UNITS_JOINED := [?]struct {
	unit, per, text: string,
}{{"mile", "gallon", "mpg"}, {"mile", "hour", "mph"}}

// The digit 0 of each way to write numbers, in hexadecimal. The others follow it, but for hanidec.
// https://402.ecma-international.org/12.0/#table-numbering-system-digits
@(private)
NUMBER_SYSTEMS :: string(
	"adlm 1E950;ahom 11730;arab 0660;arabext 06F0;bali 1B50;beng 09E6;bhks 11C50;brah 11066;cakm 11136;cham AA50;deva 0966;" +
	"diak 11950;fullwide FF10;gara 10D40;gong 11DA0;gonm 11D50;gujr 0AE6;gukh 16130;guru 0A66;hmng 16B50;hmnp 1E140;" +
	"java A9D0;kali A900;kawi 11F50;khmr 17E0;knda 0CE6;krai 16D70;lana 1A80;lanatham 1A90;laoo 0ED0;latn 0030;lepc 1C40;" +
	"limb 1946;mathbold 1D7CE;mathdbl 1D7D8;mathmono 1D7F6;mathsanb 1D7EC;mathsans 1D7E2;mlym 0D66;modi 11650;mong 1810;" +
	"mroo 16A60;mtei ABF0;mymr 1040;mymrepka 116DA;mymrpao 116D0;mymrshan 1090;mymrtlng A9F0;nagm 1E4F0;newa 11450;" +
	"nkoo 07C0;olck 1C50;onao 1E5F1;orya 0B66;osma 104A0;outlined 1CCF0;rohg 10D30;saur A8D0;segment 1FBF0;shrd 111D0;" +
	"sind 112F0;sinh 0DE6;sora 110F0;sund 1BB0;sunu 11BF0;takr 116C0;talu 19D0;tamldec 0BE6;telu 0C66;thai 0E50;tibt 0F20;" +
	"tirh 114D0;tnsa 16AC0;vaii A620;wara 118E0;wcho 1E2F0;hanidec 3007;tols 11DE0;")

@(private) HANIDEC_ZERO :: '〇'
@(private, rodata) HANIDEC := [10]rune{'〇', '一', '二', '三', '四', '五', '六', '七', '八', '九'}
