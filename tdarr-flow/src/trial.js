// Runs the finished command for a few seconds, before the long encode. If it fails, this finds what is guilty.
const path = require('path');
const { run, folderFor } = require('./film');
const { asExecute } = require('./command');

const SECONDS = 5;

const runAt = async (args, command, input, at) => {
  const c = asExecute(command, input);
  const seek = at > 0 ? ['-ss', String(at)] : [];
  const list = c.input.flatMap((a) => (a === '-i' ? [...seek, '-i'] : [a]));
  // Without this ffmpeg goes on after a sound track that cannot be converted at all.
  await run(args, SECONDS, [...list, ...seek, '-i', c.film, ...c.output, '-t', String(SECONDS),
    path.join(folderFor(args, 'trial'), `trial.${command.container}`)], { quiet: true, limit: 1800 });
};
const works = (args, command, input, at) => runAt(args, command, input, at).then(() => '', (e) => e.message || 'failed');

const withOnly = (command, keep) => ({ ...command, streams: command.streams.map((s) => ({ ...s, removed: s.removed || !keep(s) })) });
const isCoverHere = (s) => s.codec_type === 'video' && s.outputArgs.includes('attached_pic');
const withoutTitles = (command) => {
  const strip = (list) => list.filter((a, i) => {
    const pair = (k) => /^-metadata/.test(list[k] || '') && /^(title|handler_name)=/.test(list[k + 1] || '');
    return !pair(i) && !pair(i - 1);
  });
  return { ...command, streams: command.streams.map((s) => ({ ...s, outputArgs: strip(s.outputArgs) })), overallOuputArguments: strip(command.overallOuputArguments) };
};

// Returns the command that works. leave says what had to go; a fault in picture or sound is an error with a hint.
const tryCommand = async (args, command, input, length, say) => {
  const places = [0, ...(length > 6 * SECONDS ? [Math.floor(length / 2)] : [])];
  const leave = { covers: false, titles: false, subtitles: [] };
  let now = command;
  for (const at of places) {
    const test = (c) => works(args, c, input, at);
    const first = await test(now);
    if (!first) continue;
    say(`The trial failed ${at ? `at second ${at}` : 'at the start'}: ${first}`);
    const fail = (what, error) => { const e = new Error(`The trial failed because of the ${what}: ${error}`); e.hint = what; throw e; };
    const main = (s) => s.codec_type === 'video' && !isCoverHere(s);
    const bare = withoutTitles(now);
    let error = await test(withOnly(bare, main));
    if (error) fail('picture', error);
    const basic = (s) => main(s) || s.codec_type === 'audio';
    error = await test(withOnly(bare, basic));
    if (error) fail('sound', error);
    if (now.streams.some((s) => !s.removed && isCoverHere(s)) && await test(withOnly(bare, (s) => basic(s) || isCoverHere(s)))) {
      leave.covers = true;
      now = withOnly(now, (s) => !isCoverHere(s));
    }
    if (await test(withOnly(now, basic))) { leave.titles = true; now = withoutTitles(now); }
    for (const s of now.streams.filter((x) => !x.removed && !basic(x) && !isCoverHere(x))) {
      if (await test(withOnly(now, (x) => basic(x) || x.index === s.index))) {
        if (s.codec_type === 'subtitle') leave.subtitles.push(s.index);
        now = withOnly(now, (x) => x.index !== s.index);
      }
    }
    error = await test(now);
    if (error) fail('command', error);
  }
  return { command: now, leave };
};

module.exports = { tryCommand };
