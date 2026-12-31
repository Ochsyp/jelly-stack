// The rule above every other setting: whatever comes in, the result is one MP4 with H.264, 8 bit, normal colours and AAC.
// "Fine already", "made by this flow" and the last check all ask this one function, so nothing else can pass.
const path = require('path');
const { isPicture, ending } = require('./film');
const { isLanguage, languageCode } = require('./languages');

const hasHdr = (v) => ['smpte2084', 'arib-std-b67'].includes(v.color_transfer) || (v.side_data_list || []).some((d) => d.dv_profile !== undefined);

// What a file lacks, in words. Empty: it is right.
const misses = (film, set) => {
  const pictures = film.streams.filter(isPicture);
  const sound = film.streams.filter((s) => s.codec_type === 'audio');
  const [v] = pictures;
  const out = [];
  const need = (good, text) => { if (!good) out.push(text); };
  need(!set.needs_sound || sound.length, 'it has no sound');
  if (!set.always_mp4) return out;
  need(ending(film.path) === 'mp4' && /\bmp4\b/.test(String((film.format || {}).format_name)), 'it is no MP4');
  need(pictures.length === 1, `it has ${pictures.length} pictures`);
  if (v) {
    need(v.codec_name === 'h264', `the picture is ${v.codec_name}`);
    need(v.pix_fmt === 'yuv420p', `the picture has the pixels ${v.pix_fmt}`);
    need(!hasHdr(v) && v.color_primaries !== 'bt2020', 'the colours are HDR');
  }
  sound.filter((s) => s.codec_name !== 'aac').forEach((s) => need(false, `sound track ${s.index} is ${s.codec_name}`));
  return out;
};

const VIDEO = /\.(3g2|3gp|amv|asf|avi|divx|dv|evo|f4v|flv|h26[45]|hevc|iso|img|m1v|m2p|m2ts|m2v|m4v|mk3d|mkv|mov|mp4|mpe?g|mpv|mts|mxf|ogm|ogv|qt|rm|rmvb|strm|tp|trp|ts|vob|webm|wmv|wtv|xvid|y4m)$/i;
const SUBTITLE = /\.(srt|ass|ssa|sub|idx|vtt|smi|sup|mks)$/i;
// What may stand behind the language in the name of a subtitle file.
const EXTRA = /^(\d+|cc|commentary|default|forced|foreign|full|hans|hant|hoh|sdh|signs|songs|sub|subs|subtitles?|track)$/i;

// A subtitle file beside the film in a language nobody wants: Film.fr.srt, Film.1.spa.forced.srt. Without a mark it stays.
// ".en.hi" is English for the hard of hearing, ".hi" alone is Hindi.
// Only the last words count, because a title has words that are languages too: "Film.The.Italian.Job.srt" stays.
const isOther = (name, stem, wanted) => {
  if (wanted.includes('all')) return false;
  const found = [];
  for (const part of path.parse(name).name.slice(stem.length).split('.').reverse()) {
    const words = part.split(/[ ()[\]]+/).map((w) => w.split(/[-_]/)[0]).filter(Boolean);
    if (words.length && !isLanguage(words[0]) && !EXTRA.test(words[0])) break;
    found.push(...words.filter(isLanguage).map(languageCode).filter((l) => l !== 'und'));
  }
  return found.length > 0 && !found.some((l) => wanted.includes(l));
};

// The subtitle files of a film that go. "Film.No.2.srt" begins like "Film.mkv", but it belongs to "Film.No.2.mkv" if that is there too.
const dropped = (film, names, wanted) => {
  const { name: stem } = path.parse(film);
  const longer = names.filter((n) => VIDEO.test(n)).map((n) => path.parse(n).name.toLowerCase()).filter((n) => n.startsWith(`${stem.toLowerCase()}.`));
  return names.filter((n) => SUBTITLE.test(n) && n.startsWith(`${stem}.`)
    && !longer.some((l) => n.toLowerCase().startsWith(`${l}.`)) && isOther(n, stem, wanted));
};

module.exports = { SUBTITLE, misses, isOther, dropped };
