// Compares the result with the source. Anything wrong is an error, and then the source stays.
const fs = require('fs');
const path = require('path');
const { run, loudnessOf, readPackets } = require('./measure');

const LOUDNESS_WITHIN = 2; // LU around the aim; more than that above it is an error
const LOUDNESS_BROKEN = 6; // LU below the aim; between the two the limiter held it back, which is only reported
const LENGTH_WITHIN = (seconds) => Math.max(2, seconds * 0.01);

const seconds = (stream) => {
  const [h, m, s] = String((stream.tags || {}).DURATION || '').split(':').map(Number);
  return Number(stream.duration) || (h * 3600 + m * 60 + s) || 0;
};

// Is this track clearly shorter than the one it was made from? Some sources do not say how long theirs is.
const tooShort = (source, index, track) => {
  const before = seconds(source.find((s) => s.index === index));
  return Number(track.duration) < before - Math.max(5, before * 0.05);
};

// ffmpeg marks the first subtitle track of an MP4 file as default when none is, and players would show it unasked.
// The mark is one bit in the header of each track. Returns whether it found all the tracks.
const markSubtitles = (file, shown) => {
  const handle = fs.openSync(file, 'r+');
  const read = (at, length) => {
    const bytes = Buffer.alloc(length);
    fs.readSync(handle, bytes, 0, length, at);
    return bytes;
  };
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
      fs.writeSync(handle, Buffer.from([shown[i] ? flags | 1 : flags & ~1]), 0, 1, from + 3);
    });
    return true;
  } finally {
    fs.closeSync(handle);
  }
};

module.exports = async (args) => {
  const result = args.inputFileObj;
  const source = args.originalLibraryFile;
  const expected = JSON.parse(args.variables.user.expected);
  const { streams } = result.ffProbeData;
  const of = (type) => streams.filter((s) => s.codec_type === type);
  const [video] = of('video');
  const sound = of('audio');
  const wrong = [];
  const need = (good, text) => { if (!good) wrong.push(text); };

  need(video && video.codec_name === 'h264' && video.pix_fmt === 'yuv420p', 'the picture is not H.264 with 8 bit');
  if (video) {
    need(Math.max(video.width, video.height) <= 1920 && Math.min(video.width, video.height) <= 1088, 'the picture is too large');
    need(!['smpte2084', 'arib-std-b67'].includes(video.color_transfer) && video.color_primaries !== 'bt2020'
      && !(video.side_data_list || []).some((d) => d.dv_profile !== undefined), 'the colours are still marked as HDR');
    need(!['tt', 'bb', 'tb', 'bt'].includes(video.field_order), 'the picture is still interlaced');
  }
  need(sound.length === expected.levels.length, `${sound.length} sound tracks instead of ${expected.levels.length}`);
  need(sound.every((s) => s.codec_name === 'aac'), 'the sound is not AAC');
  need(of('subtitle').length === expected.shown.length, `${of('subtitle').length} subtitles instead of ${expected.shown.length}`);
  need(!expected.shown.length || markSubtitles(result._id, expected.shown), 'the marks of the subtitles cannot be set');

  const length = Number(source.ffProbeData.format.duration);
  const now = Number(result.ffProbeData.format.duration);
  need(Math.abs(length - now) <= LENGTH_WITHIN(length), `${now} seconds long instead of ${length}`);
  need(!sound.some((s, i) => i in expected.from && tooShort(source.ffProbeData.streams, expected.from[i], s)),
    'a sound track ends too early');

  if (video) {
    const work = path.join(args.workDir, 'check');
    fs.mkdirSync(work, { recursive: true });
    const list = path.join(work, 'packets.txt');
    // Decodes every picture and all the sound. With -xerror the first damage ends it; otherwise ffmpeg hides it.
    const read = ['-xerror', '-i', result._id, '-map', `0:${video.index}`, '-c', 'copy', '-f', 'framecrc', list,
      '-map', `0:${video.index}`, '-fps_mode', 'passthrough', '-f', 'null', '-'];
    sound.forEach((s) => read.push('-map', `0:${s.index}`, '-af', `ebur128@s${s.index}=framelog=quiet`, '-f', 'null', '-'));
    args.jobLog('Decoding the whole result: every picture and all the sound');
    const text = await run(args, length, read).catch((e) => {
      const copied = expected.encoded ? '' : '. The picture was copied from the source, so that may be damaged as well';
      throw new Error(`The result is refused and the source stays: ${e.message}${copied}`);
    });
    const packets = readPackets(list);
    need(packets.bytes > 0, 'the picture is empty');
    need(Math.abs(packets.seconds - length) <= LENGTH_WITHIN(length) || !expected.encoded, `the picture lasts ${packets.seconds} seconds`);
    need(packets.gap <= expected.maxKeyGap, `${packets.gap.toFixed(1)} seconds between two key frames`);
    need(!expected.smallerThan || packets.bytes < expected.smallerThan, 'the picture did not get smaller');
    sound.forEach((s, i) => {
      if (expected.levels[i] === null || expected.levels[i] === undefined) return;
      const level = loudnessOf(text, `ebur128@s${s.index}`);
      const off = level - expected.levels[i];
      args.jobLog(`Sound track ${i + 1}: ${level} LUFS`);
      need(off <= LOUDNESS_WITHIN && off >= -LOUDNESS_BROKEN, `sound track ${i + 1} has ${level} LUFS`);
      if (off < -LOUDNESS_WITHIN) {
        args.jobLog(`REPORT: sound track ${i + 1} stays quieter than wanted: ${level} LUFS`);
      }
    });
  }

  if (wrong.length) throw new Error(`The result is refused and the source stays: ${wrong.join('; ')}`);
  args.jobLog('The result is good');
  return { outputFileObj: result, outputNumber: 1, variables: args.variables };
};

module.exports.parts = { tooShort };
