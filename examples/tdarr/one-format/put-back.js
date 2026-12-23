// Asks Sonarr or Radarr to look at the folder again, waits for that, and puts the subtitle files back.
// It also does this for files an interrupted job left behind, so it stands at the start of the flow too.
// While the app does not answer, the files stay where they are: put back too early, the app deletes them.
const fs = require('fs');
const path = require('path');

const STALE_AFTER = 30 * 60 * 1000; // a job of the other machine needs a few minutes between aside and back
const WAIT_FOR_APP = 10 * 60 * 1000; // the nightly container update restarts the apps

const lastChange = (file) => (fs.existsSync(file) ? fs.statSync(file).ctimeMs : 0);
const sleep = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

// The only place that holds the app's key. No error text of fetch leaves it, and a redirect is not followed,
// so neither the key nor an address can get into the job report.
const ask = async (app, shared, what, body) => {
  let answer;
  try {
    answer = await fetch(`${String(shared[`${app}_url`]).replace(/\/+$/, '')}/api/v3/${what}`, {
      method: body ? 'POST' : 'GET',
      headers: { 'X-Api-Key': String(shared[`${app}_key`]), 'Content-Type': 'application/json' },
      body: body && JSON.stringify(body),
      redirect: 'error',
      signal: AbortSignal.timeout(60000),
    });
    if (answer.ok) return await answer.json();
  } catch (e) {
    throw new Error(`${app} does not answer`);
  }
  const error = new Error(`${app} answers with status ${answer.status}`);
  error.final = [401, 403, 404].includes(answer.status);
  throw error;
};

const rescan = async (args, note) => {
  const { app } = note;
  const shared = args.userVariables.global || {};
  const until = Date.now() + (args.waitForApp || WAIT_FOR_APP);
  const own = note.folder.split(path.sep)[0];
  const kind = app === 'sonarr' ? 'series' : 'movie';
  let command;
  for (;;) {
    try {
      if (!command) {
        const all = await ask(app, shared, kind);
        const mine = all.find((x) => String(x.path).split(/[\\/]/).filter(Boolean).pop() === own);
        if (!mine) {
          args.jobLog(`${app} does not know this folder, so it deletes nothing in it`);
          return;
        }
        command = await ask(app, shared, 'command', app === 'sonarr'
          ? { name: 'RescanSeries', seriesId: mine.id } : { name: 'RescanMovie', movieId: mine.id });
      }
      const { status } = await ask(app, shared, `command/${command.id}`);
      if (status === 'completed') {
        args.jobLog(`${app} has looked at the folder again`);
        return;
      }
      if (['failed', 'aborted', 'cancelled', 'orphaned'].includes(status)) {
        command = undefined;
        throw new Error(`${app} could not look at the folder`);
      }
    } catch (e) {
      if (e.final || Date.now() > until) throw e;
      args.jobLog(`${e.message}, trying again`);
      await sleep(Math.min(15000, args.waitForApp || 15000));
    }
    if (Date.now() > until) throw new Error(`${app} did not finish in time`);
    await sleep(1000); // short, so that Bazarr does not start to search for the files meanwhile
  }
};

// Never overwrites: a file that came in the meantime stays, and ours gets a name of its own beside it.
const putBack = (args, from, folder, name, stem) => {
  if (!fs.existsSync(from)) return;
  const names = [name, `${stem}.earlier${name.slice(stem.length)}`];
  for (let i = 2; i < 20; i += 1) names.push(`${stem}.earlier${i}${name.slice(stem.length)}`);
  for (const n of names) {
    const to = path.join(folder, n);
    try {
      fs.copyFileSync(from, to, fs.constants.COPYFILE_EXCL);
      const { atime, mtime } = fs.statSync(from);
      fs.utimesSync(to, atime, mtime);
      if (n !== name) args.jobLog(`REPORT: a new subtitle file came meanwhile, the earlier one is now ${n}`);
      fs.unlinkSync(from);
      return;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      if (fs.readFileSync(from).equals(fs.readFileSync(to))) {
        fs.unlinkSync(from);
        return;
      }
    }
  }
  throw new Error('No free name for a subtitle file');
};

