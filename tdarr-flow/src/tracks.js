// Which tracks go into the new film, and in which order.
const { TEXT, flag, titleOf, languageOf, isCover, isPicture, rateOf } = require('./film');

const isRelease = (title) => title.split('.').length > 4; // four dots or more: not the name of a track

// Commentary, or a description of the picture for blind viewers. AD stands for that only in capitals and outside
// the name of a release: there is a film called Ad Astra.
const isSpecial = (s) => flag(s, 'comment') || flag(s, 'visual_impaired') || flag(s, 'descriptions')
  || /comment|kommentar|descri(bed|pti)|deskription|hörfilm/i.test(titleOf(s))
  || (/\bAD\b/.test(titleOf(s)) && !isRelease(titleOf(s)));
const isSdh = (s) => flag(s, 'hearing_impaired') || /\b(sdh|cc|hoh)\b|hearing|hörgeschädigt/i.test(titleOf(s));

// The title of a track. Of the name of a release only the words stay that tell tracks apart.
const cleanTitle = (stream, clean) => {
  const title = titleOf(stream);
  if (!clean || !isRelease(title)) return title;
  return [...new Set(title.match(/\b(forced|sdh|cc|signs|songs|commentary|kommentar)\b/gi) || [])].join(' ');
};

const channelsOf = (s) => (s.channels >= 8 ? 8 : s.channels >= 5 ? 6 : s.channels >= 2 ? 2 : 1);
const better = (set) => (a, b) => {
  const place = (s) => {
    if (set.channel_order === 'most first') return -s.channels;
    if (set.channel_order === 'fewest first') return s.channels;
    const i = set.channel_order.indexOf(channelsOf(s));
    return i < 0 ? 99 : i;
  };
  const format = (s) => { const i = set.codec_order.findIndex((c) => c === s.codec_name || (c === 'dca' && s.codec_name === 'dts')); return i < 0 ? 99 : i; };
  return place(a) - place(b) || format(a) - format(b) || rateOf(b) - rateOf(a) || a.index - b.index;
};

// Tracks that look the same: [[track, the earlier one], ...]. Two languages without a mark look the same too, so the
// step compares what is in them.
const lookAlike = (streams) => {
  const same = (s) => JSON.stringify([s.codec_name, s.channels, languageOf(s), s.sample_rate, rateOf(s), titleOf(s), isSpecial(s)]);
  const list = streams.filter((s) => s.codec_type === 'audio');
  return list.flatMap((s, i) => list.slice(0, i).filter((x) => same(x) === same(s)).map((x) => [s.index, x.index]));
};

const chooseSound = (streams, set, report) => {
  const all = streams.filter((s) => s.codec_type === 'audio');
  if (!all.length) { report('the film has no sound'); return []; }
  const order = (l) => { const i = set.sound_languages.indexOf(l); return i >= 0 ? i : l === 'und' ? 998 : 999; };
  const sorted = (list) => [...list].sort((a, b) => order(languageOf(a)) - order(languageOf(b)) || better(set)(a, b));
  const normal = all.filter((s) => !isSpecial(s));
  const special = normal.length && set.sound_commentary === 'keep' ? all.filter(isSpecial) : [];
  const pool = normal.length ? normal : all; // commentary alone is better than silence
  if (!normal.length) report('the film has only commentary or descriptions as sound');
  if (set.sound_tracks === 'all') return [...sorted(pool), ...sorted(special)];

  const languages = [...new Set(pool.map(languageOf))];
  const lost = [...new Set(all.map(languageOf))].filter((l) => set.sound_languages.includes(l) && !languages.includes(l));
  if (lost.length && !special.length) report(`only commentary or descriptions, left out: ${lost.join(', ')}`);
  const mine = languages.filter((l) => set.sound_languages.includes(l));
  const wanted = [...mine, ...(set.sound_unmarked === 'keep' || !mine.length ? languages.filter((l) => l === 'und') : [])];
  if (!wanted.length) report(`no sound in ${set.sound_languages.join(' or ')}. The film has: ${languages.join(', ')}`);
  else if (!mine.length) report('the sound has no language mark');
  if (!wanted.length && set.sound_tracks !== 'all with the most channels') { // one of them, the film's own first choice
    return [[...pool].sort((a, b) => flag(b, 'default') - flag(a, 'default') || better(set)(a, b))[0], ...sorted(special)];
  }
  const kept = pool.filter((s) => !wanted.length || wanted.includes(languageOf(s)));
  let out;
  if (set.sound_tracks === 'all with the most channels') {
    const most = Math.max(...kept.map((s) => s.channels));
    out = sorted(kept.filter((s) => s.channels === most));
  } else {
    // One for each language. A track without a mark may be the language that is missing; of several, only the first stays.
    const open = kept.filter((s) => languageOf(s) === 'und').sort((a, b) => a.index - b.index);
    const best = mine.map((l) => kept.filter((s) => languageOf(s) === l).sort(better(set))[0])
      .concat(mine.length < set.sound_languages.length ? open.slice(0, 1) : [])
      .sort((a, b) => order(languageOf(a)) - order(languageOf(b)));
    if (open.length > 1 && best.includes(open[0])) report(`${open.length} sound tracks have no language mark, only the first stays`);
    out = set.sound_tracks === 'only the best one' ? best.slice(0, 1) : best;
  }
  const asked = special.filter((s) => !wanted.length || wanted.includes(languageOf(s)));
  return [...out, ...sorted(asked)];
};

