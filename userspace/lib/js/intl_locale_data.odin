package js

// What Intl.Locale knows of languages, scripts and regions, from the files of CLDR 48 in cldr-core. Its licence is in NOTICE.txt.

/*
"likelySubtags" of supplemental/likelySubtags.json: what a tag most likely means that leaves something out. Each record has a
value, and the keys that it is for. Languages with three letters are not here: there are 7,000 of them.
*/

// The script and the region of a language
@(private)
LIKELY_OF_LANGUAGE :: "LatnET aa,om;CyrlGE ab,os;AvstIR ae;LatnZA af,nr,ss,st,tn,ts,ve,xh,zu;LatnGH ak,ee;EthiET am,ti;LatnES an,ca,es,eu,gl;" +
	"ArabEG ar;BengIN as;CyrlRU av,ba,ce,cu,cv,kv,ru,tt;LatnBO ay;LatnAZ az;CyrlBY be;CyrlBG bg;LatnVU bi;LatnML bm;" +
	"BengBD bn;TibtCN bo;LatnFR br,co,fr,oc;LatnBA bs;LatnGU ch;CansCA cr,iu,oj;LatnCZ cs;LatnGB cy,gd,kw,pi;LatnDK da;" +
	"LatnDE de;ThaaMV dv;TibtBT dz;GrekGR el;LatnUS en,ik,nv;Latn001 eo,ia,io,vo;LatnEE et,ie;ArabIR fa;LatnSN ff,wo;" +
	"LatnFI fi;LatnFJ fj;LatnFO fo;LatnNL fy,li,nl;LatnIE ga;LatnPY gn;GujrIN gu;LatnIM gv;LatnNG ha,ig,kr,yo;HebrIL he,iw;" +
	"DevaIN hi,mr,sa;LatnPG ho;LatnHR hr;LatnHT ht;LatnHU hu;ArmnAM hy;LatnNA hz,kj,ng;LatnID id,in,jv,jw,su;YiiiCN ii;" +
	"LatnIS is;LatnIT it,sc;JpanJP ja;HebrUA ji,yi;GeorGE ka;LatnCD kg,ln,lu;LatnKE ki;CyrlKZ kk;LatnGL kl;KhmrKH km;" +
	"KndaIN kn;KoreKR ko;ArabIN ks;LatnTR ku,tr;CyrlKG ky;LatnVA la;LatnLU lb;LatnUG lg;LaooLA lo;LatnLT lt;LatnLV lv;" +
	"LatnMG mg;LatnMH mh;LatnNZ mi;CyrlMK mk;MlymIN ml;CyrlMN mn;LatnRO mo,ro;LatnMY ms;LatnMT mt;MymrMM my;LatnNR na;" +
	"LatnNO nb,nn,no,se;LatnZW nd,sn;DevaNP ne;LatnMW ny;OryaIN or;GuruIN pa;LatnPL pl;ArabAF ps;LatnBR pt;LatnPE qu;" +
	"LatnCH rm;LatnBI rn;LatnRW rw;ArabPK sd,ur;LatnCF sg;SinhLK si;LatnSK sk;LatnSI sl;LatnWS sm;LatnSO so;LatnAL sq;" +
	"CyrlRS sr;LatnSE sv;LatnTZ sw;TamlIN ta;TeluIN te;CyrlTJ tg;ThaiTH th;LatnTM tk;LatnPH tl;LatnTO to;LatnPF ty;" +
	"ArabCN ug;CyrlUA uk;LatnUZ uz;LatnVN vi;LatnBE wa;LatnCN za;HansCN zh;"

// The region of a language in a script that is not its usual one
@(private)
LIKELY_OF_LANGUAGE_SCRIPT :: "IR azArab;BG cuGlag;GB enShaw;GN ffAdlm;CN kkArab,kyArab,mnMong;IQ kuArab;AM kuCyrl;GE kuYezi;TR kyLatn;PK paArab," +
	"tgArab;IN piDeva,sdDeva,sdKhoj,sdSind;MM piMymr;LK piSinh;TH piThai;KZ ugCyrl;AF uzArab;TW zhBopo,zhHanb,zhHant;"

