// What several steps need to know about a video. The build writes this file into the steps that ask for it.
const { spawn } = require('child_process');
const { existsSync, readFileSync, statSync } = require('fs');
const path = require('path');

// Runs ffmpeg and returns what it printed.
const run = (ffmpeg, list) => new Promise((resolve, reject) => {
  const child = spawn(ffmpeg, ['-hide_banner', '-nostats', '-loglevel', 'level+info', '-y', ...list], { stdio: ['ignore', 'ignore', 'pipe'] });
  const stop = () => child.kill('SIGKILL');
  process.once('exit', stop); // cancelling a job ends the worker, and ffmpeg must not outlive it
  let text = '';
  child.stderr.on('data', (d) => { text = (text + d).slice(-200000); });
  child.on('error', reject);
  child.on('close', (code) => {
    process.removeListener('exit', stop);
    if (code === 0) {
      resolve(text);
      return;
    }
    const lines = text.trim().split('\n');
    const errors = lines.filter((l) => /\[(error|fatal)\]/.test(l));
    reject(new Error(`ffmpeg could not read the file: ${(errors.length ? errors.slice(0, 3) : lines.slice(-3)).join(' | ')}`));
  });
});

// The loudness in LUFS that the filter of this name found; -70 is silence.
const loudnessOf = (text, name) => {
  const part = text.split(`[${name} @`).find((p) => /Summary:/.test(p));
  const found = /I:\s+(-?[\d.]+) LUFS/.exec(part || '');
  return found ? Number(found[1]) : -70;
};

// Reads ffmpeg's packet list: the longest gap between two key frames in seconds, and the bytes of all packets.
const readPackets = (file) => {
  let base = 1; let last = null; let first = null; let end = 0; let gap = 0; let bytes = 0;
  readFileSync(file, 'utf8').split('\n').forEach((line) => {
    if (line.startsWith('#tb')) base = line.split(' ')[2].split('/').reduce((a, b) => a / b);
    if (!line || line.startsWith('#')) return;
    const c = line.split(',').map((x) => x.trim());
    const time = (Number(c[2]) || Number(c[1]) || 0) * base;
    bytes += Number(c[4]);
    if (first === null) first = time;
    end = Math.max(end, time + Number(c[3]) * base);
    // No mark means a key frame. Other bits say that a frame is cut away or that no other needs it.
    const mark = c.find((x) => x.startsWith('F='));
    if (mark && parseInt(mark.slice(2), 16) % 2 === 0) return;
    gap = Math.max(gap, time - (last === null ? first : last));
    last = time;
  });
  return { gap: Math.max(gap, end - (last || 0)), bytes, seconds: end - (first || 0) };
};

// Tells whether a file is still the one that was read: a better version may come while the old one is encoded.
const stateOf = (file) => {
  if (!existsSync(file)) return 'gone';
  const { size, mtimeMs } = statSync(file);
  return `${size} ${mtimeMs}`;
};

// Tdarr would overwrite another video that already has the name of the result.
const refuseTakenName = (original, result) => {
  if (path.basename(result) !== path.basename(original) && existsSync(path.join(path.dirname(original), path.basename(result)))) {
    throw new Error(`${path.basename(result)} is there already, beside ${path.basename(original)}. Keep one of the two.`);
  }
};

module.exports = { run, loudnessOf, readPackets, stateOf, refuseTakenName };
