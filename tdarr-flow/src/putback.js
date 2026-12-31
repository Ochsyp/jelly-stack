// Asks Sonarr or Radarr to look at the folder again, waits for that, and puts the subtitle files in their place: the
// ones from before and the new ones. It also does all this for files an interrupted job left behind, so it stands at the start of the flow too.
// While the app does not answer, the files stay where they are: put back too early, the app deletes them.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { there, sameState } = require('./film');

const STALE_AFTER = 30 * 60 * 1000; // a job of the other machine needs a few minutes between aside and back
const WAIT_FOR_APP = 10 * 60 * 1000; // the nightly container update restarts the apps

const lastChange = (file) => (fs.existsSync(file) ? fs.statSync(file).ctimeMs : 0);
// So that a power cut leaves no empty file under a finished name.
const sync = (file) => { const h = fs.openSync(file, 'r+'); try { fs.fsyncSync(h); } finally { fs.closeSync(h); } };
const sameContent = (a, b) => { try { return fs.readFileSync(a).equals(fs.readFileSync(b)); } catch (e) { return false; } }; // not ours to read
// A name of at most 255 bytes: the front is cut, whole letters only.
const short = (stem, rest) => {
  const letters = [...stem];
  while (letters.length > 1 && Buffer.byteLength(letters.join('') + rest) > 255) letters.pop();
  return letters.join('') + rest;
};
const sleep = (ms) => new Promise((resolve) => { setTimeout(resolve, ms); });

// The only place that holds the app's key. No error text of fetch leaves it, and a redirect is not followed,
// so neither the key nor an address can get into the job report.
// Tdarr hides the key as well, because the variable's name ends in api_key.
// The address may be several, with a space between: a helper on another computer does not know the names inside Docker.
// They are tried in this order, and a refusal by one counts only when no other answers.
const ask = async (app, shared, what, body) => {
  let error;
  for (const address of String(shared[`${app}_url`]).split(/[\s,]+/).filter(Boolean)) {
    try {
      const answer = await fetch(`${address.replace(/\/+$/, '')}/api/v3/${what}`, {
        method: body ? 'POST' : 'GET',
        headers: { 'X-Api-Key': String(shared[`${app}_api_key`]), 'Content-Type': 'application/json' },
        body: body && JSON.stringify(body),
        redirect: 'error',
        signal: AbortSignal.timeout(60000),
      });
      if (answer.ok) return await answer.json();
      error = new Error(`${app} answers with status ${answer.status}`);
      error.final = [401, 403, 404].includes(answer.status);
    } catch (e) { /* the next address, or the error below */ }
  }
  throw error || new Error(`${app} does not answer`);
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
  let old = false;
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
        // A command that runs already is handed out again. It may have read the folder before our film was in it.
        old = old === false && command.status !== 'queued';
      }
      const { status } = await ask(app, shared, `command/${command.id}`);
      if (status === 'completed' && old) {
        command = undefined;
        old = null; // once more, and that one began after our film was there
        continue;
      }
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

// Gives a file its place in one step. False if the name is taken, also if that happened just now.
const settle = (from, to) => {
  try {
    fs.linkSync(from, to);
  } catch (e) {
    if (e.code === 'EEXIST') return false;
    if (e.code === 'ENOENT') throw e;
    if (there(to)) return false;
    fs.renameSync(from, to); // a drive without links
    return true;
  }
  fs.rmSync(from, { force: true });
  return true;
};

// A new file beside others, never over one. The same content is there already, or it gets a number.
const putNew = (from, folder, name, part = path.join(folder, `.${crypto.randomBytes(6).toString('hex')}.part`)) => {
  fs.mkdirSync(folder, { recursive: true });
  const { name: stem, ext } = path.parse(name);
  for (let i = 1; i < 50; i += 1) {
    const target = path.join(folder, i === 1 ? name : short(stem, `.${i}${ext}`));
    if (!there(target)) {
      try { fs.copyFileSync(from, part); sync(part); if (settle(part, target)) return path.basename(target); } finally { fs.rmSync(part, { force: true }); }
    }
    if (sameContent(from, target)) return path.basename(target);
  }
  throw new Error(`No free name for ${name}`);
};

// Moves a file back to its place and tells its name there. One that came in the meantime stays, and ours gets a name of its own beside it.
const putBack = (args, from, folder, name, stem) => {
  if (!there(from)) return name; // an earlier job was interrupted after this one
  const names = [name, short(stem, `.earlier${name.slice(stem.length)}`)];
  for (let i = 2; i < 20; i += 1) names.push(short(stem, `.earlier${i}${name.slice(stem.length)}`));
  let free;
  try {
    free = names.find((n) => {
      const to = path.join(folder, n);
      if (settle(from, to)) return true;
      if (!sameContent(from, to)) return false;
      fs.rmSync(from); // it is there already
      return true;
    });
  } catch (e) {
    if (e.code !== 'ENOENT' || there(from)) throw e; // otherwise another job has put it back
    return name;
  }
  if (!free) throw new Error('No free name for a subtitle file');
  if (free !== name) args.jobLog(`REPORT: a new subtitle file came meanwhile, the earlier one is now ${free}`);
  return free;
};

