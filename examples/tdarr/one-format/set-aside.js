// Moves the subtitle files beside the video away, before the video is replaced.
// Sonarr and Radarr delete every subtitle file they know when its video is gone, and it is: for good when it gets
// a new name, and for two seconds when it keeps its name.
// They wait in .tdarr-aside inside the library, with a note that says where they belong. The note is written
// first, so whatever stops the job from here on, the next job of any file can bring them back.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { stateOf, refuseTakenName } = require('./measure');

const SUBTITLE = /\.(srt|ass|ssa|sub|idx|vtt|smi|sup)$/i;

module.exports = async (args) => {
  const library = args.librarySettings.folder;
  const original = args.originalLibraryFile._id;
  const folder = path.dirname(original);
  const stem = path.parse(original).name;
  const result = path.join(folder, path.basename(args.inputFileObj._id));

  // The next step replaces the source, so this is the last moment to look.
  const { user } = args.variables;
  if (stateOf(original) !== user.source) throw new Error('The source changed or went while it was converted. It stays as it is.');
  refuseTakenName(original, result);

  const names = fs.readdirSync(folder).filter((n) => n.startsWith(`${stem}.`) && SUBTITLE.test(n));
  const id = crypto.randomBytes(8).toString('hex');
  const place = path.join(library, '.tdarr-aside', id);
  fs.mkdirSync(place, { recursive: true });
  // Paths inside the library only, because the other machine has it under another path.
  const note = {
    app: args.userVariables.library.app,
    folder: path.relative(library, folder),
    original: path.basename(original),
    result: path.basename(result),
    since: Date.now(),
    date: fs.statSync(original).mtimeMs, // the result gets it, once it is in its place
    size: fs.statSync(args.inputFileObj._id).size,
    files: names.map((name, i) => ({ name, as: String(i) })),
  };
  const draft = path.join(place, 'note.part');
  const handle = fs.openSync(draft, 'w');
  fs.writeSync(handle, JSON.stringify(note));
  fs.fsyncSync(handle);
  fs.closeSync(handle);
  fs.renameSync(draft, path.join(place, 'note.json'));
  note.files.forEach((f) => fs.renameSync(path.join(folder, f.name), path.join(place, f.as)));
  user.aside = id;
  args.jobLog(`${names.length} subtitle files set aside`);
  return { outputFileObj: args.inputFileObj, outputNumber: 1, variables: args.variables };
};
