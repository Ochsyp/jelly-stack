// Reading a film: ffmpeg and ffprobe, what they print, and what the other steps want to know about a file.
const { spawn, execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');
const { languageCode } = require('./languages');

const MARK = 'converted by 2 - Convert, version 1'; // in the comment field of every result
const TEXT = ['subrip', 'srt', 'mov_text', 'webvtt', 'text', 'ass', 'ssa'];
const STYLED = ['ass', 'ssa'];
const PICTURES = ['mjpeg', 'png', 'gif', 'bmp', 'webp', 'tiff'];

// Runs ffmpeg over a film of this many seconds and returns what it printed. Tdarr hears how far it is: with
// "Auto-cancel stalled workers" on, it cancels a worker whose percentage stands still for five minutes.
const run = (args, length, list, { quiet = false, limit = 0, cwd } = {}) => new Promise((resolve, reject) => {
  const child = spawn(args.ffmpegPath, ['-hide_banner', '-nostats', '-loglevel', 'level+info', '-stats_period', '5',
    '-progress', 'pipe:1', '-y', ...list], { stdio: ['ignore', 'pipe', 'pipe'], cwd });
  child.stdout.on('data', (d) => {
    const [, h, m, s] = /out_time=(\d+):(\d+):([\d.]+)/.exec(d) || [];
    if (!quiet && s && length > 0) args.updateWorker({ percentage: Math.min(99, ((h * 3600 + m * 60 + Number(s)) / length) * 100) });
  });
  const stop = () => child.kill('SIGKILL');
  process.once('exit', stop); // cancelling a job ends the worker, and ffmpeg must not outlive it
  const timer = limit ? setTimeout(stop, limit * 1000) : null;
  let text = '';
  child.stderr.on('data', (d) => { text = (text + d).slice(-400000); });
  child.on('error', reject);
  child.on('close', (code) => {
    process.removeListener('exit', stop);
    clearTimeout(timer);
    if (code === 0) { resolve(text); return; }
    const lines = text.trim().split('\n');
    const errors = lines.filter((l) => /\[(error|fatal)\]/.test(l));
    const e = new Error((errors.length ? errors.slice(0, 3) : lines.slice(-3)).join(' | ').slice(0, 900) || 'ffmpeg was stopped');
    e.text = text;
    reject(e);
  });
});

// Some recordings have sound that starts late. Then ffmpeg must look further into the film to know what it is.
const DEEP = ['-probesize', '200M', '-analyzeduration', '200M'];
const inputOf = (film) => [...(film.deep ? DEEP : []), '-i', film.path];
const isUnclear = (s) => s.codec_type === 'audio' && !(Number(s.channels) > 0 && Number(s.sample_rate) > 0);

const probe = (args, file, deep = false) => {
  const tool = args.ffprobePath || path.join(path.dirname(args.ffmpegPath), path.basename(args.ffmpegPath).replace('ffmpeg', 'ffprobe'));
  let text;
  try {
    text = execFileSync(tool, ['-v', 'error', ...(deep ? DEEP : []), '-show_streams', '-show_format', '-show_chapters', '-of', 'json', file],
      { maxBuffer: 1e9, stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    throw new Error(`${path.basename(file)} cannot be read: ${String(e.stderr || e.message).trim().split('\n').pop().replace(`${file}: `, '')}`);
  }
  const { streams = [], format = {}, chapters = [] } = JSON.parse(text);
  if (streams.some(isUnclear)) {
    if (!deep) return probe(args, file, true);
    throw new Error(`Sound track ${streams.find(isUnclear).index} of ${path.basename(file)} cannot be recognised, and it must not get lost`);
  }
  // Some MKV files name only a part of the colours, and only the pictures themselves say that it is HDR.
  streams.filter((s) => s.codec_type === 'video' && (/p1[0-6]/.test(s.pix_fmt) || /^bt2020/.test(s.color_space)) && !(s.color_transfer && s.color_primaries)).forEach((s) => {
    try {
      const [frame = {}] = JSON.parse(execFileSync(tool, ['-v', 'error', '-select_streams', String(s.index), '-read_intervals', '%+#1',
        '-show_entries', 'frame=color_range,color_space,color_transfer,color_primaries', '-of', 'json', file], { maxBuffer: 1e8, stdio: ['ignore', 'pipe', 'pipe'] })).frames || [];
      ['color_range', 'color_space', 'color_transfer', 'color_primaries'].forEach((k) => { if (!s[k] && frame[k]) s[k] = frame[k]; });
    } catch (e) { /* the steps behind this one notice a picture that cannot be read */ }
  });
  return { path: file, deep, streams, format, chapters, length: Number(format.duration) || 0, size: fs.statSync(file).size };
};

const tag = (thing, name) => {
  const tags = (thing || {}).tags || {};
  const key = Object.keys(tags).find((k) => k.toLowerCase() === name.toLowerCase());
  return key ? String(tags[key]) : '';
};
const flag = (stream, name) => Number((stream.disposition || {})[name]) === 1;
const titleOf = (stream) => tag(stream, 'title') || tag(stream, 'name'); // MP4 calls it a name
const languageOf = (stream) => languageCode(tag(stream, 'language'));
const isCover = (s) => s.codec_type === 'video' && (flag(s, 'attached_pic') || PICTURES.includes(s.codec_name));
const isPicture = (s) => s.codec_type === 'video' && !isCover(s);
const ending = (file) => path.extname(file).slice(1).toLowerCase();
const seconds = (stream) => { // not every file says how long a track is
  const [h, m, s] = tag(stream, 'DURATION').split(':').map(Number);
  return Number(stream.duration) || (h * 3600 + m * 60 + s) || 0;
};
const rateOf = (stream) => Number(stream.bit_rate) || Number(tag(stream, 'BPS')) || Number(tag(stream, 'BPS-eng')) || 0;

// Measures loudness. Each track writes into a file of its own: in what ffmpeg prints, the tracks sometimes write into
// each other's lines. The name has no folder, because a folder's name could hold signs the filter does not take, so
// ffmpeg has to run in that folder.
const hear = (name) => `ebur128=metadata=1:framelog=quiet,ametadata=mode=print:key=lavfi.r128.I:file=${name}.loud`;

// Line by line, because what ffmpeg writes about a long film does not fit into one text.
const eachLine = (file, what) => {
  const handle = fs.openSync(file, 'r');
  const part = Buffer.alloc(1 << 20);
  let rest = '';
  for (let n = fs.readSync(handle, part); n > 0; n = fs.readSync(handle, part)) {
    const lines = (rest + part.toString('latin1', 0, n)).split('\n');
    rest = lines.pop();
    lines.forEach(what);
  }
  what(rest);
  fs.closeSync(handle);
};

// The places without anything, as [from, to]. TIMES says when each piece begins. Pieces have the usual distance, and
// what is far more than that is a gap. How long a piece says it is does not count: MP4 stretches the last one over the gap.
const gapsOf = (times) => {
  const sorted = Float64Array.from(times).sort();
  const steps = sorted.subarray(1).map((t, i) => t - sorted[i]);
  const usual = Float64Array.from(steps).sort()[steps.length >> 1] || 0;
  const out = [];
  steps.forEach((s, i) => { if (s > Math.max(3.5 * usual, 0.2)) out.push([sorted[i] + usual, sorted[i + 1]]); });
  return out;
};

// How many seconds lie in a gap of every one of these lists. Less than 0.2 seconds at one place is no scene.
const missingIn = ([first, ...others]) => others.reduce((a, b) => a.flatMap(([x, y]) => b.map(([v, w]) => [Math.max(x, v), Math.min(y, w)]).filter(([x2, y2]) => y2 > x2)), first)
  .map(([a, b]) => b - a).filter((s) => s >= 0.2).reduce((a, b) => a + b, 0);

// The loudness in LUFS over the whole track, the last value in that file, and the second where the sound ends. -70 is silence.
const heardOf = (folder, name) => {
  const file = path.join(folder, `${name}.loud`);
  const { size } = fs.statSync(file);
  const end = Buffer.alloc(Math.min(size, 4096));
  const handle = fs.openSync(file, 'r');
  fs.readSync(handle, end, 0, end.length, size - end.length);
  fs.closeSync(handle);
  fs.rmSync(file, { force: true });
  const last = (pattern) => Number(((end.toString('latin1').match(pattern) || []).pop() || '').split(/[=:]/)[1]);
  const level = last(/lavfi\.r128\.I=(-?[\d.]+|-?inf|nan)/g);
  return { level: Number.isFinite(level) ? Math.max(-70, level) : -70, end: last(/pts_time:[\d.]+/g) || 0 };
};

// Notes when each tenth of a second of a sound track begins, before another filter fills its gaps with silence.
const note = (name) => `asetnsamples=n=4800:p=0,ametadata=mode=add:key=at:value=1,ametadata=mode=print:key=at:file=${name}.times`;
const notedGaps = (folder, name) => {
  const file = path.join(folder, `${name}.times`);
  const times = [];
  eachLine(file, (l) => { const [, time] = /pts_time:([\d.]+)/.exec(l) || []; if (time) times.push(Number(time)); });
  fs.rmSync(file, { force: true });
  return gapsOf(times);
};

// Reads ffmpeg's packet list. ALL: its gaps too.
const readPackets = (file, all = false) => {
  const times = [];
  let base = 1; let last = null; let first = null; let end = 0; let gap = 0; let bytes = 0; let count = 0;
  const line = (text) => {
    if (text.startsWith('#tb')) base = text.split(' ')[2].split('/').reduce((a, b) => a / b);
    if (!text || text.startsWith('#')) return;
    const c = text.split(',').map((x) => x.trim());
    // Old AVI files have packets without a time to show them; ffmpeg writes that as the smallest number there is.
    const known = (x) => (Number(x) > -9e18 ? Number(x) : NaN);
    const time = (known(c[2]) || known(c[1]) || 0) * base;
    bytes += Number(c[4]);
    if (Number(c[4]) > 2) count += 1; // MP4 fills the time between two subtitles with empty ones of two bytes
    if (first === null) first = time;
    // The index of an MP4 outlives a damaged download, and then names packets that hold nothing but zeros. Their checksum is 0.
    if (all && Number(c[5]) !== 0) times.push(time);
    end = Math.max(end, time + Number(c[3]) * base);
    // No mark means a key frame. Other bits say that a frame is cut away or that no other needs it.
    const mark = c.find((x) => x.startsWith('F='));
    if (mark && parseInt(mark.slice(2), 16) % 2 === 0) return;
    gap = Math.max(gap, time - (last === null ? first : last));
    last = time;
  };
  eachLine(file, line);
  return { gaps: gapsOf(times), gap: Math.max(gap, end - (last || 0)), bytes, count, end, seconds: end - (first || 0) };
};

// Tells whether a file is still the one that was read: a better version may come while the old one is encoded.
// "Not there" only if the drive says so. A drive that fails is an error, never an answer.
const orGone = (look) => { try { return look(); } catch (e) { if (['ENOENT', 'ENOTDIR'].includes(e.code)) return null; throw e; } };
const there = (file) => orGone(() => fs.lstatSync(file)); // a link that leads nowhere is there too
const stateOf = (file) => {
  const now = orGone(() => fs.statSync(file));
  return now ? `${now.size} ${now.mtimeMs}` : 'gone';
};
// Another machine can see the time of a file a little rounded.
const sameState = (file, state) => {
  const [a, b] = [stateOf(file), String(state)].map((s) => s.split(' ').map(Number));
  return a.length === 2 && a[0] === b[0] && Math.abs(a[1] - b[1]) < 1000;
};

// The name of the result beside the original. Another video that has this name already must stay.
const nameBeside = (original, result) => {
  const name = path.basename(result);
  const other = there(path.join(path.dirname(original), name));
  if (name === path.basename(original) || !other) return name;
  const old = there(original);
  if (old && old.ino === other.ino && old.dev === other.dev) return path.basename(original); // Film.MP4 on a drive that knows no capitals
  throw new Error(`${name} is there already, beside ${path.basename(original)}. Keep one of the two`);
};

const folderFor = (args, name) => {
  const folder = path.join(args.workDir, 'convert', name);
  fs.mkdirSync(folder, { recursive: true });
  return folder;
};

module.exports = {
  MARK, TEXT, STYLED, run, probe, tag, flag, titleOf, languageOf, isCover, isPicture, ending, seconds, rateOf, hear, heardOf,
  readPackets, note, notedGaps, missingIn, there, stateOf, sameState, nameBeside, folderFor, inputOf, DEEP,
};
