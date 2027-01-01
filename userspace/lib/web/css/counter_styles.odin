package css

/*
The counter styles that every page can use without an @counter-style, apart from those that are a Word. In the order of their names.
https://www.w3.org/TR/css-counter-styles-3/#predefined-counters and https://www.w3.org/TR/predefined-counter-styles/

Left out: those of Chinese, ethiopic-numeric and nko-ordinal, which need algorithms of their own.
*/

@(private = "file")
ARMENIAN_SYMBOLS :: "9000 Ք 8000 Փ 7000 Ւ 6000 Ց 5000 Ր 4000 Տ 3000 Վ 2000 Ս 1000 Ռ 900 Ջ 800 Պ 700 Չ 600 Ո 500 Շ 400 Ն 300 Յ 200 Մ 100 Ճ 90 Ղ 80 Ձ 70 Հ 60 Կ 50 Ծ 40 Խ 30 Լ 20 Ի 10 Ժ 9 Թ 8 Ը 7 Է 6 Զ 5 Ե 4 Դ 3 Գ 2 Բ 1 Ա"
@(private = "file")
BANGLA_SYMBOLS :: "ক খ গ ঘ ঙ চ ছ জ ঝ ঞ ট ঠ ড ড় ঢ ঢ় ণ ত ৎ থ দ ধ ন প ফ ব ভ ম য য় র ল শ ষ স হ"
@(private = "file")
DEVANAGARI_LETTERS :: "क ख ग घ ङ च छ ज झ ञ ट ठ ड ढ ण त थ द ध न प फ ब भ म य र ल व श ष स ह"
@(private = "file")
CAMBODIAN_SYMBOLS :: "០ ១ ២ ៣ ៤ ៥ ៦ ៧ ៨ ៩"
@(private = "file")
GUJARATI_ALPHA_SYMBOLS :: "ક ખ ગ ઘ ઙ ચ છ જ ઝ ઞ ટ ઠ ડ ઢ ણ ત થ દ ધ ન પ ફ બ ભ મ ય ર લ વ શ ષ સ હ ળ"
@(private = "file")
HADIYYA_SYMBOLS :: "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ጀ ገ ጠ ጨ ጰ ፈ ፐ"
@(private = "file")
HANGUL_SYMBOLS :: "가 나 다 라 마 바 사 아 자 차 카 타 파 하"
@(private = "file")
HANGUL_CONSONANT_SYMBOLS :: "ㄱ ㄴ ㄷ ㄹ ㅁ ㅂ ㅅ ㅇ ㅈ ㅊ ㅋ ㅌ ㅍ ㅎ"
@(private = "file")
KANNADA_ALPHA_SYMBOLS :: "ಅ ಆ ಇ ಈ ಉ ಊ ಋ ಎ ಏ ಐ ಒ ಓ ಔ ಕ ಖ ಗ ಘ ಙ"
@(private = "file")
KASHMIRI_SYMBOLS :: "ا آ ب پ ت ٹ ث ج چ ح خ د ڈ ذ ر ڑ ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن ں و ہ ھ ء ی ے ۄ ؠ"
@(private = "file")
KONKANI_SYMBOLS :: "क ख ग घ ङ च छ ज झ ञ ट ठ ड ढ ण त थ द ध न प फ ब भ म य र ल व श ष स ह ळ"
@(private = "file")
OL_CHIKI_SYMBOLS :: "᱐ ᱑ ᱒ ᱓ ᱔ ᱕ ᱖ ᱗ ᱘ ᱙"
@(private = "file")
OROMO_SYMBOLS :: "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ኘ አ ከ ወ የ ደ ዸ ጀ ገ ጠ ጨ ጰ ጸ ፈ"
@(private = "file")
PERSIAN_SYMBOLS :: "۰ ۱ ۲ ۳ ۴ ۵ ۶ ۷ ۸ ۹"
@(private = "file")
PUNJABI_SYMBOLS :: "ੳ ਅ ੲ ਸ ਹ ਕ ਖ ਗ ਘ ਙ ਚ ਛ ਜ ਝ ਞ ਟ ਠ ਡ ਢ ਣ ਤ ਥ ਦ ਧ ਨ ਪ ਫ ਬ ਭ ਮ ਯ ਰ ਲ ਵ ੜ"
@(private = "file")
SANTALI_SYMBOLS :: "ᱚ ᱛ ᱜ ᱝ ᱞ ᱟ ᱠ ᱡ ᱢ ᱣ ᱤ ᱥ ᱦ ᱧ ᱨ ᱩ ᱪ ᱫ ᱬ ᱭ ᱮ ᱯ ᱰ ᱱ ᱲ ᱳ ᱴ ᱵ ᱶ ᱷ"
@(private = "file")
SINDHI_SYMBOLS :: "क ख ख़ ग ॻ ग़ घ ङ च छ ज ॼ ज़ झ ञ ट ठ ड ॾ ड़ ढ ढ़ ण त थ द ध न प फ फ़ ब ॿ भ म य र ल व श ष स ह"
@(private = "file")
TELUGU_ALPHA_SYMBOLS :: "క ఖ గ ఘ ఙ చ ౘ ఛ జ ఝ ఞ ట ఠ డ ఢ ణ త థ ద ధ న ప ఫ బ భ మ య ర ఱ ల ళ ఴ వ శ ష స హ"

