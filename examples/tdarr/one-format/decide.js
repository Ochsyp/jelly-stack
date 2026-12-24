// Decides what this file needs and writes one ffmpeg command for the next step.
// Output 1: convert. Output 2: nothing to do.
// The result is always MP4 with H.264 8 bit, at most 1080p, normal colours and AAC sound at one loudness.
// Tdarr fills in variables wherever two opening braces stand together, so this code never has them.
const fs = require('fs');
const path = require('path');
const { run, loudnessOf, readPackets, stateOf, refuseTakenName } = require('./measure');

// Written into every result, so that no file is converted twice. A new number converts all files once more.
const MARK = 'one-format 2';
const MAX_VIDEO_RATE = 8000000; // bit/s
const MAX_COPY_KEY_GAP = 12; // seconds; a video with wider gaps between key frames is encoded again
const KEY_FRAME_EVERY = 4; // seconds, in an encoded video
const LOUDNESS = -16; // LUFS
const COPY_LOUDNESS_WITHIN = 1; // AAC sound this close to LOUDNESS is copied
const MAX_BOOST = 20; // dB; more would only lift the noise
const GROW_FOR_KEY_FRAMES = 1.25; // times the source's data rate, when only the key frames are wrong
const SOUND_ORDER = ['eng', 'ger', 'und'];
const TEXT = ['subrip', 'srt', 'mov_text', 'webvtt', 'text', 'ass', 'ssa'];
const TONE_MAP = 'tonemapx=tonemap=bt2390:t=bt709:m=bt709:p=bt709:r=tv:format=yuv420p';
// tonemapx has a curve of its own for HLG that makes bright areas too bright. As PQ it comes out like HDR10.
const HLG_TO_PQ = 'zscale=tin=arib-std-b67:min=2020_ncl:pin=2020:rin=tv:t=smpte2084:m=2020_ncl:p=2020:r=tv:npl=1000,'
  + 'format=yuv420p10le';
const WIDE_TO_NORMAL = 'zscale=tin=2020_10:min=2020_ncl:pin=2020:rin=tv:t=709:m=709:p=709:r=tv';

const tag = (stream, name) => String((stream.tags || {})[name] || '');
const flag = (stream, name) => Number((stream.disposition || {})[name]) === 1;
const titleOf = (stream) => tag(stream, 'title') || tag(stream, 'name'); // MP4 calls it a name

const isRelease = (title) => title.split('.').length > 4; // four dots or more: not the name of a track

// Of the name of a release only the words stay that tell tracks apart.
const cleanTitle = (stream) => {
  const title = titleOf(stream);
  if (!isRelease(title)) return title;
  return [...new Set(title.match(/\b(forced|sdh|cc|signs|songs|commentary|kommentar)\b/gi) || [])].join(' ');
};

// In an MP4 file Jellyfin shows the handler's name as the title, so both say the same.
const titleArgs = (stream, type, i) => {
  const title = cleanTitle(stream);
  return [`-metadata:s:${type}:${i}`, `title=${title}`,
    `-metadata:s:${type}:${i}`, `handler_name=${title || (type === 'a' ? 'SoundHandler' : 'SubtitleHandler')}`];
};

const language = (stream) => {
  const l = tag(stream, 'language').toLowerCase().split('-')[0];
  if (['en', 'eng'].includes(l)) return 'eng';
  if (['de', 'ger', 'deu'].includes(l)) return 'ger';
  return ['', 'un', 'und', 'unk'].includes(l) ? 'und' : l;
};

// Commentary, or a description of the picture for blind viewers. AD stands for that only in capitals and outside
// the name of a release: there is a film called Ad Astra.
const isSpecial = (stream) => flag(stream, 'comment') || flag(stream, 'visual_impaired') || flag(stream, 'descriptions')
  || /comment|kommentar|descri(bed|pti)|deskription|hörfilm/i.test(titleOf(stream))
  || (/\bAD\b/.test(titleOf(stream)) && !isRelease(titleOf(stream)));

