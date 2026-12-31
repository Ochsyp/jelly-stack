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
