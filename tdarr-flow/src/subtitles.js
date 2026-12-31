// Plans the subtitles: into the film, into files beside it, or out. Nothing disappears without a line in the report.
const fs = require('fs');
const { TEXT, STYLED, titleOf, languageOf, flag } = require('./film');
const { cleanTitle, isSpecial, isSdh } = require('./tracks');
const { isMp4 } = require('./container');

const MARKS = ['default', 'forced', 'hearing_impaired', 'comment'];
const isPlainText = (s) => TEXT.includes(s.codec_name) && !STYLED.includes(s.codec_name);
const isStyled = (s) => STYLED.includes(s.codec_name);

// Styled subtitles as plain ones: without positions, drawings and the copies that only make a shadow.
const plainSubtitles = (ass) => {
  const stamp = (t) => {
    const [h, m, s] = t.trim().split(':');
    const [whole, part = '0'] = s.split('.');
    return `${h.padStart(2, '0')}:${m.padStart(2, '0')}:${whole.padStart(2, '0')},${part.padEnd(3, '0').slice(0, 3)}`;
  };
  const seen = new Set();
  return ass.split(/\r?\n/).filter((l) => l.startsWith('Dialogue:')).map((l) => l.slice(9).split(','))
    .filter((c) => c.length > 9 && !/\\p[1-9]/.test(c.slice(9).join(',')))
    .map((c) => ({
      from: stamp(c[1]),
      to: stamp(c[2]),
      text: c.slice(9).join(',').replace(/\{[^}]*\}/g, '').replace(/\\N/gi, '\n').replace(/\\h/g, ' ')
        .split('\n').map((t) => t.trim()).filter(Boolean).join('\n'),
    }))
    .filter((e) => e.text && !seen.has(JSON.stringify(e)) && seen.add(JSON.stringify(e)))
    .sort((a, b) => (a.from < b.from ? -1 : Number(a.from > b.from)))
    .map((e, i) => `${i + 1}\n${e.from} --> ${e.to}\n${e.text}\n`)
    .join('\n');
};

// Where each chosen subtitle goes: 'film', 'file' or nowhere, and with it why.
const placeOf = (s, set, container) => {
  const picture = !TEXT.includes(s.codec_name);
  if (set.subtitles === 'files beside the film') {
    return !picture || set.picture_subtitles === 'file beside the film' ? 'file' : 'none';
  }
  if (container === 'mkv') return 'film';
  if (!picture && isMp4(container)) return 'film';
  if (container === 'ts' && s.codec_name === 'dvb_subtitle') return 'film';
  if (picture) return set.picture_subtitles === 'file beside the film' ? 'file' : 'none';
  return 'file'; // text in a type that has no place for it
};

// read: { [index]: { file, count } }, what "Read the film once" saved.
const planSubtitles = (streams, indexes, read, set, container, stem, say, report) => {
  const names = {};
  return indexes.map((index) => {
    const s = streams.find((x) => x.index === index);
    const got = read[index] || {};
    const what = `subtitle ${index}, ${languageOf(s)} (${s.codec_name})`;
    if (got.failed) { report(`${what} cannot be read and is left out: ${got.failed}`); return null; }
    let place = placeOf(s, set, container);
    if (place === 'none') { report(`${what} is made of pictures and cannot be kept in ${container}`); return null; }
    const item = {
      index, codec: s.codec_name, language: languageOf(s), title: cleanTitle(s, set.clean_titles),
      marks: MARKS.filter((m) => flag(s, m)), count: got.count, place, how: 'copy', file: got.file,
    };
    if (isStyled(s) && (place === 'file' || isMp4(container))) {
      const text = plainSubtitles(fs.readFileSync(got.file, 'utf8'));
      if (!text) { report(`${what} holds no text and is left out`); return null; }
      item.file = got.file.replace(/\.ass$/, '.srt');
      fs.writeFileSync(item.file, text);
      item.count = text.split(' --> ').length - 1;
      item.how = 'plain';
    } else if (place === 'film' && isMp4(container) && s.codec_name !== 'mov_text') item.how = 'mov_text';
    else if (place === 'film' && container === 'mkv' && s.codec_name === 'mov_text') item.how = 'srt';
    if (item.count === 0) { report(`${what} is empty and is left out`); return null; }
    if (place === 'file') {
      const end = item.file.split('.').pop();
      const extra = [isSdh(s) && 'sdh', flag(s, 'forced') || /\bforced\b/i.test(titleOf(s)) ? 'forced' : '', isSpecial(s) && 'commentary'].filter(Boolean);
      const name = [stem, item.language, ...extra].join('.');
      names[name] = (names[name] || 0) + 1;
      item.name = `${name}${names[name] > 1 ? `.${names[name]}` : ''}.${end}`;
    }
    say(`Subtitle ${index}, ${item.language}, ${s.codec_name}: ${place === 'file' ? `becomes the file ${item.name}` : item.how === 'copy' ? 'copied' : 'as plain text into the film'}`);
    return item;
  }).filter(Boolean);
};

module.exports = { planSubtitles, plainSubtitles, placeOf, isPlainText, isStyled, isSpecial };