// The best English, German and unmarked track. A file with none of them keeps every language it has.
const chooseSound = (streams, notes) => {
  const all = streams.filter((s) => s.codec_type === 'audio' && Number(s.channels) > 0);
  if (!all.length) {
    notes.push('the source has no sound');
    return [];
  }
  // Commentary alone is not the sound of the film, so it never stands in for it.
  const normal = all.filter((s) => !isSpecial(s));
  const pool = normal.length ? normal : all;
  const languages = [...new Set(pool.map(language))];
  const only = [...new Set(all.map(language))].filter((l) => ['eng', 'ger'].includes(l) && !languages.includes(l));
  if (only.length) notes.push(`only commentary or descriptions, left out: ${only.join(', ')}`);
  const wanted = languages.filter((l) => SOUND_ORDER.includes(l));
  if (!wanted.length) notes.push(`no English or German sound, kept: ${languages.join(', ')}`);
  else if (wanted.join() === 'und') notes.push('the sound has no language mark');
  const best = (wanted.length ? wanted : languages).map((l) => pool.filter((s) => language(s) === l)
    .sort((a, b) => b.channels - a.channels || (Number(b.bit_rate) || 0) - (Number(a.bit_rate) || 0) || a.index - b.index)[0]);
  // Some players take the first track, others the default one, so they are the same.
  // Other languages have no order of ours, so there the source's default track goes first.
  return best.sort((a, b) => SOUND_ORDER.indexOf(language(a)) - SOUND_ORDER.indexOf(language(b))
    || flag(b, 'default') - flag(a, 'default') || a.index - b.index);
};

// 120k for each channel, and a fifth less for 5.1.
const layout = (stream) => {
  if (stream.channels >= 5) return { name: '5.1', rate: '576k' };
  return stream.channels >= 2 ? { name: 'stereo', rate: '240k' } : { name: 'mono', rate: '120k' };
};
const soundFormat = (stream) => `aresample=48000:async=1,aformat=channel_layouts=${layout(stream).name}`;

// What keeps the picture from being copied as it is, apart from its data rate and key frames.
const pictureFaults = (v) => {
  const dolby = (v.side_data_list || []).find((d) => d.dv_profile !== undefined);
  const hlg = v.color_transfer === 'arib-std-b67';
  // Dolby Vision without a normal or HDR10 layer below it has colours only its own data can explain.
  const hdr = hlg || v.color_transfer === 'smpte2084'
    || Boolean(dolby && Number(dolby.dv_bl_signal_compatibility_id || 0) === 0);
  const found = {
    codec: v.codec_name !== 'h264',
    'colour depth': v.pix_fmt !== 'yuv420p',
    profile: v.codec_name === 'h264' && !/^(constrained )?baseline$|^main$|^high$/i.test(String(v.profile)),
    level: v.codec_name === 'h264' && Number(v.level) > 42,
    size: Math.max(v.width, v.height) > 1920 || Math.min(v.width, v.height) > 1088,
    HDR: hdr,
    'wide colours': !hdr && v.color_primaries === 'bt2020',
    'full range': v.color_range === 'pc' && !hdr,
    interlaced: ['tt', 'bb', 'tb', 'bt'].includes(v.field_order),
  };
  return { hlg, found, list: Object.keys(found).filter((k) => found[k]) };
};

const pictureFilters = (faults) => {
  const f = [];
  if (faults.found.interlaced) f.push('bwdif=mode=send_frame');
  // Before tone mapping, because the Pi maps a small picture much faster.
  if (faults.found.size) {
    f.push("scale=w='if(gte(iw,ih),1920,1080)':h='if(gte(iw,ih),1080,1920)'"
      + ':force_original_aspect_ratio=decrease:force_divisible_by=2');
  }
  if (faults.found.HDR) f.push(...(faults.hlg ? [HLG_TO_PQ, `${TONE_MAP}:apply_dovi=0`] : [TONE_MAP]));
  if (faults.found['wide colours']) f.push(WIDE_TO_NORMAL);
  if (faults.found['full range']) f.push('scale=out_range=tv');
  f.push('format=yuv420p');
  return f.join(',');
};

// The encoder and how good it has to be. A picture whose only fault is its key frames cannot get better,
// so it gets an average data rate near its own; with a fixed quality NVIDIA cards made it twice as large.
const encoder = (nvidia, reasons, rate) => {
  const near = reasons.join() === 'key frames'
    ? ['-b:v', String(Math.min(MAX_VIDEO_RATE, Math.round(rate * GROW_FOR_KEY_FRAMES)))] : null;
  return nvidia
    ? ['-c:v:0', 'h264_nvenc', '-preset', 'p7', '-rc', 'vbr', ...(near || ['-cq', '23', '-b:v', '0']), '-rc-lookahead', '32',
      '-spatial-aq', '1', '-aq-strength', '8', '-temporal-aq', '1', '-bf', '4', '-forced-idr', '1']
    : ['-c:v:0', 'libx264', '-preset', 'medium', '-x264-params', 'rc-lookahead=32', ...(near || ['-crf', '20'])];
};

