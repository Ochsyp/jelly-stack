// What each file type can hold.
const { ending } = require('./film');

const MP4 = ['mp4', 'm4v', 'mov'];
const isMp4 = (c) => MP4.includes(c);
const HOLDS = {
  mp4: { video: ['h264', 'hevc', 'av1', 'vp9', 'mpeg4', 'mpeg2video', 'mpeg1video', 'vc1', 'mjpeg', 'png'], audio: ['aac', 'ac3', 'eac3', 'mp3', 'mp2', 'opus', 'flac', 'alac', 'dts'] },
  ts: { video: ['h264', 'hevc', 'mpeg2video', 'mpeg4', 'mpeg1video', 'vc1'], audio: ['aac', 'ac3', 'eac3', 'mp3', 'mp2', 'dts', 'truehd', 'opus'] },
};
HOLDS.m2ts = HOLDS.ts;
HOLDS.mts = HOLDS.ts;

const holds = (container, type, codec) => {
  if (container === 'mkv') return true;
  const known = HOLDS[isMp4(container) ? 'mp4' : container];
  return known ? known[type].includes(codec) : true; // an old type that stays only with its own old picture
};

// The file type of the result. "As the source" is only possible for MP4 and MKV: the others lose titles, marks and chapters.
const containerFor = (set, file, say = () => {}) => {
  if (set.container !== 'as the source') return set.container;
  const own = ending(file);
  if (own === 'mkv' || isMp4(own)) return own;
  say(`${own} cannot hold titles, marks and chapters, so the film becomes MKV`);
  return 'mkv';
};

module.exports = { holds, isMp4, containerFor };
