'use strict';
// Made by build.mjs. Do not change it here.
Object.defineProperty(exports, '__esModule', { value: true });
exports.plugin = exports.details = void 0;
const parts = {
"./languages": function (module, exports, require) {
// The whole ISO 639 table: code | second code | two letters | names. A line for each language.
const TABLE = `aar||aa|afar
abk||ab|abkhazian
ace|||achinese
ach|||acoli
ada|||adangme
ady|||adyghe|adygei
afa|||afro-asiatic languages
afh|||afrihili
afr||af|afrikaans
ain|||ainu
aka||ak|akan
akk|||akkadian
ale|||aleut
alg|||algonquian languages
alt|||southern altai
amh||am|amharic
ang|||english, old
anp|||angika
apa|||apache languages
ara||ar|arabic
arc|||official aramaic|imperial aramaic
arg||an|aragonese
arn|||mapudungun|mapuche
arp|||arapaho
art|||artificial languages
arw|||arawak
asm||as|assamese
ast|||asturian|bable|leonese|asturleonese
ath|||athapascan languages
aus|||australian languages
ava||av|avaric
ave||ae|avestan
awa|||awadhi
aym||ay|aymara
aze||az|azerbaijani
bad|||banda languages
bai|||bamileke languages
bak||ba|bashkir
bal|||baluchi
bam||bm|bambara
ban|||balinese
bas|||basa
bat|||baltic languages
bej|||beja|bedawiyet
bel||be|belarusian
bem|||bemba
ben||bn|bengali
ber|||berber languages
bho|||bhojpuri
bih|||bihari languages
bik|||bikol
bin|||bini|edo
bis||bi|bislama
bla|||siksika
bnt|||bantu languages
tib|bod|bo|tibetan
bos||bs|bosnian
bra|||braj
bre||br|breton
btk|||batak languages
bua|||buriat
bug|||buginese
bul||bg|bulgarian
byn|||blin|bilin
cad|||caddo
cai|||central american indian languages
car|||galibi carib
cat||ca|catalan|valencian
cau|||caucasian languages
ceb|||cebuano
cel|||celtic languages
cze|ces|cs|czech
cha||ch|chamorro
chb|||chibcha
che||ce|chechen
chg|||chagatai
chk|||chuukese
chm|||mari
chn|||chinook jargon
cho|||choctaw
chp|||chipewyan|dene suline
chr|||cherokee
chu||cu|church slavic|old slavonic|church slavonic|old bulgarian|old church slavonic
chv||cv|chuvash
chy|||cheyenne
cmc|||chamic languages
cnr|||montenegrin
cop|||coptic
cor||kw|cornish
cos||co|corsican
cpe|||creoles and pidgins, english based
cpf|||creoles and pidgins, french-based
cpp|||creoles and pidgins, portuguese-based
cre||cr|cree
crh|||crimean tatar|crimean turkish
crp|||creoles and pidgins
csb|||kashubian
cus|||cushitic languages
wel|cym|cy|welsh
dak|||dakota
dan||da|danish
dar|||dargwa
day|||land dayak languages
del|||delaware
den|||slave
ger|deu|de|german
dgr|||tlicho|dogrib
din|||dinka
div||dv|divehi|dhivehi|maldivian
doi|||dogri
dra|||dravidian languages
dsb|||lower sorbian
dua|||duala
dum|||dutch, middle
dyu|||dyula
dzo||dz|dzongkha
efi|||efik
egy|||egyptian
eka|||ekajuk
gre|ell|el|greek, modern
elx|||elamite
eng||en|english
enm|||english, middle
epo||eo|esperanto
est||et|estonian
baq|eus|eu|basque
ewe||ee|ewe
ewo|||ewondo
fan|||fang
fao||fo|faroese
per|fas|fa|persian
fat|||fanti
fij||fj|fijian
fil|||filipino|pilipino
fin||fi|finnish
fiu|||finno-ugrian languages
fon|||fon
fre|fra|fr|french
frm|||french, middle
fro|||french, old
frr|||northern frisian
frs|||eastern frisian
fry||fy|western frisian
ful||ff|fulah
fur|||friulian
gaa|||ga
gay|||gayo
gba|||gbaya
gem|||germanic languages
gez|||geez
gil|||gilbertese
gla||gd|gaelic|scottish gaelic
gle||ga|irish
glg||gl|galician
glv||gv|manx
gmh|||german, middle high
goh|||german, old high
gon|||gondi
gor|||gorontalo
got|||gothic
grb|||grebo
grc|||greek, ancient
grn||gn|guarani
gsw|||swiss german|alemannic|alsatian
guj||gu|gujarati
gwi|||gwich'in
hai|||haida
hat||ht|haitian|haitian creole
hau||ha|hausa
haw|||hawaiian
heb||he|hebrew
her||hz|herero
hil|||hiligaynon
him|||himachali languages|western pahari languages
hin||hi|hindi
hit|||hittite
hmn|||hmong|mong
hmo||ho|hiri motu
hrv||hr|croatian
hsb|||upper sorbian
hun||hu|hungarian
hup|||hupa
arm|hye|hy|armenian
iba|||iban
ibo||ig|igbo
ido||io|ido
iii||ii|sichuan yi|nuosu
ijo|||ijo languages
iku||iu|inuktitut
ile||ie|interlingue|occidental
ilo|||iloko
ina||ia|interlingua
inc|||indic languages
ind||id|indonesian
ine|||indo-european languages
inh|||ingush
ipk||ik|inupiaq
ira|||iranian languages
iro|||iroquoian languages
ice|isl|is|icelandic
ita||it|italian
jav||jv|javanese
jbo|||lojban
jpn||ja|japanese
jpr|||judeo-persian
jrb|||judeo-arabic
kaa|||kara-kalpak
kab|||kabyle
kac|||kachin|jingpho
kal||kl|kalaallisut|greenlandic
kam|||kamba
kan||kn|kannada
kar|||karen languages
kas||ks|kashmiri
geo|kat|ka|georgian
kau||kr|kanuri
kaw|||kawi
kaz||kk|kazakh
kbd|||kabardian
kha|||khasi
khi|||khoisan languages
khm||km|central khmer
kho|||khotanese|sakan
kik||ki|kikuyu|gikuyu
kin||rw|kinyarwanda
kir||ky|kirghiz|kyrgyz
kmb|||kimbundu
kok|||konkani
kom||kv|komi
kon||kg|kongo
kor||ko|korean
kos|||kosraean
kpe|||kpelle
krc|||karachay-balkar
krl|||karelian
kro|||kru languages
kru|||kurukh
kua||kj|kuanyama|kwanyama
kum|||kumyk
kur||ku|kurdish
kut|||kutenai
lad|||ladino
lah|||lahnda
lam|||lamba
lao||lo|lao
lat||la|latin
lav||lv|latvian
lez|||lezghian
lim||li|limburgan|limburger|limburgish
lin||ln|lingala
lit||lt|lithuanian
lol|||mongo
loz|||lozi
ltz||lb|luxembourgish|letzeburgesch
lua|||luba-lulua
lub||lu|luba-katanga
lug||lg|ganda
lui|||luiseno
lun|||lunda
luo|||luo
lus|||lushai
mad|||madurese
mag|||magahi
mah||mh|marshallese
mai|||maithili
mak|||makasar
mal||ml|malayalam
man|||mandingo
map|||austronesian languages
mar||mr|marathi
mas|||masai
mdf|||moksha
mdr|||mandar
men|||mende
mga|||irish, middle
mic|||mi'kmaq|micmac
min|||minangkabau
mis|||uncoded languages
mac|mkd|mk|macedonian
mkh|||mon-khmer languages
mlg||mg|malagasy
mlt||mt|maltese
mnc|||manchu
mni|||manipuri
mno|||manobo languages
moh|||mohawk
mon||mn|mongolian
mos|||mossi
mao|mri|mi|maori
may|msa|ms|malay
mul|||multiple languages
mun|||munda languages
mus|||creek
mwl|||mirandese
mwr|||marwari
bur|mya|my|burmese
myn|||mayan languages
myv|||erzya
nah|||nahuatl languages
nai|||north american indian languages
nap|||neapolitan
nau||na|nauru
nav||nv|navajo|navaho
nbl||nr|south ndebele
nde||nd|north ndebele
ndo||ng|ndonga
nds|||low german|low saxon|german, low|saxon, low
nep||ne|nepali
new|||nepal bhasa|newar|newari
nia|||nias
nic|||niger-kordofanian languages
niu|||niuean
dut|nld|nl|dutch|flemish
nno||nn|norwegian nynorsk
nob||nb|norwegian bokmål
nog|||nogai
non|||norse, old
nor||no|norwegian
nqo|||n'ko
nso|||pedi|sepedi|northern sotho
nub|||nubian languages
nwc|||classical newari|old newari|classical nepal bhasa
nya||ny|chichewa|chewa|nyanja
nym|||nyamwezi
nyn|||nyankole
nyo|||nyoro
nzi|||nzima
oci||oc|occitan
oji||oj|ojibwa
ori||or|oriya
orm||om|oromo
osa|||osage
oss||os|ossetian|ossetic
ota|||turkish, ottoman
oto|||otomian languages
paa|||papuan languages
pag|||pangasinan
pal|||pahlavi
pam|||pampanga|kapampangan
pan||pa|panjabi|punjabi
pap|||papiamento
pau|||palauan
peo|||persian, old
phi|||philippine languages
phn|||phoenician
pli||pi|pali
pol||pl|polish
pon|||pohnpeian
por||pt|portuguese
pra|||prakrit languages
pro|||provençal, old|occitan, old
pus||ps|pushto|pashto
que||qu|quechua
raj|||rajasthani
rap|||rapanui
rar|||rarotongan|cook islands maori
roa|||romance languages
roh||rm|romansh
rom|||romany
rum|ron|ro|romanian|moldavian|moldovan
run||rn|rundi
rup|||aromanian|arumanian|macedo-romanian
rus||ru|russian
sad|||sandawe
sag||sg|sango
sah|||yakut
sai|||south american indian languages
sal|||salishan languages
sam|||samaritan aramaic
san||sa|sanskrit
sas|||sasak
sat|||santali
scn|||sicilian
sco|||scots
sel|||selkup
sem|||semitic languages
sga|||irish, old
sgn|||sign languages
shn|||shan
sid|||sidamo
sin||si|sinhala|sinhalese
sio|||siouan languages
sit|||sino-tibetan languages
sla|||slavic languages
slo|slk|sk|slovak
slv||sl|slovenian
sma|||southern sami
sme||se|northern sami
smi|||sami languages
smj|||lule sami
smn|||inari sami
smo||sm|samoan
sms|||skolt sami
sna||sn|shona
snd||sd|sindhi
snk|||soninke
sog|||sogdian
som||so|somali
son|||songhai languages
sot||st|sotho, southern
spa||es|spanish|castilian
alb|sqi|sq|albanian
srd||sc|sardinian
srn|||sranan tongo
srp||sr|serbian
srr|||serer
ssa|||nilo-saharan languages
ssw||ss|swati
suk|||sukuma
sun||su|sundanese
sus|||susu
sux|||sumerian
swa||sw|swahili
swe||sv|swedish
syc|||classical syriac
syr|||syriac
tah||ty|tahitian
tai|||tai languages
tam||ta|tamil
tat||tt|tatar
tel||te|telugu
tem|||timne
ter|||tereno
tet|||tetum
tgk||tg|tajik
tgl||tl|tagalog
tha||th|thai
tig|||tigre
tir||ti|tigrinya
tiv|||tiv
tkl|||tokelau
tlh|||klingon|tlhingan-hol
tli|||tlingit
tmh|||tamashek
tog|||tonga
ton||to|tonga
tpi|||tok pisin
tsi|||tsimshian
tsn||tn|tswana
tso||ts|tsonga
tuk||tk|turkmen
tum|||tumbuka
tup|||tupi languages
tur||tr|turkish
tut|||altaic languages
tvl|||tuvalu
twi||tw|twi
tyv|||tuvinian
udm|||udmurt
uga|||ugaritic
uig||ug|uighur|uyghur
ukr||uk|ukrainian
umb|||umbundu
und|||undetermined
urd||ur|urdu
uzb||uz|uzbek
vai|||vai
ven||ve|venda
vie||vi|vietnamese
vol||vo|volapük
vot|||votic
wak|||wakashan languages
wal|||wolaitta|wolaytta
war|||waray
was|||washo
wen|||sorbian languages
wln||wa|walloon
wol||wo|wolof
xal|||kalmyk|oirat
xho||xh|xhosa
yao|||yao
yap|||yapese
yid||yi|yiddish
yor||yo|yoruba
ypk|||yupik languages
zap|||zapotec
zbl|||blissymbols|blissymbolics|bliss
zen|||zenaga
zgh|||standard moroccan tamazight
zha||za|zhuang|chuang
chi|zho|zh|chinese
znd|||zande languages
zul||zu|zulu
zun|||zuni
zxx|||no linguistic content|not applicable
zza|||zaza|dimili|dimli|kirdki|kirmanjki|zazaki`;
const CODES = {};
TABLE.split('\n').forEach((line) => {
  const [code, ...others] = line.split('|');
  [code, ...others].filter(Boolean).forEach((x) => { CODES[x] = CODES[x] || code; });
});
['', 'un', 'unk', 'unknown', 'undetermined', 'unmarked', 'mis', 'zxx', 'mul'].forEach((x) => { CODES[x] = 'und'; });
CODES.greek = CODES.el;
CODES.brazilian = CODES.pt;

// Any spelling of a language as one code: en, eng, English, en-US are all "eng". Unknown words stay as they are.
const languageCode = (word) => {
  const w = String(word === undefined || word === null ? '' : word).trim().toLowerCase();
  return CODES[w] || CODES[w.split(/[-_]/)[0]] || w;
};
const isLanguage = (word) => Object.values(CODES).includes(languageCode(word));

module.exports = { languageCode, isLanguage };
},
"./settings": function (module, exports, require) {
// Every setting once: its form, its default, what it may be, and its help text. The forms are built from this.
const path = require('path');
const { languageCode, isLanguage } = require('./languages');

const FORMATS = ['h264', 'hevc', 'av1'];
const MAKERS = ['nvidia', 'intel', 'amd', 'vaapi', 'apple', 'rockchip', 'processor'];
const SIZES = ['480p', '576p', '720p', '1080p', '1440p', '4k', '4k_hdr', '8k'];
const TRIES = ['processor', 'new time stamps', 'no subtitles', 'sound as it is'];

// Quality, speed and extra options for each maker and format: no encoder knows the words of another one.
// A card is fast in any case, so each maker's slowest and best speed is the default.
// NVIDIA: flat areas such as a dark sky get more bits. Its guide says not to add temporal-aq to that, and that the
// look-ahead reaches 31 pictures less the B-frames. AMD: its encoder has no default for the usage. Intel: ffmpeg uses
// a look-ahead only for a data rate, not for a quality, so there is none.
const NVIDIA = '-spatial-aq 1 -rc-lookahead 27';
const TUNING = {
  nvidia: { h264: ['25', 'p7', `-bf 4 ${NVIDIA}`], hevc: ['27', 'p7', NVIDIA], av1: ['32', 'p7', NVIDIA] },
  intel: { h264: ['23', 'veryslow', ''], hevc: ['25', 'veryslow', ''], av1: ['30', 'veryslow', ''] },
  amd: { h264: ['23', 'quality', '-usage transcoding'], hevc: ['25', 'quality', '-usage transcoding'], av1: ['30', 'quality', '-usage transcoding'] },
  vaapi: { h264: ['23', '29', ''], hevc: ['25', '29', ''], av1: ['30', '29', ''] },
  apple: { h264: ['60', '', ''], hevc: ['60', '', ''] },
  rockchip: { h264: ['23', '', ''], hevc: ['25', '', ''] },
  processor: { h264: ['20', 'medium', '-x264-params rc-lookahead=32'], hevc: ['20', 'medium', '-x265-params log-level=error'], av1: ['20', '6', '-svtav1-params mbr-overshoot-pct=0'] }, // without it the highest rate is passed by a quarter
};
const MEASURED = ['nvidia h264', 'nvidia hevc', 'processor h264', 'processor hevc', 'processor av1'];

const list = [];
const add = (form) => (name, type, value, label, tip, more = {}) => list.push({ form, name, type, value, label, tip, ...more });
const PICTURE_RATE = { min: 200, max: 400000 }; // kbit/s; so 8 instead of 8M is noticed
const SOUND_RATE = { min: 16, max: 1000 };
const only = (name, value) => ({ when: [[name, value]] });

const picture = add('setPicture');
picture('picture', 'choice', 'when needed', 'Convert the picture', 'When needed: a picture that is fine already is only copied', { choices: ['when needed', 'always', 'never'] });
picture('codec', 'choice', 'h264', 'Picture format', 'H.264 plays everywhere. HEVC and AV1 are smaller, but older devices cannot play them', { choices: FORMATS });
picture('max_size', 'choice', '1080p', 'Largest picture', 'Larger pictures are made smaller. off: every size stays', { choices: ['off', '480p', '576p', '720p', '1080p', '1440p', '4k'] });
picture('hdr', 'choice', 'normal colours', 'HDR films', 'Keep HDR needs the format HEVC or AV1', { choices: ['normal colours', 'keep HDR', 'leave the picture alone'] });
picture('deinterlace', 'choice', 'smooth', 'Interlaced films', 'Smooth: 50 pictures a second out of 25. off: they stay as they are', { choices: ['smooth', 'same frame rate', 'off'] });
picture('max_key_gap', 'number', '12', 'Longest gap between key frames, in seconds', 'You can jump only to a key frame. A picture with a longer gap is encoded again. off: never because of that', { min: 1, off: true });
picture('key_frame_every', 'number', '2', 'Key frame every … seconds', 'For encoded pictures', { min: 0.2, max: 60 });
picture('above_4k', 'choice', 'like the rest', 'Pictures larger than 4K', 'Like the rest: made smaller to the largest picture above', { choices: ['like the rest', 'keep the size'] });
picture('skip_picture', 'films', '', 'Only copy the picture of these', 'Formats or file endings, for example: hevc, avi. Tracks and sound are still worked on');
picture('skip_film', 'films', '', 'Leave these films alone', 'Formats or file endings. Nothing at all is changed');
picture('extra_filter', 'text', '', 'Your own ffmpeg picture filter', 'Comes last in the one filter chain. Only used when the picture is encoded');

const quality = add('setQuality');
quality('aim', 'choice', 'quality', 'Aim', 'Quality: every film looks equally good, thin films stay small. Fixed data rate: the rates below', { choices: ['quality', 'fixed data rate'] });
[['480p', '8000k'], ['576p', '8000k'], ['720p', '8000k'], ['1080p', '8000k'], ['1440p', '9000k'], ['4k', '24000k'], ['4k_hdr', '30000k'], ['8k', '60000k']]
  .forEach(([s, v]) => quality(`max_rate_${s}`, 'rate', v, `Highest data rate, ${s.replace('_hdr', ' HDR')}`, 'Limit for quality. A picture above it is encoded again. off: no limit', { off: true, ...PICTURE_RATE }));
quality('own_rate_factor', 'number', '1.25', 'Film has the wanted format already: at most … times its own rate', 'Encoding again cannot make it better, only larger. off: no such limit', { min: 1, off: true });
// 5000k for 1080p; the others by their number of pixels to the power of 0.75, because a large picture needs fewer bits for each one. HDR a quarter more.
[['480p', '1500k'], ['576p', '2000k'], ['720p', '2700k'], ['1080p', '5000k'], ['1440p', '7700k'], ['4k', '14000k'], ['4k_hdr', '17500k'], ['8k', '40000k']]
  .forEach(([s, v]) => quality(`rate_${s}`, 'rate', v, `Fixed data rate, ${s.replace('_hdr', ' HDR')}`, 'On average over the film', { ...PICTURE_RATE, ...only('aim', 'fixed data rate') }));
quality('peak_factor', 'number', '2', 'Highest rate, times the fixed rate', '', { min: 1, ...only('aim', 'fixed data rate') });
quality('buffer_factor', 'number', '4', 'Buffer, times the fixed rate', '', { min: 1, ...only('aim', 'fixed data rate') });
quality('rate_limit', 'number', '115', 'Film counts as above the fixed rate from … percent', '', { min: 100, ...only('aim', 'fixed data rate') });
quality('below_rate', 'choice', 'use quality', 'Film is below the fixed rate already', 'Use quality: it does not get larger for nothing', { choices: ['use quality', 'leave the picture alone'], ...only('aim', 'fixed data rate') });

const encoder = add('setEncoder');
encoder('encoder', 'choice', 'auto', 'Encoder', 'Auto tries each card with one second of picture and takes the first that works, else the processor. A card is only used by a GPU worker', { choices: ['auto', ...MAKERS] });
encoder('encoder_fallback', 'choice', 'processor', 'If the chosen encoder does not work, use', 'Error: the job ends and the film stays as it is', { choices: ['processor', 'error'] });
encoder('hardware_decoding', 'switch', 'false', 'Read the film with the card too', 'Off is safer: the filters work in normal memory');
encoder('extra_input', 'text', '', 'Your own ffmpeg options for reading', 'They stand before the film, for example -probesize 100M');
encoder('extra_output', 'text', '-max_muxing_queue_size 9999', 'Your own ffmpeg options for writing', 'They stand at the end of the command');
encoder('show_maker', 'choice', 'nvidia', 'Show the values of', 'Only changes what you see here', { choices: MAKERS, look: true });
encoder('show_format', 'choice', 'h264', 'for the format', 'Only changes what you see here', { choices: FORMATS, look: true });
Object.entries(TUNING).forEach(([m, formats]) => Object.entries(formats).forEach(([f, [q, speed, extra]]) => {
  const when = { when: [['show_maker', m], ['show_format', f]] };
  const better = m === 'apple' ? 'Higher is better, 1 to 100' : 'Lower is better';
  const state = MEASURED.includes(`${m} ${f}`) ? 'Measured on test films' : 'A start value, not measured';
  const real = ['nvidia', 'processor'].includes(m) ? '' : '. This maker was not tested on real hardware';
  encoder(`quality_${m}_${f}`, 'number', q, `Quality, ${m} ${f}`, `${better}. ${state}${real}`, { min: 0, max: m === 'apple' ? 100 : 63, ...when });
  encoder(`speed_${m}_${f}`, 'text', speed, `Speed, ${m} ${f}`, `The encoder's own word. Slower looks better${speed ? '' : '. Empty: its default'}`, when);
  encoder(`extra_${m}_${f}`, 'text', extra, `Extra ffmpeg options, ${m} ${f}`, 'Only for this encoder', when);
}));

const sound = add('setSound');
sound('sound_tracks', 'choice', 'best of each language', 'Tracks to keep', 'All: every language and every number of channels', { choices: ['best of each language', 'only the best one', 'all with the most channels', 'all'] });
sound('sound_languages', 'languages', 'eng', 'Languages, the first one plays by default', 'Every spelling is fine: en, eng or English. A film with none of them keeps what it has');
sound('sound_unmarked', 'choice', 'keep', 'Tracks without a language', 'They may be the right ones', { choices: ['keep', 'remove'] });
sound('sound_commentary', 'choice', 'remove', 'Commentary and descriptions', 'If a film has nothing else, they stay', { choices: ['remove', 'keep'] });
sound('sound_codec', 'choice', 'aac', 'Sound format', 'Keep: the sound is only copied, so its loudness stays too', { choices: ['aac', 'opus', 'ac3', 'eac3', 'keep'] });
sound('sound_channels', 'choice', '5.1', 'Most channels', 'AC3 and E-AC3 hold at most 5.1', { choices: ['mono', 'stereo', '5.1', '7.1'] });
sound('sound_rate', 'rate', '120k', 'Data rate for each channel', 'A fifth less for 5.1 and 7.1', SOUND_RATE);
sound('sound_rate_mono', 'rate', '240k', 'Data rate for mono', '', SOUND_RATE);
sound('convert_sound', 'choice', 'when needed', 'Convert the sound', 'When needed: what has the right format and loudness is copied', { choices: ['when needed', 'only lossless', 'above the limit'] });
sound('sound_limit', 'rate', '120k', 'The limit, for each channel', '', { ...SOUND_RATE, ...only('convert_sound', 'above the limit') });
sound('loudness', 'number', '-16', 'Loudness in LUFS', 'So all films are equally loud. off: it stays', { min: -40, max: -5, off: true });
sound('loudness_mode', 'choice', 'whole film', 'Even out the loudness', 'Whole film: quiet scenes stay quieter than loud ones. Each scene: they come close together', { choices: ['whole film', 'each scene'] });
sound('loudness_peak', 'number', '-1.5', 'Highest peak in dB', '', { min: -9, max: 0 });
sound('loudness_range', 'number', '11', 'Loudness range', '', { min: 1, max: 50, ...only('loudness_mode', 'each scene') });
sound('max_boost', 'number', '20', 'Raise quiet sound by at most … dB', 'More would only lift the noise', { min: 0, max: 60 });
sound('channel_order', 'words', 'most first', 'Which number of channels is best', 'most first, fewest first, or a list such as: 5.1, 7.1, stereo, mono');
sound('codec_order', 'words', 'flac, truehd, pcm_s24le, pcm_s16le, dts, eac3, opus, ac3', 'Which sound format is best', 'Decides between tracks with the same number of channels. First what loses nothing, then DTS, which may lose something, then the others by the data rate they can hold');

const subtitles = add('setSubtitles');
subtitles('container', 'choice', 'mp4', 'File type', 'MP4 plays everywhere. MKV can hold styled and picture subtitles', { choices: ['mp4', 'mkv', 'as the source'] });
subtitles('subtitles', 'choice', 'in the film', 'Subtitles', 'Files beside the film: Film.eng.srt and so on. Files that are there already always stay', { choices: ['in the film', 'files beside the film', 'remove'] });
subtitles('subtitle_languages', 'languages', 'eng, unmarked', 'Subtitle languages', 'unmarked: without a language. all: every language', { all: true });
subtitles('subtitle_sdh', 'choice', 'keep', 'Subtitles for the hard of hearing', '', { choices: ['keep', 'remove'] });
subtitles('subtitle_commentary', 'choice', 'remove', 'Subtitles for commentary', '', { choices: ['remove', 'keep'] });
subtitles('picture_subtitles', 'choice', 'report', 'Subtitles that are pictures', 'MP4 cannot hold them. MKV keeps them in any case', { choices: ['report', 'file beside the film'] });
subtitles('subtitle_folder', 'folder', '', 'Folder for subtitle files', 'Must exist. Empty: beside the film');
subtitles('other_subtitles', 'choice', 'keep', 'Subtitle files beside the film in other languages', 'Delete: at the very end, when the new film is in its place. Files without a language stay', { late: true, choices: ['delete', 'keep'] });
subtitles('remove_duplicates', 'switch', 'true', 'Remove tracks that are there twice', 'Picture and sound tracks with the same format, size, language and title');
subtitles('remove_covers', 'switch', 'true', 'Remove covers', '');
subtitles('clean_titles', 'switch', 'true', 'Clean the titles', 'Empties the title of the film and of the picture, and takes the name of a release out of the others');
subtitles('keep_fonts', 'switch', 'true', 'MKV: keep fonts', 'Styled subtitles need them');
subtitles('keep_data', 'switch', 'true', 'MKV: keep other attachments', '');
subtitles('mkv_statistics', 'switch', 'true', 'MKV: write track statistics', 'Only into the finished film, never into the original');

const saving = add('setSaving');
saving('always_mp4', 'switch', 'true', 'Always MP4 with H.264, 8 bit, normal colours and AAC', 'So every film plays everywhere. Stands above every other setting: one that asks for something else does not count, and "far too large" is no reason to keep another format', { late: true });
saving('needs_sound', 'switch', 'true', 'A film needs sound', 'A film without sound, or with sound that runs on without a picture, counts as broken. It is not converted, and the job fails and says so', { late: true });
saving('max_missing', 'number', '10', 'Missing scenes: broken from … seconds on', 'Counts only where picture and sound are both missing, all such places together. Such a film is not converted, and the job fails and says so', { min: 1, off: true, late: true });
saving('app', 'choice', 'none', 'Sonarr or Radarr', 'It looks at the film again afterwards. Needs the global variables sonarr_url and sonarr_api_key, or radarr_url and radarr_api_key. The address can be two, with a space between, if a node on another computer needs its own', { choices: ['none', 'sonarr', 'radarr'] });
saving('keep_original', 'switch', 'false', 'Only a test: keep the original', 'The original stays, and nothing is written beside it');
saving('result_folder', 'folder', '', 'Only a test: put the result here', 'Must exist, outside the library. Each film gets a folder of its own in it. Empty: the result is thrown away');
saving('review_folder', 'folder', '', 'Folder for films you should look at', 'Must exist, outside the library. Each film gets a folder of its own in it. Empty: such a film counts as failed and the original stays');
saving('review_tries', 'tries', 'new time stamps', 'Results of these new tries wait for you', `Any of: ${TRIES.join(', ')}. Or: all, none`);
saving('tries', 'number', '4', 'New tries when the encode fails', 'Each one does something else', { min: 0, max: 4, whole: true });
saving('too_large', 'choice', 'keep the old picture', 'The new film gets far too large', 'Another format, colour depth or HDR is encoded once more first, with a data rate that fits. Keep the old picture: tracks and sound are still saved', { choices: ['keep the old picture', 'leave the original alone'] });
saving('live_size_limit', 'number', '500', 'Far too large means … percent of the original', 'Watched while encoding. off: not watched', { min: 1, off: true });
saving('live_size_wait', 'number', '40', 'Watch the size after … seconds', '', { min: 0 });
saving('check', 'choice', 'full', 'Check the result', 'Full: every picture and all the sound is decoded and compared. Quick: a few places', { choices: ['full', 'quick'] });
saving('min_length', 'number', '99.5', 'Shortest result, percent of the original', 'Two seconds are always allowed. A result that lost some of its length is refused', { min: 0, max: 100, off: true });
saving('max_length', 'number', '100.5', 'Longest result, percent of the original', 'Two seconds are always allowed', { min: 100, off: true });
saving('min_file_size', 'number', '3', 'Smallest file, percent of the original', '', { min: 0, off: true });
saving('max_file_size', 'number', 'off', 'Largest file, percent of the original', '', { min: 1, off: true });
saving('keep_date', 'switch', 'true', 'Keep the date of the file', 'So sorting by date still works');
saving('redo', 'switch', 'false', 'Work on finished films again', 'Otherwise a film this flow has made is left alone');

const FORMS = {
  setPicture: 'Settings - Picture', setQuality: 'Settings - Quality', setEncoder: 'Settings - Encoder',
  setSound: 'Settings - Sound', setSubtitles: 'Settings - Subtitles and file', setSaving: 'Settings - Checks and saving',
};

const words = (text) => String(text).split(',').map((w) => w.trim().toLowerCase()).filter((w) => w && w !== 'none');
const NAMES = { h265: 'hevc', x265: 'hevc', 'h.265': 'hevc', x264: 'h264', 'h.264': 'h264', avc: 'h264', mpeg1: 'mpeg1video', mpeg2: 'mpeg2video', xvid: 'mpeg4', 'vc-1': 'vc1' };
const FILMS = 'h264 hevc av1 vvc vp3 vp6 vp6f vp7 vp8 vp9 mpeg1video mpeg2video mpeg4 msmpeg4v1 msmpeg4v2 msmpeg4v3 wmv1 wmv2 wmv3 vc1 theora prores dnxhd ffv1 mjpeg h261 h263 h263p flv1 svq1 svq3 rv10 rv20 rv30 rv40 cinepak huffyuv ffvhuff utvideo rawvideo dvvideo indeo3 indeo4 indeo5 cavs '
  + 'mp4 mkv avi mov m4v wmv asf flv f4v webm ts m2ts mts mpg mpeg vob ogv ogm 3gp 3g2 divx rm rmvb mxf iso wtv qt nut evo trp tp dv m2v';
const rateOf = (text) => { // in kbit/s
  const [, n, unit] = /^([\d.]+)\s*(k|m|)(?:bit\/s|bps)?$/i.exec(String(text).trim()) || [];
  return Number(n) * (String(unit).toLowerCase() === 'm' ? 1000 : 1);
};

// The value as the other steps use it. A wrong one is an error that names the setting and what it may be.
const read = (s, raw) => {
  const text = String(raw === undefined || raw === null ? s.value : raw).trim();
  const wrong = (may) => { throw new Error(`Setting "${s.name}" is "${text}". It may be: ${may}`); };
  const low = text.toLowerCase();
  if (s.off && ['off', 'none', 'false'].includes(low)) return null;
  switch (s.type) {
    case 'choice': return s.choices.find((c) => c.toLowerCase() === low) || wrong(s.choices.join(', '));
    case 'switch':
      if (['true', 'on', 'yes', '1'].includes(low)) return true;
      return ['false', 'off', 'no', '0'].includes(low) ? false : wrong('on, off');
    case 'number': {
      const n = /^[-+]?(\d+\.?\d*|\.\d+)\s*%?$/.test(text) ? Number(text.replace('%', '')) : NaN;
      const { min = -Infinity, max = Infinity } = s;
      const range = `a number${min > -Infinity ? ` from ${min}` : ''}${max < Infinity ? ` to ${max}` : ''}${s.whole ? ', no fractions' : ''}${s.off ? ', or off' : ''}`;
      return n >= min && n <= max && !(s.whole && n % 1) ? n : wrong(range);
    }
    case 'rate': return rateOf(text) >= s.min && rateOf(text) <= s.max ? rateOf(text) : wrong(`a data rate from ${s.min}k to ${s.max}k, such as ${s.value}${s.off ? ', or off' : ''}`);
    case 'films': {
      const all = words(text).flatMap((w) => w.split(/\s+/)).map((w) => w.replace(/^\*?\./, '')).map((w) => NAMES[w] || w);
      const bad = all.filter((w) => !FILMS.split(' ').includes(w));
      return bad.length ? wrong(`picture formats or file endings with commas between them, such as hevc, avi. Not known: ${bad.join(', ')}`) : all;
    }
    case 'folder': return ['', 'off', 'none', 'no', 'false'].includes(low) ? '' : path.isAbsolute(text) ? path.resolve(text) : wrong('a whole path that begins with /, or empty');
    case 'words': return words(text);
    case 'languages': {
      const all = words(text);
      if (s.all && all.includes('all')) return ['all'];
      const bad = all.filter((l) => !isLanguage(l));
      if (bad.length || !all.length) wrong(`languages such as ${s.value}${bad.length ? `. Not a language: ${bad.join(', ')}` : ''}`);
      return [...new Set(all.map(languageCode))];
    }
    case 'tries': {
      const all = words(text);
      if (all.includes('all')) return [...TRIES];
      if (all.some((t) => !TRIES.includes(t))) wrong(`${TRIES.join(', ')}, all, none`);
      return all;
    }
    default: return text.toLowerCase() === 'none' ? '' : text;
  }
};

// What "always_mp4" makes of the settings that could ask for something else.
const RULE = {
  picture: 'when needed', codec: 'h264', hdr: 'normal colours', skip_picture: [], skip_film: [], below_rate: 'use quality', container: 'mp4',
  sound_codec: 'aac', convert_sound: 'when needed', too_large: 'keep the old picture',
};

// All settings, checked. What flow 1 did not hand over has its default, so a newer flow 2 fits an older flow 1.
const readAll = (user, shared = {}) => {
  const out = {};
  const wrong = [];
  list.filter((s) => !s.look).forEach((s) => {
    try { out[s.name] = read(s, (user || {})[s.name]); } catch (e) { wrong.push(e.message); }
  });
  const need = (good, text) => { if (!good) wrong.push(text); };
  // The rule above every other setting. overruled: what was asked for and does not count.
  out.overruled = [];
  if (out.always_mp4) {
    Object.entries(RULE).forEach(([name, value]) => {
      if (String(out[name]) === String(value) || (name === 'picture' && out.picture === 'always')) return;
      out.overruled.push(name);
      out[name] = value;
    });
  }
  need(out.hdr !== 'keep HDR' || out.codec !== 'h264', 'Setting "hdr" is "keep HDR". That needs "codec" hevc or av1');
  need(!['apple', 'rockchip'].includes(out.encoder) || out.codec !== 'av1', `Setting "encoder" is "${out.encoder}". It has no AV1`);
  if (out.app && out.app !== 'none') {
    need(shared[`${out.app}_url`] && shared[`${out.app}_api_key`], `The global variables "${out.app}_url" and "${out.app}_api_key" must be set, because "app" is "${out.app}"`);
  }
  if (Array.isArray(out.channel_order)) {
    const known = { mono: 1, stereo: 2, '1': 1, '2': 2, '5.1': 6, '6': 6, '7.1': 8, '8': 8 };
    const first = out.channel_order.join();
    if (['most first', 'fewest first'].includes(first)) out.channel_order = first;
    else {
      need(out.channel_order.length && out.channel_order.every((c) => known[c]), 'Setting "channel_order" may be: most first, fewest first, or a list of 7.1, 5.1, stereo, mono');
      out.channel_order = out.channel_order.map((c) => known[c]);
    }
  }
  if (wrong.length) throw new Error(wrong.join('. '));
  return out;
};

// Names that settings had before. A value under such a name must not be lost without a word.
const RENAMED = { test_mode: 'keep_original', test_folder: 'result_folder' };

// What a settings block hands on: a library variable wins, then a global variable, then the form.
const collect = (form, args) => {
  const { library = {}, global: shared = {} } = args.userVariables || {};
  const filled = (v) => v !== undefined && v !== null && String(v).trim() !== '';
  const user = args.variables.user || {};
  args.variables.user = user;
  Object.entries(RENAMED).filter(([, now]) => list.some((s) => s.name === now && s.form === form)).forEach(([old, now]) => {
    if (old in (args.inputs || {})) throw new Error('The flows in Tdarr are older than its blocks. Import both flows again. The film stays as it is');
    [[library, 'library'], [shared, 'global']].filter(([from]) => old in from).forEach(([, kind]) => {
      throw new Error(`The ${kind} variable "${old}" has the name "${now}" now. Rename it, or delete it. The film stays as it is`);
    });
  });
  list.filter((s) => s.form === form && !s.look).forEach((s) => {
    const { [s.name]: chosen = s.value } = args.inputs || {}; // a form that does not know this setting yet
    const from = [[library[s.name], 'library variable'], [shared[s.name], 'global variable'], [chosen, 'form']].find(([v]) => filled(v));
    user[s.name] = String(from ? from[0] : ['text', 'words', 'films', 'folder'].includes(s.type) ? '' : s.value);
    if (user[s.name] !== s.value || (from && from[1] !== 'form')) args.jobLog(`${s.name} = ${user[s.name] || '(empty)'}${from && from[1] !== 'form' ? `, from the ${from[1]}` : ''}`);
  });
};

module.exports = { RULE, SETTINGS: list, FORMS, FORMATS, MAKERS, SIZES, TRIES, TUNING, collect, read, readAll };
}
};
const ready = {};
const load = (name) => {
  if (!parts[name]) return require(name);
  if (!ready[name]) { ready[name] = { exports: {} }; parts[name](ready[name], ready[name].exports, load); }
  return ready[name].exports;
};
const details = () => ({
 "name": "Settings - Encoder",
 "description": "A library variable with the same name wins over the value here",
 "style": {
  "borderColor": "green"
 },
 "tags": "jelly",
 "isStartPlugin": false,
 "pType": "",
 "requiresVersion": "2.11.01",
 "sidebarPosition": -1,
 "icon": "faGear",
 "inputs": [
  {
   "label": "Encoder",
   "name": "encoder",
   "type": "string",
   "defaultValue": "auto",
   "inputUI": {
    "type": "dropdown",
    "options": [
     "auto",
     "nvidia",
     "intel",
     "amd",
     "vaapi",
     "apple",
     "rockchip",
     "processor"
    ]
   },
   "tooltip": "Auto tries each card with one second of picture and takes the first that works, else the processor. A card is only used by a GPU worker. Library variable: encoder"
  },
  {
   "label": "If the chosen encoder does not work, use",
   "name": "encoder_fallback",
   "type": "string",
   "defaultValue": "processor",
   "inputUI": {
    "type": "dropdown",
    "options": [
     "processor",
     "error"
    ]
   },
   "tooltip": "Error: the job ends and the film stays as it is. Library variable: encoder_fallback"
  },
  {
   "label": "Read the film with the card too",
   "name": "hardware_decoding",
   "type": "boolean",
   "defaultValue": "false",
   "inputUI": {
    "type": "switch"
   },
   "tooltip": "Off is safer: the filters work in normal memory. Library variable: hardware_decoding"
  },
  {
   "label": "Your own ffmpeg options for reading",
   "name": "extra_input",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text"
   },
   "tooltip": "They stand before the film, for example -probesize 100M. Library variable: extra_input"
  },
  {
   "label": "Your own ffmpeg options for writing",
   "name": "extra_output",
   "type": "string",
   "defaultValue": "-max_muxing_queue_size 9999",
   "inputUI": {
    "type": "text"
   },
   "tooltip": "They stand at the end of the command. Library variable: extra_output"
  },
  {
   "label": "Show the values of",
   "name": "show_maker",
   "type": "string",
   "defaultValue": "nvidia",
   "inputUI": {
    "type": "dropdown",
    "options": [
     "nvidia",
     "intel",
     "amd",
     "vaapi",
     "apple",
     "rockchip",
     "processor"
    ]
   },
   "tooltip": "Only changes what you see here"
  },
  {
   "label": "for the format",
   "name": "show_format",
   "type": "string",
   "defaultValue": "h264",
   "inputUI": {
    "type": "dropdown",
    "options": [
     "h264",
     "hevc",
     "av1"
    ]
   },
   "tooltip": "Only changes what you see here"
  },
  {
   "label": "Quality, nvidia h264",
   "name": "quality_nvidia_h264",
   "type": "string",
   "defaultValue": "25",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. Measured on test films. Library variable: quality_nvidia_h264"
  },
  {
   "label": "Speed, nvidia h264",
   "name": "speed_nvidia_h264",
   "type": "string",
   "defaultValue": "p7",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_nvidia_h264"
  },
  {
   "label": "Extra ffmpeg options, nvidia h264",
   "name": "extra_nvidia_h264",
   "type": "string",
   "defaultValue": "-bf 4 -spatial-aq 1 -rc-lookahead 27",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_nvidia_h264"
  },
  {
   "label": "Quality, nvidia hevc",
   "name": "quality_nvidia_hevc",
   "type": "string",
   "defaultValue": "27",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. Measured on test films. Library variable: quality_nvidia_hevc"
  },
  {
   "label": "Speed, nvidia hevc",
   "name": "speed_nvidia_hevc",
   "type": "string",
   "defaultValue": "p7",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_nvidia_hevc"
  },
  {
   "label": "Extra ffmpeg options, nvidia hevc",
   "name": "extra_nvidia_hevc",
   "type": "string",
   "defaultValue": "-spatial-aq 1 -rc-lookahead 27",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_nvidia_hevc"
  },
  {
   "label": "Quality, nvidia av1",
   "name": "quality_nvidia_av1",
   "type": "string",
   "defaultValue": "32",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. Library variable: quality_nvidia_av1"
  },
  {
   "label": "Speed, nvidia av1",
   "name": "speed_nvidia_av1",
   "type": "string",
   "defaultValue": "p7",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_nvidia_av1"
  },
  {
   "label": "Extra ffmpeg options, nvidia av1",
   "name": "extra_nvidia_av1",
   "type": "string",
   "defaultValue": "-spatial-aq 1 -rc-lookahead 27",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "nvidia",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_nvidia_av1"
  },
  {
   "label": "Quality, intel h264",
   "name": "quality_intel_h264",
   "type": "string",
   "defaultValue": "23",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_intel_h264"
  },
  {
   "label": "Speed, intel h264",
   "name": "speed_intel_h264",
   "type": "string",
   "defaultValue": "veryslow",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_intel_h264"
  },
  {
   "label": "Extra ffmpeg options, intel h264",
   "name": "extra_intel_h264",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_intel_h264"
  },
  {
   "label": "Quality, intel hevc",
   "name": "quality_intel_hevc",
   "type": "string",
   "defaultValue": "25",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_intel_hevc"
  },
  {
   "label": "Speed, intel hevc",
   "name": "speed_intel_hevc",
   "type": "string",
   "defaultValue": "veryslow",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_intel_hevc"
  },
  {
   "label": "Extra ffmpeg options, intel hevc",
   "name": "extra_intel_hevc",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_intel_hevc"
  },
  {
   "label": "Quality, intel av1",
   "name": "quality_intel_av1",
   "type": "string",
   "defaultValue": "30",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_intel_av1"
  },
  {
   "label": "Speed, intel av1",
   "name": "speed_intel_av1",
   "type": "string",
   "defaultValue": "veryslow",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_intel_av1"
  },
  {
   "label": "Extra ffmpeg options, intel av1",
   "name": "extra_intel_av1",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "intel",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_intel_av1"
  },
  {
   "label": "Quality, amd h264",
   "name": "quality_amd_h264",
   "type": "string",
   "defaultValue": "23",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_amd_h264"
  },
  {
   "label": "Speed, amd h264",
   "name": "speed_amd_h264",
   "type": "string",
   "defaultValue": "quality",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_amd_h264"
  },
  {
   "label": "Extra ffmpeg options, amd h264",
   "name": "extra_amd_h264",
   "type": "string",
   "defaultValue": "-usage transcoding",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_amd_h264"
  },
  {
   "label": "Quality, amd hevc",
   "name": "quality_amd_hevc",
   "type": "string",
   "defaultValue": "25",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_amd_hevc"
  },
  {
   "label": "Speed, amd hevc",
   "name": "speed_amd_hevc",
   "type": "string",
   "defaultValue": "quality",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_amd_hevc"
  },
  {
   "label": "Extra ffmpeg options, amd hevc",
   "name": "extra_amd_hevc",
   "type": "string",
   "defaultValue": "-usage transcoding",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_amd_hevc"
  },
  {
   "label": "Quality, amd av1",
   "name": "quality_amd_av1",
   "type": "string",
   "defaultValue": "30",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_amd_av1"
  },
  {
   "label": "Speed, amd av1",
   "name": "speed_amd_av1",
   "type": "string",
   "defaultValue": "quality",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_amd_av1"
  },
  {
   "label": "Extra ffmpeg options, amd av1",
   "name": "extra_amd_av1",
   "type": "string",
   "defaultValue": "-usage transcoding",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "amd",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_amd_av1"
  },
  {
   "label": "Quality, vaapi h264",
   "name": "quality_vaapi_h264",
   "type": "string",
   "defaultValue": "23",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_vaapi_h264"
  },
  {
   "label": "Speed, vaapi h264",
   "name": "speed_vaapi_h264",
   "type": "string",
   "defaultValue": "29",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_vaapi_h264"
  },
  {
   "label": "Extra ffmpeg options, vaapi h264",
   "name": "extra_vaapi_h264",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_vaapi_h264"
  },
  {
   "label": "Quality, vaapi hevc",
   "name": "quality_vaapi_hevc",
   "type": "string",
   "defaultValue": "25",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_vaapi_hevc"
  },
  {
   "label": "Speed, vaapi hevc",
   "name": "speed_vaapi_hevc",
   "type": "string",
   "defaultValue": "29",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_vaapi_hevc"
  },
  {
   "label": "Extra ffmpeg options, vaapi hevc",
   "name": "extra_vaapi_hevc",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_vaapi_hevc"
  },
  {
   "label": "Quality, vaapi av1",
   "name": "quality_vaapi_av1",
   "type": "string",
   "defaultValue": "30",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_vaapi_av1"
  },
  {
   "label": "Speed, vaapi av1",
   "name": "speed_vaapi_av1",
   "type": "string",
   "defaultValue": "29",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_vaapi_av1"
  },
  {
   "label": "Extra ffmpeg options, vaapi av1",
   "name": "extra_vaapi_av1",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "vaapi",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_vaapi_av1"
  },
  {
   "label": "Quality, apple h264",
   "name": "quality_apple_h264",
   "type": "string",
   "defaultValue": "60",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "apple",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Higher is better, 1 to 100. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_apple_h264"
  },
  {
   "label": "Speed, apple h264",
   "name": "speed_apple_h264",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "apple",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Empty: its default. Library variable: speed_apple_h264"
  },
  {
   "label": "Extra ffmpeg options, apple h264",
   "name": "extra_apple_h264",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "apple",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_apple_h264"
  },
  {
   "label": "Quality, apple hevc",
   "name": "quality_apple_hevc",
   "type": "string",
   "defaultValue": "60",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "apple",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Higher is better, 1 to 100. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_apple_hevc"
  },
  {
   "label": "Speed, apple hevc",
   "name": "speed_apple_hevc",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "apple",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Empty: its default. Library variable: speed_apple_hevc"
  },
  {
   "label": "Extra ffmpeg options, apple hevc",
   "name": "extra_apple_hevc",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "apple",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_apple_hevc"
  },
  {
   "label": "Quality, rockchip h264",
   "name": "quality_rockchip_h264",
   "type": "string",
   "defaultValue": "23",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "rockchip",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_rockchip_h264"
  },
  {
   "label": "Speed, rockchip h264",
   "name": "speed_rockchip_h264",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "rockchip",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Empty: its default. Library variable: speed_rockchip_h264"
  },
  {
   "label": "Extra ffmpeg options, rockchip h264",
   "name": "extra_rockchip_h264",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "rockchip",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_rockchip_h264"
  },
  {
   "label": "Quality, rockchip hevc",
   "name": "quality_rockchip_hevc",
   "type": "string",
   "defaultValue": "25",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "rockchip",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. A start value, not measured. This maker was not tested on real hardware. Library variable: quality_rockchip_hevc"
  },
  {
   "label": "Speed, rockchip hevc",
   "name": "speed_rockchip_hevc",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "rockchip",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Empty: its default. Library variable: speed_rockchip_hevc"
  },
  {
   "label": "Extra ffmpeg options, rockchip hevc",
   "name": "extra_rockchip_hevc",
   "type": "string",
   "defaultValue": "",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "rockchip",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_rockchip_hevc"
  },
  {
   "label": "Quality, processor h264",
   "name": "quality_processor_h264",
   "type": "string",
   "defaultValue": "20",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. Measured on test films. Library variable: quality_processor_h264"
  },
  {
   "label": "Speed, processor h264",
   "name": "speed_processor_h264",
   "type": "string",
   "defaultValue": "medium",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_processor_h264"
  },
  {
   "label": "Extra ffmpeg options, processor h264",
   "name": "extra_processor_h264",
   "type": "string",
   "defaultValue": "-x264-params rc-lookahead=32",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "h264",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_processor_h264"
  },
  {
   "label": "Quality, processor hevc",
   "name": "quality_processor_hevc",
   "type": "string",
   "defaultValue": "20",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. Measured on test films. Library variable: quality_processor_hevc"
  },
  {
   "label": "Speed, processor hevc",
   "name": "speed_processor_hevc",
   "type": "string",
   "defaultValue": "medium",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_processor_hevc"
  },
  {
   "label": "Extra ffmpeg options, processor hevc",
   "name": "extra_processor_hevc",
   "type": "string",
   "defaultValue": "-x265-params log-level=error",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "hevc",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_processor_hevc"
  },
  {
   "label": "Quality, processor av1",
   "name": "quality_processor_av1",
   "type": "string",
   "defaultValue": "20",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Lower is better. Measured on test films. Library variable: quality_processor_av1"
  },
  {
   "label": "Speed, processor av1",
   "name": "speed_processor_av1",
   "type": "string",
   "defaultValue": "6",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "The encoder's own word. Slower looks better. Library variable: speed_processor_av1"
  },
  {
   "label": "Extra ffmpeg options, processor av1",
   "name": "extra_processor_av1",
   "type": "string",
   "defaultValue": "-svtav1-params mbr-overshoot-pct=0",
   "inputUI": {
    "type": "text",
    "displayConditions": {
     "logic": "AND",
     "sets": [
      {
       "logic": "AND",
       "inputs": [
        {
         "name": "show_maker",
         "value": "processor",
         "condition": "==="
        },
        {
         "name": "show_format",
         "value": "av1",
         "condition": "==="
        }
       ]
      }
     ]
    }
   },
   "tooltip": "Only for this encoder. Library variable: extra_processor_av1"
  }
 ],
 "outputs": [
  {
   "number": 1,
   "tooltip": "Go on"
  }
 ]
});
exports.details = details;
const plugin = async (args) => {
  load('./settings').collect("setEncoder", args);
  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
};
exports.plugin = plugin;
