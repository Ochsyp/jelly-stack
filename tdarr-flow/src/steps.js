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
const { misses, isOther } = require('./rule');

// The number of what stands in the notebook. It goes up when a block needs something there that an older one does not write.
// After an update a film that is on its way goes on with the new blocks, in the middle.
const LAYOUT = 2;
const SUBTITLE = /\.(srt|ass|ssa|sub|idx|vtt|smi|sup|mks)$/i;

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
    const names = fs.readdirSync(folder).filter((n) => n.startsWith(`${stemOf(film)}.`) && SUBTITLE.test(n) && isOther(n, stemOf(film), set.subtitle_languages));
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
