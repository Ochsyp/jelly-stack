// Tests of Tdarr's flow in examples/tdarr/: which tracks it takes, when it encodes, and above all that no
// subtitle file is lost, also when the job is killed. A small server stands in for Sonarr and Radarr and
// deletes subtitle files as they do. Needs only Node: no Tdarr, no ffmpeg, no network.
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const root = path.dirname(path.dirname(path.dirname(fileURLToPath(import.meta.url))));
const require = createRequire(import.meta.url);
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'tdarr-flow-'));
after(() => fs.rmSync(scratch, { recursive: true, force: true }));
const KEY = 'made-up-key-0123456789';

const flow = JSON.parse(fs.readFileSync(path.join(root, 'examples/tdarr/one-format.json'), 'utf8'));
// The steps as Tdarr runs them: from the flow file, each as a script of its own.
const step = Object.fromEntries(flow.flowPlugins.filter((p) => p.pluginName === 'customFunction').map((p) => {
  const file = path.join(scratch, `${p.id}.js`);
  fs.writeFileSync(file, p.inputsDB.code);
  return [p.id, file];
}));
const { tooShort } = require(step.check).parts || {};
const {
  chooseSound, cleanTitle, encoder, layout, pictureFaults, pictureFilters, plainSubtitles, readPackets, stateOf,
} = require(step.decide).parts;

const sound = (index, language, channels, more = {}) => ({
  index, codec_type: 'audio', channels, tags: { language, title: more.title || '' }, disposition: more.disposition || {},
});
const chosen = (...tracks) => {
  const notes = [];
  return { tracks: chooseSound(tracks, notes).map((s) => s.index), notes: notes.join() };
};

