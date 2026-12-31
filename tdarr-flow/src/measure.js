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