@(private, rodata)
counter_styles := [?]Counter_Style {
	{name = "adlam", system = .Numeric, symbols = "𞥐 𞥑 𞥒 𞥓 𞥔 𞥕 𞥖 𞥗 𞥘 𞥙"},
	{name = "afar", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ረ ሰ በ ተ ነ አ ከ ወ ዐ የ ደ ዸ ገ ጸ ፈ"},
	{name = "agaw", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ረ ሰ ሸ ቀ ቐ በ ቨ ተ ቸ ነ ኘ ጀ ገ ጘ ጠ ጨ ጰ ጸ ፈ ፐ"},
	{name = "ancient-tamil", system = .Additive, symbols = "9000 ௯௲ 8000 ௮௲ 7000 ௭௲ 6000 ௬௲ 5000 ௫௲ 4000 ௪௲ 3000 ௩௲ 2000 ௨௲ 1000 ௲ 900 ௯௱ 800 ௮௱ 700 ௭௱ 600 ௬௱ 500 ௫௱ 400 ௪௱ 300 ௩௱ 200 ௨௱ 100 ௱ 90 ௯௰ 80 ௮௰ 70 ௭௰ 60 ௬௰ 50 ௫௰ 40 ௪௰ 30 ௩௰ 20 ௨௰ 10 ௰ 9 ௯ 8 ௮ 7 ௭ 6 ௬ 5 ௫ 4 ௪ 3 ௩ 2 ௨ 1 ௧", range = {1, 9999}},
	{name = "arabic-abjad", system = .Fixed, symbols = "ا ب ج د ه\u200D و ز ح ط ي ك ل م ن س ع ف ص ق ر ش ت ث خ ذ ض ظ غ"},
	{name = "arabic-indic", system = .Numeric, symbols = "٠ ١ ٢ ٣ ٤ ٥ ٦ ٧ ٨ ٩"},
	{name = "ari", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ በ ቨ ተ ቸ ነ ጀ ገ ጨ ፀ ፐ"},
	{name = "armenian", system = .Additive, symbols = ARMENIAN_SYMBOLS, range = {1, 9999}},
	{name = "balinese", system = .Numeric, symbols = "᭐ ᭑ ᭒ ᭓ ᭔ ᭕ ᭖ ᭗ ᭘ ᭙"},
	{name = "bamum", system = .Numeric, symbols = "ꛯ ꛦ ꛧ ꛨ ꛩ ꛪ ꛫ ꛬ ꛭ ꛮ"},
	{name = "bangla", system = .Alphabetic, symbols = BANGLA_SYMBOLS},
	{name = "bangla-dbl-paren", system = .Alphabetic, symbols = BANGLA_SYMBOLS},
	{name = "bengali", system = .Numeric, symbols = "০ ১ ২ ৩ ৪ ৫ ৬ ৭ ৮ ৯"},
	{name = "binary", system = .Numeric, symbols = "0 1"},
	{name = "blin", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ሰ ሸ ረ ቀ ቐ በ ተ ነ ጀ ገ ጘ ጠ ጨ ፈ ቸ ኘ ጸ ጰ ፐ"},
	{name = "bodo", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "bodo-dbl-paren", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "cambodian", system = .Numeric, symbols = CAMBODIAN_SYMBOLS},
	{name = "circled-decimal", system = .Fixed, symbols = "⓪ ① ② ③ ④ ⑤ ⑥ ⑦ ⑧ ⑨ ⑩ ⑪ ⑫ ⑬ ⑭ ⑮ ⑯ ⑰ ⑱ ⑲ ⑳ ㉑ ㉒ ㉓ ㉔ ㉕ ㉖ ㉗ ㉘ ㉙ ㉚ ㉛ ㉜ ㉝ ㉞ ㉟ ㊱ ㊲ ㊳ ㊴ ㊵ ㊶ ㊷ ㊸ ㊹ ㊺ ㊻ ㊼ ㊽ ㊾ ㊿", from_zero = true},
	{name = "circled-ideograph", system = .Fixed, symbols = "㊀ ㊁ ㊂ ㊃ ㊄ ㊅ ㊆ ㊇ ㊈ ㊉"},
	{name = "circled-katakana", system = .Fixed, symbols = "㋐ ㋑ ㋒ ㋓ ㋔ ㋕ ㋖ ㋗ ㋘ ㋙ ㋚ ㋛ ㋜ ㋝ ㋞ ㋟ ㋠ ㋡ ㋢ ㋣ ㋤ ㋥ ㋦ ㋧ ㋨ ㋩ ㋪ ㋫ ㋬ ㋭ ㋮ ㋯ ㋰ ㋱ ㋲ ㋳ ㋴ ㋵ ㋶ ㋷ ㋸ ㋹ ㋺ ㋻ ㋼ ㋽ ㋾"},
	{name = "circled-korean-consonant", system = .Fixed, symbols = "㉠ ㉡ ㉢ ㉣ ㉤ ㉥ ㉦ ㉧ ㉨ ㉩ ㉪ ㉫ ㉬ ㉭"},
	{name = "circled-korean-syllable", system = .Fixed, symbols = "㉮ ㉯ ㉰ ㉱ ㉲ ㉳ ㉴ ㉵ ㉶ ㉷ ㉸ ㉹ ㉺ ㉻"},
	{name = "circled-lower-latin", system = .Fixed, symbols = "ⓐ ⓑ ⓒ ⓓ ⓔ ⓕ ⓖ ⓗ ⓘ ⓙ ⓚ ⓛ ⓜ ⓝ ⓞ ⓟ ⓠ ⓡ ⓢ ⓣ ⓤ ⓥ ⓦ ⓧ ⓨ ⓩ"},
	{name = "circled-upper-latin", system = .Fixed, symbols = "Ⓐ Ⓑ Ⓒ Ⓓ Ⓔ Ⓕ Ⓖ Ⓗ Ⓘ Ⓙ Ⓚ Ⓛ Ⓜ Ⓝ Ⓞ Ⓟ Ⓠ Ⓡ Ⓢ Ⓣ Ⓤ Ⓥ Ⓦ Ⓧ Ⓨ Ⓩ"},
	{name = "cjk-decimal", system = .Numeric, symbols = "〇 一 二 三 四 五 六 七 八 九", range = {0, max(i32)}},
	{name = "cjk-earthly-branch", system = .Fixed, symbols = "子 丑 寅 卯 辰 巳 午 未 申 酉 戌 亥", fallback = "cjk-decimal"},
	{name = "cjk-heavenly-stem", system = .Fixed, symbols = "甲 乙 丙 丁 戊 己 庚 辛 壬 癸", fallback = "cjk-decimal"},
	{name = "cjk-stem-branch", system = .Cyclic, symbols = "甲子 乙丑 丙寅 丁卯 戊辰 己巳 庚午 辛未 壬申 癸酉 甲戌 乙亥 丙子 丁丑 戊寅 己卯 庚辰 辛巳 壬午 癸未 甲申 乙酉 丙戌 丁亥 戊子 己丑 庚寅 辛卯 壬辰 癸巳 甲午 乙未 丙申 丁酉 戊戌 己亥 庚子 辛丑 壬寅 癸卯 甲辰 乙巳 丙午 丁未 戊申 己酉 庚戌 辛亥 壬子 癸丑 甲寅 乙卯 丙辰 丁巳 戊午 己未 庚申 辛酉 壬戌 癸亥"},
	{name = "cjk-tally-mark", system = .Additive, symbols = "5 𝍶 4 𝍵 3 𝍴 2 𝍳 1 𝍲"},
	{name = "devanagari", system = .Numeric, symbols = "० १ २ ३ ४ ५ ६ ७ ८ ९"},
	{name = "dizi", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ኘ ጀ ገ ጠ ጨ ጸ ፀ ፈ"},
	{name = "dogri", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "dogri-dbl-paren", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "dotted-decimal", system = .Fixed, symbols = "⒈ ⒉ ⒊ ⒋ ⒌ ⒍ ⒎ ⒏ ⒐ ⒑ ⒒ ⒓ ⒔ ⒕ ⒖ ⒗ ⒘ ⒙ ⒚ ⒛"},
	{name = "double-circled-decimal", system = .Fixed, symbols = "⓵ ⓶ ⓷ ⓸ ⓹ ⓺ ⓻ ⓼ ⓽ ⓾"},
	{name = "ethiopic-halehame", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ሠ ረ ሰ ቀ በ ተ ኀ ነ አ ከ ወ ዐ ዘ የ ደ ገ ጠ ጰ ጸ ፀ ፈ ፐ"},
	{name = "ethiopic-halehame-am", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ሠ ረ ሰ ሸ ቀ በ ተ ቸ ኀ ነ ኘ አ ከ ኸ ወ ዐ ዘ ዠ የ ደ ጀ ገ ጠ ጨ ጰ ጸ ፀ ፈ ፐ"},
	{name = "ethiopic-halehame-ti-er", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ረ ሰ ሸ ቀ ቐ በ ተ ቸ ነ ኘ አ ከ ኸ ወ ዐ ዘ ዠ የ ደ ጀ ገ ጠ ጨ ጰ ጸ ፈ ፐ"},
	{name = "ethiopic-halehame-ti-et", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ሠ ረ ሰ ሸ ቀ ቐ በ ተ ቸ ኀ ነ ኘ አ ከ ኸ ወ ዐ ዘ ዠ የ ደ ጀ ገ ጠ ጨ ጰ ጸ ፀ ፈ ፐ"},
	{name = "filled-circled-decimal", system = .Fixed, symbols = "❶ ❷ ❸ ❹ ❺ ❻ ❼ ❽ ❾ ❿ ⓫ ⓬ ⓭ ⓮ ⓯ ⓰ ⓱ ⓲ ⓳ ⓴"},
	{name = "fullwidth-decimal", system = .Numeric, symbols = "０ １ ２ ３ ４ ５ ６ ７ ８ ９"},
	{name = "fullwidth-lower-alpha", system = .Alphabetic, symbols = "ａ ｂ ｃ ｄ ｅ ｆ ｇ ｈ ｉ ｊ ｋ ｌ ｍ ｎ ｏ ｐ ｑ ｒ ｓ ｔ ｕ ｖ ｗ ｘ ｙ ｚ"},
	{name = "fullwidth-lower-roman", system = .Fixed, symbols = "ⅰ ⅱ ⅲ ⅳ ⅴ ⅵ ⅶ ⅷ ⅸ ⅹ ⅺ ⅻ"},
	{name = "fullwidth-upper-alpha", system = .Alphabetic, symbols = "Ａ Ｂ Ｃ Ｄ Ｅ Ｆ Ｇ Ｈ Ｉ Ｊ Ｋ Ｌ Ｍ Ｎ Ｏ Ｐ Ｑ Ｒ Ｓ Ｔ Ｕ Ｖ Ｗ Ｘ Ｙ Ｚ"},
	{name = "fullwidth-upper-roman", system = .Fixed, symbols = "Ⅰ Ⅱ Ⅲ Ⅳ Ⅴ Ⅵ Ⅶ Ⅷ Ⅸ Ⅹ Ⅺ Ⅻ"},
	{name = "gedeo", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ጀ ገ ጠ ጨ ጰ ጸ ፈ ፐ"},
	{name = "georgian", system = .Additive, symbols = "10000 ჵ 9000 ჰ 8000 ჯ 7000 ჴ 6000 ხ 5000 ჭ 4000 წ 3000 ძ 2000 ც 1000 ჩ 900 შ 800 ყ 700 ღ 600 ქ 500 ფ 400 ჳ 300 ტ 200 ს 100 რ 90 ჟ 80 პ 70 ო 60 ჲ 50 ნ 40 მ 30 ლ 20 კ 10 ი 9 თ 8 ჱ 7 ზ 6 ვ 5 ე 4 დ 3 გ 2 ბ 1 ა", range = {1, 19999}},
	{name = "greek-lower-ancient", system = .Additive, symbols = "900 ϡ 800 ω 700 ψ 600 χ 500 φ 400 υ 300 τ 200 σ 100 ρ 90 ϟ 80 π 70 ο 60 ξ 50 ν 40 μ 30 λ 20 κ 10 ι 9 θ 8 η 7 ζ 6 ϛ 5 ε 4 δ 3 γ 2 β 1 α", range = {1, 999}},
	{name = "greek-lower-modern", system = .Additive, symbols = "900 ϡ 800 ω 700 ψ 600 χ 500 φ 400 υ 300 τ 200 σ 100 ρ 90 ϟ 80 π 70 ο 60 ξ 50 ν 40 μ 30 λ 20 κ 10 ι 9 θ 8 η 7 ζ 6 στ 5 ε 4 δ 3 γ 2 β 1 α", range = {1, 999}},
	{name = "greek-upper-ancient", system = .Additive, symbols = "900 Ϡ 800 Ω 700 Ψ 600 Χ 500 Φ 400 Υ 300 Τ 200 Σ 100 Ρ 90 Ϟ 80 Π 70 Ο 60 Ξ 50 Ν 40 Μ 30 Λ 20 Κ 10 Ι 9 Θ 8 Η 7 Ζ 6 Ϛ 5 Ε 4 Δ 3 Γ 2 Β 1 Α", range = {1, 999}},
	{name = "greek-upper-modern", system = .Additive, symbols = "900 Ϡ 800 Ω 700 Ψ 600 Χ 500 Φ 400 Υ 300 Τ 200 Σ 100 Ρ 90 Ϟ 80 Π 70 Ο 60 Ξ 50 Ν 40 Μ 30 Λ 20 Κ 10 Ι 9 Θ 8 Η 7 Ζ 6 ΣΤ 5 Ε 4 Δ 3 Γ 2 Β 1 Α", range = {1, 999}},
	{name = "gujarati", system = .Numeric, symbols = "૦ ૧ ૨ ૩ ૪ ૫ ૬ ૭ ૮ ૯"},
	{name = "gujarati-alpha", system = .Alphabetic, symbols = GUJARATI_ALPHA_SYMBOLS},
	{name = "gujarati-alpha-paren", system = .Alphabetic, symbols = GUJARATI_ALPHA_SYMBOLS},
	{name = "gujarati-alpha-period", system = .Alphabetic, symbols = GUJARATI_ALPHA_SYMBOLS},
	{name = "gumuz", system = .Alphabetic, symbols = "ሀ ሐ ለ ሐ መ ረ ሰ ሸ ቀ በ ቨ ተ ቸ ነ ኘ ገ ጨ ጰ ፀ ፐ"},
	{name = "gurmukhi", system = .Numeric, symbols = "੦ ੧ ੨ ੩ ੪ ੫ ੬ ੭ ੮ ੯"},
	{name = "hadiyya", system = .Alphabetic, symbols = HADIYYA_SYMBOLS},
	{name = "hangul", system = .Alphabetic, symbols = HANGUL_SYMBOLS},
	{name = "hangul-consonant", system = .Alphabetic, symbols = HANGUL_CONSONANT_SYMBOLS},
	{name = "hanifi-rohingya", system = .Numeric, symbols = "𐴰 𐴱 𐴲 𐴳 𐴴 𐴵 𐴶 𐴷 𐴸 𐴹"},
	{name = "harari", system = .Alphabetic, symbols = "ሐ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ኘ ጀ ገ ጠ ጨ ፈ"},
	{name = "hebrew", system = .Additive, symbols = "10000 י׳ 9000 ט׳ 8000 ח׳ 7000 ז׳ 6000 ו׳ 5000 ה׳ 4000 ד׳ 3000 ג׳ 2000 ב׳ 1000 א׳ 400 ת 300 ש 200 ר 100 ק 90 צ 80 פ 70 ע 60 ס 50 נ 40 מ 30 ל 20 כ 19 יט 18 יח 17 יז 16 טז 15 טו 10 י 9 ט 8 ח 7 ז 6 ו 5 ה 4 ד 3 ג 2 ב 1 א", range = {1, 10999}},
	{name = "hindi", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "hiragana", system = .Alphabetic, symbols = "あ い う え お か き く け こ さ し す せ そ た ち つ て と な に ぬ ね の は ひ ふ へ ほ ま み む め も や ゆ よ ら り る れ ろ わ ゐ ゑ を ん"},
	{name = "hiragana-iroha", system = .Alphabetic, symbols = "い ろ は に ほ へ と ち り ぬ る を わ か よ た れ そ つ ね な ら む う ゐ の お く や ま け ふ こ え て あ さ き ゆ め み し ゑ ひ も せ す"},
	{name = "japanese-formal", system = .Additive, symbols = "9000 九阡 8000 八阡 7000 七阡 6000 六阡 5000 伍阡 4000 四阡 3000 参阡 2000 弐阡 1000 壱阡 900 九百 800 八百 700 七百 600 六百 500 伍百 400 四百 300 参百 200 弐百 100 壱百 90 九拾 80 八拾 70 七拾 60 六拾 50 伍拾 40 四拾 30 参拾 20 弐拾 10 壱拾 9 九 8 八 7 七 6 六 5 伍 4 四 3 参 2 弐 1 壱 0 零", negative = "マイナス", range = {-9999, 9999}, fallback = "cjk-decimal"},
	{name = "japanese-informal", system = .Additive, symbols = "9000 九千 8000 八千 7000 七千 6000 六千 5000 五千 4000 四千 3000 三千 2000 二千 1000 千 900 九百 800 八百 700 七百 600 六百 500 五百 400 四百 300 三百 200 二百 100 百 90 九十 80 八十 70 七十 60 六十 50 五十 40 四十 30 三十 20 二十 10 十 9 九 8 八 7 七 6 六 5 五 4 四 3 三 2 二 1 一 0 〇", negative = "マイナス", range = {-9999, 9999}, fallback = "cjk-decimal"},
	{name = "javanese", system = .Numeric, symbols = "꧐ ꧑ ꧒ ꧓ ꧔ ꧕ ꧖ ꧗ ꧘ ꧙"},
	{name = "kaffa", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ሠ ረ ሰ ሸ ቀ በ ተ ቸ ኀ ነ ጀ ገ ጠ ጨ ጰ ፈ ፐ"},
	{name = "kannada", system = .Numeric, symbols = "೦ ೧ ೨ ೩ ೪ ೫ ೬ ೭ ೮ ೯"},
	{name = "kannada-alpha", system = .Alphabetic, symbols = KANNADA_ALPHA_SYMBOLS},
	{name = "kannada-alpha-dbl-paren", system = .Alphabetic, symbols = KANNADA_ALPHA_SYMBOLS},
	{name = "kashmiri", system = .Alphabetic, symbols = KASHMIRI_SYMBOLS},
	{name = "kashmiri-dbl-paren", system = .Alphabetic, symbols = KASHMIRI_SYMBOLS},
	{name = "katakana", system = .Alphabetic, symbols = "ア イ ウ エ オ カ キ ク ケ コ サ シ ス セ ソ タ チ ツ テ ト ナ ニ ヌ ネ ノ ハ ヒ フ ヘ ホ マ ミ ム メ モ ヤ ユ ヨ ラ リ ル レ ロ ワ ヰ ヱ ヲ ン"},
	{name = "katakana-iroha", system = .Alphabetic, symbols = "イ ロ ハ ニ ホ ヘ ト チ リ ヌ ル ヲ ワ カ ヨ タ レ ソ ツ ネ ナ ラ ム ウ ヰ ノ オ ク ヤ マ ケ フ コ エ テ ア サ キ ユ メ ミ シ ヱ ヒ モ セ ス"},
	{name = "kayah-li", system = .Numeric, symbols = "꤁ ꤂ ꤃ ꤄ ꤅ ꤆ ꤇ ꤈ ꤉ ꤀"},
	{name = "kebena", system = .Alphabetic, symbols = HADIYYA_SYMBOLS},
	{name = "kembata", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ቨ ተ ቸ ነ ጀ ገ ጠ ጨ ጰ ፈ"},
	{name = "khmer", system = .Numeric, symbols = CAMBODIAN_SYMBOLS},
	{name = "khmer-consonant", system = .Alphabetic, symbols = "ក ខ គ ឃ ង ច ឆ ជ ឈ ញ ដ ឋ ឌ ឍ ណ ត ថ ទ ធ ន ប ផ ព ភ ម យ រ ល វ ស ហ ឡ អ"},
	{name = "konkani", system = .Alphabetic, symbols = KONKANI_SYMBOLS},
	{name = "konkani-dbl-paren", system = .Alphabetic, symbols = KONKANI_SYMBOLS},
	{name = "konso", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ኘ ጀ ፈ ፐ"},
	{name = "korean-consonant", system = .Alphabetic, symbols = HANGUL_CONSONANT_SYMBOLS},
	{name = "korean-hangul-formal", system = .Additive, symbols = "9000 구천 8000 팔천 7000 칠천 6000 육천 5000 오천 4000 사천 3000 삼천 2000 이천 1000 일천 900 구백 800 팔백 700 칠백 600 육백 500 오백 400 사백 300 삼백 200 이백 100 일백 90 구십 80 팔십 70 칠십 60 육십 50 오십 40 사십 30 삼십 20 이십 10 일십 9 구 8 팔 7 칠 6 육 5 오 4 사 3 삼 2 이 1 일 0 영", negative = "마이너스 ", range = {-9999, 9999}},
	{name = "korean-hanja-formal", system = .Additive, symbols = "9000 九仟 8000 八仟 7000 七仟 6000 六仟 5000 五仟 4000 四仟 3000 參仟 2000 貳仟 1000 壹仟 900 九百 800 八百 700 七百 600 六百 500 五百 400 四百 300 參百 200 貳百 100 壹百 90 九拾 80 八拾 70 七拾 60 六拾 50 五拾 40 四拾 30 參拾 20 貳拾 10 壹拾 9 九 8 八 7 七 6 六 5 五 4 四 3 參 2 貳 1 壹 0 零", negative = "마이너스 ", range = {-9999, 9999}, fallback = "cjk-decimal"},
	{name = "korean-hanja-informal", system = .Additive, symbols = "9000 九千 8000 八千 7000 七千 6000 六千 5000 五千 4000 四千 3000 三千 2000 二千 1000 千 900 九百 800 八百 700 七百 600 六百 500 五百 400 四百 300 三百 200 二百 100 百 90 九十 80 八十 70 七十 60 六十 50 五十 40 四十 30 三十 20 二十 10 十 9 九 8 八 7 七 6 六 5 五 4 四 3 三 2 二 1 一 0 零", negative = "마이너스 ", range = {-9999, 9999}},
	{name = "korean-syllable", system = .Alphabetic, symbols = HANGUL_SYMBOLS},
	{name = "kunama", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ በ ተ ቸ ነ ኘ ጀ ገ"},
	{name = "lanna-hora", system = .Numeric, symbols = "᪀ ᪁ ᪂ ᪃ ᪄ ᪅ ᪆ ᪇ ᪈ ᪉"},
	{name = "lanna-tham", system = .Numeric, symbols = "᪐ ᪑ ᪒ ᪓ ᪔ ᪕ ᪖ ᪗ ᪘ ᪙"},
	{name = "lao", system = .Numeric, symbols = "໐ ໑ ໒ ໓ ໔ ໕ ໖ ໗ ໘ ໙"},
	{name = "lepcha", system = .Numeric, symbols = "᱀ ᱁ ᱂ ᱃ ᱄ ᱅ ᱆ ᱇ ᱈ ᱉"},
	{name = "limbu", system = .Numeric, symbols = "᥆ ᥇ ᥈ ᥉ ᥊ ᥋ ᥌ ᥍ ᥎ ᥏"},
	{name = "lower-alpha-symbolic", system = .Symbolic, symbols = "a b c d e f g h i j k l m n o p q r s t u v w x y z"},
	{name = "lower-armenian", system = .Additive, symbols = "9000 ք 8000 փ 7000 ւ 6000 ց 5000 ր 4000 տ 3000 վ 2000 ս 1000 ռ 900 ջ 800 պ 700 չ 600 ո 500 շ 400 ն 300 յ 200 մ 100 ճ 90 ղ 80 ձ 70 հ 60 կ 50 ծ 40 խ 30 լ 20 ի 10 ժ 9 թ 8 ը 7 է 6 զ 5 ե 4 դ 3 գ 2 բ 1 ա", range = {1, 9999}},
	{name = "lower-belorussian", system = .Alphabetic, symbols = "а б в г д е ё ж з і й к л м н о п р с т у ў ф х ц ч ш ы ь э ю я"},
	{name = "lower-bulgarian", system = .Alphabetic, symbols = "а б в г д е ж з и й к л м н о п р с т у ф х ц ч ш щ ъ ь ю я"},
	{name = "lower-hexadecimal", system = .Numeric, symbols = "0 1 2 3 4 5 6 7 8 9 a b c d e f"},
	{name = "lower-macedonian", system = .Alphabetic, symbols = "а б в г д ѓ е ж з ѕ и ј к л љ м н њ о п р с т ќ у ф х ц ч џ ш"},
	{name = "lower-oromo-qubee", system = .Alphabetic, symbols = "a aa b c d e ee f g h i ii j k l m n o oo p q r s t u uu v w x y z ch dh kh ny ph sh"},
	{name = "lower-russian", system = .Alphabetic, symbols = "а б в г д е ж з и к л м н о п р с т у ф х ц ч ш щ э ю я"},
	{name = "lower-russian-full", system = .Alphabetic, symbols = "а б в г д е ё ж з и й к л м н о п р с т у ф х ц ч ш щ ъ ы ь э ю я"},
	{name = "lower-serbian", system = .Alphabetic, symbols = "а б в г д ђ е ж з и ј к л љ м н њ о п р с т ћ у ф х ц ч џ ш"},
	{name = "lower-ukrainian", system = .Alphabetic, symbols = "а б в г д е є ж з и і к л м н о п р с т у ф х ц ч ш ю я"},
	{name = "lower-ukrainian-full", system = .Alphabetic, symbols = "а б в г ґ д е є ж з и і ї й к л м н о п р с т у ф х ц ч ш щ ь ю я"},
	{name = "maghrebi-abjad", system = .Fixed, symbols = "ا ب ج د ه\u200D و ز ح ط ي ك ل م ن ض ع ف ص ق ر س ت ث خ ذ ظ غ ش"},
	{name = "maithili", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "maithili-dbl-paren", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "malayalam", system = .Numeric, symbols = "൦ ൧ ൨ ൩ ൪ ൫ ൬ ൭ ൮ ൯"},
	{name = "malayalam-alpha", system = .Alphabetic, symbols = "ക ൿ ഖ ഗ ഘ ങ ച ഛ ജ ഝ ഞ ട ഠ ഡ ഢ ണ ൺ ത ഥ ദ ധ ന ൻ പ ഫ ബ ഭ മ യ ര ർ ല ൽ വ ശ ഷ സ ഹ ള ൾ ഴ റ"},
	{name = "manipuri", system = .Alphabetic, symbols = "ꯀ ꯁ ꯂ ꯃ ꯄ ꯅ ꯆ ꯇ ꯈ ꯉ ꯊ ꯋ ꯌ ꯍ ꯎ ꯏ ꯐ ꯑ ꯒ ꯓ ꯔ ꯕ ꯖ ꯗ ꯘ ꯙ ꯚ"},
	{name = "marathi", system = .Alphabetic, symbols = KONKANI_SYMBOLS},
	{name = "marathi-dbl-paren", system = .Alphabetic, symbols = KONKANI_SYMBOLS},
	{name = "meen", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ኀ ነ ኘ ጀ ገ ጠ ጨ ጰ ፐ ፀ"},
	{name = "meetei", system = .Numeric, symbols = "꯰ ꯱ ꯲ ꯳ ꯴ ꯵ ꯶ ꯷ ꯸ ꯹"},
	{name = "mongolian", system = .Numeric, symbols = "᠐ ᠑ ᠒ ᠓ ᠔ ᠕ ᠖ ᠗ ᠘ ᠙"},
	{name = "mro", system = .Numeric, symbols = "𖩠 𖩡 𖩢 𖩣 𖩤 𖩥 𖩦 𖩧 𖩨 𖩩"},
	{name = "myanmar", system = .Numeric, symbols = "၀ ၁ ၂ ၃ ၄ ၅ ၆ ၇ ၈ ၉"},
	{name = "nag-mundari", system = .Numeric, symbols = "𞓰 𞓱 𞓲 𞓳 𞓴 𞓵 𞓶 𞓷 𞓸 𞓹"},
	{name = "new-base-60", system = .Numeric, symbols = "0 1 2 3 4 5 6 7 8 9 A B C D E F G H J K L M N P Q R S T U V W X Y Z _ a b c d e f g h i j k m n o p q r s t u v w x y z"},
	{name = "newa", system = .Numeric, symbols = "𑑐 𑑑 𑑒 𑑓 𑑔 𑑕 𑑖 𑑗 𑑘 𑑙"},
	{name = "nko-cardinal", system = .Numeric, symbols = "߁ ߂ ߃ ߄ ߅ ߆ ߇ ߈ ߉ ߀"},
	{name = "octal", system = .Numeric, symbols = "0 1 2 3 4 5 6 7"},
	{name = "odia", system = .Alphabetic, symbols = "କ ଖ ଗ ଘ ଙ ଚ ଛ ଜ ଝ ଞ ଟ ଠ ଡ ଡ଼ ଢ ଢ଼ ଣ ତ ଥ ଦ ଧ ନ ପ ଫ ବ ଭ ମ ଯ ୟ ର ଲ ଳ ୱ ଶ ଷ ସ ହ"},
	{name = "ol-chiki", system = .Numeric, symbols = OL_CHIKI_SYMBOLS},
	{name = "ol-chiki-dbl-paren", system = .Numeric, symbols = OL_CHIKI_SYMBOLS},
	{name = "ol-chiki-space", system = .Numeric, symbols = OL_CHIKI_SYMBOLS},
	{name = "oriya", system = .Numeric, symbols = "୦ ୧ ୨ ୩ ୪ ୫ ୬ ୭ ୮ ୯"},
	{name = "oromo", system = .Alphabetic, symbols = OROMO_SYMBOLS},
	{name = "parenthesized-decimal", system = .Fixed, symbols = "⑴ ⑵ ⑶ ⑷ ⑸ ⑹ ⑺ ⑻ ⑼ ⑽ ⑾ ⑿ ⒀ ⒁ ⒂ ⒃ ⒄ ⒅ ⒆ ⒇"},
	{name = "parenthesized-hangul-consonant", system = .Fixed, symbols = "㈀ ㈁ ㈂ ㈃ ㈄ ㈅ ㈆ ㈇ ㈈ ㈉ ㈊ ㈋ ㈌ ㈍"},
	{name = "parenthesized-hangul-syllable", system = .Fixed, symbols = "㈎ ㈏ ㈐ ㈑ ㈒ ㈓ ㈔ ㈕ ㈖ ㈗ ㈘ ㈙ ㈚"},
	{name = "parenthesized-ideograph", system = .Fixed, symbols = "㈠ ㈡ ㈢ ㈣ ㈤ ㈥ ㈦ ㈧ ㈨ ㈩"},
	{name = "parenthesized-lower-latin", system = .Fixed, symbols = "⒜ ⒝ ⒞ ⒟ ⒠ ⒡ ⒢ ⒣ ⒤ ⒥ ⒦ ⒧ ⒨ ⒩ ⒪ ⒫ ⒬ ⒭ ⒮ ⒯ ⒰ ⒱ ⒲ ⒳ ⒴ ⒵"},
	{name = "persian", system = .Numeric, symbols = PERSIAN_SYMBOLS},
	{name = "persian-abjad", system = .Fixed, symbols = "ا ب ج د ه\u200D و ز ح ط ی ک ل م ن س ع ف ص ق ر ش ت ث خ ذ ض ظ غ"},
	{name = "persian-alphabetic", system = .Fixed, symbols = "ا ب پ ت ث ج چ ح خ د ذ ر ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن و ه\u200D ی"},
	{name = "punjabi", system = .Alphabetic, symbols = PUNJABI_SYMBOLS},
	{name = "punjabi-dbl-paren", system = .Alphabetic, symbols = PUNJABI_SYMBOLS},
	{name = "saho", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ረ ሰ ቀ በ ተ ነ ገ ጠ ጨ ጰ ጸ ፈ"},
	{name = "sanskrit", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "sanskrit-dbl-paren", system = .Alphabetic, symbols = DEVANAGARI_LETTERS},
	{name = "santali", system = .Alphabetic, symbols = SANTALI_SYMBOLS},
	{name = "santali-dbl-paren", system = .Alphabetic, symbols = SANTALI_SYMBOLS},
	{name = "santali-oblique", system = .Alphabetic, symbols = SANTALI_SYMBOLS},
	{name = "santali-paren", system = .Alphabetic, symbols = SANTALI_SYMBOLS},
	{name = "shan", system = .Numeric, symbols = "႐ ႑ ႒ ႓ ႔ ႕ ႖ ႗ ႘ ႙"},
	{name = "sidama", system = .Alphabetic, symbols = OROMO_SYMBOLS},
	{name = "silti", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ኘ ጀ ገ ጠ ጨ ጰ ፈ"},
	{name = "simple-lower-roman", system = .Additive, symbols = "1000 m 500 d 100 c 50 l 10 x 5 v 1 i", range = {1, 4999}},
	{name = "simple-upper-roman", system = .Additive, symbols = "1000 M 500 D 100 C 50 L 10 X 5 V 1 I", range = {1, 4999}},
	{name = "sindhi", system = .Alphabetic, symbols = SINDHI_SYMBOLS},
	{name = "sindhi-dbl-paren", system = .Alphabetic, symbols = SINDHI_SYMBOLS},
	{name = "sundanese", system = .Numeric, symbols = "᮰ ᮱ ᮲ ᮳ ᮴ ᮵ ᮶ ᮷ ᮸ ᮹"},
	{name = "super-decimal", system = .Numeric, symbols = "⁰ ¹ ² ³ ⁴ ⁵ ⁶ ⁷ ⁸ ⁹"},
	{name = "tai-lue", system = .Numeric, symbols = "᧐ ᧑ ᧒ ᧓ ᧔ ᧕ ᧖ ᧗ ᧘ ᧙"},
	{name = "tally-mark", system = .Additive, symbols = "5 𝍸 1 𝍷"},
	{name = "tamil", system = .Numeric, symbols = "௦ ௧ ௨ ௩ ௪ ௫ ௬ ௭ ௮ ௯"},
	{name = "telugu", system = .Numeric, symbols = "౦ ౧ ౨ ౩ ౪ ౫ ౬ ౭ ౮ ౯"},
	{name = "telugu-alpha", system = .Alphabetic, symbols = TELUGU_ALPHA_SYMBOLS},
	{name = "telugu-alpha-dbl-paren", system = .Alphabetic, symbols = TELUGU_ALPHA_SYMBOLS},
	{name = "thai", system = .Numeric, symbols = "๐ ๑ ๒ ๓ ๔ ๕ ๖ ๗ ๘ ๙"},
	{name = "thai-alpha", system = .Alphabetic, symbols = "ก ข ค ง จ ฉ ช ซ ฌ ญ ฎ ฏ ฐ ฑ ฒ ณ ด ต ถ ท ธ น บ ป ผ ฝ พ ฟ ภ ม ย ร ล ว ศ ษ ส ห ฬ อ ฮ"},
	{name = "tibetan", system = .Numeric, symbols = "༠ ༡ ༢ ༣ ༤ ༥ ༦ ༧ ༨ ༩"},
	{name = "tigre", system = .Alphabetic, symbols = "ሀ ለ ሐ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ አ ከ ወ ዐ ዘ የ ደ ጀ ገ ጠ ጨ ጰ ጸ ፈ ፐ"},
	{name = "upper-alpha-symbolic", system = .Symbolic, symbols = "A B C D E F G H I J K L M N O P Q R S T U V W X Y Z"},
	{name = "upper-armenian", system = .Additive, symbols = ARMENIAN_SYMBOLS, range = {1, 9999}},
	{name = "upper-belorussian", system = .Alphabetic, symbols = "А Б В Г Д Е Ё Ж З І Й К Л М Н О П Р С Т У Ў Ф Х Ц Ч Ш Ы Ь Э Ю Я"},
	{name = "upper-bulgarian", system = .Alphabetic, symbols = "А Б В Г Д Е Ж З И Й К Л М Н О П Р С Т У Ф Х Ц Ч Ш Щ Ъ Ь Ю Я"},
	{name = "upper-hexadecimal", system = .Numeric, symbols = "0 1 2 3 4 5 6 7 8 9 A B C D E F"},
	{name = "upper-macedonian", system = .Alphabetic, symbols = "А Б В Г Д Ѓ Е Ж З Ѕ И Ј К Л Љ М Н Њ О П Р С Т Ќ У Ф Х Ц Ч Џ Ш"},
	{name = "upper-oromo-qubee", system = .Alphabetic, symbols = "A AA B C D E EE F G H I II J K L M N O OO P Q R S T U UU V W X Y Z CH DH KH NY PH SH"},
	{name = "upper-russian", system = .Alphabetic, symbols = "А Б В Г Д Е Ж З И К Л М Н О П Р С Т У Ф Х Ц Ч Ш Щ Э Ю Я"},
	{name = "upper-russian-full", system = .Alphabetic, symbols = "А Б В Г Д Е Ё Ж З И Й К Л М Н О П Р С Т У Ф Х Ц Ч Ш Щ Ъ Ы Ь Э Ю Я"},
	{name = "upper-serbian", system = .Alphabetic, symbols = "А Б В Г Д Ђ Е Ж З И Ј К Л Љ М Н Њ О П Р С Т Ћ У Ф Х Ц Ч Џ Ш"},
	{name = "upper-ukrainian", system = .Alphabetic, symbols = "А Б В Г Д Е Є Ж З И І К Л М Н О П Р С Т У Ф Х Ц Ч Ш Ю Я"},
	{name = "upper-ukrainian-full", system = .Alphabetic, symbols = "А Б В Г Ґ Д Е Є Ж З И І Ї Й К Л М Н О П Р С Т У Ф Х Ц Ч Ш Щ Ь Ю Я"},
	{name = "urdu", system = .Numeric, symbols = PERSIAN_SYMBOLS},
	{name = "urdu-abjad", system = .Fixed, symbols = "ا ب ج د ہ و ز ح ط ی ک ل م ن س ع ف ص ق ر ش ت ث خ ذ ض ظ غ"},
	{name = "urdu-alphabetic", system = .Fixed, symbols = "ا ب پ ت ٹ ث ج چ ح خ د ڈ ذ ر ڑ ز ژ س ش ص ض ط ظ ع غ ف ق ک گ ل م ن ں و ہ ھ ء ی"},
	{name = "warang-citi", system = .Numeric, symbols = "𑣠 𑣡 𑣢 𑣣 𑣤 𑣥 𑣦 𑣧 𑣨 𑣩"},
	{name = "wolaita", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ተ ቸ ነ ኘ ሰ ገ ጠ ጨ ጰ ጸ ፀ ፈ ፐ"},
	{name = "yemsa", system = .Alphabetic, symbols = "ሀ ለ መ ረ ሰ ሸ ቀ በ ቨ ተ ቸ ነ ኘ ጀ ገ ጘ ጠ ጨ ጰ ፈ ፐ"},
	{name = "zhuyin", system = .Alphabetic, symbols = "ㄅ ㄆ ㄇ ㄈ ㄉ ㄊ ㄋ ㄌ ㄍ ㄎ ㄏ ㄐ ㄑ ㄒ ㄓ ㄔ ㄕ ㄖ ㄗ ㄘ ㄙ ㄚ ㄛ ㄜ ㄝ ㄞ ㄟ ㄠ ㄡ ㄢ ㄣ ㄤ ㄥ ㄦ ㄧ ㄨ ㄩ"},
}