test('the flow file is built from the steps', () => {
  const r = spawnSync(process.execPath, [path.join(root, 'scripts/build-tdarr-flow.mjs'), '--check'], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
});

test('every step of the flow is reached and leads on', () => {
  const ids = flow.flowPlugins.map((p) => p.id);
  assert.equal(new Set(ids).size, ids.length);
  for (const e of flow.flowEdges) assert.ok(ids.includes(e.source) && ids.includes(e.target));
  const starts = ids.filter((id) => !flow.flowEdges.some((e) => e.target === id));
  assert.deepEqual(starts, ['start', 'error']);
});

test('the flow holds no value of its own for the apps', () => {
  const text = JSON.stringify(flow);
  assert.doesNotMatch(text, /https?:\/\//);
  assert.doesNotMatch(text, /[0-9a-f]{32}/i);
});

test('sound: the best English and the best German track, not only the one with most channels', () => {
  assert.deepEqual(chosen(sound(1, 'ger', 6), sound(2, 'eng', 2), sound(3, 'eng', 6), sound(4, 'fre', 8)).tracks, [3, 1]);
});
test('sound: commentary and descriptions only when the language has nothing else', () => {
  assert.deepEqual(chosen(sound(1, 'eng', 6, { title: 'Commentary by the director' }), sound(2, 'eng', 2)).tracks, [2]);
  assert.deepEqual(chosen(sound(1, 'ger', 6, { disposition: { visual_impaired: 1 } }), sound(2, 'deu', 2)).tracks, [2]);
  assert.deepEqual(chosen(sound(1, 'eng', 2, { title: 'Audio Description' })).tracks, [1]);
});
test('sound: commentary in English does not push out the sound of the film', () => {
  const r = chosen(sound(1, 'jpn', 2), sound(2, 'eng', 2, { title: 'Commentary' }));
  assert.deepEqual(r.tracks, [1]);
  assert.match(r.notes, /only commentary or descriptions, left out: eng/);
});
test('sound: neither English nor German keeps what there is and reports it', () => {
  const r = chosen(sound(1, 'jpn', 2), sound(2, 'kor', 6));
  assert.deepEqual(r.tracks, [1, 2]);
  assert.match(r.notes, /no English or German sound, kept: jpn, kor/);
});
test('sound: an unmarked track is kept beside the others', () => {
  assert.deepEqual(chosen(sound(1, 'eng', 2), sound(2, undefined, 2)).tracks, [1, 2]);
});
test('sound: English comes first, then German, then unmarked, whatever the source starts with', () => {
  const first = { disposition: { default: 1 } };
  assert.deepEqual(chosen(sound(1, undefined, 2, first), sound(2, 'ger', 6), sound(3, 'eng', 2)).tracks, [3, 2, 1]);
  assert.deepEqual(chosen(sound(1, undefined, 2), sound(2, 'deu', 2, first)).tracks, [2, 1]);
});
test('sound: of other languages the default track of the source comes first', () => {
  assert.deepEqual(chosen(sound(1, 'jpn', 2), sound(2, 'kor', 2, { disposition: { default: 1 } })).tracks, [2, 1]);
});
test('sound: commentary in an MP4 source is found by the name MP4 gives it', () => {
  const track = { ...sound(1, 'eng', 6), tags: { language: 'eng', name: 'Commentary' } };
  assert.deepEqual(chosen(track, sound(2, 'eng', 2)).tracks, [2]);
});
test('sound: "Ad" in the name of a film is no audio description', () => {
  for (const title of ['Ad Astra', 'Ad.Astra.2019.German.DL.1080p', 'AD.ASTRA.2019.GERMAN.DL.1080P']) {
    assert.deepEqual(chosen(sound(1, 'ger', 6, { title }), sound(2, 'eng', 2)).tracks, [2, 1], title);
  }
  for (const title of ['AD', 'English AD', 'Deutsch [AD]']) {
    assert.deepEqual(chosen(sound(1, 'eng', 6, { title }), sound(2, 'eng', 2)).tracks, [2], title);
  }
});
test('sound: 120k for each channel, and a fifth less for 5.1', () => {
  assert.deepEqual([1, 2, 3, 6, 8].map((channels) => layout({ channels }).rate), ['120k', '240k', '240k', '576k', '576k']);
  assert.equal(layout({ channels: 8 }).name, '5.1');
});
test('sound: a source without any is reported', () => assert.match(chosen().notes, /no sound/));

const good = { codec_name: 'h264', profile: 'High', level: 40, pix_fmt: 'yuv420p', width: 1920, height: 1080, field_order: 'progressive' };
const faults = (more) => pictureFaults({ ...good, ...more });
const dolby = (profile, base) => ({ side_data_list: [{ dv_profile: profile, dv_bl_signal_compatibility_id: base }] });
test('picture: one that fits has no fault, also in cinema size', () => {
  assert.deepEqual(faults({}).list, []);
  assert.deepEqual(faults({ height: 800, color_transfer: 'bt709' }).list, []);
});
test('picture: what makes it encode', () => {
  for (const [name, more] of [['codec', { codec_name: 'hevc' }], ['colour depth', { pix_fmt: 'yuv420p10le' }],
    ['profile', { profile: 'High 4:2:2' }], ['level', { level: 51 }], ['size', { width: 3840, height: 1600 }],
    ['HDR', { color_transfer: 'smpte2084' }], ['HDR', { color_transfer: 'arib-std-b67' }],
    ['wide colours', { color_primaries: 'bt2020' }], ['full range', { color_range: 'pc' }], ['interlaced', { field_order: 'tt' }]]) {
    assert.ok(faults(more).list.includes(name), name);
  }
});
test('picture: Dolby Vision counts as HDR unless its base is normal', () => {
  assert.ok(faults(dolby(5, 0)).found.HDR);
  assert.ok(faults({ ...dolby(8, 1), color_transfer: 'smpte2084' }).found.HDR);
  assert.ok(!faults({ ...dolby(8, 2), color_transfer: 'bt709' }).found.HDR);
});
test('picture: made small before tone mapping, and HLG goes through PQ', () => {
  const big = pictureFilters(faults({ width: 3840, height: 2160, color_transfer: 'smpte2084' }));
  assert.ok(big.indexOf('scale=') < big.indexOf('tonemapx='));
  const hlg = pictureFilters(faults({ color_transfer: 'arib-std-b67' }));
  assert.ok(hlg.indexOf('zscale=tin=arib-std-b67') >= 0 && hlg.includes('apply_dovi=0'));
});

test('picture: encoded only for its key frames it stays near the size of the source', () => {
  for (const nvidia of [false, true]) {
    const near = encoder(nvidia, ['key frames'], 3000000);
    assert.equal(near[near.indexOf('-b:v') + 1], '3750000');
    const fast = encoder(nvidia, ['key frames'], 7500000);
    assert.equal(fast[fast.indexOf('-b:v') + 1], '8000000', 'never above the maximum');
    assert.ok(!near.includes('-crf') && !near.includes('-cq'));
    for (const reasons of [['codec'], ['key frames', 'data rate'], ['size', 'key frames']]) {
      assert.ok(encoder(nvidia, reasons, 3000000).some((a) => a === '-crf' || a === '-cq'), reasons.join());
    }
  }
});

test('picture: the settings of both encoders', () => {
  const has = (list, more) => assert.ok(list.join(' ').includes(more), `${more} in ${list.join(' ')}`);
  for (const reasons of [['codec'], ['key frames']]) {
    const nvidia = encoder(true, reasons, 3000000);
    for (const more of ['-preset p7', '-bf 4', '-spatial-aq 1', '-aq-strength 8', '-temporal-aq 1', '-rc-lookahead 32', '-forced-idr 1']) has(nvidia, more);
    for (const more of ['-preset medium', '-x264-params rc-lookahead=32']) has(encoder(false, reasons, 3000000), more);
  }
  has(encoder(false, ['codec'], 0), '-crf 20');
});

test('titles: the name of a release goes, and what tells two tracks apart stays', () => {
  const clean = (title, more) => cleanTitle({ tags: { title, ...more } });
  assert.equal(clean('Some.Film.2020.1080p.WEB.x264-GROUP'), '');
  assert.equal(clean('Some.Film.2020.German.FORCED.1080p.x264-GROUP'), 'FORCED');
  assert.equal(clean('Some.Film.2020.English.SDH.WEB'), 'SDH');
  assert.equal(clean('Some.Film.Accident.Enforced.Unsigned.x264'), '', 'only whole words');
  for (const title of ['Forced', 'English (SDH)', 'Signs & Songs', 'Surround 5.1', 'www.one.example.invalid', '']) assert.equal(clean(title), title);
  assert.equal(cleanTitle({ tags: { name: 'SDH' } }), 'SDH', 'an MP4 source calls the title a name');
  assert.equal(cleanTitle({}), '');
});

test('key frames: only the lowest bit of the mark means one', () => {
  const file = path.join(scratch, 'packets.txt');
  const line = (t, mark) => `0, ${t}, ${t}, 1, 100, 0x0${mark}`;
  const gap = (mark) => {
    fs.writeFileSync(file, ['#tb 0: 1/1', line(0, ''), ...[1, 2, 3, 4, 5].map((t) => line(t, mark))].join('\n'));
    return readPackets(file).gap;
  };
  for (const mark of [', F=0x0', ', F=0x4', ', F=0x10', ', F=0x0, S=1, 8, 0x0']) assert.equal(gap(mark), 6, mark);
  for (const mark of ['', ', F=0x5']) assert.equal(gap(mark), 1, mark);
});

test('check: each sound track is as long as its own source, whatever the others are', () => {
  const source = [{ index: 1, duration: '900' }, { index: 2, tags: { DURATION: '00:16:40.000000000' } }, { index: 3 }];
  assert.ok(!tooShort(source, 1, { duration: '899' }));
  assert.ok(tooShort(source, 2, { duration: '899' }));
  assert.ok(!tooShort(source, 3, { duration: '5' }), 'a source that does not say its length');
});

// Stands in for ffmpeg: writes the files and the loudness the steps read, and remembers what it was asked.
const ffmpeg = path.join(scratch, 'ffmpeg');
fs.writeFileSync(ffmpeg, `#!${process.execPath}
const fs = require('fs');
const list = process.argv.slice(2);
fs.appendFileSync(process.env.FFMPEG_ASKED, JSON.stringify(list) + '\\n');
list.forEach((a, i) => {
  if (a === 'framecrc') fs.writeFileSync(list[i + 1], ['#tb 0: 1/1', ...Array.from({ length: 100 }, (_, t) => \`0, \${t}, \${t}, 1, 100, 0x0\`)].join('\\n'));
  const found = /ebur128@s(\\d+)/.exec(a);
  if (found) process.stderr.write(\`[ebur128@s\${found[1]} @ 0x1] Summary:\\n I: -16.0 LUFS\\n\`);
});
if (list.includes('-progress')) process.stdout.write('out_time=N/A\\nprogress=continue\\nout_time=00:00:25.500000\\nprogress=continue\\n');
if (process.env.FFMPEG_SAYS) process.stderr.write(process.env.FFMPEG_SAYS);
process.exitCode = process.env.FFMPEG_SAYS && list.includes('-xerror') ? 183 : 0;
`, { mode: 0o755 });
const asking = async (says, action) => {
  const asked = path.join(scratch, 'asked.txt');
  fs.writeFileSync(asked, '');
  Object.assign(process.env, { FFMPEG_ASKED: asked, FFMPEG_SAYS: says });
  await action();
  return fs.readFileSync(asked, 'utf8').trim().split('\n').map((l) => JSON.parse(l));
};
const picture = { index: 0, codec_type: 'video', ...good, tags: { title: 'Encoded.by.x' }, disposition: {} };
const flowArgs = (file, streams, format = {}) => ({
  inputFileObj: { _id: file, ffProbeData: { streams, format: { duration: '100', tags: {}, ...format } } },
  userVariables: { library: { app: 'none' }, global: {} },
  variables: { automation: {} },
  workDir: fs.mkdtempSync(path.join(scratch, 'work-')),
  workerType: 'transcodecpu',
  ffmpegPath: ffmpeg,
  logs: [],
  jobLog(t) { this.logs.push(t); },
  told: [],
  updateWorker(t) { this.told.push(t); },
});

test('decide: the order, the default track, the rates and the titles reach ffmpeg', async () => {
  const file = path.join(scratch, 'Film.mkv');
  fs.writeFileSync(file, 'film');
  const text = (index, title, disposition = {}) => ({ index, codec_type: 'subtitle', codec_name: 'subrip', tags: { language: 'eng', title }, disposition });
  const ac3 = (index, language, channels, more) => ({ ...sound(index, language, channels, more), codec_name: 'ac3', sample_rate: '48000' });
  const a = flowArgs(file, [picture, ac3(1, 'ger', 6, { title: 'Some.Film.2020.German.DL-GROUP', disposition: { default: 1 } }), ac3(2, 'eng', 2, { title: 'Stereo' }),
    text(3, 'Some.Film.2020.Forced.x264-GROUP', { forced: 1 }), text(4, 'SDH'), text(5, 'Some.Film.2020.English.x264-GROUP')]);
  await asking('', () => require(step.decide)(a));
  assert.deepEqual(a.told, [{ percentage: 25.5 }], 'Tdarr cancels a worker that shows no progress');
  assert.deepEqual(JSON.parse(a.variables.user.expected).shown, [false, false, false]);
  const { streams, overallOuputArguments: overall } = a.variables.ffmpegCommand;
  assert.deepEqual(streams.map((s) => s.mapArgs[1]), ['0:0', '0:2', '0:1', '0:3', '0:4', '0:5']);
  const all = streams.flatMap((s) => s.outputArgs);
  const value = (option, from = all) => from.flatMap((o, i) => (o === option ? [from[i + 1]] : []));
  assert.deepEqual([value('-disposition:a:0'), value('-disposition:a:1')], [['default'], ['0']]);
  assert.deepEqual([value('-b:a:0'), value('-b:a:1')], [['240k'], ['576k']]);
  assert.deepEqual(value('-metadata:s:v:0'), ['title=']);
  assert.deepEqual(value('-metadata:s:a:0'), ['language=eng', 'title=Stereo', 'handler_name=Stereo']);
  assert.deepEqual(value('-metadata:s:a:1'), ['language=ger', 'title=', 'handler_name=SoundHandler']);
  assert.deepEqual(value('-metadata:s:s:0'), ['language=eng', 'title=Forced', 'handler_name=Forced']);
  assert.deepEqual(value('-metadata:s:s:1'), ['language=eng', 'title=SDH', 'handler_name=SDH']);
  assert.deepEqual(value('-metadata:s:s:2'), ['language=eng', 'title=', 'handler_name=SubtitleHandler']);
  assert.deepEqual(value('-disposition:s:0'), ['forced']);
  assert.deepEqual(value('-metadata', overall), ['title=', 'comment=one-format 2']);
});

const checked = (encoded = true) => {
  const streams = [picture, { index: 1, codec_type: 'audio', codec_name: 'aac', channels: 2, duration: '100' }];
  const a = flowArgs(path.join(scratch, 'result.mp4'), streams);
  a.originalLibraryFile = { ffProbeData: { streams, format: { duration: '100' } } };
  a.variables.user = { expected: JSON.stringify({ levels: [-16], from: [1], shown: [], encoded, maxKeyGap: 12, smallerThan: 0 }) };
  return a;
};
test('check: every picture and all the sound of the result is decoded, and a good one passes', async () => {
  const a = checked();
  const [list] = await asking('', async () => assert.equal((await require(step.check)(a)).outputNumber, 1));
  assert.ok(list.includes('-xerror'));
  assert.deepEqual(a.told, [{ percentage: 25.5 }], 'Tdarr cancels a worker that shows no progress');
  const outputs = list.join(' ').split('-map ').slice(1);
  assert.ok(outputs.some((o) => o.startsWith('0:0') && !o.includes('-c copy') && o.includes('-f null')), outputs.join('\n'));
  assert.ok(outputs.some((o) => o.startsWith('0:1') && o.includes('ebur128') && o.includes('-f null')));
});
test('check: a result with an error in it is refused, and says when the source has it too', async () => {
  for (const encoded of [true, false]) {
    const a = checked(encoded);
    await asking('[dec:h264 @ 0x1] [fatal] corrupt decoded frame\n[out#0 @ 0x2] [info] one\ntwo\nthree\n', () => assert.rejects(require(step.check)(a), (e) => {
      assert.match(e.message, /refused and the source stays: .*corrupt decoded frame/);
      assert.equal(/copied from the source/.test(e.message), !encoded);
      return true;
    }));
  }
});

// ffmpeg marks the first subtitle track of an MP4 file as default when none is, so players show it unasked.
test('check: only the subtitles the source shows by itself are default in the result', async () => {
  const box = (type, ...parts) => {
    const body = Buffer.concat(parts);
    const head = Buffer.alloc(8);
    head.writeUInt32BE(body.length + 8);
    head.write(type, 4, 'latin1');
    return Buffer.concat([head, body]);
  };
  const track = (type, flags) => box('trak', box('tkhd', Buffer.from([0, 0, 0, flags]), Buffer.alloc(80)),
    box('mdia', box('mdhd', Buffer.alloc(24)), box('hdlr', Buffer.alloc(8), Buffer.from(type, 'latin1'), Buffer.alloc(13))));
  const film = (...flags) => Buffer.concat([box('ftyp', Buffer.from('isom')),
    box('moov', box('mvhd', Buffer.alloc(100)), track('vide', 3), track('soun', 3), ...flags.map((f) => track('sbtl', f))),
    box('mdat', Buffer.from('trak tkhd sbtl'))]);
  const text = { codec_type: 'subtitle', codec_name: 'mov_text' };
  for (const [before, shown, after] of [[[3, 2], [false, false], [2, 2]], [[2, 3], [false, true], [2, 3]], [[3], [true], [3]], [[], [], []]]) {
    const a = checked();
    a.inputFileObj._id = path.join(scratch, 'marks.mp4');
    fs.writeFileSync(a.inputFileObj._id, film(...before));
    a.inputFileObj.ffProbeData.streams = [...a.inputFileObj.ffProbeData.streams, ...before.map((_, i) => ({ ...text, index: 2 + i }))];
    a.variables.user.expected = JSON.stringify({ ...JSON.parse(a.variables.user.expected), shown });
    await asking('', () => require(step.check)(a));
    assert.ok(fs.readFileSync(a.inputFileObj._id).equals(film(...after)), `${before} with ${shown}`);
  }
});
test('check: a result whose subtitle marks cannot be found is refused', async () => {
  const a = checked();
  a.inputFileObj._id = path.join(scratch, 'broken.mp4');
  fs.writeFileSync(a.inputFileObj._id, Buffer.alloc(64));
  a.inputFileObj.ffProbeData.streams = [...a.inputFileObj.ffProbeData.streams, { index: 2, codec_type: 'subtitle', codec_name: 'mov_text' }];
  a.variables.user.expected = JSON.stringify({ ...JSON.parse(a.variables.user.expected), shown: [false] });
  await asking('', () => assert.rejects(require(step.check)(a), /refused and the source stays/));
});

test('styled subtitles become plain, without drawings and doubles', () => {
  const line = (from, to, text) => `Dialogue: 0,${from},${to},Default,,0,0,0,,${text}`;
  assert.equal(plainSubtitles([line('0:00:04.00', '0:00:05.00', '{\\p1}m 0 0 l 9 0{\\p0}'),
    line('0:00:02.50', '0:00:03.00', '{\\pos(1,2)}Two\\Nlines, one comma'), line('0:00:01.00', '0:00:02.00', 'First'),
    line('0:00:01.00', '0:00:02.00', '{\\i1}First')].join('\r\n')),
  '1\n00:00:01,000 --> 00:00:02,000\nFirst\n\n2\n00:00:02,500 --> 00:00:03,000\nTwo\nlines, one comma\n');
});

// ---- the subtitle files beside the video ----

// Two libraries and an app. Like Sonarr's own scan: a video it knows that is gone takes along every subtitle
// file registered to it that is still there; after that it registers what it finds.
const world = async (name, { app = 'sonarr', show = 'Some Show' } = {}) => {
  const media = path.join(scratch, name);
  const folder = path.join(media, 'Series', show, 'Season 01');
  fs.mkdirSync(folder, { recursive: true });
  fs.mkdirSync(path.join(media, 'Movies', 'Some Film'), { recursive: true });
  const write = (file, text) => fs.writeFileSync(path.join(folder, file), text);
  write('Show - 1.mkv', 'old video');
  write('Show - 1.en.srt', 'english');
  write('Show - 1.de.forced.srt', 'german');
  write('Show - 10.en.srt', 'another episode');
  const w = { media, folder, video: path.join(folder, 'Show - 1.mkv'), deleted: [], status: 200, asked: [], logs: [], told: [] };
  const files = () => fs.readdirSync(folder);
  let known = { video: 'Show - 1.mkv', subtitles: ['Show - 1.en.srt', 'Show - 1.de.forced.srt'] };
  w.scan = () => {
    if (!files().includes(known.video)) {
      known.subtitles.filter((f) => files().includes(f)).forEach((f) => { fs.unlinkSync(path.join(folder, f)); w.deleted.push(f); });
      const video = files().find((f) => /^Show - 1\.(mkv|mp4)$/.test(f));
      known = { video, subtitles: files().filter((f) => f.startsWith('Show - 1.') && f.endsWith('.srt')) };
    }
  };
  const server = http.createServer((q, r) => {
    let body = '';
    q.on('data', (d) => { body += d; });
    q.on('end', () => {
      w.asked.push(`${q.method} ${q.url} ${body}`);
      const send = (code, value) => { r.writeHead(code, { 'content-type': 'application/json' }); r.end(JSON.stringify(value)); };
      if (w.status !== 200) return send(w.status, { message: `wrong key ${q.headers['x-api-key']}` });
      if (q.headers['x-api-key'] !== KEY) return send(401, {});
      if (q.url === '/api/v3/series') return send(200, w.titles || [{ id: 3, path: '/other/Another' }, { id: 7, path: '/data/media/Series/Some Show/' }]);
      if (q.method === 'POST') { w.scan(); if (w.afterScan) w.afterScan(); return send(201, { id: 55 }); }
      return send(200, { status: w.busy ? 'started' : 'completed' });
    });
  });
  await new Promise((done) => { server.listen(0, '127.0.0.1', done); });
  after(() => { server.close(); server.closeAllConnections(); });
  w.url = `http://127.0.0.1:${server.address().port}`;
  w.args = (library, original, now = original) => ({
    inputFileObj: { _id: now },
    originalLibraryFile: { _id: original },
    librarySettings: { folder: path.join(media, library) },
    userVariables: { library: { app: library === 'Series' ? app : 'radarr' }, global: { sonarr_url: w.url, sonarr_api_key: KEY } },
    variables: { automation: {} }, // all that Tdarr 3.14 gives a flow at its start
    waitForApp: 300,
    staleAfter: w.staleAfter,
    jobLog: (t) => w.logs.push(t),
    updateWorker: (t) => w.told.push(t),
  });
  const result = (file) => {
    const place = path.join(scratch, 'work', name, file);
    fs.mkdirSync(path.dirname(place), { recursive: true });
    fs.writeFileSync(place, 'new video');
    return place;
  };
  w.job = () => w.args('Series', w.video, result('Show - 1.mp4'));
  w.sameName = () => w.args('Series', w.video, result('Show - 1.mkv'));
  w.film = () => w.args('Movies', path.join(media, 'Movies', 'Some Film', 'Film.mkv'));
  w.replace = () => { fs.writeFileSync(path.join(folder, 'Show - 1.mp4'), 'new video'); fs.unlinkSync(w.video); };
  // A leftover of another file counts as one after half an hour; from here on at once.
  w.age = () => { w.staleAfter = -1000; };
  w.complete = () => {
    assert.equal(fs.readFileSync(path.join(folder, 'Show - 1.en.srt'), 'utf8'), 'english');
    assert.equal(fs.readFileSync(path.join(folder, 'Show - 1.de.forced.srt'), 'utf8'), 'german');
    assert.ok(!fs.existsSync(path.join(media, 'Series', '.tdarr-aside')), 'nothing stays aside');
    assert.deepEqual(w.deleted, []);
  };
  return w;
};
// What the step before remembers of the file it read.
const read = (a) => { a.variables.user = { source: stateOf(a.originalLibraryFile._id) }; return a; };
const aside = (a) => require(step.aside)(a.variables.user ? a : read(a));
const back = (a) => require(step.back)(a);

test('the stand-in deletes subtitle files as Sonarr does', async () => {
  const w = await world('standin');
  w.replace();
  w.scan();
  assert.equal(w.deleted.length, 2);
});

test('subtitle files survive the new name of the video', async () => {
  const w = await world('normal');
  const a = w.job();
  await aside(a);
  assert.deepEqual(fs.readdirSync(w.folder).sort(), ['Show - 1.mkv', 'Show - 10.en.srt']);
  w.replace();
  await back(a);
  w.complete();
  assert.ok(w.asked.some((q) => q.includes('"RescanSeries","seriesId":7')));
  w.scan();
  assert.deepEqual(w.deleted, [], 'also at the next scan');
});

test('the app finds a show that sits one folder deeper', async () => {
  const w = await world('deeper', { show: 'Anime/Some Show' });
  const a = w.job();
  await aside(a);
  w.replace();
  await back(a);
  w.scan();
  w.complete();
  assert.ok(w.asked.some((q) => q.includes('"seriesId":7')));
});

test('of two shows with the same folder name the app looks at the right one', async () => {
  const w = await world('namesakes', { show: 'Anime/Some Show' });
  const titles = [{ id: 3, path: '/data/media/Series/Some Show' }, { id: 7, path: '/data/media/Series/Anime/Some Show' }];
  for (const list of [titles, [...titles].reverse()]) {
    w.titles = list;
    w.asked.length = 0;
    fs.rmSync(path.join(w.folder, 'Show - 1.mp4'), { force: true });
    fs.writeFileSync(w.video, 'old video');
    const a = w.job();
    await aside(a);
    w.replace();
    await back(a);
    assert.ok(w.asked.some((q) => q.includes('"seriesId":7')), w.asked.join());
  }
});

// Sonarr and Radarr may bring a better version while the old one is encoded for hours.
test('a source that changed or went meanwhile stops the job before anything is moved', async () => {
  const w = await world('upgrade');
  const before = fs.readdirSync(w.folder);
  const a = read(w.job());
  fs.writeFileSync(w.video, 'a better video');
  await assert.rejects(aside(a), /changed/);
  assert.deepEqual(fs.readdirSync(w.folder), before);
  const b = read(w.job());
  fs.unlinkSync(w.video);
  await assert.rejects(aside(b), /changed/);
  assert.ok(fs.existsSync(path.join(w.folder, 'Show - 1.en.srt')));
  assert.ok(!fs.existsSync(path.join(w.media, 'Series', '.tdarr-aside')));
});

test('another video that has the name of the result is never overwritten', async () => {
  const w = await world('taken');
  const a = read(w.job());
  fs.writeFileSync(path.join(w.folder, 'Show - 1.mp4'), 'another cut');
  await assert.rejects(aside(a), /Show - 1\.mp4 is there already/);
  const b = w.job();
  b.inputFileObj = { _id: w.video, ffProbeData: { streams: [], format: {} } };
  await assert.rejects(require(step.decide)(b), /Show - 1\.mp4 is there already/);
  assert.ok(fs.existsSync(path.join(w.folder, 'Show - 1.en.srt')));
});

test('a folder the app does not know is reported', async () => {
  const w = await world('unknown', { show: 'Strange Show' });
  const a = w.job();
  await aside(a);
  w.replace();
  await back(a);
  w.complete();
  assert.match(w.logs.join(), /REPORT: sonarr does not know this folder/);
});

test('a job does not wait for the app because of files another job left', async () => {
  const w = await world('no waiting');
  await aside(w.job());
  w.replace();
  w.status = 500;
  w.age();
  const from = Date.now();
  await back({ ...w.film(), waitForApp: 20000 });
  assert.ok(Date.now() - from < 5000);
  assert.ok(!fs.existsSync(path.join(w.folder, 'Show - 1.en.srt')));
});

test('two jobs at the same files: both end well', async () => {
  const w = await world('two jobs');
  const a = w.job();
  await aside(a);
  w.replace();
  const other = w.args('Series', path.join(w.folder, 'Show - 1.mp4'));
  w.busy = true;
  setTimeout(() => { w.busy = false; }, 600); // both ask by then, and the other job hears it first
  a.waitForApp = 5000;
  other.waitForApp = 5000;
  await Promise.all([back(other), new Promise((r) => { setTimeout(r, 300); }).then(() => back(a))]);
  // The wait can take minutes, and Tdarr cancels a worker that shows no progress.
  assert.ok(new Set(w.told.map((t) => t.percentage)).size > 1 && w.told.every((t) => t.percentage >= 0 && t.percentage < 100));
  w.complete();
});

test('a disk that is full while a subtitle file is written leaves no cut file', async () => {
  const w = await world('full disk');
  const a = w.job();
  await aside(a);
  w.replace();
  const { copyFileSync } = fs;
  fs.copyFileSync = (from, to) => { fs.writeFileSync(to, 'eng'); throw Object.assign(new Error('full'), { code: 'ENOSPC' }); };
  try {
    await assert.rejects(back(a), /stay aside/);
  } finally {
    fs.copyFileSync = copyFileSync;
  }
  assert.deepEqual(fs.readdirSync(w.folder).sort(), ['Show - 1.mp4', 'Show - 10.en.srt']);
  w.age();
  await back(w.film());
  w.complete();
});

test('a library without an app needs none', async () => {
  const w = await world('none', { app: 'none' });
  const a = w.job();
  await aside(a);
  w.replace();
  await back(a);
  w.complete();
  assert.deepEqual(w.asked, []);
});

// The job really dies: a process of its own does the first half and is killed there.
const killed = async (w, half) => {
  const a = { ...read(w.job()), jobLog: undefined };
  const code = `const a = JSON.parse(process.argv[1]); a.jobLog = () => {};
    const fs = require('fs');
    (async () => { ${half}; process.stdout.write('here'); setInterval(() => {}, 1000); })();`;
  const child = spawn(process.execPath, ['-e', code, JSON.stringify(a), step.aside, w.folder], { stdio: ['ignore', 'pipe', 'inherit'] });
  await new Promise((done, no) => {
    child.stdout.once('data', done);
    child.once('close', () => no(new Error('the half job stopped by itself')));
  });
  child.kill('SIGKILL');
  await new Promise((done) => { child.once('close', done); });
};
const ASIDE = 'await require(process.argv[2])(a)';
const at = (f) => `process.argv[3] + '/${f}'`;
const cases = {
  'before the source is replaced': { half: ASIDE, video: 'Show - 1.mkv' },
  'while the source is renamed': {
    half: `${ASIDE}; fs.renameSync(${at('Show - 1.mkv')}, ${at('Show - 1.mkv.partial.old')})`, video: 'Show - 1.mkv',
  },
  'after the replacement, before the app looked': {
    half: `${ASIDE}; fs.writeFileSync(${at('Show - 1.mp4')}, 'new'); fs.unlinkSync(${at('Show - 1.mkv')})`, video: 'Show - 1.mp4',
  },
};
for (const [name, c] of Object.entries(cases)) {
  test(`killed ${name}: the next job of any library puts all back`, async () => {
    const w = await world(`killed ${name}`);
    await killed(w, c.half);
    assert.ok(!fs.existsSync(path.join(w.folder, 'Show - 1.en.srt')));
    await back(w.film());
    assert.ok(!fs.existsSync(path.join(w.folder, 'Show - 1.en.srt')), 'a job this young may still run on the other machine');
    w.age();
    await back(w.film());
    w.complete();
    assert.ok(fs.existsSync(path.join(w.folder, c.video)));
  });
}
test('killed: the same file does not wait half an hour', async () => {
  const w = await world('killed same');
  await killed(w, ASIDE);
  await back(w.job());
  w.complete();
});

test('the app does not answer: the files stay aside, the job fails, the key stays secret, a later job helps', async () => {
  const w = await world('app away');
  const a = w.job();
  await aside(a);
  w.replace();
  for (const [status, url] of [[500, w.url], [401, w.url], [200, `http://user:${KEY}@127.0.0.1:1`], [200, `no address ${KEY}`]]) {
    w.status = status;
    a.userVariables.global.sonarr_url = url;
    delete a.variables.user.asideFailed;
    await assert.rejects(back(a), (e) => {
      assert.match(e.message, /stay aside until a later job/);
      assert.ok(!`${e.message} ${e.stack} ${JSON.stringify(e)} ${e.cause}`.includes(KEY));
      return true;
    });
  }
  await back(a); // the way of an error does not wait for the app again
  assert.ok(![...w.logs, JSON.stringify(a.variables)].join().includes(KEY));
  assert.ok(!fs.existsSync(path.join(w.folder, 'Show - 1.en.srt')));
  w.status = 200;
  w.age();
  await back(w.film());
  w.complete();
});

test('a subtitle file that came meanwhile is never overwritten', async () => {
  const w = await world('collision');
  const a = w.job();
  await aside(a);
  w.replace();
  w.afterScan = () => {
    fs.writeFileSync(path.join(w.folder, 'Show - 1.en.srt'), 'new from Bazarr');
    fs.writeFileSync(path.join(w.folder, 'Show - 1.de.forced.srt'), 'german');
  };
  await back(a);
  const text = (f) => fs.readFileSync(path.join(w.folder, f), 'utf8');
  assert.equal(text('Show - 1.en.srt'), 'new from Bazarr');
  assert.equal(text('Show - 1.earlier.en.srt'), 'english');
  assert.ok(!fs.existsSync(path.join(w.folder, 'Show - 1.earlier.de.forced.srt')), 'the same text is not kept twice');
});

// Tdarr renames the source away for two seconds, and a scan by the app in that moment would cost the files.
test('a video that keeps its name: files aside as well, and back without asking the app', async () => {
  const w = await world('same name');
  const a = w.sameName();
  await aside(a);
  fs.renameSync(w.video, `${w.video}.partial.old`);
  w.scan();
  fs.renameSync(`${w.video}.partial.old`, w.video);
  await back(a);
  w.complete();
  assert.deepEqual(w.asked, []);
});

test('killed while a video that keeps its name is renamed: it comes back', async () => {
  const w = await world('same name killed');
  await aside(w.sameName());
  fs.renameSync(w.video, `${w.video}.partial.old`);
  w.age();
  await back(w.film());
  w.complete();
  assert.equal(fs.readFileSync(w.video, 'utf8'), 'old video');
});

// A date that no new file has.
const DAY = new Date('2020-02-03T04:05:06Z');
const dated = (w) => { fs.utimesSync(w.video, DAY, DAY); return w; };
const off = (file) => (fs.statSync(file).mtimeMs - DAY) / 1000;
test('date: the result keeps the one of the source, before the app looks', async () => {
  const w = dated(await world('date'));
  const file = path.join(w.folder, 'Show - 1.mp4');
  const a = w.job();
  await aside(a);
  w.replace();
  let seen;
  w.afterScan = () => { seen = off(file); };
  await back(a);
  assert.deepEqual([seen, off(file)], [0, 0]);
});
// Jellyfin reads a file again only when its date moved by more than a second.
test('date: a result with the name of the source is two seconds younger', async () => {
  const w = dated(await world('date same name'));
  const a = w.sameName();
  await aside(a);
  fs.writeFileSync(w.video, 'new video');
  await back(a);
  assert.equal(off(w.video), 2);
});
test('date: a killed job keeps it too, but another file that came meanwhile has its own', async () => {
  const w = dated(await world('date killed'));
  await killed(w, cases['after the replacement, before the app looked'].half.replace("'new'", "'new video'"));
  w.age();
  await back(w.film());
  assert.equal(off(path.join(w.folder, 'Show - 1.mp4')), 0);
  const o = dated(await world('date newer'));
  const a = o.job();
  await aside(a);
  fs.writeFileSync(path.join(o.folder, 'Show - 1.mp4'), 'a better video from Sonarr');
  fs.unlinkSync(o.video);
  await back(a);
  assert.ok(off(path.join(o.folder, 'Show - 1.mp4')) > 1000);
});
test('date: one that cannot be set is reported and stops nothing', async () => {
  const w = dated(await world('date refused'));
  const a = w.job();
  await aside(a);
  w.replace();
  const { utimesSync } = fs;
  fs.utimesSync = (file, ...more) => { if (file.endsWith('.mp4')) throw new Error('not allowed'); utimesSync(file, ...more); };
  try { await back(a); } finally { fs.utimesSync = utimesSync; }
  w.complete();
  assert.match(w.logs.join(), /REPORT: the date of the source could not be kept/);
});

test('killed while the result is copied: the unfinished copy goes', async () => {
  const w = await world('unfinished');
  await aside(w.job());
  fs.writeFileSync(path.join(w.folder, 'Show - 1.mp4.tmp'), 'half');
  w.age();
  await back(w.film());
  w.complete();
  assert.ok(!fs.existsSync(path.join(w.folder, 'Show - 1.mp4.tmp')));
});

test('killed before the source is deleted: it stays and is reported', async () => {
  const w = await world('source left');
  await aside(w.job());
  fs.writeFileSync(path.join(w.folder, 'Show - 1.mp4'), 'new video');
  fs.renameSync(w.video, `${w.video}.partial.old`);
  w.age();
  await back(w.film());
  w.complete();
  assert.ok(fs.existsSync(`${w.video}.partial.old`));
  assert.match(w.logs.join(), /REPORT: .*Show - 1\.mkv\.partial\.old/);
});

test('a copy that takes longer than half an hour is no leftover', async () => {
  const w = await world('slow copy');
  await aside(w.job());
  const place = path.join(w.media, 'Series', '.tdarr-aside');
  const file = path.join(place, fs.readdirSync(place)[0], 'note.json');
  fs.writeFileSync(file, JSON.stringify({ ...JSON.parse(fs.readFileSync(file)), since: Date.now() - 3600000 }));
  fs.writeFileSync(path.join(w.folder, 'Show - 1.mp4.tmp'), 'still growing');
  await back(w.film());
  assert.ok(fs.existsSync(file));
  assert.ok(fs.existsSync(path.join(w.folder, 'Show - 1.mp4.tmp')));
});

test('without the app variables nothing is done at all', async () => {
  const w = await world('variables');
  const probe = { streams: [], format: {} };
  for (const [vars, says] of [[{ library: {}, global: {} }, /"app" must be/], [{ library: { app: 'radarr' }, global: {} }, /"radarr_url"/]]) {
    const a = { ...w.job(), userVariables: vars };
    a.inputFileObj.ffProbeData = probe;
    await assert.rejects(require(step.decide)(a), says);
  }
});

test('a file this flow made is not converted again', async () => {
  const w = await world('mark');
  const a = w.job();
  a.inputFileObj.ffProbeData = { streams: [], format: { tags: { comment: 'one-format 2' } } };
  assert.equal((await require(step.decide)(a)).outputNumber, 2);
});
test('a file of the first trial is not taken for finished', async () => {
  const w = await world('old mark');
  const a = w.job();
  a.inputFileObj.ffProbeData = { streams: [], format: { tags: { comment: 'one-format 1' } } };
  await assert.rejects(require(step.decide)(a), /has no picture/);
});