// Styled subtitles as plain ones: without positions, drawings and the copies that only make a shadow.
const plainSubtitles = (ass) => {
  const stamp = (t) => {
    const [h, m, s] = t.trim().split(':');
    return `${h.padStart(2, '0')}:${m}:${s.replace('.', ',')}0`;
  };
  const seen = new Set();
  return ass.split(/\r?\n/).filter((l) => l.startsWith('Dialogue:')).map((l) => l.slice(9).split(','))
    .filter((c) => !/\\p[1-9]/.test(c.slice(9).join(',')))
    .map((c) => ({
      from: c[1].trim(),
      to: c[2].trim(),
      text: c.slice(9).join(',').replace(/\{[^}]*\}/g, '').replace(/\\N/gi, '\n').replace(/\\h/g, ' ')
        .split('\n').map((t) => t.trim()).filter(Boolean).join('\n'),
    }))
    .filter((e) => e.text && !seen.has(JSON.stringify(e)) && seen.add(JSON.stringify(e)))
    .sort((a, b) => (a.from < b.from ? -1 : Number(a.from > b.from)))
    .map((e, i) => `${i + 1}\n${stamp(e.from)} --> ${stamp(e.to)}\n${e.text}\n`)
    .join('\n');
};

module.exports = async (args) => {
  const file = args.inputFileObj;
  const { streams, format } = file.ffProbeData;
  const library = args.userVariables.library || {};
  const shared = args.userVariables.global || {};
  const { app } = library;
  // Without it the subtitles beside the video would be lost, so this stops before anything is done.
  if (!['sonarr', 'radarr', 'none'].includes(app)) throw new Error('Library variable "app" must be sonarr, radarr or none');
  if (app !== 'none' && !(shared[`${app}_url`] && shared[`${app}_api_key`])) {
    throw new Error(`Global variables "${app}_url" and "${app}_api_key" must be set`);
  }

  const notes = [];
  const report = () => notes.forEach((n) => args.jobLog(`REPORT: ${n}`));
  const done = (outputNumber) => ({ outputFileObj: file, outputNumber, variables: args.variables });

  if (((format || {}).tags || {}).comment === MARK) {
    args.jobLog('This flow made the file. Nothing to do.');
    return done(2);
  }
  refuseTakenName(file._id, `${path.parse(file._id).name}.mp4`);
  args.variables.user = args.variables.user || {};
  args.variables.user.source = stateOf(file._id);

  const video = streams.find((s) => s.codec_type === 'video' && !flag(s, 'attached_pic')
    && !['mjpeg', 'png', 'gif', 'bmp'].includes(s.codec_name));
  if (!video) throw new Error('The file has no picture');
  const sound = chooseSound(streams, notes);
  const allText = streams.filter((s) => s.codec_type === 'subtitle');
  const text = allText.filter((s) => TEXT.includes(s.codec_name));
  const lost = allText.filter((s) => !TEXT.includes(s.codec_name));
  if (lost.length) {
    notes.push(`subtitles that are pictures cannot be kept: ${lost.map((s) => `${language(s)} (${s.codec_name})`).join(', ')}`);
  }
  const faults = pictureFaults(video);

  // One reading of the file measures all that is needed.
  const work = path.join(args.workDir, 'decide');
  fs.mkdirSync(work, { recursive: true });
  const read = ['-i', file._id];
  sound.forEach((s) => read.push('-map', `0:${s.index}`, '-af',
    `${soundFormat(s)},ebur128@s${s.index}=framelog=quiet`, '-f', 'null', '-'));
  const packets = path.join(work, 'packets.txt');
  if (!faults.list.length) read.push('-map', `0:${video.index}`, '-c', 'copy', '-f', 'framecrc', packets);
  const styled = text.filter((s) => ['ass', 'ssa'].includes(s.codec_name));
  styled.forEach((s) => read.push('-map', `0:${s.index}`, '-c', 'copy', '-f', 'ass', path.join(work, `${s.index}.ass`)));
  args.jobLog('Reading the whole file once: loudness, key frames, data rate');
  const measured = read.length > 2 ? await run(args, Number((format || {}).duration), read) : '';

  const reasons = [...faults.list];
  let sourceBytes = 0;
  let rate = 0;
  if (!faults.list.length) {
    const p = readPackets(packets);
    sourceBytes = p.bytes;
    rate = (p.bytes * 8) / p.seconds;
    if (p.gap > MAX_COPY_KEY_GAP) reasons.push('key frames');
    if (rate > MAX_VIDEO_RATE) reasons.push('data rate');
  }
  args.jobLog(reasons.length ? `The picture is encoded, because of: ${reasons.join(', ')}` : 'The picture is copied');

  const plain = styled.map((s) => {
    const target = path.join(work, `${s.index}.srt`);
    fs.writeFileSync(target, plainSubtitles(fs.readFileSync(path.join(work, `${s.index}.ass`), 'utf8')));
    return { index: s.index, target };
  }).filter((p) => fs.statSync(p.target).size > 0);
  const kept = text.filter((s) => !styled.includes(s) || plain.some((p) => p.index === s.index));
  const source = plain.length; // the plain subtitles come first on the command line, then the file itself

  const nvidia = String(args.workerType).includes('gpu');
  const out = [];
  const add = (stream, from, outputArgs) => out.push({
    ...stream, index: out.length, removed: false, mapArgs: ['-map', from], inputArgs: [], outputArgs,
  });
  add(video, `${source}:${video.index}`, ['-metadata:s:v:0', 'title=', ...(reasons.length ? [
    '-filter:v:0', pictureFilters(faults), ...encoder(nvidia, reasons, rate),
    '-profile:v:0', 'high', '-maxrate', String(MAX_VIDEO_RATE), '-bufsize', String(2 * MAX_VIDEO_RATE),
    '-force_key_frames:v:0', `expr:gte(t,n_forced*${KEY_FRAME_EVERY})`,
  ] : ['-c:v:0', 'copy'])]);

  const levels = sound.map((s, i) => {
    const before = loudnessOf(measured, `ebur128@s${s.index}`);
    const silent = before <= -70;
    const gain = silent ? 0 : Math.min(MAX_BOOST, LOUDNESS - before);
    const name = `${language(s)} sound`;
    if (silent) notes.push(`${name} is silent`);
    else if (gain === MAX_BOOST) notes.push(`${name} stays quiet: ${(before + gain).toFixed(1)} instead of ${LOUDNESS} LUFS`);
    const copy = s.codec_name === 'aac' && /^LC$/i.test(String(s.profile)) && [1, 2, 6].includes(Number(s.channels))
      && Number(s.sample_rate) <= 48000 && Math.abs(gain) <= COPY_LOUDNESS_WITHIN;
    args.jobLog(`Track ${s.index}, ${name}: ${before} LUFS, ${copy ? 'copied' : `changed by ${gain.toFixed(1)} dB`}`);
    add(s, `${source}:${s.index}`, [...(copy ? [`-c:a:${i}`, 'copy'] : [
      `-filter:a:${i}`, `${soundFormat(s)},volume=${gain.toFixed(2)}dB,`
        + 'alimiter=limit=0.794:attack=5:release=100:level=false:latency=true',
      `-c:a:${i}`, 'aac', `-b:a:${i}`, layout(s).rate]),
    `-metadata:s:a:${i}`, `language=${language(s)}`, ...titleArgs(s, 'a', i), `-disposition:a:${i}`, i === 0 ? 'default' : '0']);
    return silent ? null : before + gain;
  });

  const marks = ['default', 'forced', 'hearing_impaired'];
  kept.forEach((s, i) => {
    const own = plain.findIndex((p) => p.index === s.index);
    add(s, own >= 0 ? `${own}:0` : `${source}:${s.index}`, [`-c:s:${i}`, 'mov_text',
      `-metadata:s:s:${i}`, `language=${language(s)}`, ...titleArgs(s, 's', i),
      `-disposition:s:${i}`, marks.filter((m) => flag(s, m)).join('+') || '0']);
  });

  args.variables.ffmpegCommand = {
    init: true,
    inputFiles: [],
    streams: out,
    container: 'mp4',
    hardwareDecoding: false,
    shouldProcess: true,
    overallInputArguments: plain.flatMap((p) => ['-i', p.target]),
    overallOuputArguments: ['-map_metadata', String(source), '-map_chapters', String(source),
      '-metadata', 'title=', '-metadata', `comment=${MARK}`, '-movflags', '+faststart', '-max_muxing_queue_size', '9999'],
  };
  args.variables.user.expected = JSON.stringify({
    levels,
    from: sound.map((s) => s.index),
    shown: kept.map((s) => flag(s, 'default')), // for each subtitle track: does the source show it by itself?
    encoded: reasons.length > 0,
    // A key frame needs a frame to stand on, so a hole in the recording makes a gap longer.
    maxKeyGap: reasons.length ? 2 * KEY_FRAME_EVERY : MAX_COPY_KEY_GAP,
    smallerThan: reasons.join() === 'data rate' ? sourceBytes : 0,
  });
  report();
  return done(1);
};

module.exports.parts = {
  chooseSound, cleanTitle, encoder, layout, pictureFaults, pictureFilters, plainSubtitles, readPackets, stateOf,
};