// The script of a language in a region that has another one
@(private)
LIKELY_OF_LANGUAGE_REGION :: "Arab azIQ,azIR,haCM,haSD,kkAF,kkCN,kkIR,kkMN,kuIQ,kuIR,kuLB,kyCN,msCC,paPK,tgPK,uzAF;Cyrl azRU,kuAM,kuAZ,kuGE,kuTM," +
	"ugKZ,ugMN,uzCN;Latn kyTR,srME,srRO,srTR;Mong mnCN;Deva piIN,sdIN;Sinh piLK;Mymr piMM;Thai piTH;Hant zhAU,zhBN,zhGB," +
	"zhGF,zhHK,zhID,zhMO,zhPA,zhPF,zhPH,zhSR,zhTH,zhTW,zhUS,zhVN;"

// The language and the script of a region
@(private)
LIKELY_OF_REGION :: "esLatn 419,AR,BO,CL,CO,CR,CU,DO,EA,EC,ES,GQ,GT,HN,IC,MX,NI,PA,PE,PR,SV,UY,VE;caLatn AD;arArab AE,BH,DZ,EG,EH,IQ,JO,KM," +
	"KW,LB,LY,MA,MR,OM,PS,QA,SA,SD,SS,SY,TD,TN,YE;faArab AF,IR;sqLatn AL,XK;hyArmn AM;ptLatn AO,BR,CV,GW,MZ,PT,ST,TL;" +
	"smLatn AS,WS;deLatn AT,CH,DE,LI;nlLatn AW,BE,NL,SR;svLatn AX,SE;azLatn AZ;bsLatn BA;bnBeng BD;frLatn BF,BJ,BL,CD,CG," +
	"CI,CM,DJ,FR,GA,GF,GN,GP,LU,MC,MF,MQ,MU,NC,PF,PM,RE,SC,TF,TG,WF,YT;bgCyrl BG;rnLatn BI;msLatn BN,MY;dzTibt BT;" +
	"noLatn BV;ruCyrl BY,KZ,RU;msArab CC;sgLatn CF;zhHans CN;elGrek CY,GR;csLatn CZ;daLatn DK;etLatn EE;tiEthi ER;" +
	"amEthi ET;fiLatn FI;foLatn FO;kaGeor GE;akLatn GH;klLatn GL;zhHant HK,MO,TW;hrLatn HR;htLatn HT;huLatn HU;idLatn ID;" +
	"heHebr IL;hiDeva IN;isLatn IS;itLatn IT,SM,VA;jaJpan JP;swLatn KE,TZ,UG;kyCyrl KG;kmKhmr KH;koKore KP,KR;loLaoo LA;" +
	"siSinh LK;stLatn LS;ltLatn LT;lvLatn LV;roLatn MD,RO;srLatn ME;mgLatn MG;mkCyrl MK;bmLatn ML;myMymr MM;mnCyrl MN;" +
	"mtLatn MT;dvThaa MV;afLatn NA;haLatn NE;nbLatn NO,SJ;neDeva NP;urArab PK;plLatn PL;gnLatn PY;srCyrl RS;rwLatn RW;" +
	"slLatn SI;skLatn SK;woLatn SN;soLatn SO;thThai TH;tgCyrl TJ;tkLatn TM;toLatn TO;trLatn TR;ukCyrl UA;uzLatn UZ;" +
	"viLatn VN;biLatn VU;snLatn ZW;"

// The language and the region of a script
@(private)
LIKELY_OF_SCRIPT :: "ffGN Adlm;arEG Arab;hyAM Armn;aeIR Avst;bnBD Beng;saIN Bhks,Gran,Nand,Shrd,Sidd,Tutg;zhTW Bopo,Hanb,Hant;frFR Brai," +
	"Dupl;iuCA Cans;ruRU Cyrl;hiIN Deva,Mahj;dvMV Diak,Thaa;sqAL Elba,Todr,Vith;amET Ethi;woSN Gara;kaGE Geor;cuBG Glag;" +
	"elGR Grek;guIN Gujr;paIN Guru;koKR Hang,Jamo,Kore;zhCN Hani,Hans;heIL Hebr;jaJP Hira,Jpan,Kana;huHU Hung;jvID Java;" +
	"kmKH Khmr;sdIN Khoj,Sind;knIN Knda;loLA Laoo;boCN Marc,Tibt;mlIN Mlym;mrIN Modi;mnCN Mong;myMM Mymr;orIN Orya;" +
	"soSO Osma;kvRU Perm;enGB Shaw;siLK Sinh;suID Sund;taIN Taml;teIN Telu;thTH Thai;kuGE Yezi;iiCN Yiii;"

