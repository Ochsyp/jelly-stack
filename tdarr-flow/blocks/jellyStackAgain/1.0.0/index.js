'use strict';
// Made by build.mjs. Do not change it here.
Object.defineProperty(exports, '__esModule', { value: true });
exports.plugin = exports.details = void 0;
const parts = {
"./check": function (module, exports, require) {
// Compares the finished film with the plan. What is wrong decides what happens: a cheap cure, your own eyes, or an error.
const fs = require('fs');
const path = require('path');
const { MARK, run, probe, tag, titleOf, languageOf, isPicture, seconds, hear, heardOf, readPackets, folderFor, ending } = require('./film');
const { isMp4 } = require('./container');
const { misses } = require('./rule');

const LOUDNESS_WITHIN = 2; // LU around the wanted loudness; more than that above it is an error
const LOUDNESS_BROKEN = 6; // LU below; between the two the limiter held it back, which is only reported

// ffmpeg marks the first subtitle track of an MP4 file as default when none is, and players would show it unasked.
// The mark is one bit in the header of each track. Returns whether it found all the tracks.
const markSubtitles = (file, shown) => {
  const handle = fs.openSync(file, 'r+');
  const read = (at, length) => { const bytes = Buffer.alloc(length); fs.readSync(handle, bytes, 0, length, at); return bytes; };
  const boxes = (from, to, type) => {
    const found = [];
    for (let at = from; at + 8 <= to;) {
      const head = read(at, 16);
      const long = head.readUInt32BE(0) === 1; // then the size follows in eight bytes
      const size = long ? Number(head.readBigUInt64BE(8)) : head.readUInt32BE(0);
      if (size < 8) break;
      if (head.toString('latin1', 4, 8) === type) found.push([at + (long ? 16 : 8), at + size]);
      at += size;
    }
    return found;
  };
  const inside = (parents, type) => parents.flatMap(([from, to]) => boxes(from, to, type));
  try {
    const tracks = inside(boxes(0, fs.fstatSync(handle).size, 'moov'), 'trak')
      .filter((t) => inside(inside([t], 'mdia'), 'hdlr').some(([from]) => read(from + 8, 4).toString('latin1') === 'sbtl'))
      .flatMap((t) => inside([t], 'tkhd'));
    if (tracks.length !== shown.length) return false;
    tracks.forEach(([from], i) => {
      const [flags] = read(from + 3, 1);
      const wanted = shown[i] ? flags | 1 : flags & ~1;
      if (wanted !== flags) fs.writeSync(handle, Buffer.from([wanted]), 0, 1, from + 3);
    });
    return true;
  } finally {
    fs.closeSync(handle);
  }
};

const checkResult = async (args, j, set, file, say, report) => {
  const { expect, film } = j;
  const allowed = Math.max(2, film.length * 0.005); // seconds that sound may end earlier than in the original
  const p = j.plan.picture;
  if (isMp4(expect.container) && expect.subtitles.length && !markSubtitles(file, expect.subtitles.map((s) => s.marks.includes('default')))) {
    say('The marks of the subtitles could not be set, so a track is missing');
  }
  const r = probe(args, file);
  const wrong = { never: [], length: [], small: [], big: [], subtitles: [], loudness: [], sound: [], marks: [] };
  const need = (kind, good, text) => { if (!good) wrong[kind].push(text); };
  const pictures = r.streams.filter((s) => isPicture(s));
  const [v] = pictures;
  const sound = r.streams.filter((s) => s.codec_type === 'audio');
  const subtitles = r.streams.filter((s) => s.codec_type === 'subtitle');

  // The picture. Nothing here has a cheap cure.
  need('never', ending(file) === expect.container, `the file type is ${ending(file)} instead of ${expect.container}`);
  need('never', v, 'there is no picture');
  need('never', pictures.length === 1, `${pictures.length} pictures instead of one`);
  const hdrNow = v && (['smpte2084', 'arib-std-b67'].includes(v.color_transfer) || (v.side_data_list || []).some((d) => d.dv_profile !== undefined));
  if (v && expect.picture !== 'copy' && p.encode) {
    need('never', v.codec_name === p.codec, `the picture is ${v.codec_name} instead of ${p.codec}`);
    need('never', p.ten ? /10/.test(v.pix_fmt) : v.pix_fmt === 'yuv420p', `the picture has the pixels ${v.pix_fmt}`);
    need('never', Math.abs(v.width - p.width) <= 2 && Math.abs(v.height - p.height) <= 2, `the picture is ${v.width}x${v.height} instead of ${p.width}x${p.height}`);
    need('never', p.keepHdr || !p.hdr || (!hdrNow && v.color_primaries !== 'bt2020'), 'the colours are still marked as HDR');
    need('marks', !p.keepHdr || hdrNow, 'the marks of the HDR colours are missing');
    need('never', p.interlaced || !['tt', 'bb', 'tb', 'bt'].includes(v.field_order), 'the picture is still interlaced');
  }
  // A picture out of an old file of this film stays as it was, so it is compared with its source only.
  if (v && expect.picture === 'copy') {
    const old = film.streams.find((s) => s.index === p.index);
    need('never', v.codec_name === old.codec_name && v.width === old.width && v.height === old.height, 'the copied picture is another one');
  }

  // Length and size.
  // The film may say another length than its picture and its chosen sound really have.
  const real = Math.max(j.measured.picture.end || 0, ...expect.sound.map((e) => e.end || 0));
  const near = (length) => {
    const percent = (r.length / length) * 100;
    return Math.abs(r.length - length) <= 2 || ((set.min_length === null || percent >= set.min_length) && (set.max_length === null || percent <= set.max_length));
  };
  if (film.length > 0) need('length', near(film.length) || (real > 0 && near(real)), `${r.length.toFixed(1)} seconds long instead of ${film.length.toFixed(1)}`);
  const share = (r.size / film.size) * 100;
  need('small', set.min_file_size === null || share >= set.min_file_size, `the file has only ${share.toFixed(1)} percent of the original's size`);
  // Too large is no reason to refuse a film: another format is tried with fewer bits, a good old picture stays.
  need(set.always_mp4 ? 'big' : 'never', set.max_file_size === null || j.anySize || (set.always_mp4 && j.way.oldPicture) || share <= set.max_file_size, `the file has ${share.toFixed(0)} percent of the original's size`);

  // The sound.
  need('sound', sound.length === expect.sound.length, `${sound.length} sound tracks instead of ${expect.sound.length}`);
  if (sound.length === expect.sound.length) {
    expect.sound.forEach((e, i) => {
      const s = sound[i];
      need('sound', s.codec_name === e.codec && Number(s.channels) === Number(e.channels), `sound track ${i + 1} is ${s.codec_name} with ${s.channels} channels`);
      need('marks', languageOf(s) === e.language, `sound track ${i + 1} is marked ${languageOf(s)} instead of ${e.language}`);
      if (set.check !== 'full') need('sound', !(seconds(s) > 0) || (Number(s.start_time) || 0) + seconds(s) >= e.end - allowed, `sound track ${i + 1} ends too early`);
      need('marks', i > 0 || Number((s.disposition || {}).default) === 1, 'the first sound track is not the default');
      if (!(j.leaveOut || {}).titles) need('marks', titleOf(s) === e.title || (!e.title && titleOf(s) === 'SoundHandler'), `the title of sound track ${i + 1} is wrong`);
    });
  }

  // The subtitles, and what stands around them.
  if (!isMp4(expect.container) && expect.container !== 'mkv') wrong.marks = []; // an old type that stays with its old picture has no place for them
  need('subtitles', subtitles.length === expect.subtitles.length, `${subtitles.length} subtitles instead of ${expect.subtitles.length}`);
  if (subtitles.length === expect.subtitles.length) {
    expect.subtitles.forEach((e, i) => {
      need('marks', languageOf(subtitles[i]) === e.language, `subtitle ${i + 1} is marked ${languageOf(subtitles[i])} instead of ${e.language}`);
      ['default', 'forced', 'hearing_impaired'].forEach((m) => need('marks', (Number((subtitles[i].disposition || {})[m]) === 1) === e.marks.includes(m), `the mark ${m} of subtitle ${i + 1} is wrong`));
    });
  }
  if (isMp4(expect.container) || expect.container === 'mkv') {
    need('marks', r.chapters.length === film.chapters.length, `${r.chapters.length} chapters instead of ${film.chapters.length}`);
    need('marks', tag(r.format, 'comment') === MARK, 'the mark in the comment field is missing');
    if (set.clean_titles && !(j.leaveOut || {}).titles) need('marks', !tag(r.format, 'title') && !(v && titleOf(v)), 'a title is still there');
  }

  // Now read it: every packet always, every picture and all sound unless "check" is "quick".
  if (v && !wrong.never.length) {
    const work = folderFor(args, 'check');
    const list = path.join(work, 'picture.txt');
    const subs = subtitles.map((s, i) => [s, path.join(work, `s${i}.txt`)]);
    const packets = ['-map', `0:${v.index}`, '-c', 'copy', '-f', 'framecrc', list, ...subs.flatMap(([s, f]) => ['-map', `0:${s.index}`, '-c', 'copy', '-f', 'framecrc', f])];
    const picture = ['-map', `0:${v.index}`, '-fps_mode', 'passthrough', '-f', 'null', '-'];
    const listen = (s) => ['-map', `0:${s.index}`, '-af', hear(s.index), '-f', 'null', '-'];
    const words = subtitles.flatMap((s) => (/^(subrip|srt|mov_text|ass|ssa|webvtt|text)$/.test(s.codec_name) ? ['-map', `0:${s.index}`, '-c', 'srt', '-f', 'null', '-'] : []));
    const strict = ['-xerror', '-i', file]; // with -xerror the first damage ends it; otherwise ffmpeg hides it
    let heard = set.check === 'full';
    if (set.check === 'full') {
      say('Decoding the whole result: every picture and all the sound');
      try {
        await run(args, r.length, [...strict, ...packets, ...picture, ...sound.flatMap(listen), ...words], { cwd: work });
      } catch (e) {
        say(`Something in it cannot be read: ${e.message}. Looking for the part`);
        await run(args, r.length, ['-i', file, ...packets]).catch((x) => wrong.never.push(`the file cannot be read: ${x.message}`));
        if (!wrong.never.length) await run(args, r.length, [...strict, ...picture]).catch((x) => wrong.never.push(`the picture cannot be read: ${x.message}${expect.picture === 'encode' ? '' : '. It was copied, so the original may be damaged too'}`));
        for (const [i, s] of sound.entries()) {
          if (!wrong.never.length) await run(args, r.length, [...strict, ...listen(s)], { cwd: work }).catch((x) => { heard = false; wrong[expect.sound[i] && expect.sound[i].copy ? 'never' : 'sound'].push(`sound track ${i + 1} cannot be read: ${x.message}`); });
        }
        if (!wrong.never.length && words.length) await run(args, r.length, [...strict, ...words]).catch((x) => wrong.subtitles.push(`a subtitle cannot be read: ${x.message}`));
      }
    } else {
      say('Looking at three places of the result');
      await run(args, r.length, ['-i', file, ...packets]).catch((x) => wrong.never.push(`the file cannot be read: ${x.message}`));
      for (const at of [0.05, 0.5, 0.9]) {
        await run(args, 0, ['-xerror', '-ss', (r.length * at).toFixed(1), '-t', '10', '-i', file, '-map', `0:${v.index}`, '-map', '0:a?', '-f', 'null', '-'], { quiet: true })
          .catch((x) => wrong.never.push(`the place at ${Math.round(at * 100)} percent cannot be read: ${x.message}`));
      }
    }
    if (!wrong.never.length) {
      const k = readPackets(list);
      need('never', k.bytes > 0, 'the picture is empty');
      if (film.length > 0 && expect.picture !== 'copy') {
        // Compared with the picture of the source, which may end before or after its sound. That alone is no fault.
        const source = j.measured.picture.seconds;
        const like = (length) => Math.abs(k.seconds - length) <= Math.max(2, film.length * 0.01);
        need('length', like(source) || like(film.length), `the picture lasts ${k.seconds.toFixed(1)} seconds instead of ${source.toFixed(1)}`);
      }
      if (p.encode && expect.picture !== 'copy') {
        need('never', k.gap <= p.maxGap, `${k.gap.toFixed(1)} seconds between two key frames`);
        need('big', !p.smallerThan || k.bytes < p.smallerThan, 'the new picture is not smaller than the old one');
      }
      say(`Data rate of the picture: ${Math.round((k.bytes * 8) / Math.max(k.seconds, 1) / 1000)} kbit/s, at most ${k.gap.toFixed(1)} s between key frames`);
      if (subtitles.length === expect.subtitles.length) {
        subs.forEach(([, f], i) => {
          const { count } = readPackets(f);
          const from = expect.subtitles[i].count;
          need('subtitles', from === undefined || count >= from * 0.9, `subtitle ${i + 1} has ${count} lines instead of ${from}`);
        });
      }
      if (heard && sound.length === expect.sound.length) {
        sound.forEach((s, i) => {
          const wanted = expect.sound[i].level;
          const { level, end } = heardOf(work, s.index);
          say(`Sound track ${i + 1}: ${level} LUFS, ends at second ${end.toFixed(1)}`);
          need('length', end <= expect.sound[i].end + allowed, `sound track ${i + 1} goes on until second ${end.toFixed(0)} instead of ${expect.sound[i].end.toFixed(0)}`);
          need('sound', end >= expect.sound[i].end - allowed, `sound track ${i + 1} ends at second ${end.toFixed(0)} instead of ${expect.sound[i].end.toFixed(0)}`);
          if (wanted === null || wanted === undefined || expect.sound[i].silent) return;
          if (level <= -70) { need('sound', false, `sound track ${i + 1} is silent`); return; }
          need('loudness', level - wanted <= LOUDNESS_WITHIN && level - wanted >= -LOUDNESS_BROKEN, `sound track ${i + 1} has ${level} LUFS instead of ${wanted.toFixed(1)}`);
          if (level - wanted < -LOUDNESS_WITHIN && level - wanted >= -LOUDNESS_BROKEN) report(`sound track ${i + 1} stays quieter than wanted: ${level} LUFS`);
        });
      }
    }
  }
  // The last word: nothing gets the mark that is not what the rule asks for.
  if (Object.values(wrong).every((w) => !w.length)) misses(r, set).forEach((t) => need('never', false, t));
  return { wrong, audible: expect.sound.some((s) => !s.silent) };
};

module.exports = { checkResult, markSubtitles };
},
"./command": function (module, exports, require) {
// Turns the three plans into one ffmpeg command, in Tdarr's own form, so the stock block "Execute" can run it.
const { MARK } = require('./film');
const { encoderArgs, lastFilters, words, HWACCEL } = require('./encoders');
const { isMp4, holds } = require('./container');
const { ending, DEEP } = require('./film');

// Which picture this run writes: encoded, the old one, or the finished one of an earlier run.
const pictureOf = (j) => (j.way.finished ? 'finished' : j.way.oldPicture || !j.plan.picture.encode ? 'copy' : 'encode');

// "Too large" keeps the old picture. If the new file type cannot hold it, the film keeps its old one.
const containerNow = (j) => {
  if (pictureOf(j) !== 'copy') return j.container;
  const { codec_name: codec } = j.film.streams.find((s) => s.index === j.tracks.picture);
  return holds(j.container, 'video', codec) ? j.container : ending(j.film.path);
};

// May this sound be copied when it cannot be converted?
const mayStay = (s, set, container) => holds(container, 'audio', s.from) && (!set.always_mp4 || s.from === 'aac');

const writeCommand = (j, set, input) => {
  const container = containerNow(j);
  const mp4 = isMp4(container);
  const mkv = container === 'mkv';
  const at = (i) => (j.repaired ? j.repaired.index[i] : i); // the repaired film has its tracks in another order
  const picture = pictureOf(j);
  const p = j.plan.picture;
  const left = j.leaveOut || {}; // what the trial found guilty
  const before = []; // inputs before the film
  const addInput = (file) => { before.push('-i', file); return before.length / 2 - 1; };
  const out = [];
  const source = (i) => j.film.streams.find((s) => s.index === i) || {};
  const add = (type, codec, map, outputArgs) => out.push({
    codec_type: type, codec_name: codec, index: out.length, removed: false, mapArgs: ['-map', map], inputArgs: [], outputArgs });
  const subtitles = j.way.noSubtitles ? [] : j.plan.subtitles.filter((s) => s.place === 'film' && !(left.subtitles || []).includes(s.index)
    && (mp4 || mkv || (container === 'ts' && s.codec === 'dvb_subtitle')));
  const files = Object.fromEntries(subtitles.filter((s) => s.how === 'plain').map((s) => [s.index, addInput(s.file)]));
  const finished = picture === 'finished' ? addInput(j.way.finished) : null;
  const main = before.length / 2;
  const t = '{outputTypeIndex}';
  const titled = (type, title) => (left.titles ? [] : [`-metadata:s:${type}:${t}`, `title=${title}`,
    ...(mp4 ? [`-metadata:s:${type}:${t}`, `handler_name=${title || (type === 'a' ? 'SoundHandler' : 'SubtitleHandler')}`] : [])]);

  // MP4 players outside of Apple's take hev1 too, Apple's only this one.
  const apple = (codec) => (mp4 && codec === 'hevc' ? [`-tag:v:${t}`, 'hvc1'] : []);
  const cleanPicture = set.clean_titles && !left.titles ? [`-metadata:s:v:${t}`, 'title='] : [];
  if (picture === 'encode') {
    const filters = [...p.filters, ...lastFilters(j.encoder.maker, p.ten)].join(',');
    const args = encoderArgs(j.encoder, p, set);
    // Every option that may be there once for each track gets its number, so that covers and other pictures stay copied.
    const own = args.slice(1).map((a) => (/^-(preset|b:v|maxrate|bufsize|profile:v|g|force_key_frames|crf|cq|bf|q:v|tag:v)$/.test(a) ? `${a.replace(/:v$/, '')}:v:${t}` : a));
    add('video', p.codec, `${main}:${at(p.index)}`, [`-c:v:${t}`, args[0], `-filter:v:${t}`, filters, ...own, ...apple(p.codec), ...cleanPicture]);
  } else {
    const codec = picture === 'finished' ? p.codec : source(p.index).codec_name;
    add('video', codec, finished === null ? `${main}:${at(p.index)}` : `${finished}:v:0`, [`-c:v:${t}`, 'copy', ...apple(codec), ...cleanPicture]);
  }

  const sound = j.plan.sound.map((s) => (j.way.keepSound && !s.copy && mayStay(s, set, container) ? { ...s, copy: true, codec: s.from } : s))
    // An old file type that stays with its old picture may not know the new sound.
    .map((s) => (s.copy && !holds(container, 'audio', s.codec) ? { ...s, copy: false } : s));
  sound.forEach((s) => add('audio', s.codec, `${main}:${at(s.index)}`, [...(s.copy ? [`-c:a:${t}`, 'copy'] : [
    `-c:a:${t}`, { opus: 'libopus' }[s.codec] || s.codec, `-filter:a:${t}`, s.filter, `-b:a:${t}`, `${s.rate}k`,
    ...(s.codec === 'opus' ? [`-mapping_family:a:${t}`, s.channels > 2 ? '1' : '0'] : [])]),
  `-metadata:s:a:${t}`, `language=${s.language}`, ...titled('a', s.title), `-disposition:a:${t}`, s.marks.join('+') || '0']));

  subtitles.forEach((s) => add('subtitle', s.codec, s.how === 'plain' ? `${files[s.index]}:0` : `${main}:${at(s.index)}`, [
    // The repaired film holds text subtitles as SRT.
    `-c:s:${t}`, { copy: j.repaired && s.codec === 'mov_text' && mp4 ? 'mov_text' : 'copy', srt: 'srt', mov_text: 'mov_text', plain: mp4 ? 'mov_text' : 'srt' }[s.how],
    `-metadata:s:s:${t}`, `language=${s.language}`, ...titled('s', s.title), `-disposition:s:${t}`, s.marks.join('+') || '0']));

  if (!left.covers && mp4) {
    j.tracks.covers.filter((i) => ['mjpeg', 'png', 'bmp'].includes(source(i).codec_name))
      .forEach((i) => add('video', source(i).codec_name, `${main}:${at(i)}`, [`-c:v:${t}`, 'copy', `-disposition:v:${t}`, 'attached_pic']));
  }
  if (mkv) {
    [...(set.keep_fonts ? j.tracks.fonts : []), ...(set.keep_data ? j.tracks.data.filter((i) => source(i).codec_type === 'attachment') : [])]
      .forEach((i) => add('attachment', source(i).codec_name || 'none', `${main}:${at(i)}`, [`-c:t:${t}`, 'copy']));
  }
  const attached = out.filter((s) => s.codec_type === 'attachment').length;
  const covers = mkv ? (j.measured.covers || []).flatMap((c, i) => ['-attach', c.file, `-metadata:s:t:${attached + i}`, `mimetype=image/${c.kind}`]) : [];

  j.expect = {
    container,
    picture,
    sound: sound.map((s) => ({ index: s.index, codec: s.codec, copy: s.copy, channels: s.channels, language: s.language, title: s.title,
      level: s.copy ? s.before : s.level, end: j.measured.sound[s.index].end, silent: s.before !== null && s.before <= -70 })),
    subtitles: subtitles.map((s) => ({ index: s.index, language: s.language, title: s.title, marks: s.marks, count: s.count })),
  };

  const input1 = [...(j.repaired ? ['-fflags', '+genpts'] : ['ts', 'm2ts', 'mts', 'avi', 'mpg', 'mpeg', 'vob'].includes(ending(input)) ? ['-fflags', '+genpts'] : []),
    ...(set.hardware_decoding && picture === 'encode' ? ['-hwaccel', HWACCEL[j.encoder.maker]] : []), ...(j.film.deep ? DEEP : []), ...words(set.extra_input)];
  const device = picture === 'encode' && j.encoder.device ? ['-vaapi_device', j.encoder.device] : [];
  return {
    init: true,
    inputFiles: [],
    streams: out,
    container,
    hardwareDecoding: Boolean(set.hardware_decoding && picture === 'encode'),
    shouldProcess: true,
    overallInputArguments: [...device, ...before, ...input1],
    overallOuputArguments: [...covers, '-map_metadata', String(main), '-map_chapters', String(main),
      ...(left.titles || !set.clean_titles ? [] : ['-metadata', 'title=']), '-metadata', `comment=${MARK}`,
      ...(j.repaired && mp4 ? ['-video_track_timescale', '90000'] : []), ...(mp4 ? ['-movflags', '+faststart'] : []), ...words(set.extra_output)],
  };
};

// The arguments as Tdarr's "Execute" will put them together, for the trial.
const asExecute = (command, input) => {
  const streams = command.streams.filter((s) => !s.removed);
  const args = [];
  const more = [];
  streams.forEach((s, i) => {
    const type = streams.slice(0, i).filter((x) => x.codec_type === s.codec_type).length;
    const list = s.outputArgs.map((a) => a.replace('{outputIndex}', String(i)).replace('{outputTypeIndex}', String(type)));
    const codec = list.some((a) => /^-(c|codec)(:|$)/.test(a) || /^-[vasd]codec(:|$)/.test(a));
    args.push(...s.mapArgs, ...(codec ? [] : [`-c:${i}`, 'copy']), ...list);
    more.push(...s.inputArgs);
  });
  return { input: [...command.overallInputArguments, ...more], film: input, output: [...args, ...command.overallOuputArguments] };
};

module.exports = { mayStay, writeCommand, asExecute, pictureOf, containerNow };
},
"./container": function (module, exports, require) {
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
},
"./encoders": function (module, exports, require) {
// One table for all makers and formats: how each encoder is told its quality, its limits and its key frames.
const fs = require('fs');
const { run } = require('./film');
const { TUNING } = require('./settings');

const NAMES = { nvidia: 'nvenc', intel: 'qsv', amd: 'amf', vaapi: 'vaapi', apple: 'videotoolbox', rockchip: 'rkmpp' };
const CARDS = Object.keys(NAMES); // in the order "auto" tries them
const SOFTWARE = { h264: 'libx264', hevc: 'libx265', av1: 'libsvtav1' };
const encoderName = (maker, format) => (maker === 'processor' ? SOFTWARE[format] : `${format}_${NAMES[maker]}`);
const words = (text) => (String(text).match(/"[^"]*"|'[^']*'|\S+/g) || []).map((w) => w.replace(/^(["'])(.*)\1$/, '$2'));

// mode: { kind: 'quality', most } or { kind: 'rate', rate, peak, buffer }, all in kbit/s. most is null without a limit.
const RATE = {
  nvidia: (m, q) => (m.kind === 'rate' ? ['-rc', 'vbr', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : ['-rc', 'vbr', '-cq', q, '-b:v', '0', ...(m.most ? ['-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`] : [])]),
  processor: (m, q, format) => (m.kind === 'rate' ? ['-b:v', `${m.rate}k`, ...(format === 'av1' ? [] : ['-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`])]
    : ['-crf', q, ...(m.most ? ['-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`] : [])]),
  // A quality with a limit is Intel's mode QVBR, and that needs an average below the limit. Its look-ahead mode ignores the limit.
  intel: (m, q) => (m.kind === 'rate' ? ['-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : ['-global_quality', q, ...(m.most ? ['-b:v', `${Math.round(m.most * 0.9)}k`, '-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`] : [])]),
  amd: (m, q) => (m.kind === 'rate' ? ['-rc', 'vbr_peak', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : m.most ? ['-rc', 'qvbr', '-qvbr_quality_level', q, '-b:v', `${Math.round(m.most * 0.9)}k`, '-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`]
      : ['-rc', 'cqp', '-qp_i', q, '-qp_p', q]),
  vaapi: (m, q) => (m.kind === 'rate' ? ['-rc_mode', 'VBR', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`, '-bufsize', `${m.buffer}k`]
    : m.most ? ['-rc_mode', 'QVBR', '-global_quality', q, '-b:v', `${Math.round(m.most * 0.9)}k`, '-maxrate', `${m.most}k`, '-bufsize', `${2 * m.most}k`]
      : ['-rc_mode', 'CQP', '-global_quality', q]),
  // Only Apple's own chips know a quality. On the others the trial fails and a data rate is taken.
  apple: (m, q) => (m.kind === 'rate' ? ['-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`] : ['-q:v', q, ...(m.most ? ['-maxrate', `${m.most}k`] : [])]),
  rockchip: (m, q) => (m.kind === 'rate' ? ['-rc_mode', 'VBR', '-b:v', `${m.rate}k`, '-maxrate', `${m.peak}k`]
    : ['-rc_mode', 'CQP', '-qp_init', q, '-qp_max', String(Math.min(51, Number(q) + 8)), '-qp_min', String(Math.max(0, Number(q) - 8))]),
};
const SPEED = { nvidia: '-preset', processor: '-preset', intel: '-preset', amd: '-quality', vaapi: '-compression_level' };
const KEY = { nvidia: ['-forced-idr', '1'], intel: ['-forced_idr', '1'], amd: ['-forced_idr', '1'], vaapi: ['-idr_interval', '0'] };
const PROFILE = { h264: () => 'high', hevc: (ten) => (ten ? 'main10' : 'main') };

const pixels = (maker, ten) => (['nvidia', 'processor'].includes(maker) ? (ten ? (maker === 'nvidia' ? 'p010le' : 'yuv420p10le') : 'yuv420p') : ten ? 'p010le' : 'nv12');

// The filters end with the pixels the encoder wants. VAAPI wants the picture on the card.
const lastFilters = (maker, ten) => [`format=${pixels(maker, ten)}`, ...(maker === 'vaapi' ? ['hwupload'] : [])];

// Everything behind "-c:v". plan is what "Plan the picture" wrote, choice what "Choose the encoder" found.
const encoderArgs = (choice, plan, set) => {
  const { maker } = choice;
  const format = plan.codec;
  const at = `${maker}_${format}`;
  let extra = words(set[`extra_${at}`]);
  const speed = set[`speed_${at}`];
  if (choice.withoutB) extra = extra.filter((x, i) => x !== '-bf' && extra[i - 1] !== '-bf');
  let { mode } = plan;
  if (choice.onlyRate && mode.kind === 'quality') mode = { kind: 'rate', rate: Math.round((mode.most || 8000) / 2), peak: mode.most || 8000, buffer: 2 * (mode.most || 8000) };
  const rate = RATE[maker](choice.noLimit ? { ...mode, most: null } : mode, String(set[`quality_${at}`]), format);
  const profile = PROFILE[format] && !(maker === 'rockchip' && plan.ten) ? ['-profile:v', PROFILE[format](plan.ten)] : [];
  return [encoderName(maker, format), ...(speed && SPEED[maker] ? [SPEED[maker], speed] : []), ...rate, ...extra, ...profile, ...(KEY[maker] || []),
    '-g', String(Math.max(1, Math.round(plan.fps * set.key_frame_every))), '-force_key_frames', `expr:gte(t,n_forced*${set.key_frame_every})`,
    ...(plan.keepHdr ? ['-color_primaries', plan.colours.color_primaries || 'bt2020', '-color_trc', plan.colours.color_transfer || 'smpte2084', '-colorspace', plan.colours.color_space || 'bt2020nc'] : [])];
};

const DEVICES = () => { try { return fs.readdirSync('/dev/dri').filter((d) => d.startsWith('renderD')).map((d) => `/dev/dri/${d}`); } catch (e) { return []; } };

// One second of a moving picture in the size of the result, with everything the real encode will use.
const trySecond = async (args, choice, plan, set) => {
  const list = [...(choice.device ? ['-vaapi_device', choice.device] : []), '-f', 'lavfi', '-i', `testsrc2=s=${plan.width}x${plan.height}:r=25:d=1`,
    '-vf', lastFilters(choice.maker, plan.ten).join(','), '-c:v', ...encoderArgs(choice, plan, set), '-f', 'null', '-'];
  return run(args, 0, list, { quiet: true, limit: 60 }).then(() => '', (e) => e.message.split(' | ')[0].slice(0, 200));
};

// The ways to try one maker: as set, then without what older cards do not know.
const ways = (maker, plan) => {
  const devices = maker === 'vaapi' ? DEVICES() : [undefined];
  const more = { nvidia: [{ withoutB: true }], amd: [{ withoutB: true }], vaapi: [{ noLimit: true }], apple: [{ onlyRate: true }] }[maker] || [];
  return devices.flatMap((device) => [{}, ...(plan.mode.kind === 'rate' ? more.filter((m) => m.withoutB) : more)].map((m) => ({ maker, ...(device ? { device } : {}), ...m })));
};

// The maker works with the values it came with, but not with yours: then a value is wrong, and nothing else should be tried.
const blameValues = async (args, choice, plan, set) => {
  const at = `${choice.maker}_${plan.codec}`;
  const [quality, speed, extra] = TUNING[choice.maker][plan.codec];
  const names = Object.entries({ quality, speed, extra }).filter(([k, v]) => String(set[`${k}_${at}`]) !== v);
  if (!names.length) return;
  const error = await trySecond(args, choice, plan, set);
  if (!error || await trySecond(args, choice, plan, { ...set, [`quality_${at}`]: quality, [`speed_${at}`]: speed, [`extra_${at}`]: extra })) return;
  throw new Error(`${choice.maker} works here, but not with ${names.map(([k]) => `"${k}_${at}" = "${set[`${k}_${at}`]}"`).join(', ')}: ${error}`);
};

const pick = async (args, plan, set, { onlyProcessor }, say, report) => {
  const processor = { maker: 'processor' };
  const gpuWorker = String(args.workerType).includes('gpu');
  if (onlyProcessor || set.encoder === 'processor') { say('Encoder: processor'); return processor; }
  if (!gpuWorker) {
    say(`Encoder: processor, because this is a CPU worker${set.encoder === 'auto' ? '' : `. "${set.encoder}" needs a GPU worker`}`);
    if (set.encoder !== 'auto' && set.encoder_fallback === 'error') throw new Error(`Setting "encoder" is "${set.encoder}", but this is a CPU worker`);
    return processor;
  }
  for (const maker of set.encoder === 'auto' ? CARDS : [set.encoder]) {
    if (!TUNING[maker][plan.codec]) { say(`${maker}: has no ${plan.codec}`); continue; }
    const list = ways(maker, plan);
    if (!list.length) say(`${maker}: no card found`);
    for (const choice of list) {
      const error = await trySecond(args, choice, plan, set);
      if (!error) {
        say(`Encoder: ${maker}${choice.withoutB ? ', without B-frames' : ''}`);
        if (choice.noLimit) report('this card has no quality with a highest rate, so the limit does not hold');
        if (choice.onlyRate) report('this Mac has no quality setting, so a data rate is used');
        return choice;
      }
      say(`${maker} does not work here: ${error}`);
    }
    if (list.length) await blameValues(args, list[0], plan, set);
  }
  if (set.encoder !== 'auto') {
    if (set.encoder_fallback === 'error') throw new Error(`Setting "encoder" is "${set.encoder}", but it does not work here`);
    report(`the encoder ${set.encoder} does not work here, the processor was used`);
  }
  say('Encoder: processor');
  return processor;
};

const chooseEncoder = async (args, plan, set, limits, say, report) => {
  const choice = await pick(args, plan, set, limits, say, report);
  if (choice.maker === 'processor') await blameValues(args, choice, plan, set);
  return choice;
};

const HWACCEL = { nvidia: 'cuda', intel: 'qsv', amd: 'vaapi', vaapi: 'vaapi', apple: 'videotoolbox', rockchip: 'rkmpp', processor: 'auto' };

module.exports = { chooseEncoder, encoderArgs, encoderName, lastFilters, words, trySecond, HWACCEL, CARDS };
},
"./film": function (module, exports, require) {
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
},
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
"./measure": function (module, exports, require) {
// One reading of the film measures all that is needed: loudness, key frames, data rate, interlacing, subtitles.
const fs = require('fs');
const path = require('path');
const { run, hear, heardOf, inputOf, readPackets, note, notedGaps, missingIn, folderFor, STYLED, TEXT } = require('./film');
const { shapeOf, targetChannels } = require('./sound');
const { placeOf } = require('./subtitles');

// ffprobe does not know for every film whether it is interlaced. Then three places of it tell.
const fieldOf = async (args, film, v, say) => {
  if (v.field_order && v.field_order !== 'unknown') return v.field_order;
  if (v.height > 1088 || v.height < 400) return 'progressive';
  const count = { TFF: 0, BFF: 0, Progressive: 0 };
  for (const at of [0.2, 0.5, 0.8]) {
    const text = await run(args, 0, ['-ss', String(Math.floor(film.length * at)), ...inputOf(film), '-map', `0:${v.index}`, '-frames:v', '200',
      '-vf', 'idet', '-f', 'null', '-'], { quiet: true }).catch(() => '');
    // ffmpeg prints an empty table first, so the last one counts.
    const line = (text.match(/Multi frame detection:.*/g) || ['']).pop();
    Object.keys(count).forEach((k) => { count[k] += Number((new RegExp(`${k}:\\s*(\\d+)`).exec(line) || [])[1]) || 0; });
  }
  const fields = count.TFF + count.BFF;
  const field = fields > 4 * count.Progressive && fields > 50 ? (count.TFF >= count.BFF ? 'tt' : 'bb') : 'progressive';
  say(`The film does not say whether it is interlaced. Three places say: ${field === 'progressive' ? 'no' : 'yes'}`);
  return field;
};

// For each sound track: { level, end, gaps }.
const readSound = async (args, film, indexes, set, extra = []) => {
  const list = indexes.flatMap((i) => {
    const s = film.streams.find((x) => x.index === i);
    return ['-map', `0:${i}`, '-af', `${note(i)},${shapeOf(targetChannels(s, set))},${hear(i)}`, '-f', 'null', '-'];
  });
  if (!list.length && !extra.length) return {};
  const cwd = folderFor(args, 'loudness');
  await run(args, film.length, [...inputOf(film), ...list, ...extra], { cwd });
  return Object.fromEntries(indexes.map((i) => [i, { ...heardOf(cwd, i), gaps: notedGaps(cwd, i) }]));
};

// MKV holds a cover as an attached file, and ffmpeg makes one only out of a file.
const saveCovers = async (args, film, tracks, container, report) => {
  const out = [];
  for (const i of container === 'mkv' ? tracks.covers : []) {
    const { codec_name: codec } = film.streams.find((s) => s.index === i);
    const [end, kind] = { mjpeg: ['jpg', 'jpeg'] }[codec] || [codec, codec];
    const file = path.join(folderFor(args, 'read'), `cover${out.length ? out.length + 1 : ''}.${end}`);
    await run(args, 0, [...inputOf(film), '-map', `0:${i}`, '-c', 'copy', '-frames:v', '1', '-f', 'image2', '-update', '1', file], { quiet: true, limit: 600 })
      .then(() => out.push({ file, kind }), () => report('a cover cannot be read and is left out'));
  }
  return out;
};

const TAIL = 10; // seconds that sound or picture may go on alone before anybody asks why
const HEARD = -50; // dB; quieter than that is silence or noise
const BRIGHT = 40; // of 255, and 16 is black. White words on black stay below it

// Which of the two goes on alone, for how long, and is there something to hear or to see? A program cannot tell credits
// from a scene, so a picture is only reported.
const tailOf = async (args, film, tracks, picture, sound) => {
  const end = Math.max(0, ...Object.values(sound).map((s) => s.end));
  if (!end || !(picture.end > 0)) return null;
  if (end - picture.end > TAIL) {
    let level = -Infinity;
    for (const i of tracks.sound) {
      const text = await run(args, 0, ['-ss', String(picture.end), ...inputOf(film), '-map', `0:${i}`, '-af', 'volumedetect', '-f', 'null', '-'], { quiet: true });
      level = Math.max(level, Number((/mean_volume: (-?[\d.]+) dB/.exec(text) || [])[1] || -Infinity));
    }
    return { what: 'sound', seconds: end - picture.end, there: level > HEARD };
  }
  if (picture.end - end > TAIL) {
    const text = await run(args, 0, ['-ss', String(end), '-t', '600', ...inputOf(film), '-map', `0:${tracks.picture}`,
      '-vf', 'fps=1,scale=160:90,format=yuv420p,signalstats,metadata=print:key=lavfi.signalstats.YAVG', '-f', 'null', '-'], { quiet: true });
    const light = [...text.matchAll(/signalstats\.YAVG=([\d.]+)/g)].map((m) => Number(m[1]));
    return { what: 'picture', seconds: picture.end - end, there: light.filter((x) => x > BRIGHT).length > light.length / 4 };
  }
  return null;
};

const measure = async (args, film, tracks, set, container, say, report) => {
  const work = folderFor(args, 'read');
  const v = film.streams.find((s) => s.index === tracks.picture);
  const packets = path.join(work, 'picture.txt');
  const picture = ['-map', `0:${v.index}`, '-c', 'copy', '-f', 'framecrc', packets];
  const subtitles = Object.fromEntries(tracks.subtitles.map((i) => {
    const s = film.streams.find((x) => x.index === i);
    const place = placeOf(s, set, container);
    const text = TEXT.includes(s.codec_name);
    const kind = STYLED.includes(s.codec_name) ? 'ass' : text ? 'srt' : s.codec_name === 'hdmv_pgs_subtitle' ? 'sup' : 'mks';
    const file = path.join(work, `${i}.${kind}`);
    const save = place === 'file' || (kind === 'ass' && place === 'film' && container !== 'mkv');
    const list = path.join(work, `${i}.txt`);
    const out = [...(save ? ['-map', `0:${i}`, '-c', kind === 'srt' ? 'srt' : 'copy', '-f', { mks: 'matroska' }[kind] || kind, file] : []),
      ...(place === 'none' ? [] : ['-map', `0:${i}`, '-c', 'copy', '-f', 'framecrc', list])];
    return [i, { file: save ? file : '', list: place === 'none' ? '' : list, out }];
  }));
  const all = Object.values(subtitles).flatMap((s) => s.out);
  say('Reading the whole film once: loudness, key frames, data rate, subtitles');
  let sound;
  try {
    sound = await readSound(args, film, tracks.sound, set, [...picture, ...all]);
  } catch (e) {
    if (!all.length) throw new Error(`The film cannot be read: ${e.message}`);
    // One bad subtitle must not stop the film. So each one is read alone, to find it.
    say(`Reading failed (${e.message}). Once more, with each subtitle alone`);
    sound = await readSound(args, film, tracks.sound, set, picture).catch((x) => { throw new Error(`The film cannot be read: ${x.message}`); });
    for (const s of Object.values(subtitles)) {
      if (s.out.length) await run(args, film.length, [...inputOf(film), ...s.out]).catch((x) => { s.failed = x.message.slice(0, 200); });
    }
  }
  const read = Object.fromEntries(Object.entries(subtitles).map(([i, s]) => [i, {
    file: s.file, failed: s.failed, count: s.list && !s.failed ? readPackets(s.list).count : undefined }]));
  const p = readPackets(packets, true);
  Object.values(subtitles).filter((s) => s.list).forEach((s) => fs.rmSync(s.list, { force: true }));
  fs.rmSync(packets, { force: true });
  const rate = p.seconds > 0 ? Math.round((p.bytes * 8) / p.seconds / 1000) : 0;
  say(`Longest gap between key frames: ${p.gap.toFixed(1)} s, data rate of the picture: ${rate} kbit/s`);
  // Only what neither the picture nor any sound track has. A picture that stands still has no new frames, but its sound goes on.
  const missing = tracks.sound.length ? missingIn([p.gaps, ...Object.values(sound).map((s) => s.gaps)]) : 0;
  Object.values(sound).forEach((s) => { delete s.gaps; }); // Tdarr copies this at every step
  if (missing) say(`Picture and sound are both missing for ${missing.toFixed(1)} seconds in all`);
  const tail = await tailOf(args, film, tracks, p, sound);
  if (tail) say(`The ${tail.what} goes on alone for ${tail.seconds.toFixed(0)} seconds, ${tail.there ? 'with something in it' : 'silent or dark'}`);
  return { tail, missing, sound, subtitles: read, covers: await saveCovers(args, film, tracks, container, report), picture: { gap: p.gap, end: p.end, rate, bytes: p.bytes, seconds: p.seconds, field: await fieldOf(args, film, v, say) } };
};

module.exports = { measure, readSound };
},
"./picture": function (module, exports, require) {
// Plans the picture: copied or encoded, why, with which filters and how many bits.
const { ending, isPicture, rateOf } = require('./film');

const TONE_MAP = 'tonemapx=tonemap=bt2390:t=bt709:m=bt709:p=bt709:r=tv:format=yuv420p';
// tonemapx has a curve of its own for HLG that makes bright areas too bright. As PQ it comes out like HDR10.
const HLG_TO_PQ = 'zscale=tin=arib-std-b67:min=2020_ncl:pin=2020:rin=tv:t=smpte2084:m=2020_ncl:p=2020:r=tv:npl=1000,format=yuv420p10le';
const WIDE_TO_NORMAL = 'zscale=tin=2020_10:min=2020_ncl:pin=2020:rin=tv:t=709:m=709:p=709:r=tv';
const LIMITS = { '480p': [854, 480], '576p': [1024, 576], '720p': [1280, 720], '1080p': [1920, 1080], '1440p': [2560, 1440], '4k': [3840, 2160] };
const MORE = 8; // some 1080p films are 1088 high

// The class of a size. An odd size counts as the next larger class, so every film has one.
const classOf = (w, h) => {
  const [long, short] = [Math.max(w, h), Math.min(w, h)];
  if (long <= 854 && short <= 480 + MORE) return '480p';
  if (long <= 4096 && short <= 2160 + MORE && (long > 3840 || short > 1440 + MORE)) return '4k';
  return Object.keys(LIMITS).find((c) => long <= LIMITS[c][0] && short <= LIMITS[c][1] + MORE) || '8k';
};

const look = (v) => {
  const side = v.side_data_list || [];
  const dolby = side.find((d) => d.dv_profile !== undefined);
  const hlg = v.color_transfer === 'arib-std-b67';
  const onlyDolby = Boolean(dolby && Number(dolby.dv_bl_signal_compatibility_id || 0) === 0);
  const turned = side.some((d) => Math.abs(Number(d.rotation)) % 180 === 90);
  const [n, d] = String(v.avg_frame_rate || v.r_frame_rate || '25/1').split('/').map(Number);
  return {
    hlg, onlyDolby, dolby: Boolean(dolby), hdr: hlg || v.color_transfer === 'smpte2084' || onlyDolby,
    wide: v.color_primaries === 'bt2020', full: v.color_range === 'pc', ten: /p1[0-6]|10le|12le/.test(String(v.pix_fmt)),
    width: turned ? v.height : v.width, height: turned ? v.width : v.height, fps: n > 0 && d > 0 && n / d < 500 ? n / d : 25,
  };
};

const matches = (list, file, streams) => list.filter((x) => x === ending(file) || x === (streams.find(isPicture) || {}).codec_name);

const planPicture = (v, file, measured, set, say, report) => {
  const f = look(v);
  const h264 = set.codec === 'h264';
  const interlaced = ['tt', 'bb', 'tb', 'bt'].includes(measured.field || v.field_order);
  const own = classOf(f.width, f.height);
  const [L, S] = LIMITS[set.max_size] || [Infinity, Infinity];
  const huge = own === '8k';
  const tooLarge = !(huge && set.above_4k === 'keep the size')
    && (Math.max(f.width, f.height) > L + (L === 3840 ? 256 : 0) || Math.min(f.width, f.height) > S + MORE);
  const by = tooLarge ? Math.min(L / Math.max(f.width, f.height), S / Math.min(f.width, f.height)) : 1;
  const even = (x) => 2 * Math.floor((x * by) / 2 + 0.01);
  const [width, height] = [even(f.width), even(f.height)];
  const size = classOf(width, height);
  // Dolby Vision of the kind that has no normal HDR inside cannot be kept, its colours would be wrong.
  const keepHdr = f.hdr && set.hdr === 'keep HDR' && !f.onlyDolby;
  if (f.hdr && set.hdr === 'keep HDR' && f.onlyDolby) report('this kind of Dolby Vision cannot be kept, the film gets normal colours');
  const rate = measured.rate || 0; // kbit/s
  const most = set[`max_rate_${size === '4k' && keepHdr ? '4k_hdr' : size}`];
  const fixed = set.aim === 'fixed data rate' && !(huge && set.above_4k === 'keep the size') ? set[`rate_${size === '4k' && keepHdr ? '4k_hdr' : size}`] : null;
  const above = rate > 0 && fixed !== null && rate > (fixed * set.rate_limit) / 100;

  const reasons = [];
  const why = (is, text) => { if (is) reasons.push(text); };
  why(v.codec_name !== set.codec, 'format');
  why(h264 ? v.pix_fmt !== 'yuv420p' : !['yuv420p', 'yuv420p10le'].includes(v.pix_fmt), 'colour depth');
  why(v.codec_name === 'h264' && h264 && !/^(constrained )?baseline$|^main$|^high$/i.test(String(v.profile)), 'profile');
  why(v.codec_name === 'h264' && h264 && Math.max(width, height) <= 1920 && Number(v.level) > 42, 'level');
  why(tooLarge, 'size');
  why(f.hdr && !keepHdr, 'HDR');
  why(!f.hdr && f.wide && set.hdr !== 'keep HDR', 'wide colours');
  why(f.full && !f.hdr, 'full range');
  why(interlaced && set.deinterlace !== 'off', 'interlaced');
  if (v.codec_name === set.codec) {
    why(set.max_key_gap !== null && measured.gap > set.max_key_gap, 'key frames');
    why(fixed === null ? most !== null && rate > most : above, 'data rate');
  }
  if (set.picture === 'always' && !reasons.length) reasons.push('set to always');

  const skipped = matches(set.skip_picture, file, [v]);
  const alone = [set.picture === 'never' && 'set to never', skipped.length && `skip_picture has ${skipped[0]}`,
    f.hdr && set.hdr === 'leave the picture alone' && 'it is HDR', reasons.length && fixed !== null && rate > 0 && !above
      && set.below_rate === 'leave the picture alone' && 'it is below the fixed data rate'].filter(Boolean);
  const encode = reasons.length > 0 && !alone.length;
  say(encode ? `The picture is encoded, because of: ${reasons.join(', ')}` : `The picture is copied: ${alone[0] || 'it is fine'}`);
  if (encode && f.dolby && keepHdr) report('the extra layer of Dolby Vision cannot survive a new encode, normal HDR stays');

  const ten = keepHdr || (!h264 && f.ten && !f.hdr);
  const filters = [];
  if (interlaced && set.deinterlace !== 'off') {
    // When ffprobe does not name the field order, the frames do not either.
    const parity = !['tt', 'bb', 'tb', 'bt'].includes(v.field_order) ? `:parity=${['bb', 'bt'].includes(measured.field) ? 'bff' : 'tff'}` : '';
    filters.push(`bwdif=mode=${set.deinterlace === 'smooth' ? 'send_field' : 'send_frame'}${parity}`);
  }
  // Before the colours, because they are much faster on a small picture.
  if (tooLarge) filters.push(`scale=${width}:${height}`);
  else if (width !== f.width || height !== f.height) filters.push(`crop=${width}:${height}:0:0`);
  if (f.hdr && !keepHdr) filters.push(...(f.hlg ? [HLG_TO_PQ, `${TONE_MAP}:apply_dovi=0`] : [TONE_MAP]));
  if (!f.hdr && f.wide && set.hdr !== 'keep HDR') filters.push(WIDE_TO_NORMAL);
  if (f.full && !f.hdr) filters.push('scale=out_range=tv');
  if (set.extra_filter) filters.push(set.extra_filter);

  // Encoding a film again that has the wanted format cannot make it better, so it stays near its own rate.
  const near = v.codec_name === set.codec && rate > 0 && set.own_rate_factor !== null ? Math.round(rate * set.own_rate_factor) : 0;
  let mode;
  if (fixed !== null && above) mode = { kind: 'rate', rate: fixed, peak: Math.round(fixed * set.peak_factor), buffer: Math.round(fixed * set.buffer_factor) };
  else if (near && (most === null || near < most)) mode = { kind: 'rate', rate: near, peak: most || near * 4, buffer: 2 * (most || near * 4) };
  else mode = { kind: 'quality', most };
  return {
    index: v.index, encode, reasons, filters, ten, keepHdr, hdr: f.hdr, width, height, size, mode, codec: encode ? set.codec : v.codec_name,
    // These may not stay as they are: not every player shows them, or not in the right colours.
    must: encode && reasons.some((r) => ['format', 'colour depth', 'profile', 'HDR', 'wide colours'].includes(r)),
    fps: f.fps * (interlaced && set.deinterlace === 'smooth' ? 2 : 1), interlaced: interlaced && !(encode && set.deinterlace !== 'off'),
    // An encoder sets its key frames in time, but a hole in the recording makes a gap longer.
    maxGap: encode ? Math.max(4 * set.key_frame_every, 8) : null, smallerThan: encode && reasons.join() === 'data rate' ? measured.bytes : 0,
    colours: { color_primaries: v.color_primaries, color_transfer: v.color_transfer, color_space: v.color_space },
  };
};

// The highest data rate that keeps the whole file inside the limit, for a second try. 0 when that is less than the old
// picture has: then a new one would only be worse. The buffer may hold two seconds more than the average.
const rateThatFits = (j, set) => {
  const { film, plan: { picture, sound }, measured } = j;
  const limit = Math.min(...[set.live_size_limit, set.max_file_size].filter((x) => x !== null));
  const all = (film.size * 8 * limit) / 100 / film.length / 1000;
  const heard = sound.reduce((sum, s) => sum + (s.copy ? rateOf(film.streams.find((x) => x.index === s.index)) / 1000 : s.rate), 0);
  const most = (all * 0.95 - heard) * (film.length / (film.length + 2));
  const peak = Math.floor(Math.min(most, picture.mode.most || picture.mode.peak || Infinity));
  const rate = Math.floor(peak * 0.85);
  return rate > measured.picture.rate ? { kind: 'rate', rate, peak, buffer: 2 * peak } : null;
};

module.exports = { rateThatFits, planPicture, classOf, look, matches };
},
"./putback": function (module, exports, require) {
// Asks Sonarr or Radarr to look at the folder again, waits for that, and puts the subtitle files in their place: the
// ones from before and the new ones. It also does all this for files an interrupted job left behind, so it stands at the start of the flow too.
// While the app does not answer, the files stay where they are: put back too early, the app deletes them.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { there, sameState } = require('./film');

const STALE_AFTER = 30 * 60 * 1000; // a job of the other machine needs a few minutes between aside and back
const WAIT_FOR_APP = 10 * 60 * 1000; // the nightly container update restarts the apps

const lastChange = (file) => (fs.existsSync(file) ? fs.statSync(file).ctimeMs : 0);
// So that a power cut leaves no empty file under a finished name.
const sync = (file) => { const h = fs.openSync(file, 'r+'); try { fs.fsyncSync(h); } finally { fs.closeSync(h); } };
const sameContent = (a, b) => { try { return fs.readFileSync(a).equals(fs.readFileSync(b)); } catch (e) { return false; } }; // not ours to read
// A name of at most 255 bytes: the front is cut, whole letters only.
const short = (stem, rest) => {
  const letters = [...stem];
  while (letters.length > 1 && Buffer.byteLength(letters.join('') + rest) > 255) letters.pop();
  return letters.join('') + rest;
};
const sleep = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

// The only place that holds the app's key. No error text of fetch leaves it, and a redirect is not followed,
// so neither the key nor an address can get into the job report.
// Tdarr hides the key as well, because the variable's name ends in api_key.
// The address may be several, with a space between: a helper on another computer does not know the names inside Docker.
// They are tried in this order, and a refusal by one counts only when no other answers.
const ask = async (app, shared, what, body) => {
  let error;
  for (const address of String(shared[`${app}_url`]).split(/[\s,]+/).filter(Boolean)) {
    try {
      const answer = await fetch(`${address.replace(/\/+$/, '')}/api/v3/${what}`, {
        method: body ? 'POST' : 'GET',
        headers: { 'X-Api-Key': String(shared[`${app}_api_key`]), 'Content-Type': 'application/json' },
        body: body && JSON.stringify(body),
        redirect: 'error',
        signal: AbortSignal.timeout(60000),
      });
      if (answer.ok) return await answer.json();
      error = new Error(`${app} answers with status ${answer.status}`);
      error.final = [401, 403, 404].includes(answer.status);
    } catch (e) { /* the next address, or the error below */ }
  }
  throw error || new Error(`${app} does not answer`);
};

// How many folders in a row, upwards from the title's own, the app's path of a title has in common with ours.
// The app has the library under another path, and two titles can have folders of the same name.
const fit = (folders, title) => {
  const theirs = String(title).split(/[\\/]/).filter(Boolean).reverse();
  return Math.max(...folders.slice(1).map((_, i) => { // the first one is the library, never a title
    const ours = folders.slice(0, i + 2).reverse();
    const differs = theirs.findIndex((name, k) => name !== ours[k]);
    return differs < 0 ? theirs.length : differs;
  }));
};

// Only the files of this job are worth waiting for an app that does not answer; others get one try.
const rescan = async (args, note, library, patient) => {
  const { app } = note;
  const shared = args.userVariables.global || {};
  const until = Date.now() + (args.waitForApp || WAIT_FOR_APP);
  const folders = [path.basename(library), ...note.folder.split(path.sep)];
  const kind = app === 'sonarr' ? 'series' : 'movie';
  let command;
  let old = false;
  for (;;) {
    // Tdarr can cancel a worker whose percentage stands still for five minutes, and this may take ten.
    args.updateWorker({ percentage: Math.min(99, 100 - ((until - Date.now()) / (args.waitForApp || WAIT_FOR_APP)) * 100) });
    try {
      if (!command) {
        const all = await ask(app, shared, kind);
        const [mine] = all.map((x) => ({ id: x.id, fit: fit(folders, x.path) }))
          .filter((x) => x.fit > 0).sort((a, b) => b.fit - a.fit);
        if (!mine) {
          args.jobLog(`REPORT: ${app} does not know this folder, so nobody asked it to look: ${note.folder}`);
          return;
        }
        command = await ask(app, shared, 'command', app === 'sonarr'
          ? { name: 'RescanSeries', seriesId: mine.id } : { name: 'RescanMovie', movieId: mine.id });
        // A command that runs already is handed out again. It may have read the folder before our film was in it.
        old = old === false && command.status !== 'queued';
      }
      const { status } = await ask(app, shared, `command/${command.id}`);
      if (status === 'completed' && old) {
        command = undefined;
        old = null; // once more, and that one began after our film was there
        continue;
      }
      if (status === 'completed') {
        args.jobLog(`${app} has looked at the folder again`);
        return;
      }
      if (['failed', 'aborted', 'cancelled', 'orphaned'].includes(status)) {
        command = undefined;
        throw new Error(`${app} could not look at the folder`);
      }
    } catch (e) {
      if (e.final || !patient || Date.now() > until) throw e;
      args.jobLog(`${e.message}, trying again`);
      await sleep(Math.min(15000, args.waitForApp || 15000));
    }
    if (Date.now() > until) throw new Error(`${app} did not finish in time`);
    await sleep(1000); // short, so that Bazarr does not start to search for the files meanwhile
  }
};

// Gives a file its place in one step. False if the name is taken, also if that happened just now.
const settle = (from, to) => {
  try {
    fs.linkSync(from, to);
  } catch (e) {
    if (e.code === 'EEXIST') return false;
    if (e.code === 'ENOENT') throw e;
    if (there(to)) return false;
    fs.renameSync(from, to); // a drive without links
    return true;
  }
  fs.rmSync(from, { force: true });
  return true;
};

// A new file beside others, never over one. The same content is there already, or it gets a number.
const putNew = (from, folder, name, part = path.join(folder, `.${crypto.randomBytes(6).toString('hex')}.part`)) => {
  fs.mkdirSync(folder, { recursive: true });
  const { name: stem, ext } = path.parse(name);
  for (let i = 1; i < 50; i += 1) {
    const target = path.join(folder, i === 1 ? name : short(stem, `.${i}${ext}`));
    if (!there(target)) {
      try { fs.copyFileSync(from, part); sync(part); if (settle(part, target)) return path.basename(target); } finally { fs.rmSync(part, { force: true }); }
    }
    if (sameContent(from, target)) return path.basename(target);
  }
  throw new Error(`No free name for ${name}`);
};

// Moves a file back to its place and tells its name there. One that came in the meantime stays, and ours gets a name of its own beside it.
const putBack = (args, from, folder, name, stem) => {
  if (!there(from)) return name; // an earlier job was interrupted after this one
  const names = [name, short(stem, `.earlier${name.slice(stem.length)}`)];
  for (let i = 2; i < 20; i += 1) names.push(short(stem, `.earlier${i}${name.slice(stem.length)}`));
  let free;
  try {
    free = names.find((n) => {
      const to = path.join(folder, n);
      if (settle(from, to)) return true;
      if (!sameContent(from, to)) return false;
      fs.rmSync(from); // it is there already
      return true;
    });
  } catch (e) {
    if (e.code !== 'ENOENT' || there(from)) throw e; // otherwise another job has put it back
    return name;
  }
  if (!free) throw new Error('No free name for a subtitle file');
  if (free !== name) args.jobLog(`REPORT: a new subtitle file came meanwhile, the earlier one is now ${free}`);
  return free;
};

// Finishes what a job began to save: its own, or one that was cut off anywhere between "aside" and "back".
const finish = async (args, library, place, mine) => {
  const noteFile = path.join(place, 'note.json');
  // A note of the first version knows no new files, no copy and no source.
  const note = { fresh: [], copy: '.tdarr-none.tmp', source: 'unknown', ...JSON.parse(fs.readFileSync(noteFile, 'utf8')) };
  const folder = path.join(library, note.folder);
  const at = (name) => path.join(folder, name);
  const original = at(note.original);
  const result = at(note.result);
  const target = note.subtitles ? path.join(note.subtitles, note.folder) : folder;
  const part = path.join(target, `${path.parse(note.copy).name}.part`);
  [at(note.copy), part].forEach((f) => fs.rmSync(f, { force: true })); // unfinished copies
  if (result !== original && there(original) && there(result) && !there(result).size) fs.rmSync(result); // its name, taken but not filled yet
  const saved = there(result) && there(result).size === note.size && !sameState(result, note.source);
  if (saved && result !== original && there(original)) {
    if (sameState(original, note.source)) {
      fs.rmSync(original);
      args.jobLog('REPORT: an interrupted job had saved the new film, but the old one was still beside it. It is removed now');
    } else args.jobLog(`REPORT: a newer version of ${note.original} came beside ${note.result}. Keep one of the two`);
  }
  // Only then the original stayed, with its own subtitles in it. In any doubt the new files are kept.
  const stayed = there(original) && (sameState(original, note.source) || (result !== original && !there(result)));
  if (!there(original) && note.app !== 'none') await rescan(args, note, library, mine);
  if (!there(folder)) {
    args.jobLog('REPORT: the folder of these subtitle files is gone, they stay aside');
    return [];
  }
  const placed = note.files.map((f) => at(putBack(args, path.join(place, f.as), folder, f.name, path.parse(note.original).name)));
  // Counted on the disk, not in the note.
  const found = placed.filter(there).length;
  args.jobLog(`${found} subtitle files are back`);
  if (found < placed.length && !mine) args.jobLog(`REPORT: ${placed.length - found} of ${placed.length} subtitle files of an interrupted job are gone`);
  note.fresh.forEach((f) => {
    const from = path.join(place, f.as);
    if (!there(from)) return;
    if (!stayed) {
      if (note.subtitles && !there(note.subtitles)) throw new Error(`The folder ${note.subtitles} is not there`);
      const name = putNew(from, target, f.name, part);
      args.jobLog(saved ? `New subtitle file: ${name}` : `REPORT: the film of this subtitle file got another name or was changed since. Look whether they still belong together: ${name}`);
    }
    fs.rmSync(from);
  });
  const more = fs.readdirSync(place).filter((n) => !['note.json', 'note.part'].includes(n));
  if (more.length) {
    args.jobLog(`REPORT: ${more.length} files in .tdarr-aside are not in their note, so they stay there`);
    return placed;
  }
  fs.unlinkSync(noteFile);
  fs.rmdirSync(place);
  return placed;
};

const list = (folder) => {
  try {
    return fs.readdirSync(folder);
  } catch (e) {
    return []; // not a folder, not ours to read, or gone since
  }
};

const putBackAll = async (args, user) => {
  const libraries = path.dirname(args.librarySettings.folder);
  const current = path.relative(libraries, args.originalLibraryFile._id);
  const staleAfter = args.staleAfter || STALE_AFTER;
  let failure;
  for (const library of list(libraries).map((n) => path.join(libraries, n))) {
    const aside = path.join(library, '.tdarr-aside');
    for (const id of list(aside)) {
      let place = path.join(aside, id);
      const mine = id === user.aside;
      try {
        const noteFile = path.join(place, 'note.json');
        if (!fs.existsSync(noteFile)) {
          // The note comes before the first file is moved, so only copies are in here.
          if (Date.now() - fs.statSync(place).mtimeMs > staleAfter) {
            list(place).filter((n) => /^(note\.part|n\d+)$/.test(n)).forEach((n) => fs.rmSync(path.join(place, n)));
            fs.rmdirSync(place);
          }
          continue;
        }
        const note = JSON.parse(fs.readFileSync(noteFile, 'utf8'));
        const same = path.relative(libraries, path.join(library, note.folder, note.original)) === current
          || path.relative(libraries, path.join(library, note.folder, note.result)) === current;
        if (mine && user.asideFailed) continue; // already tried in this job
        // A large result takes a while to copy, so the job counts as alive while Tdarr's copy still grows.
        const alive = Math.max(note.since || 0, ...[note.copy, note.result].filter(Boolean)
          .map((f) => lastChange(path.join(library, note.folder, f))));
        if (!mine && !same && Date.now() - alive < staleAfter) continue;
        if (!mine) {
          args.jobLog('Found subtitle files that an interrupted job left behind');
          // Under a new name only this job has them. If the other one lives after all, it finds its note gone and stops.
          place = path.join(aside, crypto.randomBytes(8).toString('hex'));
          fs.renameSync(path.join(aside, id), place);
        }
        const placed = await finish(args, library, place, mine);
        if (mine) user.placed = placed;
      } catch (e) {
        if (e.code === 'ENOENT' && !fs.existsSync(path.join(place, 'note.json'))) {
          args.jobLog('Another job was quicker and has put these files back');
        } else if (mine) {
          user.asideFailed = 'yes';
          failure = e;
        } else {
          args.jobLog(`REPORT: left-behind subtitle files stay aside for now: ${e.message}`);
        }
      }
    }
    if (fs.existsSync(aside) && !list(aside).length) {
      try { fs.rmdirSync(aside); } catch (e) { /* another job just began to use it */ }
    }
  }
  if (failure) throw new Error(`The subtitle files stay aside until a later job can put them back: ${failure.message}`);
};

module.exports = { putBackAll, putNew, sync };
},
"./rule": function (module, exports, require) {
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
},
"./sound": function (module, exports, require) {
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
},
"./steps": function (module, exports, require) {
// What each block of flow 2 does. The blocks share one notebook, args.variables.jelly, because Tdarr hands only variables on.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { readAll, TRIES } = require('./settings');
const { MARK, TEXT, probe, tag, run, there, stateOf, sameState, nameBeside, isPicture, titleOf, ending, folderFor, inputOf, seconds } = require('./film');
const { choose, lookAlike } = require('./tracks');
const { containerFor, holds, isMp4 } = require('./container');
const { measure, readSound } = require('./measure');
const { planSound } = require('./sound');
const { planSubtitles } = require('./subtitles');
const { planPicture, rateThatFits, matches } = require('./picture');
const { chooseEncoder } = require('./encoders');
const { mayStay, writeCommand, containerNow } = require('./command');
const { tryCommand } = require('./trial');
const { checkResult } = require('./check');
const { putBackAll, putNew, sync } = require('./putback');
const { SUBTITLE, misses, dropped } = require('./rule');

// The number of what stands in the notebook. It goes up when a block needs something there that an older one does not write.
// After an update a film that is on its way goes on with the new blocks, in the middle.
const LAYOUT = 2;

// The notebook, the settings, and the two ways to speak: say is for the report's body, report for what you should read.
const open = (args, stage) => {
  const j = args.variables.jelly || {};
  args.variables.jelly = j;
  if (stage) j.stage = stage;
  if (stage === 'look') j.layout = LAYOUT;
  j.mixed = j.layout !== LAYOUT;
  // Not in "back": there the new film is in its place already, and what is left to do stands in a note on the disk.
  if (j.mixed && stage && stage !== 'back') throw new Error('The blocks were updated while this film was on its way');
  args.variables.user = args.variables.user || {};
  j.reports = j.reports || [];
  const say = (text) => args.jobLog(text);
  const report = (text) => { if (!j.reports.includes(text)) { j.reports.push(text); args.jobLog(`REPORT: ${text}`); } };
  const set = readAll(args.variables.user, (args.userVariables || {}).global || {});
  const go = (outputNumber = 1, file = args.inputFileObj) => ({ outputFileObj: file, outputNumber, variables: args.variables });
  return { j, set, say, report, go, user: args.variables.user };
};
// All that matters once more, near the end of the report.
const sum = (args, j, end) => {
  args.jobLog(`===== ${end} =====`);
  (j.reports || []).forEach((r) => args.jobLog(`REPORT: ${r}`));
};
// "Put back" is older than this flow and writes its report lines itself. So they are collected on the way.
const putBackFor = (args, j, report) => putBackAll({ ...args, jobLog: (t) => (String(t).startsWith('REPORT: ') ? report(t.slice(8)) : args.jobLog(t)) }, j);
const insideLibrary = (args) => path.relative(args.librarySettings.folder, path.dirname(args.originalLibraryFile._id));
const stemOf = (file) => path.parse(file).name;

const look = async (args) => {
  args.variables.jelly = undefined; // a new job, nothing of an older one counts
  const { j, set, say, report, go } = open(args, 'look');
  const file = args.inputFileObj._id;
  const original = args.originalLibraryFile._id;
  // First, because this may be the very film whose subtitle files an interrupted job left behind.
  if (!set.keep_original) await putBackFor(args, j, report);
  noCaptionCheck(args);
  if (!there(original)) throw new Error('An interrupted job has saved this film already. Its new file comes with the next scan');
  checkFolders(args, set);
  const film = probe(args, file);
  if (!film.streams.some(isPicture)) throw new Error('The film has no picture');
  const skip = matches(set.skip_film, original, film.streams)[0];
  if (skip) { say(`Left alone: skip_film has ${skip}`); return go(2, args.originalLibraryFile); }
  const old = file === original ? film : probe(args, original);
  if (tag(old.format, 'comment') === MARK && !set.redo) {
    const bad = misses(old, set);
    if (!bad.length) {
      say('This flow has made the film. Nothing to do. To convert it once more, set "redo" or remove its comment');
      if (!set.keep_original) dropOthers(args, set, original, say, report);
      return go(2, args.originalLibraryFile);
    }
    report(`this flow has made the film, but it is not as it must be: ${bad.join(', ')}. So it is converted again`);
  }
  if (set.overruled.length) report(`always_mp4 is on, so these settings do not count: ${set.overruled.join(', ')}`);
  // Only what the later steps need: Tdarr copies this notebook at every step.
  const slim = (s) => { const { index, codec_name, codec_type, profile, width, height, pix_fmt, level, field_order, color_range, color_space, color_transfer, color_primaries, r_frame_rate, avg_frame_rate, sample_rate, channels, bit_rate, duration, disposition, tags, side_data_list } = s; return { index, codec_name, codec_type, profile, width, height, pix_fmt, level, field_order, color_range, color_space, color_transfer, color_primaries, r_frame_rate, avg_frame_rate, sample_rate, channels, bit_rate, duration, disposition, tags, side_data_list }; };
  j.film = { ...film, streams: film.streams.map(slim), chapters: film.chapters.map(() => 1), format: { tags: film.format.tags, format_name: film.format.format_name } };
  j.source = stateOf(original);
  j.date = fs.statSync(original).mtimeMs;
  args.variables.user.keep_original = String(set.keep_original); // a stock block asks for it
  j.container = containerFor(set, file, report);
  j.way = {};
  j.used = [];
  j.files = [];
  if (!set.keep_original) nameBeside(original, `${stemOf(file)}.${j.container}`);
  if (ending(file) === 'iso') throw new Error('A disc image is no film file');
  say(`${film.streams.length} tracks, ${(film.length / 60).toFixed(1)} minutes, ${(film.size / 1048576).toFixed(0)} MB`);
  return go(1);
};

// Which tracks are there twice, bit for bit. The film is read for that only if two look the same.
const findDoubles = async (args, film, say) => {
  const pairs = lookAlike(film.streams);
  if (!pairs.length) return [];
  const all = [...new Set(pairs.flat())];
  const list = path.join(folderFor(args, 'read'), 'twice.txt');
  say(`These tracks look the same, so they are compared: ${all.join(', ')}`);
  await run(args, film.length, [...inputOf(film), ...all.flatMap((i) => ['-map', `0:${i}`]), '-c', 'copy', '-f', 'streamhash', '-hash', 'md5', list]);
  const hashes = fs.readFileSync(list, 'utf8').trim().split('\n').map((l) => l.split('=').pop());
  const doubles = pairs.filter(([a, b]) => hashes[all.indexOf(a)] === hashes[all.indexOf(b)]);
  doubles.forEach(([a, b]) => say(`Track ${a} is the same as track ${b} and is left out`));
  return [...new Set(doubles.map(([a]) => a))];
};

// A source that cannot become a good film. It is not converted: the job fails, and the original stays until a better one is there.
const broken = (args, j, set, text, report) => {
  j.broken = true;
  const film = args.originalLibraryFile._id;
  if (byHand(args, set, film)) inList(args, set, 'broken-files.txt', film, `${text}. ${set.app === 'none' ? 'It is a video' : 'It is an extra'}, no app can search for a new one`, report);
  throw new Error(`BROKEN: ${text}`);
};

// Sonarr and Radarr know only episodes and films. Their extras, and the videos of the other libraries, are left to the user.
const byHand = (args, set, film) => {
  const [, ...folders] = path.relative(args.librarySettings.folder, path.dirname(film)).split(path.sep);
  return set.app === 'none' || folders.some((f) => !/^(season|staffel|specials?|s)[ ._-]*\d*$/i.test(f))
    || (set.app === 'sonarr' && !/s\d+[ ._-]*e\d+|\d+x\d+|\d{4}[ ._-]\d\d[ ._-]\d\d/i.test(path.basename(film)));
};

// One line for each film in a list of the review folder. The user may delete lines, or the whole list.
const inList = (args, set, name, film, text, report) => {
  if (set.keep_original || !set.review_folder) return;
  const list = path.join(set.review_folder, name);
  const line = `${path.join(path.basename(args.librarySettings.folder), path.relative(args.librarySettings.folder, film))}: ${text}\n`;
  try { if (!there(list) || !fs.readFileSync(list, 'utf8').includes(line)) fs.appendFileSync(list, line); } catch (e) { report(`the list ${name} cannot be written: ${e.code}`); }
};

const tracks = async (args) => {
  const { j, set, say, report, go } = open(args, 'tracks');
  j.tracks = choose(j.film.streams, set, say, report, set.remove_duplicates ? await findDoubles(args, j.film, say) : []);
  say(`Sound tracks: ${j.tracks.sound.join(', ') || 'none'}. Subtitles: ${j.tracks.subtitles.join(', ') || 'none'}`);
  if (set.needs_sound && !j.tracks.sound.length) broken(args, j, set, 'the film has no sound', report);
  return go();
};

const measureFilm = async (args) => {
  const { j, set, say, report, go } = open(args, 'measure');
  j.measured = await measure(args, j.film, j.tracks, set, j.container, say, report);
  if (!(j.film.length > 0)) { // some files do not say it, and then a result that is too short would not be noticed
    j.film.length = j.measured.picture.seconds;
    say(`The film does not say how long it is. Measured: ${j.film.length.toFixed(1)} seconds`);
    if (!(j.film.length > 0)) throw new Error('The length of the film cannot be measured');
  }
  const { tail, missing, sound: heard } = j.measured;
  // A download that was cut off still says its full length. One with jumps in its time stamps would play with gaps.
  const said = Math.max(...[j.tracks.picture, ...j.tracks.sound].map((i) => seconds(j.film.streams.find((s) => s.index === i)))) || j.film.length;
  const real = Math.max(j.measured.picture.end, ...Object.values(heard).map((s) => s.end));
  if (set.max_length !== null && Math.abs(said - real) > Math.max(5, said / 100)) broken(args, j, set, `it says it is ${Math.round(said)} seconds long, but its content is ${Math.round(real)} seconds long`, report);
  if (set.max_missing !== null && missing >= set.max_missing) broken(args, j, set, `${Math.round(missing)} seconds of it are missing in the middle, picture and sound`, report);
  if (set.needs_sound && Object.values(heard).every((s) => s.level <= -70)) broken(args, j, set, 'its sound is silent from beginning to end', report);
  if (set.needs_sound && tail && tail.there && tail.what === 'sound') broken(args, j, set, `the sound goes on for ${Math.round(tail.seconds)} seconds after the picture has ended`, report);
  return go();
};

const sound = async (args) => {
  const { j, set, say, report, go } = open(args, 'plan');
  j.plan = { sound: planSound(j.film.streams, j.tracks.sound, j.measured.sound, set, j.container, say, report) };
  return go();
};

const subtitles = async (args) => {
  const { j, set, say, report, go } = open(args, 'plan');
  j.plan.subtitles = planSubtitles(j.film.streams, j.tracks.subtitles, j.measured.subtitles, set, j.container, stemOf(j.film.path), say, report);
  j.files = j.plan.subtitles.filter((s) => s.place === 'file').map((s) => ({ from: s.file, name: s.name }));
  j.planned = j.files;
  return go();
};

// Is the film already as it would become? Then nothing is written at all.
const fine = (j, set) => {
  const { film, plan } = j;
  const kept = [j.tracks.picture, ...j.tracks.sound, ...j.tracks.subtitles, ...j.tracks.covers];
  const there = film.streams.filter((s) => ['video', 'audio', 'subtitle'].includes(s.codec_type)).map((s) => s.index);
  const byType = (list) => ['video', 'audio', 'subtitle'].map((t) => list.filter((i) => film.streams.find((s) => s.index === i).codec_type === t).join()).join('|');
  const more = j.container === 'mkv' && ((!set.keep_fonts && j.tracks.fonts.length) || (!set.keep_data && j.tracks.data.length));
  return !misses(film, set).length && !plan.picture.encode && ending(film.path) === j.container && !j.files.length && !more
    && plan.sound.every((s) => s.copy && s.title === s.hadTitle.replace(/^SoundHandler$/, '')) && plan.subtitles.every((s) => s.how === 'copy')
    && plan.subtitles.length === j.tracks.subtitles.length && byType(kept) === byType(there)
    && !(set.clean_titles && (tag(film.format, 'title') || film.streams.some((s) => isPicture(s) && titleOf(s))));
};

const picture = async (args) => {
  const { j, set, say, report, go } = open(args, 'plan');
  j.plan.picture = planPicture(j.film.streams.find((s) => s.index === j.tracks.picture), j.film.path, j.measured.picture, set, say, report);
  if (!j.plan.picture.encode && !holds(j.container, 'video', j.plan.picture.codec)) {
    report(`${j.container} cannot hold the old picture (${j.plan.picture.codec}), so the film keeps the file type ${containerNow(j)}`);
  }
  if (fine(j, set) && args.inputFileObj._id === args.originalLibraryFile._id) {
    say('The film is fine as it is. Nothing to do');
    if (!set.keep_original) dropOthers(args, set, args.originalLibraryFile._id, say, report);
    noteTail(args, j, set, args.originalLibraryFile._id, report);
    sum(args, j, 'The film was good already and stays as it is');
    return go(1);
  }
  return go(2);
};

const encoder = async (args) => {
  const { j, set, say, report, go, user } = open(args, 'encoder');
  // Tdarr's block behind this one watches the size. It has only fixed fields, so the values go there as variables.
  const watched = set.live_size_limit !== null && !j.anySize && j.plan.picture.encode && !j.way.oldPicture && !j.way.finished;
  user.watch_limit = watched ? String(set.live_size_limit) : '999999999';
  user.watch_wait = String(set.live_size_wait);
  if (!j.plan.picture.encode || j.way.oldPicture || j.way.finished) {
    say('No encoder is needed, the picture is copied');
    j.encoder = { maker: 'processor' };
    return go();
  }
  j.encoder = await chooseEncoder(args, j.plan.picture, set, { onlyProcessor: Boolean(j.way.processor) }, say, report);
  return go();
};

const command = async (args) => {
  const { j, set, go } = open(args, 'command');
  args.variables.ffmpegCommand = writeCommand(j, set, args.inputFileObj._id);
  return go();
};

const trial = async (args) => {
  const { j, say, report, go } = open(args, 'trial');
  j.hint = '';
  let done;
  try {
    done = await tryCommand(args, args.variables.ffmpegCommand, args.inputFileObj._id, j.film.length, say);
  } catch (e) {
    j.hint = e.hint || '';
    throw e;
  }
  const { leave } = done;
  args.variables.ffmpegCommand = done.command;
  if (leave.covers || leave.titles || leave.subtitles.length) {
    const inCommand = done.command.streams.filter((s) => s.codec_type === 'subtitle').map((s) => s.index);
    const lost = leave.subtitles.map((i) => j.expect.subtitles[inCommand.indexOf(i)]).filter(Boolean);
    const before = j.leaveOut || {};
    j.leaveOut = { covers: before.covers || leave.covers, titles: before.titles || leave.titles, subtitles: [...(before.subtitles || []), ...lost.map((s) => s.index)] };
    j.expect.subtitles = j.expect.subtitles.filter((s) => !lost.includes(s));
    if (leave.covers) report('the cover breaks the film and is left out');
    if (leave.titles) report('a title breaks the film, so the titles stay as they are');
    lost.forEach((s) => report(`subtitle ${s.index}, ${s.language}, breaks the film and is left out`));
  }
  say('The trial of a few seconds worked');
  j.stage = 'encode'; // Tdarr's own block does it, and it cannot say so itself
  return go();
};

// A folder of its own for each film you should look at and for each result of a test: two films can have the same
// name, and a file that is there already must stay. mkdir makes it for one job only, even if two ask at once.
const ownFolder = (args, base) => {
  const { name } = path.parse(args.originalLibraryFile._id);
  const inside = insideLibrary(args);
  const wanted = path.join(base, inside, path.basename(inside) === name ? '' : name);
  fs.mkdirSync(path.dirname(wanted), { recursive: true });
  for (let i = 1; i < 1000; i += 1) {
    const folder = i === 1 ? wanted : `${wanted} ${i}`;
    try { fs.mkdirSync(folder); return folder; } catch (e) { if (e.code !== 'EEXIST') throw e; }
  }
  throw new Error(`No free folder for ${name} in ${base}`);
};

const within = (a, b) => { const way = path.relative(b, a); return way === '' || !(way === '..' || way.startsWith(`..${path.sep}`) || path.isAbsolute(way)); };

// Subtitle files beside the film in a language nobody wants. This is the very last thing: the film is good and in its place, and the
// files that were set aside are counted. After a failed job they are beside the film as before.
const dropOthers = (args, set, film, say, report) => {
  if (set.other_subtitles !== 'delete' || !there(film) || !there(film).size) return;
  const folder = path.dirname(film);
  try {
    const names = dropped(path.basename(film), fs.readdirSync(folder), set.subtitle_languages);
    names.forEach((n) => fs.rmSync(path.join(folder, n)));
    if (names.length) say(`${names.length} subtitle files in other languages are deleted`);
  } catch (e) { report(`subtitle files in other languages stay beside the film: ${e.code || e.message}`); }
};

// A bright picture without sound at the end: credits or a scene, only a person can tell. The film is converted all the same.
const noteTail = (args, j, set, film, report) => {
  const { tail } = j.measured || {};
  if (!tail || !tail.there || tail.what !== 'picture') return;
  const text = `the picture goes on for ${Math.round(tail.seconds)} seconds without sound`;
  report(text);
  inList(args, set, 'picture-without-sound.txt', film, text, report);
};

// A wrong folder is noticed here, before anything is done, and not when the film is finished.
// Tdarr runs this check after the last block, and then it deletes every .srt whose name begins like the film's.
const noCaptionCheck = (args) => {
  if (args.librarySettings.closedCaptionScan) throw new Error('Tdarr\'s caption check is on for this library. It deletes the subtitle files beside a film. Switch off the scan for closed captions in the settings of this library first');
};

const checkFolders = (args, set) => {
  const library = fs.realpathSync(args.librarySettings.folder);
  ['review_folder', 'subtitle_folder', ...(set.keep_original ? ['result_folder'] : [])].filter((k) => set[k]).forEach((k) => {
    const wrong = (why) => { throw new Error(`Setting "${k}" is "${set[k]}". ${why}`); };
    let real;
    try {
      real = fs.realpathSync(set[k]);
      if (!fs.statSync(real).isDirectory()) wrong('That is no folder');
      fs.accessSync(real, fs.constants.W_OK | fs.constants.X_OK);
    } catch (e) {
      if (!e.code) throw e;
      wrong(e.code === 'ENOENT' ? 'This folder is not there. Make it first' : 'This folder cannot be written to');
    }
    if (k !== 'subtitle_folder' && (within(real, library) || within(library, real))) wrong('It must be outside the library, and the library must not be in it');
  });
};

const check = async (args) => {
  const { j, set, say, report, go, user } = open(args, 'check');
  const file = args.inputFileObj._id;
  if (file === j.film.path) throw new Error('There is no new film to check');
  if (ending(file) === 'mkv' && set.mkv_statistics) {
    const { execFileSync } = require('child_process');
    try { execFileSync(args.mkvpropeditPath || 'mkvpropedit', ['--add-track-statistics-tags', file], { stdio: 'pipe' }); say('Track statistics written'); } catch (e) {
      report('the track statistics could not be written, everything else is fine');
    }
  }
  const { wrong, audible } = await checkResult(args, j, set, file, say, report);
  const text = (...kinds) => kinds.flatMap((k) => wrong[k]).join('; ');
  const refuse = (t) => { throw new Error(`The result is refused and the original stays: ${t}`); };
  if (wrong.never.length) refuse(text('never'));
  if (wrong.big.length) {
    j.tooBig = true;
    throw new Error(`The new picture is too large: ${text('big')}`);
  }
  if (wrong.length.length) refuse(text('length')); // the encode lost something, the source is not like that
  const eyes = [];
  if (wrong.small.length) {
    if (!set.review_folder) refuse(text('small'));
    eyes.push(text('small'));
  }
  // Each of these has one cheap cure, once for a film. The picture is copied from this result, never encoded again.
  const cures = ['subtitles', 'loudness', 'sound', 'marks'].filter((k) => wrong[k].length);
  if (cures.length) {
    j.cured = j.cured || [];
    const again = cures.filter((k) => j.cured.includes(k));
    if (again.length) refuse(text(...again));
    j.cured.push(...cures);
    j.cure = { kinds: cures, file };
    throw new Error(`This part is made again, the picture stays: ${text(...cures)}`);
  }
  if (!audible) report('the film has no sound that can be heard');
  const tries = j.used.filter((t) => j.way[{ processor: 'processor', 'new time stamps': 'repaired', 'no subtitles': 'noSubtitles', 'sound as it is': 'keepSound' }[t]] && set.review_tries.includes(t));
  if (tries.length) {
    if (!set.review_folder) refuse(`it was made with the new try "${tries.join(', ')}", and "review_folder" is empty, so you cannot look at it`);
    eyes.push(`made with the new try "${tries.join(', ')}"`);
  }
  if (j.way.oldPicture) report('the new film got too large, so the old picture was kept. Tracks and sound are new');
  if (j.way.oldPicture && j.plan.picture.must && set.review_folder) {
    eyes.push(`the picture is still ${j.film.streams.find((s) => s.index === j.tracks.picture).codec_name}, because every new one got too large. Not every player shows it`);
  }
  // Tdarr's copy block does nothing when the file is there already. So without a folder the result is thrown away.
  user.test_target = set.keep_original && set.result_folder ? ownFolder(args, set.result_folder) : path.dirname(file);
  j.size = fs.statSync(file).size;
  if (eyes.length) {
    eyes.forEach((e) => report(`please look at this film yourself: ${e}. If Tdarr's option "Auto accept successful transcodes" is on, it does not wait for you`));
    // The working folder is gone when you say yes, so the subtitle files wait beside the film.
    j.review = ownFolder(args, set.review_folder);
    user.review_target = j.review;
    j.files = j.files.map((f) => ({ from: path.join(j.review, putNew(f.from, j.review, f.name)), name: f.name }));
    return go(2);
  }
  if (set.keep_original && set.result_folder) j.files.forEach((f) => putNew(f.from, user.test_target, f.name));
  say('The result is good');
  if (set.keep_original) sum(args, j, 'Only a test: the result is good, the original stays');
  return go(1);
};

// Sonarr and Radarr delete every subtitle file they know when its video is gone, and it is when the film gets a new
// name. So the files wait in .tdarr-aside inside the library, with a note that says where they belong. The new subtitle
// files wait there too. The note comes first: whatever stops the job, the next job of any film finishes it.
const aside = async (args) => {
  const { j, set, say, go } = open(args, 'aside');
  const file = args.inputFileObj._id;
  const library = args.librarySettings.folder;
  const original = args.originalLibraryFile._id;
  const folder = path.dirname(original);
  noCaptionCheck(args);
  if (!sameState(original, j.source)) throw new Error('The original changed or went while it was converted. It stays as it is');
  if (fs.statSync(file).size !== j.size) throw new Error('This is not the file that was checked. The original stays as it is');
  j.result = nameBeside(original, file);
  const long = [j.result, ...j.files.map((f) => f.name)].find((n) => Buffer.byteLength(n) > 255);
  if (long) throw new Error(`This name is too long for a file: ${long}`);
  const names = fs.readdirSync(folder).filter((n) => n.startsWith(`${stemOf(original)}.`) && SUBTITLE.test(n));
  const id = crypto.randomBytes(8).toString('hex');
  const spot = path.join(library, '.tdarr-aside', id);
  fs.mkdirSync(spot, { recursive: true });
  j.files.forEach((f, i) => { fs.copyFileSync(f.from, path.join(spot, `n${i}`)); sync(path.join(spot, `n${i}`)); });
  // Paths inside the library only, because another machine has it under another path.
  const note = {
    app: set.app, folder: path.relative(library, folder), original: path.basename(original), result: j.result, copy: `.tdarr-${id}.tmp`, since: Date.now(),
    source: j.source, size: j.size, files: names.map((name, i) => ({ name, as: String(i) })), fresh: j.files.map((f, i) => ({ name: f.name, as: `n${i}` })), subtitles: set.subtitle_folder,
  };
  fs.writeFileSync(path.join(spot, 'note.part'), JSON.stringify(note));
  sync(path.join(spot, 'note.part'));
  fs.renameSync(path.join(spot, 'note.part'), path.join(spot, 'note.json'));
  j.aside = id;
  note.files.forEach((f) => fs.renameSync(path.join(folder, f.name), path.join(spot, f.as)));
  say(`${names.length} subtitle files set aside`);
  return go();
};

// Copies in pieces, so that Tdarr hears how far it is, and returns when the file is really on the disk.
const copyWhole = async (args, from, to) => {
  const { size } = fs.statSync(from);
  const source = await fs.promises.open(from, 'r');
  const target = await fs.promises.open(to, 'wx');
  try {
    const part = Buffer.alloc(8 << 20);
    let done = 0;
    for (let n = (await source.read(part, 0, part.length)).bytesRead; n > 0; n = (await source.read(part, 0, part.length)).bytesRead) {
      for (let at = 0; at < n;) at += (await target.write(part, at, n - at)).bytesWritten;
      done += n;
      args.updateWorker({ percentage: Math.min(99, (done / size) * 100) });
    }
    await target.sync();
  } finally {
    await source.close();
    await target.close();
  }
  if (fs.statSync(to).size !== size) throw new Error('The copy of the new film is not complete');
};

// Tdarr's own block looks at the original only before it copies, which takes minutes, and it overwrites whatever came
// meanwhile. This one copies under a hidden name first, looks then, and takes the name of the result only if it is free.
const replace = async (args) => {
  const { j, set, say, report, go } = open(args, 'replace');
  const original = args.originalLibraryFile._id;
  const folder = path.dirname(original);
  const result = path.join(folder, j.result);
  const copy = path.join(folder, `.tdarr-${j.aside}.tmp`);
  try {
    await copyWhole(args, args.inputFileObj._id, copy);
    // Under the same name Jellyfin reads a file again only when its date moved by more than a second.
    if (set.keep_date) {
      try { fs.utimesSync(copy, new Date(), j.date / 1000 + (result === original ? 2 : 0)); } catch (e) { report(`the date of the source could not be kept: ${e.code}`); }
    }
    if (!there(path.join(args.librarySettings.folder, '.tdarr-aside', j.aside, 'note.json'))) throw new Error('Another job took this one for dead and has tidied up after it. The original stays as it is');
    if (!sameState(original, j.source)) throw new Error('The original changed or went while the new film was copied. It stays as it is');
    if (result === original) fs.renameSync(copy, original); // in one step: there is always a whole film under this name
    else {
      nameBeside(original, result);
      try { fs.linkSync(copy, result); } catch (e) { // one step, and never over another file
        if (e.code === 'EEXIST') throw e;
        fs.closeSync(fs.openSync(result, 'wx')); // a drive without links: of two jobs, only one gets the name
        try { fs.renameSync(copy, result); } catch (error) { fs.rmSync(result, { force: true }); throw error; }
      }
    }
    j.saved = result;
    try { const h = fs.openSync(folder, 'r'); fs.fsyncSync(h); fs.closeSync(h); } catch (e) { /* not every drive can do that */ }
    if (result !== original) {
      if (sameState(original, j.source)) fs.unlinkSync(original);
      else report('a newer version of the original came at the last moment. Both are there now, keep one of the two');
    }
  } catch (e) {
    throw e.code === 'EEXIST' ? new Error(`${j.result} is there already. The original stays as it is`) : e;
  } finally {
    fs.rmSync(copy, { force: true });
  }
  say(`Saved: ${j.result}`);
  return go(1, { _id: result });
};

const back = async (args) => {
  const { j, set, report, go } = open(args, 'back');
  await putBackFor(args, j, report);
  if (!j.saved) throw new Error('The original could not be replaced. It stays as it is');
  // What waited in the review folder is in the library now.
  if (j.review) {
    [path.join(j.review, j.result), ...j.files.map((f) => f.from)].forEach((f) => fs.rmSync(f, { force: true }));
    try { for (let d = j.review; within(d, set.review_folder) && path.relative(d, set.review_folder); d = path.dirname(d)) fs.rmdirSync(d); } catch (e) { /* something else is still in it */ }
  }
  if (j.placed && j.placed.length) {
    await new Promise((resolve) => { setTimeout(resolve, 1500); }); // whoever removes them does it right away
    const lost = j.placed.filter((f) => !there(f)).length;
    j.lost = lost > 0;
    if (lost) throw new Error(`${lost} of ${j.placed.length} subtitle files are not in their place`);
  }
  dropOthers(args, set, j.saved, args.jobLog, report);
  noteTail(args, j, set, j.saved, report);
  if (j.used.length) report(`it took more than one try: ${j.used.join(', ')}`);
  sum(args, j, 'FINISHED');
  return go();
};

// The next way that changes something. order puts the one first that fits the fault.
const nextTry = (j, set, args) => {
  const { hint } = j;
  const text = j.plan.subtitles.filter((s) => s.place === 'film' && !((j.leaveOut || {}).subtitles || []).includes(s.index));
  const encodes = j.plan.picture.encode && !j.way.oldPicture;
  const makesSense = {
    processor: encodes && j.encoder && j.encoder.maker !== 'processor' && hint !== 'sound',
    'new time stamps': !j.repaired,
    'no subtitles': text.length > 0 && !['picture', 'sound'].includes(hint),
    'sound as it is': j.plan.sound.some((s) => !s.copy && mayStay(s, set, containerNow(j))) && hint !== 'picture',
  };
  const order = hint === 'sound' ? ['sound as it is', ...TRIES] : TRIES;
  return j.used.length >= set.tries ? undefined : order.find((t) => makesSense[t] && !j.used.includes(t) && args);
};

// All tracks copied once into a clean file, with new time stamps. The tracks get new numbers.
const repairFilm = async (args, j, say) => {
  const file = path.join(folderFor(args, 'repaired'), `${stemOf(j.film.path)}.mkv`);
  const used = [...new Set([j.tracks.picture, ...j.tracks.sound,
    ...j.plan.subtitles.filter((s) => s.place === 'film' && s.how !== 'plain').map((s) => s.index), ...(isMp4(j.container) ? j.tracks.covers : []), ...j.tracks.fonts,
    ...j.tracks.data.filter((i) => j.film.streams.find((s) => s.index === i).codec_type === 'attachment')])];
  const codec = (i) => (j.film.streams.find((s) => s.index === i).codec_name === 'mov_text' ? 'srt' : 'copy');
  await run(args, j.film.length, ['-fflags', '+genpts', ...inputOf(j.film), ...used.flatMap((i) => ['-map', `0:${i}`]),
    ...used.flatMap((i, k) => [`-c:${k}`, codec(i)]), '-map_chapters', '0', '-avoid_negative_ts', 'make_zero', '-max_muxing_queue_size', '9999', file]);
  j.repaired = { file, index: Object.fromEntries(used.map((i, k) => [i, k])) };
  say('The film was copied into a clean file with new time stamps');
};

const saveText = async (args, j, say, report) => {
  const list = j.plan.subtitles.filter((s) => s.place === 'film' && TEXT.includes(s.codec));
  const work = folderFor(args, 'subtitles');
  j.files = [...j.files];
  for (const s of list) {
    const file = s.how === 'plain' ? s.file : path.join(work, `${s.index}.srt`);
    const error = s.how === 'plain' ? '' : await run(args, j.film.length, [...inputOf(j.film), '-map', `0:${s.index}`, '-c', 'srt', '-f', 'srt', file]).then(() => '', (e) => e.message);
    if (error || !fs.statSync(file).size) report(`subtitle ${s.index}, ${s.language}, is lost: it cannot be read`);
    else {
      const extra = [s.marks.includes('hearing_impaired') && 'sdh', s.marks.includes('forced') && 'forced'].filter(Boolean);
      const name = [stemOf(j.film.path), s.language, ...extra].join('.');
      const same = j.files.filter((f) => f.name.startsWith(`${name}.`)).length;
      j.files.push({ from: file, name: `${name}${same ? `.${same + 1}` : ''}.srt` });
    }
  }
  say(`${list.length} subtitles are saved as files instead`);
};

const again = async (args) => {
  const { j, set, say, report, go } = open(args);
  const { stage } = j;
  const live = args.variables.liveSizeCompare || {};
  const film = () => ({ _id: j.repaired && j.way.repaired ? j.repaired.file : j.film.path });
  const giveUp = (why) => {
    if (j.broken) why = 'It is not converted. The original stays until a better one is there';
    why = j.fault ? why[0].toUpperCase() + why.slice(1) : why;
    const text = [String(j.fault || '').replace(/[.\s]+$/, ''), why].filter(Boolean).join('. ');
    report(text);
    sum(args, j, j.saved ? 'THE NEW FILM IS SAVED, but something is left to do' : 'GIVEN UP, the original stays');
    args.variables.user.fail_reason = text;
    args.variables.flowFailed = true; // so that the next block's error ends the job and is not caught once more
    return go(2, { _id: j.saved || args.originalLibraryFile._id });
  };
  if (j.mixed && !['aside', 'replace', 'back'].includes(stage)) return giveUp('the original stays. Put the film into the queue once more');
  if (['aside', 'replace', 'back'].includes(stage)) {
    if (!j.asideFailed) await putBackFor(args, j, report).catch((e) => report(e.message));
    return giveUp(j.lost ? 'the new film is saved' : j.saved ? 'the new film is saved. The next job of any film does the rest' : 'saving failed');
  }
  const tooBig = j.tooBig || (stage === 'encode' && live.error && live.errorType === 'upperThreshold');
  if (tooBig) {
    j.tooBig = false;
    args.variables.liveSizeCompare = { ...live, error: false, errorType: '' };
    const fits = j.plan.picture.must && !j.lower ? rateThatFits(j, set) : null;
    if (fits) {
      j.lower = true; // once for a film, and every later try keeps it
      j.plan.picture.mode = fits;
      report(`the new film got too large, so the picture was encoded once more, with ${fits.rate} kbit/s and at most ${fits.peak}`);
      return go(1, film());
    }
    if (j.plan.picture.must && set.always_mp4 && !j.anySize) {
      j.anySize = true;
      report(`the new film is larger than the limit. Its old picture may not stay, ${j.plan.picture.reasons.join(', ')}, so the larger film is taken`);
      return go(1, film());
    }
    if (set.too_large === 'leave the original alone') {
      report('the new film gets too large, so the original is left alone, as set');
      sum(args, j, 'The original stays');
      return go(3, args.originalLibraryFile);
    }
    say('Too large. The old picture is kept, and only tracks and sound are new');
    j.way.oldPicture = true;
    j.leaveOut = undefined;
    return go(1, film());
  }
  if (stage === 'check' && j.cure) {
    const { kinds, file } = j.cure;
    j.cure = undefined;
    // The picture comes out of this result. An old picture comes from the film again, that costs nothing.
    if (!j.way.oldPicture && j.plan.picture.encode) j.way.finished = file;
    if (kinds.includes('loudness')) {
      say('Measuring the sound again');
      const level = await readSound(args, j.film, j.tracks.sound, set);
      j.plan.sound = planSound(j.film.streams, j.tracks.sound, level, set, j.container, say, report);
    }
    if (kinds.includes('sound') && j.plan.sound.some((s) => mayStay(s, set, containerNow(j)))) { j.way.keepSound = true; report('a sound track could not be made, so the sound stays as it was'); }
    if (kinds.includes('subtitles')) {
      const work = folderFor(args, 'subtitles');
      for (const s of j.plan.subtitles.filter((x) => x.place === 'film' && TEXT.includes(x.codec) && x.how !== 'plain')) {
        const target = path.join(work, `${s.index}.srt`);
        const bad = await run(args, j.film.length, [...inputOf(j.film), '-map', `0:${s.index}`, '-c', 'srt', '-f', 'srt', target]).then(() => !fs.statSync(target).size, () => true);
        if (bad) { report(`subtitle ${s.index}, ${s.language}, cannot be read and is left out`); s.place = 'none'; } else if (isMp4(j.container)) { s.how = 'plain'; s.file = target; }
      }
    }
    say(`Made again: ${kinds.join(', ')}. The finished picture is copied`);
    return go(1, film());
  }
  if (!['trial', 'encode'].includes(stage)) return giveUp('a new encode would not help');
  if (stage === 'encode' && args.variables.ffmpegCommand && args.variables.ffmpegCommand.init === false) {
    return giveUp('a block of your own behind the encode failed');
  }
  if (j.way.finished) return giveUp('making a part again failed too');
  for (let t = nextTry(j, set, args); t; t = nextTry(j, set, args)) {
    j.used.push(t);
    // What the try before gave up is wanted again.
    j.files = j.planned;
    j.reports = j.reports.filter((r) => !(j.gaveUp || []).includes(r));
    j.gaveUp = [];
    const giveAway = (text) => { report(text); j.gaveUp.push(text); };
    // Each try is another one. Only the processor stays, once the card has failed.
    j.way = { processor: j.used.includes('processor'), oldPicture: j.way.oldPicture };
    say(`New try ${j.used.length} of at most ${set.tries}: ${t}`);
    if (t === 'sound as it is') { j.way.keepSound = true; giveAway('the new sound could not be made, so the sound stays as it was'); }
    if (t === 'no subtitles') {
      j.way.noSubtitles = true;
      giveAway('the film is saved without its subtitles, they stopped it');
      await saveText(args, j, say, giveAway);
    }
    if (t === 'new time stamps') {
      const error = await repairFilm(args, j, say).then(() => '', (e) => e.message);
      if (error) { say(`The film cannot be copied into a clean file: ${error}`); j.repaired = undefined; continue; }
      j.way.repaired = true;
    } else j.repaired = undefined;
    return go(1, film());
  }
  return giveUp(j.used.length ? `all new tries failed: ${j.used.join(', ')}` : 'there is no other way to try');
};

// What a block fails with is what you should read in the end, so it is kept for "Is there another way?".
const steps = { look, tracks, measure: measureFilm, sound, subtitles, picture, encoder, command, try: trial, check, aside, replace, back };
const noted = Object.fromEntries(Object.entries(steps).map(([name, step]) => [name, async (args) => {
  try { return await step(args); } catch (e) {
    args.variables.jelly = args.variables.jelly || {};
    args.variables.jelly.fault = e.message;
    throw e;
  }
}]));

// This one comes after an error, so it must not fail itself: the flow would run in circles.
const safeAgain = async (args) => {
  try {
    const done = await again(args);
    args.variables.jelly.fault = '';
    return done;
  } catch (e) {
    const j = args.variables.jelly || {};
    const text = j.fault || e.message;
    args.variables.user = { ...args.variables.user, fail_reason: text };
    args.variables.flowFailed = true;
    args.jobLog(`REPORT: ${text}`);
    sum(args, { reports: (j.reports || []).filter((x) => x !== text) }, j.saved ? 'THE NEW FILM IS SAVED, but something is left to do' : 'GIVEN UP, the original stays');
    return { outputFileObj: { _id: j.saved || args.originalLibraryFile._id }, outputNumber: 2, variables: args.variables };
  }
};

module.exports = { ...noted, again: safeAgain };
},
"./subtitles": function (module, exports, require) {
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
},
"./tracks": function (module, exports, require) {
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
},
"./trial": function (module, exports, require) {
// Runs the finished command for a few seconds, before the long encode. If it fails, this finds what is guilty.
const path = require('path');
const { run, folderFor } = require('./film');
const { asExecute } = require('./command');

const SECONDS = 5;

const runAt = async (args, command, input, at) => {
  const c = asExecute(command, input);
  const seek = at > 0 ? ['-ss', String(at)] : [];
  const list = c.input.flatMap((a) => (a === '-i' ? [...seek, '-i'] : [a]));
  // Without this ffmpeg goes on after a sound track that cannot be converted at all.
  await run(args, SECONDS, [...list, ...seek, '-i', c.film, ...c.output, '-t', String(SECONDS),
    path.join(folderFor(args, 'trial'), `trial.${command.container}`)], { quiet: true, limit: 1800 });
};
const works = (args, command, input, at) => runAt(args, command, input, at).then(() => '', (e) => e.message || 'failed');

const withOnly = (command, keep) => ({ ...command, streams: command.streams.map((s) => ({ ...s, removed: s.removed || !keep(s) })) });
const isCoverHere = (s) => s.codec_type === 'video' && s.outputArgs.includes('attached_pic');
const withoutTitles = (command) => {
  const strip = (list) => list.filter((a, i) => {
    const pair = (k) => /^-metadata/.test(list[k] || '') && /^(title|handler_name)=/.test(list[k + 1] || '');
    return !pair(i) && !pair(i - 1);
  });
  return { ...command, streams: command.streams.map((s) => ({ ...s, outputArgs: strip(s.outputArgs) })), overallOuputArguments: strip(command.overallOuputArguments) };
};

// Returns the command that works. leave says what had to go; a fault in picture or sound is an error with a hint.
const tryCommand = async (args, command, input, length, say) => {
  const places = [0, ...(length > 6 * SECONDS ? [Math.floor(length / 2)] : [])];
  const leave = { covers: false, titles: false, subtitles: [] };
  let now = command;
  for (const at of places) {
    const test = (c) => works(args, c, input, at);
    const first = await test(now);
    if (!first) continue;
    say(`The trial failed ${at ? `at second ${at}` : 'at the start'}: ${first}`);
    const fail = (what, error) => { const e = new Error(`The trial failed because of the ${what}: ${error}`); e.hint = what; throw e; };
    const main = (s) => s.codec_type === 'video' && !isCoverHere(s);
    const bare = withoutTitles(now);
    let error = await test(withOnly(bare, main));
    if (error) fail('picture', error);
    const basic = (s) => main(s) || s.codec_type === 'audio';
    error = await test(withOnly(bare, basic));
    if (error) fail('sound', error);
    if (now.streams.some((s) => !s.removed && isCoverHere(s)) && await test(withOnly(bare, (s) => basic(s) || isCoverHere(s)))) {
      leave.covers = true;
      now = withOnly(now, (s) => !isCoverHere(s));
    }
    if (await test(withOnly(now, basic))) { leave.titles = true; now = withoutTitles(now); }
    for (const s of now.streams.filter((x) => !x.removed && !basic(x) && !isCoverHere(x))) {
      if (await test(withOnly(now, (x) => basic(x) || x.index === s.index))) {
        if (s.codec_type === 'subtitle') leave.subtitles.push(s.index);
        now = withOnly(now, (x) => x.index !== s.index);
      }
    }
    error = await test(now);
    if (error) fail('command', error);
  }
  return { command: now, leave };
};

module.exports = { tryCommand };
}
};
const ready = {};
const load = (name) => {
  if (!parts[name]) return require(name);
  if (!ready[name]) { ready[name] = { exports: {} }; parts[name](ready[name], ready[name].exports, load); }
  return ready[name].exports;
};
const details = () => ({
 "name": "Is there another way?",
 "description": "Looks at where it failed and chooses what comes next",
 "style": {
  "borderColor": "orange"
 },
 "tags": "jelly-stack",
 "isStartPlugin": false,
 "pType": "",
 "requiresVersion": "2.11.01",
 "sidebarPosition": -1,
 "icon": "faQuestion",
 "inputs": [],
 "outputs": [
  {
   "number": 1,
   "tooltip": "Try again"
  },
  {
   "number": 2,
   "tooltip": "Give up"
  },
  {
   "number": 3,
   "tooltip": "Too large, leave it alone"
  }
 ]
});
exports.details = details;
const plugin = async (args) => {
  return load('./steps')["again"](args);
};
exports.plugin = plugin;
