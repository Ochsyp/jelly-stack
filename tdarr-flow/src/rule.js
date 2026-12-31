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

// A subtitle file beside the film in a language nobody wants: Film.fr.srt, Film.1.spa.forced.srt. Without a mark it stays.
// ".en.hi" is English for the hard of hearing, ".hi" alone is Hindi.
const isOther = (name, stem, wanted) => {
  if (wanted.includes('all')) return false;
  const words = path.parse(name).name.slice(stem.length).split(/[. ()[\]]+/).map((w) => w.split(/[-_]/)[0]);
  const found = words.filter((w) => w && isLanguage(w)).map(languageCode).filter((l) => l !== 'und');
  return found.length > 0 && !found.some((l) => wanted.includes(l));
};

module.exports = { misses, isOther };