// The language of a script in a region
@(private)
LIKELY_OF_SCRIPT_REGION :: "fa ArabAF,ArabIR,ArabTJ;az ArabAZ,CyrlAZ;ms ArabBN,ArabCC,ArabID;ug ArabCN;ur ArabGB,ArabIN,ArabMU,ArabPK;kk ArabMN;" +
	"ha ArabNG;mk CyrlAL,CyrlGR,CyrlMK;sr CyrlBA,CyrlME,CyrlRS,CyrlXK;bg CyrlBG,CyrlRO;ab CyrlGE;ky CyrlKG;uk CyrlMD," +
	"CyrlSK,CyrlUA;mn CyrlMN;tg CyrlTJ;uz CyrlUZ;ne DevaBT,DevaNP;ti EthiER;yi HebrSE,HebrUA,HebrUS;en LatnAE,LatnBD," +
	"LatnBG,LatnBT,LatnCC,LatnEG,LatnER,LatnET,LatnGR,LatnHK,LatnIL,LatnIN,LatnIQ,LatnJO,LatnKZ,LatnLB,LatnLK,LatnMO," +
	"LatnMV,LatnNP,LatnPK,LatnSD,LatnSS,LatnTH,LatnYE;tk LatnAF,LatnIR;ku LatnAM,LatnSY;za LatnCN;tr LatnCY;fr LatnDZ," +
	"LatnKM,LatnMA,LatnMR,LatnTD,LatnTN;sq LatnMK;pl LatnUA;bm NkooML;dz TibtBT;"

// "firstDay" of supplemental/weekData.json: with which day a week begins, by its number, and where
@(private)
WEEK_STARTS :: "1 001,AD,AE,AI,AL,AM,AN,AR,AT,AU,AX,AZ,BA,BE,BG,BM,BN,BY,CH,CL,CM,CN,CR,CY,CZ,DE,DK,EC,EE,ES,FI,FJ,FO,FR,GB,GE,GF,GP," +
	"GR,HR,HU,IE,IT,KG,KZ,LB,LI,LK,LT,LU,LV,MC,MD,ME,MK,MN,MQ,MY,NL,NO,NZ,PL,RE,RO,RS,RU,SE,SI,SK,SM,TJ,TM,TR,UA,UY,UZ,VA," +
	"VN,XK;5 MV;6 AF,BH,DJ,DZ,EG,IQ,IR,JO,KW,LY,OM,QA,SD,SY;7 AG,AS,BD,BR,BS,BT,BW,BZ,CA,CO,DM,DO,ET,GT,GU,HK,HN,ID,IL,IN," +
	"IS,JM,JP,KE,KH,KR,LA,MH,MM,MO,MT,MX,MZ,NI,NP,PA,PE,PH,PK,PR,PT,PY,SA,SG,SV,TH,TT,TW,UM,US,VE,VI,WS,YE,ZA,ZW;"

// "weekendStart" and "weekendEnd" of the same: the first and the last day where it is not Saturday and Sunday
@(private)
WEEKENDS :: "45 AF;55 IR;56 BH,DZ,EG,IL,IQ,JO,KW,LY,OM,QA,SA,SD,SY,YE;77 IN,UG;"

