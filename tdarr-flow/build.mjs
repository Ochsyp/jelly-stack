// Builds everything that goes into Tdarr:  node build.mjs [FOLDER]   ->  blocks/<block>/1.0.0/index.js, 1-settings.json, 2-convert.json
// Without a folder they are written beside this file.
// Each block is one file with all it needs in it, because Tdarr loads every block for itself.
import { mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const src = join(here, 'src');
const out = process.argv[2] || here;
const { SETTINGS, FORMS } = createRequire(import.meta.url)(join(src, 'settings.js'));

const wrap = (names) => names.map((n) => `${JSON.stringify(`./${n}`)}: function (module, exports, require) {\n${readFileSync(join(src, `${n}.js`), 'utf8')}}`).join(',\n');
const all = readdirSync(src).map((f) => f.replace(/\.js$/, ''));
const bundle = (names, details, body) => `'use strict';
// Made by build.mjs. Do not change it here.
Object.defineProperty(exports, '__esModule', { value: true });
exports.plugin = exports.details = void 0;
const parts = {
${wrap(names)}
};
const ready = {};
const load = (name) => {
  if (!parts[name]) return require(name);
  if (!ready[name]) { ready[name] = { exports: {} }; parts[name](ready[name], ready[name].exports, load); }
  return ready[name].exports;
};
const details = () => (${JSON.stringify(details, null, 1)});
exports.details = details;
const plugin = async (args) => {
${body}
};
exports.plugin = plugin;
`;

const input = (s) => ({
  label: s.label, name: s.name, type: s.type === 'switch' ? 'boolean' : 'string', defaultValue: s.value,
  inputUI: {
    type: s.type === 'choice' ? 'dropdown' : s.type === 'switch' ? 'switch' : 'text',
    ...(s.choices ? { options: s.choices } : {}),
    ...(s.when ? { displayConditions: { logic: 'AND', sets: [{ logic: 'AND', inputs: s.when.map(([name, value]) => ({ name, value, condition: '===' })) }] } } : {}),
  },
  tooltip: [s.tip, s.look ? '' : `Library variable: ${s.name}`].filter(Boolean).join('. '),
});
const base = (name, description, colour, icon, inputs, outputs) => ({
  name, description, style: { borderColor: colour }, tags: 'jelly-stack', isStartPlugin: false, pType: '', requiresVersion: '2.11.01', sidebarPosition: -1, icon, inputs,
  outputs: outputs.map((tooltip, i) => ({ number: i + 1, tooltip })),
});
const one = ['Go on'];
const BLOCKS = {
  look: ['Look at the film', 'orange', ['Work on it', 'Leave it alone'], 'Checks the settings and reads the film. Leaves alone what this flow has made, and what is on skip_film'],
  tracks: ['Choose the tracks', 'green', one, 'Languages, commentary, duplicates, covers and their order'],
  measure: ['Read the film once', 'green', one, 'One reading measures loudness, key frames, data rate and interlacing'],
  sound: ['Plan the sound', '#6efefc', one, 'What is copied, what is converted, and how much louder or quieter it gets'],
  subtitles: ['Plan the subtitles', '#6efefc', one, 'Into the film, into files beside it, or out'],
  picture: ['Plan the picture', 'orange', ['The whole film is fine already', 'Something to do'], 'Copied or encoded, and why'],
  encoder: ['Choose the encoder', 'orange', one, 'Tries each card with one second of picture'],
  command: ['Write the command', '#6efefc', one, 'Turns the plans into one ffmpeg command. Your own ffmpeg blocks go behind this one'],
  try: ['Try a few seconds', 'green', one, 'Runs the finished command for a few seconds, and leaves out what breaks it'],
  check: ['Check the result', 'orange', ['All good', 'Look at it yourself'], 'Decodes every picture and all the sound, and compares the film with the plan'],
  aside: ['Set subtitles aside', 'green', one, 'Sonarr and Radarr would delete the subtitle files beside the film'],
  replace: ['Replace the original', 'green', one, 'Looks once more that nothing has changed, then puts the new film in the place of the old one'],
  back: ['Put subtitles back', 'green', one, 'Tells Sonarr or Radarr, puts the subtitle files back, sets the date'],
  again: ['Is there another way?', 'orange', ['Try again', 'Give up', 'Too large, leave it alone'], 'Looks at where it failed and chooses what comes next'],
};
// Other names than any flow of your own has: Tdarr finds a block by its name alone, whatever folder it is in.
const pluginName = (key) => `jellyStack${key[0].toUpperCase()}${key.slice(1)}`;
const save = (key, text) => { const d = join(out, 'blocks', pluginName(key), '1.0.0'); mkdirSync(d, { recursive: true }); writeFileSync(join(d, 'index.js'), text); };
for (const [form, name] of Object.entries(FORMS)) {
  save(form, bundle(['languages', 'settings'], base(name, 'A library variable with the same name wins over the value here', 'green', 'faGear', SETTINGS.filter((s) => s.form === form).map(input), one),
    `  load('./settings').collect(${JSON.stringify(form)}, args);\n  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };`));
}
for (const [key, [name, colour, outputs, text]] of Object.entries(BLOCKS)) {
  save(key, bundle(all, base(name, text, colour, colour === 'orange' ? 'faQuestion' : key === 'replace' ? 'faArrowRight' : 'faGear', [], outputs), `  return load('./steps')[${JSON.stringify(key)}](args);`));
}

// The two flows.
const own = { ...FORMS, ...BLOCKS };
// How high Tdarr's editor draws each comment, so that it ends just above its block. Read again in the editor when a text changes.
const H = { jellyStackSettings_n_setPicture: 111, jellyStackConvert_n_measure: 51, jellyStackConvert_n_encoder: 96, jellyStackConvert_n_try: 51, jellyStackConvert_n_again: 186 };
const flow = (id, name, description) => {
  const f = { _id: id, name, description, tags: '', flowPlugins: [], flowEdges: [] };
  const put = (key, plugin, title, x, y, inputsDB = {}, version = '1.0.0') => f.flowPlugins.push({
    name: title, sourceRepo: own[plugin] ? 'Local' : 'Community', pluginName: own[plugin] ? pluginName(plugin) : plugin, version, inputsDB, fpEnabled: true, id: `${id}_${key}`, position: { x, y } });
  const line = (a, b, o = '1') => f.flowEdges.push({ source: `${id}_${a}`, sourceHandle: o, target: `${id}_${b}`, targetHandle: null, id: `${id}_${a}_${o}_${b}`, type: 'smoothstep', animated: true });
  const chain = (...keys) => keys.slice(1).forEach((k, i) => line(keys[i], k));
  const at = (key) => f.flowPlugins.find((p) => p.id === `${id}_${key}`).position;
  // A comment stands left (or right) of a block and just above it, with a line to it.
  const note = (to, dx, words) => { const h = H[`${id}_n_${to}`]; const p = at(to); put(`n_${to}`, 'comment', words, p.x + dx, p.y - 44 - h); line(`n_${to}`, to); };
  return { f, put, line, chain, note };
};
const write = (f, n) => writeFileSync(join(out, n), `${JSON.stringify(f, null, 1)}\n`);

const s = flow('jellyStackSettings', '1 - Settings', 'The values. Change only this flow');
const forms = Object.keys(FORMS);
const signs = { setPicture: 'Settings - Picture 🎯', setQuality: 'Settings - Quality 🎯', setEncoder: 'Settings - Encoder 🎯', setSound: 'Settings - Sound 🎯', setSubtitles: 'Settings - Subtitles & file 🎯', setSaving: 'Settings - Checks & saving 🎯' };
s.put('in', 'inputFile', 'The film to work on 📁', 0, 0, { fileAccessChecks: 'true' });
s.put('bad', 'failFlow', "Can't read the file 🚨", 190, 60, { reason: 'The file cannot be read' });
forms.forEach((k, i) => s.put(k, k, signs[k], 0, 130 + i * 62, Object.fromEntries(SETTINGS.filter((x) => x.form === k && !x.late).map((x) => [x.name, x.value]))));
s.put('go', 'goToFlow', 'Go to Flow 2 Convert ➡️', 0, 130 + 6 * 62, { flowId: 'jellyStackConvert', pluginId: 'jellyStackConvert_start' }, '2.0.0');
s.chain('in', ...forms, 'go');
s.line('in', 'bad', 'err1');
s.note('setPicture', -190, 'ℹ️ Double-click a block to change its values.\n\nA library variable with the same name wins, for example\nquality_nvidia_h264 = 23');
write(s.f, '1-settings.json');

const w = flow('jellyStackConvert', '2 - Convert', 'The work. The values are in 1 - Settings');
const [A, B, C] = [0, 560, 1120];
const fromUser = (name) => `{{{args.variables.user.${name}}}}`;
// 1 Look and decide
w.put('start', 'comment', '1 Look & decide - Start 🚀', A, 0);
w.put('own1', 'comment', 'Your own blocks, place 1: the film as it arrived 🧩', A, 60);
w.put('look', 'look', 'Look at the film 🔍', A, 136);
w.put('same', 'comment', 'Made by this flow, or on the skip list ✅', A + 145, 204);
w.put('tracks', 'tracks', 'Choose the tracks 🧮', A - 25, 204);
w.put('measure', 'measure', 'Read the film once ⏳', A - 25, 266);
w.put('sound', 'sound', 'Plan the sound 🧮', A - 25, 328);
w.put('subtitles', 'subtitles', 'Plan the subtitles 🧮', A - 25, 390);
w.put('picture', 'picture', 'Plan the picture: anything to do? 🔍', A - 25, 452);
w.put('fine', 'comment', 'Fine already, nothing to do ✅', A - 125, 528);
w.chain('start', 'own1', 'look', 'tracks', 'measure', 'sound', 'subtitles', 'picture', 'fine');
w.line('look', 'same', '2');
w.note('measure', -170, 'ℹ️ One reading measures everything: loudness, key frames and data rate.');
// 2 Convert
w.put('convert', 'comment', '2 Convert - Start 🚀', B, 0);
w.line('picture', 'convert', '2');
w.put('encoder', 'encoder', 'Choose the encoder 🔍', B, 60);
w.put('watch', 'compareFileSizeRatioLive', 'Stop if it gets too large ⏳', B, 122, { enabled: 'true', compareMethod: 'estimatedFinalSize', thresholdPerc: fromUser('watch_limit'), lowerThresholdPerc: '0', checkDelaySeconds: fromUser('watch_wait') });
w.put('begin', 'ffmpegCommandStart', 'Begin 📼', B, 184);
w.put('command', 'command', 'Write the command 📼', B, 260);
w.put('try', 'try', 'Try a few seconds first 🔍', B, 336);
w.put('run', 'ffmpegCommandExecute', 'Execute ⏳', B, 398);
w.put('own2', 'comment', 'Your own blocks, place 2: the finished film, before the check 🧩', B, 474);
w.chain('convert', 'encoder', 'watch', 'begin', 'command', 'try', 'run', 'own2');
w.note('encoder', 190, 'ℹ️ On a GPU worker, auto tries every card for one second: NVIDIA, Intel, AMD, VAAPI, Apple, Rockchip. If none works: the processor.');
w.note('try', -170, 'ℹ️ Your own ffmpeg blocks go in here, so the trial tests them too.');
// 3 Check and save
w.put('save', 'comment', '3 Check & save - Start 🚀', C, 0);
w.line('own2', 'save');
w.put('check', 'check', 'Check the result 🔍', C, 60);
w.put('move', 'moveToDirectory', 'Move to the review folder ⏳', C + 145, 128, { outputDirectory: fromUser('review_target'), keepRelativePath: 'false' }, '2.0.0');
w.put('wait', 'requireReview', 'Wait for your OK ⚠️', C + 145, 190);
w.put('test', 'checkFlowVariable', 'Replace the original? 🔍', C - 25, 272, { variable: 'keep_original', condition: '==', value: 'false' });
w.put('keep', 'copyToDirectory', 'Only a test: copy to the result folder ⏳', C + 120, 340, { outputDirectory: fromUser('test_target'), keepRelativePath: 'false', makeWorkingFile: 'false' });
w.put('hand', 'setWorkingFile', 'Tdarr keeps the original', C + 120, 408, { source: 'originalFile', customPath: '' });
w.put('aside', 'aside', 'Set subtitles aside 🧮', C - 50, 340);
w.put('replace', 'replace', 'Put the new film in its place 💾', C - 50, 402);
w.put('back', 'back', 'Put subtitles back, tell Sonarr or Radarr 🧮', C - 50, 464);
w.put('done', 'comment', 'Finished, the new film is in its place 🎉', C - 50, 540);
w.chain('save', 'check', 'test', 'aside', 'replace', 'back', 'done');
w.line('check', 'move', '2'); w.chain('move', 'wait', 'test'); w.line('test', 'keep', '2'); w.line('keep', 'hand');
// When something fails
w.put('error', 'onFlowError', 'When anything above fails 🚨', B, 600);
w.put('reset', 'resetFlowError', 'Reset the error ⚠️', B, 662);
w.put('again', 'again', 'Is there another way? 🔍', B, 724);
w.put('jump', 'goToFlow', 'Go back to 2 Convert ➡️', B - 165, 792, { flowId: 'jellyStackConvert', pluginId: 'jellyStackConvert_convert' }, '2.0.0');
w.put('fail', 'failFlow', 'Give up, the original stays 🚨🚨', B, 792, { reason: fromUser('fail_reason') });
w.put('big', 'comment', 'Too large, and you chose to leave the original alone ✅', B + 165, 792);
w.chain('error', 'reset', 'again', 'jump'); w.line('again', 'fail', '2'); w.line('again', 'big', '3');
w.note('again', -170, 'ℹ️ If the encode fails, each new try is another one:\n1 Processor instead of the card\n2 Repair the film first\n3 Without the subtitles\n4 Keep the sound as it is\n\nIf it gets too large, or only sound or subtitles are wrong, the picture is not encoded again.');
write(w.f, '2-convert.json');
console.log(`${s.f.flowPlugins.length} and ${w.f.flowPlugins.length} blocks, ${s.f.flowEdges.length + w.f.flowEdges.length} lines`);
