# The Tdarr flow

The folder [tdarr-flow/](../../tdarr-flow/) holds the flow that converts the films. It works in any
Tdarr, not only in this stack. What comes out of it is on the page [tdarr.md](tdarr.md#what-comes-out).

## What is in the folder

| Name | What it is |
|---|---|
| `src/` | the code, one file for each task |
| `build.mjs` | makes the blocks and both flows from `src/` |
| `blocks/` | the 20 finished blocks. Tdarr loads each one alone, so each holds all the code |
| `1-settings.json` | the first flow: only settings |
| `2-convert.json` | the second flow: the work |
| `test/` | the tests, with made-up films |

## How a film goes through it

```mermaid
flowchart TD
  S[1 - Settings] --> L[Look at the film and measure it]
  L --> F([Is it fine already?])
  F -->|yes| X[Nothing changes]
  F -->|no| C[2 - Convert]
  C --> K([Does the result pass the check?])
  K -->|yes| R[It takes the original's place]
  K -->|no| T([Is there another way?])
  T -->|yes| C
  T -->|no| O[The original stays]
```

1. The first flow collects the settings and hands them on.
2. The second flow reads the whole film once. It measures the loudness, the jump points and the data rate.
3. It converts only what does not fit.
4. It reads the result from beginning to end and compares it with the original.
5. If something fails, it tries again in another way: on the processor, with new time stamps, without
   subtitles, or with the old sound.
6. The new file takes the original's place only at the very end. If no way works, the original stays.

## Bring it into Tdarr

**In this stack** the blocks are there already: `docker-compose.yml` mounts `tdarr-flow/blocks`. Begin
with step 3.

1. Copy the folder `blocks` to `server/Tdarr/Plugins/FlowPlugins/LocalFlowPlugins/jelly-stack` in
   Tdarr's data.
2. Restart Tdarr's server. Its nodes fetch the blocks by themselves.
3. Open *Flows* in Tdarr and import `1-settings.json` and `2-convert.json`.
4. Make a library with **copies** of a few films, and choose the flow `1 - Settings` for it.
5. Look at the results. Then choose the flow for your real libraries.

Other flows and blocks in your Tdarr stay as they are: these have names of their own.

A flow replaces files. To see results without that, switch on *Only a test: keep the original* and name a
folder for them.

## Change a setting

There are two places, and the first one wins:

1. **A variable of the library,** with the name that the setting's help text shows. It survives a new
   version of the flow, so this is the better place.
2. **The form** in the flow `1 - Settings`. A double-click on a block opens it.

| Setting | Default | Change it when |
|---|---|---|
| `sound_languages` | `eng` | you want more than English sound, for example `eng, ger` |
| `subtitle_languages` | `eng, unmarked` | the same for subtitles |
| `other_subtitles` | `keep` | `delete` removes subtitle files in other languages beside a film |
| `app` | `none` | `sonarr` or `radarr` hears about each new file |
| `review_folder` | empty | doubtful results shall wait there for you |
| `always_mp4` | on | you want another format than MP4 with H.264 and AAC |

A wrong value stops the job, and the message names the setting and what it may be.

## Update it

- **The blocks** come with a release of this stack. The server restarts, and its nodes fetch them.
- **The two flows** stay as they are in Tdarr. A new setting has its default value until you import them
  again, and the release notes say when that is worth it.
- **At a second import** Tdarr says that the flow exists already. Choose *Update Existing Flow*, for both
  flows. *Create New Flow* makes a copy, and the first flow would still go on to the old second one.
  The import replaces the values in the form. The variables of a library stay.
- **A film that is being converted during an update** may stop too. Its original stays. Put it into
  the queue once more.

## When its blocks are gone

That happens after a way back to a release without the flow. A film then fails before the first block,
and the job report says `Plugin does not exist`. Nothing is converted, and the original stays.

A node that ran all the time still has its own copy of the blocks, and works with it until it is made
anew.

1. Choose another flow in the settings of each library.
2. Put the failed films into the queue again.

## Where it ran

| | State |
|---|---|
| Processor, H.264 | many real films |
| NVIDIA card, H.264 | many real films |
| Processor and NVIDIA card, HEVC | test films |
| Processor, AV1 | test films |
| Intel, AMD, VAAPI | ffmpeg accepts the command. It never ran on such a card |
| Apple, Rockchip | written from the documentation |
| Dolby Vision | no test film |
| Tdarr | version 3.14 on Linux, in Docker |

A card that does not work is noticed before the film begins, and the processor takes over.

## Change the code

1. Change a file in `src/`, never one in `blocks/`.
2. Build it:

```bash
node tdarr-flow/build.mjs
```

3. Run the tests that need Node alone. GitHub runs the same ones:

```bash
node tdarr-flow/test/0-rules.cjs
```

4. The other tests convert made-up films with the ffmpeg of an installed Tdarr node. The first lines of
   `test/all.sh` say how to start them.