const chooseSubtitles = (streams, set, say) => {
  const all = streams.filter((s) => s.codec_type === 'subtitle');
  if (set.subtitles === 'remove') { if (all.length) say(`${all.length} subtitles are removed, as set`); return []; }
  const every = set.subtitle_languages.includes('all');
  return all.filter((s) => {
    const why = [!every && !set.subtitle_languages.includes(languageOf(s)) && `language ${languageOf(s)}`,
      set.subtitle_commentary === 'remove' && isSpecial(s) && 'commentary', set.subtitle_sdh === 'remove' && isSdh(s) && 'for the hard of hearing'].filter(Boolean);
    if (why.length) say(`Subtitle ${s.index} is left out: ${why.join(', ')}`);
    return !why.length;
  });
};

// doubles: tracks that are there twice, bit for bit.
const choose = (every, set, say, report, doubles = []) => {
  const streams = every.filter((s) => !doubles.includes(s.index));
  const pictures = streams.filter(isPicture);
  if (!pictures.length) throw new Error('The film has no picture');
  // One picture: the largest, and of two like that the first.
  const [main] = [...pictures].sort((a, b) => b.width * b.height - a.width * a.height || a.index - b.index);
  if (pictures.length > 1) report(`the film has ${pictures.length} pictures. Only the largest stays, ${main.width}x${main.height}`);
  const index = (list) => list.map((s) => s.index);
  const sound = index(chooseSound(streams, set, report));
  every.filter((s) => s.codec_type === 'audio' && !sound.includes(s.index)).forEach((s) => {
    const why = doubles.includes(s.index) ? 'it is there twice' : isSpecial(s) ? 'commentary, or a description for the blind'
      : streams.some((x) => sound.includes(x.index) && languageOf(x) === languageOf(s)) ? 'another track of this language fits better' : 'language not wanted';
    say(`Sound ${s.index} is left out, ${languageOf(s)}, ${s.codec_name}, ${s.channels} channels: ${why}`);
  });
  return {
    picture: main.index,
    sound,
    subtitles: index(chooseSubtitles(streams, set, say)),
    covers: set.remove_covers ? [] : index(streams.filter(isCover)),
    fonts: index(streams.filter((s) => s.codec_type === 'attachment' && /font|ttf|otf/i.test(`${s.codec_name} ${(s.tags || {}).mimetype} ${(s.tags || {}).filename}`))),
    data: index(streams.filter((s) => ['data', 'attachment'].includes(s.codec_type) && !/font|ttf|otf/i.test(`${s.codec_name} ${(s.tags || {}).mimetype} ${(s.tags || {}).filename}`))),
  };
};

module.exports = { choose, lookAlike, cleanTitle, isSpecial, isSdh, isRelease, channelsOf, isText: (s) => TEXT.includes(s.codec_name) };