// Finishes what a job began to save: its own, or one that was cut off anywhere between "aside" and "back".
const finish = async (args, library, place, mine) => {
  const noteFile = path.join(place, 'note.json');
  // A note of the first version knows no new files, no copy and no source.
  const note = { fresh: [], copy: '.tdarr-none.tmp', source: 'unknown', ...JSON.parse(fs.readFileSync(noteFile, 'utf8')) };
  const folder = path.join(library, note.folder);
  const at = (name) => path.join(folder, name);
  const original = at(note.original);
  const result = at(note.result);
  const target = note.subtitles ? path.join(note.subtitles, note.folder) : folder;
  const part = path.join(target, `${path.parse(note.copy).name}.part`);
  [at(note.copy), part].forEach((f) => fs.rmSync(f, { force: true })); // unfinished copies
  if (result !== original && there(original) && there(result) && !there(result).size) fs.rmSync(result); // its name, taken but not filled yet
  const saved = there(result) && there(result).size === note.size && !sameState(result, note.source);
  if (saved && result !== original && there(original)) {
    if (sameState(original, note.source)) {
      fs.rmSync(original);
      args.jobLog('REPORT: an interrupted job had saved the new film, but the old one was still beside it. It is removed now');
    } else args.jobLog(`REPORT: a newer version of ${note.original} came beside ${note.result}. Keep one of the two`);
  }
  // Only then the original stayed, with its own subtitles in it. In any doubt the new files are kept.
  const stayed = there(original) && (sameState(original, note.source) || (result !== original && !there(result)));
  if (!there(original) && note.app !== 'none') await rescan(args, note, library, mine);
  if (!there(folder)) {
    args.jobLog('REPORT: the folder of these subtitle files is gone, they stay aside');
    return [];
  }
  const placed = note.files.map((f) => at(putBack(args, path.join(place, f.as), folder, f.name, path.parse(note.original).name)));
  // Counted on the disk, not in the note.
  const found = placed.filter(there).length;
  args.jobLog(`${found} subtitle files are back`);
  if (found < placed.length && !mine) args.jobLog(`REPORT: ${placed.length - found} of ${placed.length} subtitle files of an interrupted job are gone`);
  note.fresh.forEach((f) => {
    const from = path.join(place, f.as);
    if (!there(from)) return;
    if (!stayed) {
      if (note.subtitles && !there(note.subtitles)) throw new Error(`The folder ${note.subtitles} is not there`);
      const name = putNew(from, target, f.name, part);
      args.jobLog(saved ? `New subtitle file: ${name}` : `REPORT: the film of this subtitle file got another name or was changed since. Look whether they still belong together: ${name}`);
    }
    fs.rmSync(from);
  });
  const more = fs.readdirSync(place).filter((n) => !['note.json', 'note.part'].includes(n));
  if (more.length) {
    args.jobLog(`REPORT: ${more.length} files in .tdarr-aside are not in their note, so they stay there`);
    return placed;
  }
  fs.unlinkSync(noteFile);
  fs.rmdirSync(place);
  return placed;
};

const list = (folder) => {
  try {
    return fs.readdirSync(folder);
  } catch (e) {
    return []; // not a folder, not ours to read, or gone since
  }
};

const putBackAll = async (args, user) => {
  const libraries = path.dirname(args.librarySettings.folder);
  const current = path.relative(libraries, args.originalLibraryFile._id);
  const staleAfter = args.staleAfter || STALE_AFTER;
  let failure;
  for (const library of list(libraries).map((n) => path.join(libraries, n))) {
    const aside = path.join(library, '.tdarr-aside');
    for (const id of list(aside)) {
      let place = path.join(aside, id);
      const mine = id === user.aside;
      try {
        const noteFile = path.join(place, 'note.json');
        if (!fs.existsSync(noteFile)) {
          // The note comes before the first file is moved, so only copies are in here.
          if (Date.now() - fs.statSync(place).mtimeMs > staleAfter) {
            list(place).filter((n) => /^(note\.part|n\d+)$/.test(n)).forEach((n) => fs.rmSync(path.join(place, n)));
            fs.rmdirSync(place);
          }
          continue;
        }
        const note = JSON.parse(fs.readFileSync(noteFile, 'utf8'));
        const same = path.relative(libraries, path.join(library, note.folder, note.original)) === current
          || path.relative(libraries, path.join(library, note.folder, note.result)) === current;
        if (mine && user.asideFailed) continue; // already tried in this job
        // A large result takes a while to copy, so the job counts as alive while Tdarr's copy still grows.
        const alive = Math.max(note.since || 0, ...[note.copy, note.result].filter(Boolean)
          .map((f) => lastChange(path.join(library, note.folder, f))));
        if (!mine && !same && Date.now() - alive < staleAfter) continue;
        if (!mine) {
          args.jobLog('Found subtitle files that an interrupted job left behind');
          // Under a new name only this job has them. If the other one lives after all, it finds its note gone and stops.
          place = path.join(aside, crypto.randomBytes(8).toString('hex'));
          fs.renameSync(path.join(aside, id), place);
        }
        const placed = await finish(args, library, place, mine);
        if (mine) user.placed = placed;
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
};

module.exports = { putBackAll, putNew, sync };