const finish = async (args, library, place) => {
  const noteFile = path.join(place, 'note.json');
  const note = JSON.parse(fs.readFileSync(noteFile, 'utf8'));
  const folder = path.join(library, note.folder);
  const at = (name) => path.join(folder, name);
  // Tdarr renames the source away for a moment. Stopped right there, the video would be missing.
  if (!fs.existsSync(at(note.original)) && !fs.existsSync(at(note.result)) && fs.existsSync(at(`${note.original}.partial.old`))) {
    fs.renameSync(at(`${note.original}.partial.old`), at(note.original));
    args.jobLog('REPORT: an interrupted job had moved the source away, it is back');
  }
  // Tdarr's unfinished copy of the result. The source is still there, so nothing is lost with it.
  fs.rmSync(at(`${note.result}.tmp`), { force: true });
  if (fs.existsSync(at(`${note.original}.partial.old`))) {
    args.jobLog(`REPORT: the source is still there beside the result: ${note.original}.partial.old`);
  }
  if (!fs.existsSync(at(note.original)) && note.app !== 'none') await rescan(args, note);
  if (fs.existsSync(folder)) {
    note.files.forEach((f) => putBack(args, path.join(place, f.as), folder, f.name, path.parse(note.original).name));
    args.jobLog(`${note.files.length} subtitle files are back`);
  } else {
    args.jobLog('REPORT: the folder of these subtitle files is gone, they stay aside');
    return;
  }
  fs.unlinkSync(noteFile);
  fs.rmdirSync(place);
};

const list = (folder) => {
  try {
    return fs.readdirSync(folder);
  } catch (e) {
    return []; // not a folder, not ours to read, or gone since
  }
};

module.exports = async (args) => {
  const { user } = args.variables;
  const libraries = path.dirname(args.librarySettings.folder);
  const current = path.relative(libraries, args.originalLibraryFile._id);
  const staleAfter = args.staleAfter || STALE_AFTER;
  let failure;
  for (const library of list(libraries).map((n) => path.join(libraries, n))) {
    const aside = path.join(library, '.tdarr-aside');
    for (const id of list(aside)) {
      const place = path.join(aside, id);
      const mine = id === user.aside;
      try {
        const noteFile = path.join(place, 'note.json');
        if (!fs.existsSync(noteFile)) {
          // The note comes before the first file, so nothing is in here yet.
          if (Date.now() - fs.statSync(place).mtimeMs > staleAfter) {
            fs.rmSync(path.join(place, 'note.part'), { force: true });
            fs.rmdirSync(place);
          }
          continue;
        }
        const note = JSON.parse(fs.readFileSync(noteFile, 'utf8'));
        const same = path.relative(libraries, path.join(library, note.folder, note.original)) === current
          || path.relative(libraries, path.join(library, note.folder, note.result)) === current;
        if (mine && user.asideFailed) continue; // already tried in this job
        // A large result takes a while to copy, so the job counts as alive while Tdarr's copy still grows.
        const alive = Math.max(note.since, ...[`${note.result}.tmp`, note.result]
          .map((f) => lastChange(path.join(library, note.folder, f))));
        if (!mine && !same && Date.now() - alive < staleAfter) continue;
        if (!mine) args.jobLog('Found subtitle files that an interrupted job left behind');
        await finish(args, library, place);
      } catch (e) {
        if (mine) {
          user.asideFailed = 'yes';
          failure = e;
        } else if (e.code !== 'ENOENT') { // the other machine was quicker
          args.jobLog(`REPORT: left-behind subtitle files stay aside for now: ${e.message}`);
        }
      }
    }
    if (fs.existsSync(aside) && !list(aside).length) {
      try { fs.rmdirSync(aside); } catch (e) { /* another job just began to use it */ }
    }
  }
  if (failure) throw new Error(`The subtitle files stay aside until a later job can put them back: ${failure.message}`);
  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
};
