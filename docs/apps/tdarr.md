# Tdarr

Tdarr turns every new video into one form that every device plays as it is. This page says what comes
out, when Tdarr works, and what happens to the original.

- **Why one form:** a device that cannot play a file makes Jellyfin convert it while someone watches.
  That is hard work for the host, and the film can stop and wait.
- **The way it converts is a flow.** This repository holds it, and [tdarr-flow.md](tdarr-flow.md) says
  how it works and how to use it elsewhere.

## The way of a file

```mermaid
flowchart TD
  N[A new file in the library] --> L[Tdarr reads it from beginning to end]
  L --> F([Has it the right form?])
  F -->|yes| S[It stays as it is]
  F -->|no| C[Only what does not fit is converted]
  C --> K([Is the new file complete and right?])
  K -->|yes| R[It takes the original's place]
  K -->|no| O[The original stays]
```

1. Tdarr looks for new files once an hour.
2. It reads the whole file: the picture, the sound, the tracks and the jump points.
3. A file that has the right form already is not converted again.
4. Otherwise only the part that does not fit is converted. A picture in the right form is copied without
   loss, even when the sound changes.
5. Tdarr reads the new file from beginning to end and compares it with the original.
6. Only then it takes the original's place. For a series or a film, Tdarr tells Sonarr or Radarr, which
   look at the folder again.
7. When something is wrong, Tdarr tries other ways. When none works, the original stays and the
   [media check](../host.md#the-media-check) says so.

## What comes out

| Part | Form | Why |
|---|---|---|
| File | MP4 | plays everywhere |
| Picture | one, H.264, 8 bit, at most 1080p | the same |
| Colours | normal ones; HDR is converted | HDR in this form would look grey |
| Quality | a fixed quality, not a fixed size: 25 on a graphics card, 20 on the processor | a calm film becomes small, a busy one gets what it needs |
| Data rate | at most 8000 kbit/s | keeps a busy film from growing without end |
| Jump points | one every 2 seconds | jumping in the film is quick. A file with more than 12 seconds between two of them is converted |
| Sound | AAC, at most one track for English and one for German | the best one of each |
| Channels | at most 5.1, with 576 kbit/s | a 7.1 track becomes 5.1 |
| Loudness | -16 LUFS for the film as a whole | films are equally loud, and quiet scenes stay quieter than loud ones |
| Subtitles | English, German and unmarked text tracks, inside the film | the only two languages here |

- **The size never decides about the form.** A film that grows is converted all the same, unless its
  picture has the right form already.
- **A film with neither an English nor a German track** keeps an unmarked one, or else its first choice.
- **Subtitle files beside the film:** English, German and unmarked ones stay. Files in other languages are
  deleted as the last step. After a failed conversion they stay too.

Three of these are not the flow's own defaults: German beside English, the deletion of subtitle files in
other languages, and the word to Sonarr or Radarr. Here they are
[variables of the libraries](tdarr-flow.md#change-a-setting).

## Broken files

A film without any sound counts as broken. So does one whose sound goes on without a picture, or
whose file is cut off. Tdarr does not convert it, and the job counts as failed.

Two lists in the folder `Review` on the media disk name what a person should look at:

| List | What it names |
|---|---|
| `broken-files.txt` | broken extras and videos, with the reason |
| `picture-without-sound.txt` | films whose picture goes on without sound: credits, or a scene |

## When it works

| Setting | Value | Why |
|---|---|---|
| Libraries | Movies, Series and Videos, all with the same flow | the three folders of the media disk |
| Search for new files | every hour, at all hours | |
| Order | the newest file first | a new episode does not wait behind old ones |
| The host's own node | works every day, one file at a time | the host also serves DNS and Jellyfin |
| Its hours | a conversion starts between 04:00 and 22:00 | one that runs goes on after 22:00 |
| Health check of new files | on, the quick one, 2 at a time | finds a file that cannot be opened |
| Caption check | off | after it, Tdarr deletes the `.srt` files beside the film |
| Nodes update themselves | on | a node and the server should have the same version |

**A second computer can help** with its graphics card. It rests, until someone starts Tdarr's node on it.
Then it converts two files at a time, which was faster than one or three when measured. New files do not
need it.

How much of the processor and which folders Tdarr gets stands in `docker-compose.yml`.

## Access

- Tdarr asks for a login, and each node for a key
  ([setup.md](../setup.md#tdarrs-login)).
- It has no list of allowed host names.

## Setting it up again

On a new host the backup image brings everything back, the flow's settings included. Without it:

1. **Login and key:** the two files, as [setup.md](../setup.md#tdarrs-login) says, before the first start.
2. **Libraries:** `/media/Movies`, `/media/Series` and `/media/Videos`, each with `/app/cache` as the
   folder for work in progress. Switch on the hourly search, and the caption check off.
3. **The flow:** import it as [tdarr-flow.md](tdarr-flow.md#bring-it-into-tdarr) says, and set these
   variables in each library:

   | Variable | Value |
   |---|---|
   | `sound_languages` | `eng, ger` |
   | `subtitle_languages` | `eng, ger, unmarked` |
   | `other_subtitles` | `delete` |
   | `app` | `radarr` for Movies, `sonarr` for Series, `none` for Videos |
   | `review_folder` | `/media/Review` |

   The flow reaches the two apps by four global variables: `sonarr_url`, `sonarr_api_key`, `radarr_url`
   and `radarr_api_key`.
4. **The node:** the hours and limits of the table above.
