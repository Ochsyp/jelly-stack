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