// "_preferred" of supplemental/timeData.json, for regions and for languages in a region
@(private)
HOUR_CYCLES :: "h12 419,AE,AG,AL,AR,AS,AU,BB,BD,BH,BM,BN,BO,BS,BT,CA,CL,CO,CR,CU,CY,DJ,DM,DO,DZ,EC,EG,EH,ER,ET,FJ,FM,GD,GH,GM,GR,GT," +
	"GU,GY,HK,HN,IN,IQ,JM,JO,KH,KI,KN,KP,KR,KW,KY,LB,LC,LR,LS,LY,MH,MO,MP,MR,MW,MX,MY,NA,NI,NZ,OM,PA,PE,PG,PH,PK,PR,PS,PW," +
	"PY,QA,SA,SB,SD,SG,SL,SO,SS,SV,SY,SZ,TC,TD,TN,TO,TT,TW,UM,US,UY,VC,VE,VG,VI,VU,WS,YE,ZM,ar001,en001,enHK,enMY,guIN," +
	"hiIN,knIN,mlIN,mrIN,paIN,taIN,teIN;h23 001,AC,AD,AF,AI,AM,AO,AT,AW,AX,AZ,BA,BE,BF,BG,BI,BJ,BL,BQ,BR,BW,BY,BZ,CC,CD,CF," +
	"CG,CH,CI,CK,CM,CN,CP,CV,CW,CX,CZ,DE,DG,DK,EA,EE,ES,FI,FK,FO,FR,GA,GB,GE,GF,GG,GI,GL,GN,GP,GQ,GS,GW,HR,HU,IC,ID,IE,IL," +
	"IM,IO,IR,IS,IT,JE,JP,KE,KG,KM,KZ,LA,LI,LK,LT,LU,LV,MA,MC,MD,ME,MF,MG,MK,ML,MM,MN,MQ,MS,MT,MU,MV,MZ,NC,NE,NF,NG,NL,NO," +
	"NP,NR,NU,PF,PL,PM,PN,PT,RE,RO,RS,RU,RW,SC,SE,SH,SI,SJ,SK,SM,SN,SR,ST,SX,TA,TF,TG,TH,TJ,TL,TM,TR,TZ,UA,UG,UZ,VA,VN,WF," +
	"XK,YT,ZA,ZW,afZA,caES,enIL,esBR,esES,esGQ,frCA,glES,itCH,itIT,kuSY,zuZA;"

// "rtl" of scriptMetadata.json, where it is known
@(private)
SCRIPT_DIRECTIONS :: "rtl Adlm,Arab,Armi,Avst,Chrs,Cprt,Elym,Gara,Hatr,Hebr,Hung,Khar,Lydi,Mand,Mani,Mend,Merc,Mero,Narb,Nbat,Nkoo,Orkh," +
	"Ougr,Palm,Phli,Phlp,Phnx,Prti,Rohg,Samr,Sarb,Sidt,Sogd,Sogo,Syrc,Thaa,Yezi;ltr Aghb,Ahom,Armn,Bali,Bamu,Bass,Batk," +
	"Beng,Berf,Bhks,Bopo,Brah,Bugi,Buhd,Cakm,Cans,Cari,Cham,Cher,Copt,Cpmn,Cyrl,Deva,Diak,Dogr,Dsrt,Dupl,Egyp,Elba,Ethi," +
	"Geor,Glag,Gong,Gonm,Goth,Gran,Grek,Gujr,Gukh,Guru,Hanb,Hang,Hani,Hano,Hans,Hant,Hira,Hluw,Hmng,Hmnp,Ital,Jamo,Java," +
	"Jpan,Kali,Kana,Kawi,Khmr,Khoj,Kits,Knda,Kore,Krai,Kthi,Lana,Laoo,Latn,Lepc,Limb,Lina,Linb,Lisu,Lyci,Mahj,Maka,Marc," +
	"Medf,Mlym,Modi,Mong,Mroo,Mtei,Mult,Mymr,Nagm,Nand,Newa,Nshu,Ogam,Olck,Onao,Orya,Osge,Osma,Pauc,Perm,Phag,Plrd,Rjng," +
	"Runr,Saur,Sgnw,Shaw,Shrd,Sidd,Sind,Sinh,Sora,Soyo,Sund,Sunu,Sylo,Tagb,Takr,Tale,Talu,Taml,Tang,Tavt,Tayo,Telu,Tfng," +
	"Tglg,Thai,Tibt,Tirh,Tnsa,Todr,Tols,Toto,Tutg,Ugar,Vaii,Vith,Wara,Wcho,Xpeo,Xsux,Yiii,Zanb;"
