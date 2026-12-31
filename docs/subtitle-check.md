# The subtitle check

A subtitle file made for another version of an episode comes too early or too late. Bazarr moves a new
file by one amount, but it does not see that a file still does not fit. `host/subtitle-check.py` finds
such files at night. It can also repair them; that is off until you switch it on.

- [What it finds](#what-it-finds)
- [How it repairs](#how-it-repairs)
- [Switching it on](#switching-it-on)
- [The way back](#the-way-back)
- [Commands](#commands)

## What it finds

1. **It compares** the English with the German file of each episode and film. Two files that fit each
   other are taken as right.
2. **Where they do not fit, it finds the wrong one.** A file Bazarr took out of the film itself is
   right. Otherwise three pieces of sound of 4 minutes decide.
3. **Where there is only one of the two languages,** it compares that file with the sound.

The files that do not fit, and how many seconds they are off, are in the list
`Review/subtitles-that-do-not-fit.txt` on the media disk. The log, `/var/log/subtitle-check.log`,
holds numbers only.

**It keeps out of the way:** it works from 23:00 to 02:30, on one file at a time, with the lowest
priority. It leaves out files that changed in the last day, and it stands still while a release is
being installed. The first round takes some nights; after that it looks only at what is new or changed.

**What it cannot tell:**

- Two files that are off by the same amount fit each other, so it takes both as right.
- A file that is off by more than a minute is found only if the other language fits the sound. It is
  then listed without the number of seconds.
- Music and effects can cover the speech. Then the file counts as unclear and is not listed.

## How it repairs

Only the times in a file change. Its words, their order and the encoding stay as they are.

```mermaid
flowchart TD
  A[A file on the list] --> B[Listen to the whole film]
  B --> C{Is the other language right<br>in each third of the film?}
  C -->|yes| D[Fit a copy to it]
  C -->|no| E{Is the repair by<br>the sound on?}
  E -->|yes| F[Fit a copy to the sound]
  E -->|no| N[Nothing changes]
  D --> G{Does the copy fit the sound?}
  F --> G
  G -->|yes| H[Keep the old file, put the copy in its place]
  G -->|no| N
```

| Way | Compares with | Program |
|---|---|---|
| the other language | the English file for a German one, and the other way round | the one that Bazarr brings for fitting, used in its container |
| the sound alone | the speech in the film | its own code |

**A copy replaces the file only if:**

- none of 17 places over the film is surely off by more than 1 second;
- it fits the other language in all three thirds, or, by the sound alone, at least 5 of 9 places are
  surely right;
- no part that fitted before has moved.

**What it leaves alone:**

- **A file younger than 8 days:** Bazarr may still replace it with a better one.
- **A film or a file that changes meanwhile,** links, and files in UTF-16.
- **What it could not repair once.** The list says so. It tries again when one of the files changes.

Bazarr does not notice a repair and does not have to: the name of the file stays.

**What it cannot do:** where music covers the speech for long, nothing is sure and nothing is repaired.
Near a cut, single lines can stay off by some seconds. The sound alone cannot repair a file made for another
speed.

## Switching it on

1. **Repair ten files now** with `--trial 10`. It works by day, from 06:30 to 22:45, and takes ten
   different series. It says how long it needs. Ctrl-C ends it after the file it is at.
2. **Look at three of them.** The trial names three films and three minutes in each. The text must come
   with the speech.
3. **Switch it on** with `--on`. It then repairs at most 10 files in each of the first two nights, and
   40 in the later ones.

The repair by the sound alone has its own switches, because its proof is thinner. Look at all ten films
of its trial before you use `--sound-on`.

## The way back

The old files lie in `Review/old-subtitles` on the media disk **for two days**. The first night after
that deletes them. A file there that somebody has changed stays.

`--back` switches both ways off and puts every old file back that is still kept. A subtitle file that
has changed since its repair stays as it is.

## Commands

Each is `sudo /srv/jelly-stack/host/subtitle-check.py` with one of these:

| Option | What it does |
|---|---|
| `--look` | Shows how far it is and how many files it could try. It changes nothing |
| `--trial 10` | Repairs ten files at once with the other language, then stops |
| `--status` | Shows the films of the last trial or night, and until when `--back` reaches them |
| `--on`, `--off` | Repairs every night with the other language, or no longer |
| `--sound-trial 10`, `--sound-on`, `--sound-off` | The same with the sound alone |
| `--back` | Switches both off and puts the old files back |
