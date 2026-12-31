// Plans the sound: what is copied, what is converted, and how much louder or quieter it gets.
const { titleOf, languageOf, rateOf, flag } = require('./film');
const { cleanTitle, channelsOf, isSpecial } = require('./tracks');
const { holds } = require('./container');

const COPY_WITHIN = 1; // LU; sound this close to the wanted loudness is copied
const LAYOUT = { 1: 'mono', 2: 'stereo', 6: '5.1', 8: '7.1' };
const AC3_RATES = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640];
const LOSSLESS = /^(pcm_(?!alaw|mulaw|vidc)|flac$|alac$|truehd$|mlp$|ape$|tta$|wavpack$|wmalossless$|shorten$|tak$|als$|mp4als$|ralf$|atrac3al$|atrac3pal$|s302m$|dst$|dsd_|sonicls$)/;
const isLossless = (s) => LOSSLESS.test(s.codec_name) || (s.codec_name === 'dts' && /MA/.test(String(s.profile)));

// Counts that players do not know, like 3 or 7, become the next smaller one they know. 5 is 5.1 without its bass.
const targetChannels = (s, set) => {
  const most = { mono: 1, stereo: 2, 5.1: 6, 7.1: 8 }[set.sound_channels];
  return Math.min(['ac3', 'eac3'].includes(set.sound_codec) ? 6 : 8, most, channelsOf(s));
};
const targetRate = (n, set, codec) => {
  const rate = Math.round(n === 1 ? set.sound_rate_mono : set.sound_rate * n * (n >= 6 ? 0.8 : 1));
  if (codec === 'ac3') return AC3_RATES.find((r) => r >= rate) || 640;
  return codec === 'eac3' ? Math.min(rate, 3024) : codec === 'opus' ? Math.min(rate, 255 * n) : rate;
};
const shapeOf = (n) => `aresample=48000:async=1,aformat=channel_layouts=${LAYOUT[n]}`;

const planSound = (streams, indexes, loudness, set, container, say, report) => indexes.map((index, i) => {
  const s = streams.find((x) => x.index === index);
  const name = `${languageOf(s)} sound`;
  const { level = null } = loudness[index] || {};
  const silent = level !== null && level <= -70;
  let codec = set.sound_codec === 'keep' ? s.codec_name : set.sound_codec;
  const n = targetChannels({ ...s }, set);
  const most = targetRate(n, set, codec);
  let gain = set.loudness === null || level === null || silent || set.sound_codec === 'keep' ? 0 : Math.min(set.max_boost, set.loudness - level);
  if (Math.abs(gain) <= COPY_WITHIN) gain = 0;
  if (silent) report(`${name} is silent`);
  else if (gain && gain === set.max_boost) report(`${name} stays quiet: ${(level + gain).toFixed(1)} instead of ${set.loudness} LUFS`);

  const why = [];
  if (set.sound_codec === 'keep') { /* nothing to change */
  } else if (set.convert_sound === 'only lossless') { if (isLossless(s)) why.push('lossless');
  } else if (set.convert_sound === 'above the limit') { if (rateOf(s) > set.sound_limit * 1000 * s.channels || (!rateOf(s) && isLossless(s))) why.push('above the limit');
  } else {
    if (s.codec_name !== codec) why.push(`format ${s.codec_name}`);
    if (codec === 'aac' && s.codec_name === 'aac' && !/^LC$/i.test(String(s.profile))) why.push(`profile ${s.profile}`);
    if (Number(s.channels) !== n) why.push(`${s.channels} channels`);
    if (Number(s.sample_rate) > 48000) why.push(`${s.sample_rate} Hz`);
    if (rateOf(s) > (most + 50) * 1000) why.push('data rate');
    if (gain) why.push(`loudness ${level} LUFS`);
  }
  if (!why.length && !holds(container, 'audio', s.codec_name)) {
    why.push(`${container} cannot hold ${s.codec_name}`);
    if (set.sound_codec === 'keep') { codec = 'aac'; report(`${name} is converted, because ${container} cannot hold ${s.codec_name}`); }
  }
  const copy = !why.length;
  if (copy) gain = 0;
  say(`Track ${index}, ${name}, ${s.codec_name} ${s.channels} channels${level === null ? '' : `, ${level} LUFS`}: ${copy ? 'copied' : `converted, because of: ${why.join(', ')}`}`);
  const out = copy ? s.channels : n;
  const aim = set.loudness;
  const peak = (10 ** (set.loudness_peak / 20)).toFixed(4);
  const even = copy || aim === null || silent || !level ? [] : set.loudness_mode === 'each scene'
    ? [`loudnorm=I=${aim}:TP=${set.loudness_peak}:LRA=${set.loudness_range}`, 'aresample=48000']
    : gain ? [`volume=${gain.toFixed(2)}dB`, `alimiter=limit=${peak}:attack=5:release=100:level=false:latency=true`] : [];
  return {
    index, copy, codec: copy ? s.codec_name : codec, from: s.codec_name, channels: out, rate: copy ? 0 : targetRate(n, set, codec),
    filter: copy ? '' : [shapeOf(n), ...even].join(','), language: languageOf(s), title: cleanTitle(s, set.clean_titles), hadTitle: titleOf(s),
    marks: [i === 0 && 'default', ...['comment', 'visual_impaired', 'descriptions', 'hearing_impaired'].filter((m) => flag(s, m))].filter(Boolean),
    special: isSpecial(s), before: level,
    level: level === null || silent ? null : copy ? level : set.loudness_mode === 'each scene' && aim !== null ? aim : level + gain,
  };
});

module.exports = { planSound, shapeOf, targetChannels, isLossless };
