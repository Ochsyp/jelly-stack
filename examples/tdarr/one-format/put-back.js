// Asks Sonarr or Radarr to look at the folder again, waits for that, and puts the subtitle files back.
// Before that the result gets the date of its source.
// It also does all this for files an interrupted job left behind, so it stands at the start of the flow too.
// While the app does not answer, the files stay where they are: put back too early, the app deletes them.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const STALE_AFTER = 30 * 60 * 1000; // a job of the other machine needs a few minutes between aside and back
const WAIT_FOR_APP = 10 * 60 * 1000; // the nightly container update restarts the apps

const lastChange = (file) => (fs.existsSync(file) ? fs.statSync(file).ctimeMs : 0);
const sleep = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

// The only place that holds the app's key. No error text of fetch leaves it, and a redirect is not followed,
// so neither the key nor an address can get into the job report.
// Tdarr hides the key as well, because the variable's name ends in api_key.
const ask = async (app, shared, what, body) => {
  let answer;
  try {
    answer = await fetch(`${String(shared[`${app}_url`]).replace(/\/+$/, '')}/api/v3/${what}`, {
      method: body ? 'POST' : 'GET',
      headers: { 'X-Api-Key': String(shared[`${app}_api_key`]), 'Content-Type': 'application/json' },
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

// How many folders in a row, upwards from the title's own, the app's path of a title has in common with ours.
// The app has the library under another path, and two titles can have folders of the same name.
const fit = (folders, title) => {
  const theirs = String(title).split(/[\\/]/).filter(Boolean).reverse();
  return Math.max(...folders.slice(1).map((_, i) => { // the first one is the library, never a title
    const ours = folders.slice(0, i + 2).reverse();
    const differs = theirs.findIndex((name, k) => name !== ours[k]);
    return differs < 0 ? theirs.length : differs;
  }));
};

// Only the files of this job are worth waiting for an app that does not answer; others get one try.
const rescan = async (args, note, library, patient) => {
  const { app } = note;
  const shared = args.userVariables.global || {};
  const until = Date.now() + (args.waitForApp || WAIT_FOR_APP);
  const folders = [path.basename(library), ...note.folder.split(path.sep)];
  const kind = app === 'sonarr' ? 'series' : 'movie';
  let command;
  for (;;) {
    // Tdarr can cancel a worker whose percentage stands still for five minutes, and this may take ten.
    args.updateWorker({ percentage: Math.min(99, 100 - ((until - Date.now()) / (args.waitForApp || WAIT_FOR_APP)) * 100) });
    try {
      if (!command) {
        const all = await ask(app, shared, kind);
        const [mine] = all.map((x) => ({ id: x.id, fit: fit(folders, x.path) }))
          .filter((x) => x.fit > 0).sort((a, b) => b.fit - a.fit);
        if (!mine) {
          args.jobLog(`REPORT: ${app} does not know this folder, so nobody asked it to look: ${note.folder}`);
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
      if (e.final || !patient || Date.now() > until) throw e;
      args.jobLog(`${e.message}, trying again`);
      await sleep(Math.min(15000, args.waitForApp || 15000));
    }
    if (Date.now() > until) throw new Error(`${app} did not finish in time`);
    await sleep(1000); // short, so that Bazarr does not start to search for the files meanwhile
  }
};

// Never overwrites: a file that came in the meantime stays, and ours gets a name of its own beside it.
// It is written under a name for the moment first, so that nothing leaves half a file under the real one.
const putBack = (args, from, folder, name, stem) => {
  if (!fs.existsSync(from)) return;
  const part = path.join(folder, `.${crypto.randomBytes(6).toString('hex')}.part`);
  const names = [name, `${stem}.earlier${name.slice(stem.length)}`];
  for (let i = 2; i < 20; i += 1) names.push(`${stem}.earlier${i}${name.slice(stem.length)}`);
  try {
    fs.copyFileSync(from, part);
    const { atime, mtime } = fs.statSync(from);
    fs.utimesSync(part, atime, mtime);
    const free = names.find((n) => !fs.existsSync(path.join(folder, n))
      || fs.readFileSync(path.join(folder, n)).equals(fs.readFileSync(part)));
    if (!free) throw new Error('No free name for a subtitle file');
    if (!fs.existsSync(path.join(folder, free))) {
      fs.renameSync(part, path.join(folder, free));
      if (free !== name) args.jobLog(`REPORT: a new subtitle file came meanwhile, the earlier one is now ${free}`);
    }
    fs.rmSync(from, { force: true });
  } catch (e) {
    if (e.code !== 'ENOENT' || fs.existsSync(from)) throw e; // otherwise another job has put it back
  } finally {
    fs.rmSync(part, { force: true });
  }
};

// Gives the result the date of its source, so that sorting by date still works. The size tells the result from
// a file that Sonarr or Radarr brought meanwhile.
const keepDate = (args, note, result) => {
  if (!note.date || !fs.existsSync(result) || fs.statSync(result).size !== note.size) return;
  // Under the same name Jellyfin reads a file again only when its date moved by more than a second.
  const later = note.result === note.original ? 2 : 0;
  try {
    fs.utimesSync(result, new Date(), note.date / 1000 + later);
  } catch (e) {
    args.jobLog(`REPORT: the date of the source could not be kept: ${e.code || e.message}`);
  }
};

const finish = async (args, library, place, mine) => {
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
  keepDate(args, note, at(note.result));
  if (!fs.existsSync(at(note.original)) && note.app !== 'none') await rescan(args, note, library, mine);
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
  const user = args.variables.user || {}; // Tdarr has none until a step makes it
  args.variables.user = user;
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
        await finish(args, library, place, mine);
      } catch (e) {
        if (e.code === 'ENOENT' && !fs.existsSync(path.join(place, 'note.json'))) {
          args.jobLog('Another job was quicker and has put these files back');
        } else if (mine) {
          user.asideFailed = 'yes';
          failure = e;
        } else {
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
