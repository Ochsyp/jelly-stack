// Reading a video with ffmpeg. The build writes this file into the steps that ask for it.
const { spawn } = require('child_process');
const { readFileSync } = require('fs');

// Runs ffmpeg and returns what it printed.
const run = (ffmpeg, list) => new Promise((resolve, reject) => {
  const child = spawn(ffmpeg, ['-hide_banner', '-nostats', '-y', ...list], { stdio: ['ignore', 'ignore', 'pipe'] });
  const stop = () => child.kill('SIGKILL');
  process.once('exit', stop); // cancelling a job ends the worker, and ffmpeg must not outlive it
  let text = '';
  child.stderr.on('data', (d) => { text = (text + d).slice(-200000); });
  child.on('error', reject);
  child.on('close', (code) => {
    process.removeListener('exit', stop);
    if (code === 0) resolve(text);
    else reject(new Error(`ffmpeg could not read the file: ${text.trim().split('\n').slice(-3).join(' | ')}`));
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
    if (c.includes('F=0x0')) return;
    gap = Math.max(gap, time - (last === null ? first : last));
    last = time;
  });
  return { gap: Math.max(gap, end - (last || 0)), bytes, seconds: end - (first || 0) };
};

module.exports = { run, loudnessOf, readPackets };
