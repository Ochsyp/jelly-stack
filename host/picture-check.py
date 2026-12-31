#!/usr/bin/env python3

# -------------------------------------------------------
# Picture check
#
# Some films have missing scenes, no sound, grey colours or far too little data, and often a better
# version exists.
# This job, from cron seven times a day half an hour after the media search, finds them:
#   - broken: no sound at all, scenes missing for MISSING seconds or more in all, or Tdarr's last job
#     for the file ended with "BROKEN:". A scene is missing where neither the picture nor the sound
#     has anything. For MP4 the index of the file tells, so no film is read for it;
#   - grey: the marks of HDR on a picture of 8 bit;
#   - green: black lies below the lowest value a normal picture has. It is only listed;
#   - too little data: 1080p below LIMIT bits per pixel;
#   - what you wrote into Review/looks-bad.txt on the media disk. The line written once more means that
#     the new file is bad too.
# For each of them, except green, it asks Sonarr or Radarr for the releases and takes one only when
# the app itself allows it and it has clearly more data than the file.
#
# The app would move the old file away and only then take the new one. So the job holds each of its
# downloads back: it takes the app's category off it in qBittorrent, and the app no longer sees it.
# Once the download is finished, the job reads the whole film. A good one gets its category back, and
# the app imports it. One without sound or with missing scenes is deleted and its release blocked,
# and the old file has never moved. After the import the job compares the size: with less data than
# promised, that release is blocked too. After TRIES tries a file is only listed.
#
# Its searches count among the 20 a day of host/media-search.py, and come after what is missing. It
# holds back when that job does. A file that Tdarr's present flow made is judged by its download,
# not by its own size, so nothing goes in circles.
#
# After the install it only writes down what it would do. Its log holds numbers, never a title or a
# key; the titles are in Review/pictures.txt. An app that does not answer is a [WARN]; an [ERROR],
# which pages, means this job cannot work. scripts/ci/picture-check-test.py tests it.
#
#   sudo /srv/jelly-stack/host/picture-check.py             # what cron runs
#   sudo /srv/jelly-stack/host/picture-check.py --look      # show what it would do now, change nothing
#   sudo /srv/jelly-stack/host/picture-check.py --status    # what was found and what became of it, with titles
#   sudo /srv/jelly-stack/host/picture-check.py --trial 5   # work for five episodes only
#   sudo /srv/jelly-stack/host/picture-check.py --on        # from now on it works
#   sudo /srv/jelly-stack/host/picture-check.py --off       # from now on it only writes down
#   sudo /srv/jelly-stack/host/picture-check.py --back      # off, and the old files back from the recycle bin
# -------------------------------------------------------

import array
import collections
import datetime
import fcntl
import glob
import http.client
import importlib.util
import json
import os
import re
import sqlite3
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

# Without spaces: scripts/check-consistency.sh reads this line in every host script.
LOGFILE="/var/log/picture-check.log"
# An unfinished install of a release: every job stands still meanwhile.
TRANSACTION = '/var/lib/jelly-stack/transaction'
# The switches and what was found: readable by root only.
STATEDIR = '/var/lib/jelly-stack/picture-check'
LOCKFILE = '/run/picture-check.lock'
MEDIA = '/mnt/media'
# Where the containers see the media disk.
IN_APPS, IN_TDARR = '/data/media', '/media'
WISHES = MEDIA + '/Review/looks-bad.txt'
LISTFILE = MEDIA + '/Review/pictures.txt'
APP_DB = '/srv/jelly-stack/%s/%s.db'
TDARR = '/srv/jelly-stack/tdarr/server/Tdarr/DB2'
# In the comment of every file that Tdarr's present flow made.
MARK = 'converted by 2 - Convert'

LIMIT = .03             # bits per pixel, about 1.5 Mbit/s for a film in 1080p
MORE = 1.5              # a new file needs at least this many times the data
TRIES = 3
SETTLED = 20            # hours a file must have been seen unchanged, so that nothing still works on it
AGAIN = 30              # days until the next try when nothing better was found
STALE = 7               # days until a download that does not end counts as failed
KEPT = 14               # days a way back is remembered; the recycle bins keep files as long
RELEASES_TIMEOUT = 300  # seconds; the app answers only when all sources have
LOCK_WAIT = 600         # seconds for the media search to end
GREEN_BELOW = 12        # black is 16 in a normal picture of 8 bit
GREEN_SECONDS = 600     # in one run
MISSING = 10            # seconds without picture and sound, all such places together
SCENE = .2              # seconds; a shorter gap is none
INDEX_SECONDS = 600     # in one run, for the indexes of MP4 files
FILM_TIMEOUT = 3600     # seconds to read one download
READ_AGAIN = 60         # seconds until a file that could not be read is read once more
UNREADABLE = 'nothing that can be read'
PIECES = 10**7          # more pictures or pieces of sound than any film has
HOLD_WAIT = 60          # seconds until a download that was just started must be known to qBittorrent
TAG = 'picture-check'   # what qBittorrent's page shows on a download that is held back
VIDEO = ('.mkv', '.mp4', '.m4v', '.avi', '.ts', '.m2ts', '.mov', '.wmv', '.webm', '.mpg', '.mpeg')
FAULTS = ('broken', 'grey', 'green', 'wish', 'data')     # the worst first; what you named comes before what was measured
DONE = ('uploading', 'stalledUP', 'queuedUP', 'forcedUP', 'stoppedUP')     # qBittorrent's words for a finished download
GRABBED, IMPORTED, FAILED = 1, 3, 4     # the kinds of event in the history of both apps

# How the apps are asked, the 20 searches and when to hold back are the media search's.
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    'media_search', os.path.join(os.path.dirname(os.path.realpath(__file__)), 'media-search.py'))
media = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(media)

NAME, APPS, AppDown = media.NAME, media.APPS, media.AppDown
now = datetime.datetime.now

# KEY is the app and its film or lowest episode, and stays when the file is replaced. PARENT is the series or the
# film, PATH is relative to the media disk, CHANGED is when this file came there.
File = collections.namedtuple('File', 'key app id parent season episodes path size changed length pixels hd fps rate depth hdr sound anime profile name')


class CannotRead(Exception):
    """A database cannot be read now."""


def utc():
    return datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None, microsecond=0)


def moment(text):
    """A time from an app's database, which is UTC."""
    return datetime.datetime.fromisoformat(re.sub(r'\.\d+|Z$|\+00:00$', '', str(text)).replace(' ', 'T'))


def table(path, query, values=()):
    try:
        db = sqlite3.connect('file:%s?mode=ro' % path, uri=True, timeout=30)
        try:
            return db.execute(query, values).fetchall()
        finally:
            db.close()
    except sqlite3.Error:
        raise CannotRead(path) from None


def seconds(text):
    m = re.match(r'(?:(\d+)\.)?(\d+):(\d+):(\d+)', str(text or ''))
    return sum(int(x or 0) * n for x, n in zip(m.groups(), (86400, 3600, 60, 1))) if m else 0


def plain(title):
    return ''.join(c for c in str(title or '').casefold() if c.isalnum())


def make_file(app, number, parent, season, episodes, folder, relative, size, added, info, profile, name, anime=False):
    """A File from an app's database, or None while the app's facts are not those of the file on the disk."""
    path = '%s/%s' % (folder.rstrip('/'), relative)
    m = {k.lower(): v for k, v in json.loads(info or '{}').items()}
    try:
        width, height, fps, length = int(m['width']), int(m['height']), float(m['videofps']), seconds(m['runtime'])
        if not path.startswith(IN_APPS + '/') or not width * height * fps * length:
            return None
        path = path[len(IN_APPS) + 1:]
        there = os.stat('%s/%s' % (MEDIA, path))
        # An import keeps the old time of a file, so the app's own note counts too.
        changed = max(there.st_mtime, moment(added).replace(tzinfo=datetime.timezone.utc).timestamp())
    except (KeyError, TypeError, ValueError, OSError):
        return None
    if there.st_size != size:
        return None
    # Radarr names every track, Sonarr the first one and how many there are.
    sound = bool(m['audiostreams']) if 'audiostreams' in m else bool(m.get('audioformat')) and m.get('audiostreamcount') != 0
    return File('%s %d' % (app, min(episodes)), app, number, parent, season, tuple(sorted(episodes)), path, size, changed, length, width * height,
                1700 <= width <= 2000 or 1000 <= height <= 1100, fps, float(m.get('videobitrate') or 0) or size * 8 / length, int(m.get('videobitdepth') or 8),
                m.get('videotransfercharacteristics') in ('smpte2084', 'arib-std-b67'), sound, anime, profile, name)


# --- missing scenes ----------------------------------------------------------------------------------
def gaps(times):
    """The places without anything in one track, as (from, to). TIMES says when each piece of it begins."""
    times = sorted(times)
    steps = [b - a for a, b in zip(times, times[1:])]
    usual = sorted(steps)[len(steps) // 2] if steps else 0
    return [(t + usual, t + step) for t, step in zip(times, steps) if step > max(3.5 * usual, SCENE)]


def missing_in(tracks):
    """The seconds that lie in a gap of every track. A picture that stands still has a gap too, but its sound goes on."""
    both = tracks[0]
    for other in tracks[1:]:
        both = [(max(a, c), min(b, d)) for a, b in both for c, d in other if min(b, d) > max(a, c)]
    return sum(b - a for a, b in both if b - a >= SCENE)


def fault_of_film(app, path):
    """Why a finished download is no good, or '' when it is; None when that cannot be told now."""
    fault = read_film(app, path)
    # The app may have been starting, or its disk may be away, so once more before the file is to blame.
    if fault == UNREADABLE and runs(app) and media.free_bytes() is not None:
        time.sleep(READ_AGAIN)
        fault = read_film(app, path)
    return None if fault == UNREADABLE and not (runs(app) and media.free_bytes() is not None) else fault


def read_film(app, path):
    """The app's own ffprobe reads the whole film without decoding it: what is damaged is not there then."""
    with tempfile.TemporaryFile('w+', errors='replace') as out:
        try:
            subprocess.run(['docker', 'exec', app, 'nice', '-n', '19', '/app/bin/ffprobe', '-v', 'error', '-show_entries',
                            'packet=stream_index,pts_time,dts_time,duration_time:stream=index,codec_type:stream_disposition=attached_pic:format=duration',
                            '-of', 'compact', path], stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.DEVNULL, timeout=FILM_TIMEOUT)
        except (OSError, subprocess.SubprocessError):
            return None
        out.seek(0)
        times, picture, sound, length, end = collections.defaultdict(lambda: array.array('d')), [], [], None, 0
        for line in out:
            kind, *fields = line.rstrip('\n').split('|')
            x = dict(f.split('=', 1) for f in fields if '=' in f)
            if kind == 'packet':
                at = x.get('pts_time', 'N/A')
                at = x.get('dts_time', 'N/A') if at == 'N/A' else at
                if at != 'N/A':
                    times[x.get('stream_index')].append(float(at))
                    lasts = x.get('duration_time', 'N/A')
                    end = max(end, float(at) + (0 if lasts == 'N/A' else float(lasts)))
            elif kind == 'stream' and x.get('codec_type') == 'video' and x.get('disposition:attached_pic') != '1':
                picture.append(x.get('index'))
            elif kind == 'stream' and x.get('codec_type') == 'audio':
                sound.append(x.get('index'))
            elif kind == 'format':          # the last line
                length = 0 if x.get('duration', 'N/A') == 'N/A' else float(x['duration'])
    if length is None:
        return None if times else UNREADABLE        # cut off in the middle, or never begun
    if not times:
        return UNREADABLE
    picture, sound = ([i for i in found if i in times] for found in (picture, sound))
    if not picture or not sound:
        return 'no sound' if picture else 'no picture'
    # A file that was cut off still names its whole length. Subtitles count, because they may go on after the film.
    seconds_missing = missing_in([gaps(times[i]) for i in picture[:1] + sound]) + max(0, length - end)
    return 'missing scenes, %d seconds in all' % seconds_missing if seconds_missing >= MISSING else ''


def boxes(h, start, end):
    """The boxes an MP4 consists of, between two places: name, start and end of what is in them."""
    while start + 8 <= end:
        h.seek(start)
        size, name = struct.unpack('>I4s', h.read(8))
        head = 8
        if size == 1:
            size, head = struct.unpack('>Q', h.read(8))[0], 16
        size = size or end - start
        if size < head:
            return
        yield name, start + head, start + size
        start += size


def box(h, area, *names):
    for name in names:
        area = area and next(((a, b) for n, a, b in boxes(h, *area) if n == name), None)
    return area


def pairs(h, area, kind):
    """A table of an MP4: a count, then that many pairs."""
    h.seek(area[0] + 4)
    count = struct.unpack('>I', h.read(4))[0]
    if 8 * count > area[1] - area[0]:
        raise ValueError
    return list(struct.iter_unpack(kind, h.read(8 * count)))


def missing_in_mp4(path):
    """The seconds of missing scenes in an MP4, from its index alone: where nothing is, and where the picture is missing
    and the sound is silent. Tdarr's flow once filled missing sound with silence. But a good film can have dark, silent
    places whose equal pictures were left out, so the second number says nothing by itself."""
    with open(path, 'rb') as h:
        index = box(h, (0, os.fstat(h.fileno()).st_size), b'moov')
        tracks, scale = [], ticks(h, box(h, index, b'mvhd'))
        for name, *area in boxes(h, *index):
            media_area = name == b'trak' and box(h, area, b'mdia')
            if not media_area:
                continue
            h.seek(box(h, media_area, b'hdlr')[0] + 8)
            kind, unit = h.read(4), ticks(h, box(h, media_area, b'mdhd'))
            tables = box(h, media_area, b'minf', b'stbl')
            steps = pairs(h, box(h, tables, b'stts'), '>II') if kind in (b'vide', b'soun') else []
            if sum(n for n, _ in steps) > 2:        # a cover is one picture
                tracks.append((kind, unit, steps, box(h, tables, b'ctts'), box(h, area, b'edts', b'elst'), box(h, tables, b'stsz')))
        if {t[0] for t in tracks} != {b'vide', b'soun'}:
            return 0, 0
        found, silent = [], []
        for kind, unit, steps, later, edits, sizes in sorted(tracks, key=lambda t: t[0] != b'vide'):
            # Most films have no long steps in the picture, so nothing is worked out for them.
            if not found and sum(n * step for n, step in steps if step > SCENE * unit) < MISSING * unit:
                return 0, 0
            if sum(n for n, _ in steps) > PIECES:
                raise ValueError
            times, at = [], 0
            for n, step in steps:
                times += range(at, at + n * step, step) if step else [at] * n
                at += n * step
            if later:
                times = [t + x for t, x in zip(times, (x for n, x in pairs(h, later, '>Ii') for _ in range(n)))]
            begin = starts(h, edits, scale, unit) if edits else 0
            times = [t / unit + begin for t in times]
            found.append(gaps(times))
            if kind == b'soun':
                h.seek(sizes[0] + 4)
                one, count = struct.unpack('>II', h.read(8))
                if count > PIECES:
                    raise ValueError
                sizes = [one] * count if one else struct.unpack('>%dI' % count, h.read(4 * count))
                usual = sorted(sizes)[count // 2]
                silent.append(gaps(t for t, size in zip(times, sizes) if size * 5 > usual))
        return missing_in(found), missing_in(found[:1] + silent)


def ticks(h, area):
    """How many units a second has, from a box that begins with the times of its making."""
    h.seek(area[0])
    h.seek(area[0] + (20 if h.read(1)[0] else 12))
    return struct.unpack('>I', h.read(4))[0]


def starts(h, area, scale, unit):
    """When a track begins, in seconds: after an empty entry of its list, and without what the first one leaves out."""
    h.seek(area[0])
    long, count = h.read(1)[0], struct.unpack('>3xI', h.read(7))[0]
    begin = 0
    for _ in range(count):
        length, at = struct.unpack('>Qq', h.read(16)) if long else struct.unpack('>Ii', h.read(8))
        h.read(4)
        if at >= 0:
            return begin - at / unit
        begin += length / scale
    return begin


# --- the downloads -----------------------------------------------------------------------------------
class Client:
    """qBittorrent, with the login that the app itself uses for it."""

    def __init__(self, app):
        key = 'tvcategory' if app == 'sonarr' else 'moviecategory'
        rows = table(APP_DB % (app, app), "select Settings from DownloadClients where Implementation = 'QBittorrent' and Enable = 1")
        settings = {k.lower(): v for k, v in json.loads(rows[0][0]).items()} if len(rows) == 1 else {}
        self.category = settings.get(key)
        if not self.category:
            raise AppDown('qbittorrent')
        self.url, self.headers = media.address('qbittorrent') + '/api/v2/', {}
        if settings.get('apikey'):
            self.headers['Authorization'] = 'Bearer ' + settings['apikey']
        else:
            answer = self.send('auth/login', {'username': settings.get('username') or '', 'password': settings.get('password') or ''})[1]
            self.headers['Cookie'] = '; '.join(c.split(';')[0] for c in answer.get_all('Set-Cookie') or [])

    def send(self, path, form=None):
        request = urllib.request.Request(self.url + path, None if form is None else urllib.parse.urlencode(form).encode(), headers=self.headers)
        try:
            with media.opener.open(request, timeout=media.TIMEOUT) as answer:
                return answer.read(), answer.headers
        except (OSError, ValueError, http.client.HTTPException):
            raise AppDown('qbittorrent') from None

    def get(self, path):
        try:
            return json.loads(self.send('torrents/' + path)[0])
        except ValueError:
            raise AppDown('qbittorrent') from None

    def torrent(self, download):
        return next(iter(self.get('info?hashes=' + download.lower())), None)

    def films(self, download, torrent):
        """The films in a download, by their path in the apps; what is far smaller than the largest is a sample or an extra."""
        files = [f for f in self.get('files?hash=' + download.lower()) if f.get('priority') and f['name'].lower().endswith(VIDEO)]
        most = max((f['size'] for f in files), default=0)
        return ['%s/%s' % (torrent['save_path'].rstrip('/'), f['name']) for f in files if f['size'] * 10 >= most]

    def hold(self, download):
        self.send('torrents/addTags', {'hashes': download.lower(), 'tags': TAG})
        self.send('torrents/setCategory', {'hashes': download.lower(), 'category': ''})

    def give(self, download):
        self.send('torrents/setCategory', {'hashes': download.lower(), 'category': self.category})
        self.send('torrents/removeTags', {'hashes': download.lower(), 'tags': TAG})

    def delete(self, download):
        self.send('torrents/delete', {'hashes': download.lower(), 'deleteFiles': 'true'})


class Job:
    def __init__(self, look):
        self.look = look                    # it writes no file at all
        self.on = os.path.exists(STATEDIR + '/on')
        self.trial = 0 if self.on else read_trial()
        self.files, self.unsure = {}, set()     # by key; and the keys whose facts are not known now
        self.owner = {}                     # (app, episode or film) -> the key of its file
        self.hits = {}                      # key -> its fault now
        self.queued, self.marked = set(), set()     # paths Tdarr works on, and those its present flow made
        self.named = {}                     # how many lines of the user's list name a file, by key
        self.unknown = []                   # lines of the user's list that fit nothing
        self.apps, self.queues, self.config, self.held, self.search = {}, {}, {}, {}, None
        self.lists, self.blocked = {}, set()    # what each app has blocked; what this run blocked
        self.dropped = set()                # downloads this run took out of a queue
        self.clients = {}                   # qBittorrent, by app
        self.verdicts, self.told = {}, set()    # what is wrong with a download, by its id; and those the log has named
        self.load()
        self.live = not look and bool(self.on or self.trial)

    # --- the log and the state ---------------------------------------------------------------------
    def say(self, level, text):
        line = '%-7s [%s] %s' % ('[%s]' % level, now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line)
        if not self.look:
            write_log(line)

    def load(self):
        empty = {'items': {}, 'trial': [], 'looked': {}, 'green': [], 'index': {}, 'poor': 0}
        self.state = dict(empty)
        try:
            with open(STATEDIR + '/state.json') as f:
                self.state.update({k: v for k, v in json.load(f).items() if k in empty and isinstance(v, type(empty[k]))})
        except FileNotFoundError:
            pass
        except (ValueError, AttributeError):
            # How many episodes the trial had begun is lost too, so it ends here.
            self.state, self.trial = dict(empty), 0
            self.say('WARN', 'The state file was damaged. Everything is looked at again.')
        self.items = self.state['items']

    def save(self):
        if not self.look:
            replace(STATEDIR + '/state.json', json.dumps(self.state), 0o600)

    # --- what there is -------------------------------------------------------------------------------
    def read_library(self):
        """Every episode and film the two apps know. Their extras are in neither database, so they are left alone."""
        sonarr, radarr = (APP_DB % (app, app) for app in APPS)
        episodes, first = collections.defaultdict(list), {}
        for number, file, episode in table(sonarr, 'select Id, EpisodeFileId, EpisodeNumber from Episodes where EpisodeFileId > 0'):
            episodes[file].append(number)
            first[file] = min(episode, first.get(file, episode))
        rows = [('sonarr', i, series, season, episodes[i], folder, path, size, added, info, profile, '%s S%02dE%02d' % (title, season, first[i]), kind == 2)
                for i, series, season, path, size, added, info, folder, title, kind, profile in table(
                    sonarr, 'select f.Id, f.SeriesId, f.SeasonNumber, f.RelativePath, f.Size, f.DateAdded, f.MediaInfo, s.Path, s.Title, s.SeriesType, '
                            's.QualityProfileId from EpisodeFiles f join Series s on s.Id = f.SeriesId') if i in episodes]
        rows += [('radarr', i, film, 0, [film], folder, path, size, added, info, profile, '%s (%s)' % (title, year))
                 for i, film, path, size, added, info, folder, title, year, profile in table(
                     radarr, 'select f.Id, m.Id, f.RelativePath, f.Size, f.DateAdded, f.MediaInfo, m.Path, x.Title, x.Year, m.QualityProfileId '
                             'from MovieFiles f join Movies m on m.Id = f.MovieId join MovieMetadata x on x.Id = m.MovieMetadataId')]
        for row in rows:
            key = '%s %d' % (row[0], min(row[4]))
            file = make_file(*row)
            self.owner.update({(row[0], e): key for e in row[4]})
            if file:
                self.files[key] = file
            else:
                self.unsure.add(key)

    def read_tdarr(self):
        """What Tdarr works on and what its present flow made; the paths it calls broken."""
        database, known, broken, last = TDARR + '/SQL/database.db', set(), set(), {}
        for path, comment, decision in table(database, "select json_extract(json_data, '$._id'), json_extract(json_data, '$.ffProbeData.format.tags.comment'), "
                                                       'transcode_decision_maker from filejsondb where json_valid(json_data)'):
            path = str(path)[len(IN_TDARR) + 1:]
            known.add(path)
            if decision == 'Queued':
                self.queued.add(path)
            if MARK in str(comment):
                self.marked.add(path)
        for path, end, status, folder, number in table(database, "select json_extract(json_data, '$.file'), json_extract(json_data, '$.end'), json_extract(json_data, '$.status'), "
                                                                 "json_extract(json_data, '$.job.footprintId'), json_extract(json_data, '$.job.jobId') from jobsjsondb "
                                                                 "where json_valid(json_data) and json_extract(json_data, '$.job.type') = 'transcode'"):
            path = str(path)[len(IN_TDARR) + 1:]
            if end and end > last.get(path, (0,))[0]:
                last[path] = end, status, folder, number
        for key, f in list(self.files.items()):
            if f.path not in known:         # new: Tdarr has not looked at it yet
                self.unsure.add(key)
                del self.files[key]
                continue
            end, status, folder, number = last.get(f.path, (0, '', '', ''))
            if status == 'Transcode error' and end / 1000 > f.changed and says_broken(folder, number):
                broken.add(f.path)
        return broken

    def wishes(self):
        """How many lines name each file, by key: 'Title S01E02' or 'Title (2001)', one a line; None when that is not known."""
        try:
            with open(WISHES, encoding='utf-8', errors='replace') as f:
                lines = [x.strip() for x in f.read(1_000_000).splitlines()]
        except FileNotFoundError:
            lines = []
        except OSError:
            return None
        lines = [x for x in lines if x and not x.startswith('#')]
        names = collections.defaultdict(set)
        for app, query in (('sonarr', 'select e.Id, s.Title, e.SeasonNumber, e.EpisodeNumber from Episodes e join Series s on s.Id = e.SeriesId'),
                           ('radarr', 'select m.Id, x.Title, x.Year, null from Movies m join MovieMetadata x on x.Id = m.MovieMetadataId')) if lines else ():
            for number, title, a, b in table(APP_DB % (app, app), query):
                key = self.owner.get((app, number))
                if not key:
                    continue
                if b is None:
                    names[plain(title), None].add(key)
                    names[plain('%s %s' % (title, a)), None].add(key)
                else:
                    names[plain(title), (a, b)].add(key)
        found = collections.Counter()
        for line in lines:
            m = re.match(r'(.+?)[\s,.:_-]*S(\d{1,4})\s?E(\d{1,4})\b', line, re.I)
            keys = names.get((plain(m[1]), (int(m[2]), int(m[3]))) if m else (plain(line), None), set())
            # Two films of the same name: only the year tells which one is meant.
            if len(keys) == 1:
                found.update(keys)
            else:
                self.unknown.append(line[:200])
        return found

    def history(self, app, number, since=None):
        """The rows of an episode or a film, the oldest first: id, kind, time, release, download, more."""
        rows = table(APP_DB % (app, app), 'select Id, EventType, Date, SourceTitle, DownloadId, Data from History where %s = ? order by Date, Id' % (
            'EpisodeId' if app == 'sonarr' else 'MovieId'), (number,))
        return [r for r in rows if since is None or moment(r[2]) >= since]

    def has_little(self, f):
        """Whether the picture has too little data. What Tdarr's present flow made may rightly need little, so there
        the size of the download counts; without a note of it, the file counts as good."""
        limit = LIMIT * f.pixels * f.fps
        if not f.hd or f.rate >= limit:
            return False
        if f.path not in self.marked:
            return True
        sizes = [size_in(r[5]) for r in self.history(f.app, f.episodes[0]) if r[1] == IMPORTED]
        return bool(sizes) and 0 < sizes[-1] * 8 / f.length < limit

    def was_grey(self, f):
        """Tdarr can give a grey file its colours back, but not what 8 bit lost, so it stays on the list until another
        download has replaced it."""
        item = self.items.get(f.key, {})
        return item.get('fault') == 'grey' and ('run' in item or 'first' in item or not any(
            r[1] == IMPORTED for r in self.history(f.app, f.episodes[0], datetime.datetime.fromisoformat(item['found']))))

    def judge(self):
        """The fault of each file, by key."""
        broken, self.named = self.read_tdarr(), self.wishes()
        wishes = self.named or {}
        green, looked = set(self.state['green']), self.state['looked']
        for key, f in self.files.items():
            size, gone, silent = self.state['index'].get(key, (0, 0, 0))
            # Silence counts for the file that was named, not for the new one that came for it.
            named = key in wishes and 'better' not in self.items.get(key, {})
            if not f.sound or f.path in broken or size == f.size and (gone >= MISSING or named and silent >= MISSING):
                self.hits[key] = 'broken'
            elif f.hdr and f.depth < 10 or self.was_grey(f):
                self.hits[key] = 'grey'
            elif key in green and looked.get(key) == f.size and key not in wishes:
                self.hits[key] = 'green'
            elif key in wishes:
                self.hits[key] = 'wish'
            elif self.has_little(f):
                self.hits[key] = 'data'

    def read_indexes(self):
        """How much is missing in each MP4, read once for each file."""
        until = time.monotonic() + INDEX_SECONDS
        index = self.state['index'] = {k: v for k, v in self.state['index'].items() if k in self.files or k in self.unsure}
        todo = [f for k, f in self.files.items() if f.path.lower().endswith(('.mp4', '.m4v')) and index.get(k, [0])[0] != f.size]
        for n, f in enumerate(todo):
            if time.monotonic() > until or os.path.exists(TRANSACTION):
                self.say('INFO', '%d files are not read for missing scenes yet.' % (len(todo) - n))
                break
            try:
                index[f.key] = [f.size, *(round(s, 1) for s in missing_in_mp4('%s/%s' % (MEDIA, f.path)))]
            except OSError:
                pass                        # it may be gone since; the next run sees
            except (TypeError, ValueError, IndexError, struct.error):
                index[f.key] = [f.size, 0, 0]   # no index this can read, which says nothing about the film

    def note(self):
        """What was found goes into the state; what is good again leaves it."""
        for key, item in list(self.items.items()):
            if key in self.hits or key in self.unsure or 'run' in item or 'back' in item and key in self.files:
                continue
            if 'first' in item and age(item['since']) < datetime.timedelta(days=KEPT):
                continue
            del self.items[key]
        for key, fault in self.hits.items():
            f = self.files[key]
            item = self.items.setdefault(key, {'found': utc().isoformat(), 'since': now().isoformat(), 'size': f.size, 'tries': 0, 'next': '', 'bad': []})
            if item['size'] != f.size:
                item.update(size=f.size, since=now().isoformat())
            item['fault'] = fault
        for key, item in self.items.items():
            if self.named is None or key not in self.files:
                continue
            count = self.named.get(key, 0)
            # A line more than before: what is there now is bad. While a download runs, it is about the file that goes.
            if count > item.get('named', 0) and 'run' not in item:
                item['again'] = True
            item['named'] = count

    def open_items(self):
        """What is still poor. Green is only listed, and what was replaced is not judged again."""
        return {k: v for k, v in self.items.items() if k in self.hits and not {'better', 'back'} & set(v) and v['fault'] != 'green'}

    # --- the apps ------------------------------------------------------------------------------------
    def reachable(self, app, work):
        """Run WORK for an app; when the app does not answer, say so once and leave it out."""
        if app not in self.apps:
            return None
        try:
            return work(self.apps[app])
        except (AppDown, CannotRead) as e:
            down = e.args[0] if isinstance(e, AppDown) else app
            self.say('WARN', '%s did not answer as expected; the next run tries again.' % NAME[down])
            self.apps.pop(down, None)
            self.config.pop(down, None)
            if down == 'qbittorrent':
                self.clients.clear()
            return None

    def connect(self):
        """The apps, their queues, and why no search may start in one of them."""
        for app in ('prowlarr',) + APPS:
            try:
                self.apps[app] = media.App(app)
            except AppDown:
                self.say('WARN', '%s is not running; the next run tries again.' % NAME[app])
        self.search = media.Job(live=self.live, look=self.look)
        # The media search tested the paused ones half an hour ago.
        works = self.reachable('prowlarr', lambda a: {s['id'] for s in a.get('indexer') if s['enable']} - {
            s['indexerId'] for s in a.get('indexerstatus')} - set(self.search.state['paused']))
        queues = {app: self.reachable(app, self.search.read_queue) for app in APPS}
        self.queues = {app: queue for app, queue in queues.items() if queue is not None}
        for app in self.queues:
            self.reachable(app, self.meet_client)
        self.held = self.search.hold(self.queues, works)
        self.held.update({app: 'qBittorrent does not answer' for app in self.queues if app not in self.clients and app not in self.held})
        coming = sum(max(float(r.get('sizeleft') or 0) for r in records) for queue in self.queues.values() for records in queue.values())
        self.space = (media.free_bytes() or 0) - coming - media.KEEP_FREE
        for app in self.queues:
            settings = self.reachable(app, lambda a: dict(a.get('config/downloadclient'), **a.get('config/mediamanagement')))
            if settings is not None:
                self.config[app] = settings
                if not settings.get('recycleBin'):
                    self.held.setdefault(app, 'it has no recycle bin, so the old files would be lost')

    def meet_client(self, app):
        """Log in to qBittorrent, and note how much of each download that is held back is still to come."""
        client = Client(app.app)
        for key, item in self.items.items():
            run = item.get('run', {})
            if key.startswith(app.app + ' ') and 'held' in run and 'passed' not in run:
                torrent = client.torrent(run['held'])
                run['left'] = (torrent or {}).get('amount_left') or 0
                for record in self.queues[app.app].get(run['held'], []):
                    record['sizeleft'] = run['left']
        self.clients[app.app] = client

    def missing_waits(self):
        """Whether the media search still has something missing to search for in this round."""
        if not os.path.exists(media.STATEDIR + '/on'):
            return False
        done, start = self.search.state['searched'], self.search.state['round']
        return any(done.get(k, '') < start for app in self.queues if app not in self.held
                   for k in self.reachable(app, lambda a, q=self.queues[app]: self.search.missing(a, q)) or {})

    # --- after a download ----------------------------------------------------------------------------
    def follow(self):
        """What became of the downloads this job started. Switched off, it still ends those that run: nobody else gives
        back what is held."""
        if media.downloads_paused():
            # Time during which nothing may load does not count against a download.
            for item in self.items.values():
                if 'run' in item:
                    item['run']['at'] = now().isoformat()
            self.save()
        for key, item in list(self.items.items()):
            app = key.split(' ')[0]
            if app not in self.config or key in self.unsure:
                continue
            if 'run' in item:
                self.reachable(app, lambda a, k=key, i=item: self.follow_one(a, k, i))
            elif not self.live:
                continue
            elif 'again' in item:
                # Your word counts more than the tries so far, and than a file that --back has put back.
                if 'better' in item:
                    if not self.reachable(app, lambda a, i=item: self.block(a, i, i['title'], i['grab'])):
                        continue
                    self.say('INFO', 'You named a new file as bad; that release is blocked.')
                for word in ('better', 'back', 'again'):
                    item.pop(word, None)
                item.update(tries=0, next='')
            elif 'better' in item and self.hits.get(key) == 'broken':
                # Tdarr found out only later that the new file is broken.
                if self.reachable(app, lambda a, i=item: self.block(a, i, i['title'], i['grab'])):
                    del item['better']
                    self.say('INFO', 'A new file turned out broken; that release is blocked.')
            else:
                continue
            self.save()

    def grab_of(self, key, run):
        """What the app noted since this download began, and the line that says it took it."""
        rows = self.history(key.split(' ')[0], int(key.split(' ')[1]), datetime.datetime.fromisoformat(run['started']))
        return rows, next((r for r in rows if r[1] == GRABBED and plain(r[3]) == plain(run['title'])), None)

    def hold_back(self, app, key, item):
        """Take the app's category off a download, so that the app does not see it; False while qBittorrent does not know it."""
        grab = self.grab_of(key, item['run'])[1]
        torrent = grab and grab[4] and app.app in self.clients and self.clients[app.app].torrent(grab[4])
        if not torrent:
            return False
        self.clients[app.app].hold(grab[4])
        item['run'].update(held=grab[4], grab=grab[0], left=torrent.get('amount_left') or 0)
        self.save()
        return True

    def hold_new(self):
        """Hold back what this run started, before any of it can be finished."""
        until = time.monotonic() + HOLD_WAIT
        while True:
            rest = [k for k, v in self.items.items() if 'run' in v and not {'held', 'passed'} & set(v['run'])
                    and not self.reachable(k.split(' ')[0], lambda a, k=k, v=v: self.hold_back(a, k, v))]
            if not rest or time.monotonic() >= until:
                break
            time.sleep(3)
        if rest:
            self.say('WARN', '%d downloads could not be held back in qBittorrent. If one is imported meanwhile, its film is read after that.' % len(rest))

    def follow_held(self, app, item):
        """A download that the app does not see: read the finished film, then give it to the app or delete it."""
        run, client = item['run'], self.clients.get(app.app)
        if not client:
            return
        download = run['held']
        if download not in self.verdicts and 'bad' not in run:
            torrent = client.torrent(download)
            if not torrent:
                self.give_up(item, 'is gone from qBittorrent')
                return
            if torrent.get('state') in DONE and torrent.get('progress') == 1:
                films = client.films(download, torrent)
                verdict = '' if films else 'no film in it'
                for path in films:
                    verdict = fault_of_film(app.app, path)
                    if verdict != '':
                        break
                if verdict is None:
                    self.say('WARN', 'A finished download could not be read; the next run tries again.')
                    if age(run.setdefault('unread', now().isoformat())) < datetime.timedelta(days=STALE):
                        return
                    verdict = UNREADABLE
            elif age(run['at']) >= datetime.timedelta(days=STALE):
                verdict = 'not ended in %d days' % STALE
            else:
                return
            self.verdicts[download] = verdict
        fault = run.get('bad') or self.verdicts[download]
        if fault:
            run['bad'] = fault              # first, so that a run that is cut off goes on here
            self.save()
            client.delete(download)
            self.queues[app.app].pop(download, None)
            if not self.block(app, item, run['title'], run['grab']):
                return
            del item['run']
            word = 'A download has %s; that release is blocked, and the old file is still there.' % fault
        else:
            client.give(download)
            run.update(passed=True, at=now().isoformat())
            word = 'A download is whole, so the app may import it.'
        if download not in self.told:       # once for a pack
            self.told.add(download)
            self.say('INFO', word)

    def follow_one(self, app, key, item):
        run, f = item['run'], self.files.get(key)
        rows, grab = self.grab_of(key, run)
        done = next((r for r in reversed(rows) if r[1] == IMPORTED), None)
        if done and f and f.id != run['id']:
            if not grab or done[4] != grab[4]:
                # Another download brought it, so it is looked at like any other file. The one that is held back is of
                # no use any more, unless another episode waits for it.
                if 'held' in run and 'passed' not in run and not any(
                        k != key and v.get('run', {}).get('held') == run['held'] for k, v in self.items.items()):
                    if app.app not in self.clients:
                        return
                    self.clients[app.app].delete(run['held'])
                del self.items[key]
                return
            # What could not be held back is read only now.
            unread = '' if 'passed' in run or not f.sound else fault_of_film(app.app, '%s/%s' % (IN_APPS, f.path))
            if unread is None:
                self.say('WARN', 'A new file could not be read; the next run tries again.')
                return
            good = f.sound and not unread and (run['fault'] == 'broken' or (size_in(done[5]) or f.size) >= run['need'])
            if not good and not self.block(app, item, run['title'], grab[0]):
                return
            del item['run']
            item.setdefault('first', {'path': run['path'], 'size': run['size'], 'parent': f.parent, 'fault': run['fault']})
            item.update(size=f.size, since=now().isoformat())
            if good:
                item.update(better=now().isoformat(), title=run['title'], grab=grab[0])
                self.say('INFO', 'A new file is in, and better than the old one.')
            else:
                self.say('INFO', 'A new file has %s; that release is blocked.' % (unread or ('less data than promised' if f.sound else 'no sound')))
            return
        if 'passed' not in run and ('held' in run or self.hold_back(app, key, item)):
            self.follow_held(app, item)
            return
        waited = age(run['at'])
        records = self.queues[app.app].get(grab[4]) if grab else None
        if grab and grab[4] in self.dropped:
            self.give_up(item, 'was not imported')      # another episode of the same download was first
        elif records:
            state, status = (str(records[0].get(k)).lower() for k in ('trackedDownloadState', 'trackedDownloadStatus'))
            stuck = state == 'importblocked' or state == 'importpending' and status in ('warning', 'error')
            # A refused import is seen twice before it counts: the first time the app may still be at it.
            if stuck and not run.get('stuck') or not stuck and waited < datetime.timedelta(days=STALE):
                run['stuck'] = stuck
                return
            app.api('DELETE', 'queue/%d?removeFromClient=true&blocklist=true&skipRedownload=true' % records[0]['id'], allowed=(404,))
            self.dropped.add(grab[4])
            del self.queues[app.app][grab[4]]
            self.give_up(item, 'was not imported' if stuck else 'did not end in %d days' % STALE)
        elif grab and (any(r[1] == FAILED for r in rows) or waited > datetime.timedelta(days=1)):
            self.give_up(item, 'failed')
        elif not grab and waited > datetime.timedelta(hours=1):
            del item['run']                 # the app never took it
            item['next'] = (now() + datetime.timedelta(days=1)).isoformat()

    def give_up(self, item, why):
        """The old file is still there, so this is a failed try and no more."""
        item['bad'].append(item.pop('run')['title'])
        item.update(tries=item['tries'] + 1, next='')
        self.say('INFO', 'A download %s; the old file is still there.' % why)

    def block(self, app, item, title, grab):
        """Block the release of a file that is in, and count the try; False when that has to wait."""
        if (app.app, title) not in self.blocked:
            # The app may then search again by itself, and that search counts too.
            again = all(self.config[app.app].get(k) is not False for k in ('autoRedownloadFailed', 'autoRedownloadFailedFromInteractiveSearch'))
            if again:
                if self.search.left() < 1:
                    return False
                self.search.spend(1)
            app.api('POST', 'history/failed/%d' % grab, allowed=(404,))
            self.blocked.add((app.app, title))
        item['bad'].append(title)
        item.update(tries=item['tries'] + 1, next='')
        return True

    # --- the searches --------------------------------------------------------------------------------
    def due(self):
        """What may be searched for now, as lists of keys that one search covers, the worst first."""
        waiting = {(app, r.get('episodeId' if app == 'sonarr' else 'movieId')) for app, queue in self.queues.items() for records in queue.values() for r in records}
        keys = [k for k, v in self.open_items().items() if v['tries'] < TRIES and 'run' not in v and v['next'] <= now().isoformat()
                and age(v['since']) >= datetime.timedelta(hours=SETTLED) and self.files[k].path not in self.queued
                and not {(self.files[k].app, e) for e in self.files[k].episodes} & waiting]
        if self.trial:
            begun = self.state['trial']
            keys = [k for k in keys if k in begun or len(begun) < self.trial and k.startswith('sonarr ')]
        keys.sort(key=lambda k: (FAULTS.index(self.items[k]['fault']), self.items[k]['tries'], self.files[k].name))
        units = {}
        for k in keys:
            f = self.files[k]
            # One search covers a season. Sonarr searches specials and anime episode by episode, so each one counts.
            alone = self.trial or f.app == 'radarr' or not f.season or f.anime
            units.setdefault(k if alone else (f.parent, f.season), []).append(k)
        return list(units.values())

    def start(self):
        units = self.due()
        for app, reason in sorted(self.held.items()):
            if any(self.files[u[0]].app == app for u in units):
                self.say('INFO', 'Not searching in %s now: %s.' % (NAME[app], reason))
        units = [u for u in units if self.files[u[0]].app in self.config and self.files[u[0]].app not in self.held]
        room = min(media.MAX_PER_RUN, self.search.left() - media.KEEP_FOR_REST)
        if not units or room <= 0:
            return
        if self.missing_waits():
            self.say('INFO', 'Not searching now: the media search is not through with what is missing.')
            return
        if not self.live:
            self.say('INFO', 'Would start %d of %d searches for better files.' % (min(room, len(units)), len(units)))
            return
        count = taken = 0
        for unit in units:
            app = self.files[unit[0]].app
            if count >= room or app not in self.config or app not in self.clients or len(self.queues[app]) >= media.QUEUE_FULL:
                continue
            if self.trial and unit[0] not in self.state['trial']:
                if len(self.state['trial']) >= self.trial:
                    continue
                self.state['trial'].append(unit[0])
            count += 1
            taken += self.reachable(app, lambda a, u=unit: self.find(a, u)) or 0
            self.hold_new()                 # at once: the next search can take minutes
        self.say('INFO', 'Started %d of %d searches for better files, and from them %d downloads.' % (count, len(units), taken))

    def find(self, app, unit):
        """One search: ask for the releases for these files, and take those that are clearly better."""
        f, sonarr = self.files[unit[0]], app.app == 'sonarr'
        present = {x['id']: x for x in app.get('episodefile?seriesId=%d' % f.parent if sonarr else 'moviefile?movieId=%d' % f.parent)}
        rank = ranks(app.get('qualityprofile/%d' % f.profile))
        if app.app not in self.lists:
            self.lists[app.app] = {plain(x.get('sourceTitle')) for x in app.get('blocklist?page=1&pageSize=5000')['records']}
        for k in unit:                      # first, so that a run that is cut off does not search again at once
            self.items[k]['next'] = (now() + datetime.timedelta(days=1)).isoformat()
        self.save()
        self.search.spend(1)
        if not sonarr:
            query = 'movieId=%d' % f.parent
        elif len(unit) > 1:
            query = 'seriesId=%d&seasonNumber=%d' % (f.parent, f.season)
        else:
            query = 'episodeId=%d' % f.episodes[0]
        releases = app.api('GET', 'release?' + query, timeout=RELEASES_TIMEOUT)[1] or []
        left, taken, refused = {k: self.files[k] for k in unit}, 0, 0
        # In the app's own order: the first one is what it would take itself.
        for release in sorted(releases, key=lambda r: r.get('releaseWeight') or 0):
            if not left or refused >= 3 or len(self.queues[app.app]) >= media.QUEUE_FULL:
                break
            covered = self.fits(app, release, left, present, rank)
            if not covered:
                continue
            for k, need in covered.items():
                x = left[k]
                self.items[k]['run'] = {'id': x.id, 'path': x.path, 'size': x.size, 'need': need, 'fault': fault_at_first(self.items[k]),
                                        'title': release['title'], 'started': utc().isoformat(), 'at': now().isoformat()}
            self.save()                     # first here too: the next run looks what became of it
            status, _ = app.api('POST', 'release', {'guid': release['guid'], 'indexerId': release['indexerId']},
                                timeout=media.TEST_TIMEOUT, allowed=(400, 404, 409, 500))
            if status >= 400:
                refused += 1
                for k in covered:
                    del self.items[k]['run']
                continue
            taken += 1
            self.space -= release['size']
            self.queues[app.app]['started ' + release['title']] = []
            for k in covered:
                del left[k]
        for k in left:
            self.items[k].update(tries=self.items[k]['tries'] + 1, next=(now() + datetime.timedelta(days=AGAIN)).isoformat())
        self.save()
        return taken

    def fits(self, app, release, left, present, rank):
        """The files this release may replace, each with the size it must have; none unless it is right for all it brings."""
        # What the app has against a release because of the file that is there is checked below. It names nothing else
        # then, so its list of blocked releases is asked here.
        if not release.get('downloadAllowed') or any(not str(r).startswith('Existing file') for r in release.get('rejections') or []):
            return {}
        title, size = plain(release.get('title')), release.get('size') or 0
        if not title or title in self.lists[app.app] or size > self.space:
            return {}
        episodes = {e.get('id') for e in release.get('mappedEpisodeInfo') or []} if app.app == 'sonarr' else {release.get('mappedMovieId')}
        keys = {self.owner[app.app, e] for e in episodes if (app.app, e) in self.owner}
        if not keys or not keys <= set(left):
            return {}
        covered = {}
        for k in keys:
            f, item, old, new = left[k], self.items[k], present.get(left[k].id), release['quality']
            if not old or not set(f.episodes) <= episodes or title in map(plain, item['bad']):
                return {}
            # The app would refuse such a file after the download.
            step = rank.get(new['quality']['id'], -1) - rank.get(old['quality']['quality']['id'], -1)
            if step < 0 or not step and (release.get('customFormatScore') or 0) < (old.get('customFormatScore') or 0):
                return {}
            if not step and str(self.config[app.app].get('downloadPropersAndRepacks')).lower() != 'donotprefer' and revision(new) < revision(old['quality']):
                return {}
            if item['fault'] == 'broken' and title in {plain(r[3]) for r in self.history(f.app, f.episodes[0]) if r[1] == GRABBED}:
                return {}                   # the broken file came from it
            need = 0
            if fault_at_first(item) != 'broken':
                # A broken file says nothing about how much data is much.
                need = MORE * max(0 if item['fault'] == 'broken' else f.size, item.get('first', {}).get('size', 0))
                lines, lines_now = new['quality'].get('resolution') or 0, old['quality']['quality'].get('resolution') or 0
                if lines >= 1080:
                    need = max(need, LIMIT * f.pixels * (max(1, lines / lines_now) ** 2 if lines_now else 1) * f.fps * f.length / 8)
            if size / len(episodes) * len(f.episodes) < need:
                return {}
            covered[k] = int(need)
        return covered

    # --- green pictures ------------------------------------------------------------------------------
    def look_for_green(self):
        """Dolby Vision without its marks looks green and purple. Three single frames of each file tell, once.
        The number of files that are left."""
        until, saved = time.monotonic() + GREEN_SECONDS, time.monotonic()
        looked = self.state['looked'] = {k: v for k, v in self.state['looked'].items() if k in self.files or k in self.unsure}
        self.state['green'] = [k for k in self.state['green'] if k in looked]
        todo = [f for k, f in self.files.items() if looked.get(k) != f.size and f.depth == 8 and not f.hdr]
        for n, f in enumerate(todo):
            if time.monotonic() > until or os.path.exists(TRANSACTION):
                return len(todo) - n
            values = [darkest(f.path, int(f.length * part)) for part in (.2, .5, .8)]
            if None in values and not runs('tdarr-node'):
                self.say('INFO', "Tdarr's node does not run, so the look for green pictures waits.")
                return len(todo) - n
            self.state['green'] = [k for k in self.state['green'] if k != f.key]
            if None not in values and max(values) < GREEN_BELOW:
                self.state['green'].append(f.key)
            looked[f.key] = f.size
            if time.monotonic() - saved > 60:
                self.save()
                saved = time.monotonic()
        return 0

    # --- one run -------------------------------------------------------------------------------------
    def scan(self):
        """Read everything and note what is poor; False when that is not possible now."""
        if not os.path.isdir(MEDIA + '/Series'):
            self.say('WARN', 'The media disk is not there; nothing was looked at.')
            return False
        try:
            self.read_library()
            if not self.look:
                self.read_indexes()
            self.judge()
        except CannotRead as e:
            self.say('WARN', 'The database %s cannot be read; the next run tries again.' % os.path.basename(e.args[0]))
            return False
        self.note()
        return True

    def run(self):
        if not self.live:
            self.say('INFO', 'This only shows what a run would do now.' if self.look else 'Not switched on: it only says what it would do.')
        if not self.scan():
            return
        with media_lock(self.look) as free:
            if free:
                self.connect()
                if self.live or not self.look and any('run' in v for v in self.items.values()):
                    self.follow()
                self.start()
            else:
                self.say('INFO', 'The media search is still at work, so nothing is searched for now.')
        # By day only: at night the backup and the subtitle check read the disks.
        self.report(self.look_for_green() if not self.look and 7 <= now().hour < 23 else 0)

    def report(self, rest):
        poor = self.open_items()
        count = collections.Counter(v['fault'] for v in poor.values())
        self.state['poor'] = len(poor)
        self.save()
        if not self.look:
            try:
                write_list(LISTFILE, self.text())
            except OSError as e:
                self.say('WARN', 'The list on the media disk could not be written (%s).' % type(e).__name__)
        if self.trial:
            self.say('INFO', 'Trial: %d of %d episodes begun, %d of them have a better file.' % (
                len(self.state['trial']), self.trial, sum('better' in self.items.get(k, {}) for k in self.state['trial'])))
        self.say('INFO', 'Run finished: %d broken, %d grey, %d with too little data, %d from your list, %d green to look at%s. %d wait for a download, '
                         '%d are better now, %d were given up. %d of %d searches used today.' % (
                             count['broken'], count['grey'], count['data'], count['wish'], sum(v == 'green' for v in self.hits.values()),
                             ' (%d files not looked at yet)' % rest if rest else '', sum('run' in v for v in self.items.values()),
                             sum('better' in v for v in self.items.values()), sum(v['tries'] >= TRIES for v in poor.values()),
                             self.search.state['searches'] if self.search else 0, media.MAX_SEARCHES))

    def text(self):
        """The list for the user, with titles."""
        def names(good):
            return sorted('    ' + self.files[k].name for k, v in self.items.items() if k in self.files and good(k, v)) or ['    None.']
        poor = self.open_items()
        lines = ['What the picture check found, as of %s.' % now().strftime('%Y-%m-%d'),
                 'To have a file replaced, write it into looks-bad.txt in this folder, one a line: Title S01E02 or Title (2001).',
                 'Is the new file bad too, or was the search given up? Then write its line once more, below the first one.', '',
                 'Look at these, their picture may be green and purple:'] + names(lambda k, v: self.hits.get(k) == 'green')
        lines += ['', 'A new file is on its way:'] + names(lambda k, v: 'run' in v)
        lines += ['', 'Better, because a new file came:'] + names(lambda k, v: 'better' in v)
        lines += ['', 'Given up after %d tries:' % TRIES] + names(lambda k, v: k in poor and v['tries'] >= TRIES)
        if self.unknown:
            lines += ['', 'These lines of looks-bad.txt fit no episode and no film:'] + ['    ' + x for x in self.unknown]
        return '\n'.join(lines) + '\n'

    def status(self):
        if not self.scan():
            return
        print('The picture check is %s.' % ('on' if self.on else 'off' if not self.trial else
                                           'at work for %d episodes only; %d of them are begun' % (self.trial, len(self.state['trial']))))
        count = collections.Counter(v['fault'] for v in self.open_items().values())
        for fault, what in (('broken', 'broken'), ('grey', 'grey'), ('data', 'with too little data'), ('wish', 'from looks-bad.txt')):
            print('%5d %s' % (count[fault], what))
        print('\n' + self.text(), end='')

    # --- the way back --------------------------------------------------------------------------------
    def back(self):
        """Stop the downloads this job started, and put the old files back that are still in a recycle bin."""
        if not self.scan():
            return 1
        with media_lock(False) as free:
            if not free:
                print('The media search is at work now. Run this again in some minutes.')
                return 1
            self.connect()
            self.state['trial'] = []        # a new trial starts from none
            stopped, returned, lost, later = 0, 0, [], 0
            for key, item in list(self.items.items()):
                app = key.split(' ')[0]
                if 'run' not in item and 'first' not in item:
                    continue
                if key in self.unsure or app not in self.config:
                    later += 1
                    continue
                if 'run' in item:
                    if not self.reachable(app, lambda a, k=key, i=item: self.stop(a, k, i)):
                        later += 1
                        continue
                    stopped += 1
                if 'first' in item:
                    done = self.reachable(app, lambda a, k=key, i=item: self.put_back(a, k, i))
                    if done is None:
                        later += 1
                        continue
                    returned += done
                    if not done:
                        lost.append(self.files[key].name if key in self.files else key)
                item['back'] = now().isoformat()
                for word in ('run', 'first', 'better'):
                    item.pop(word, None)
                self.save()
        self.save()
        self.say('INFO', 'The way back: %d downloads stopped, %d old files are back, %d could not be put back, %d must wait.' % (stopped, returned, len(lost), later))
        for name in lost:
            print('    not in the recycle bin any more, or its place is taken: ' + name)
        if later:
            print('Run --back again in some minutes for the rest.')
        return int(bool(later))

    def stop(self, app, key, item):
        """Take a download out of the queue. When its new file is in already, the old one has to come back."""
        run, f = item['run'], self.files.get(key)
        rows = self.history(app.app, int(key.split(' ')[1]), datetime.datetime.fromisoformat(run['started']))
        if f and f.id != run['id'] and any(r[1] == IMPORTED for r in rows):
            item.setdefault('first', {'path': run['path'], 'size': run['size'], 'parent': f.parent, 'fault': run['fault']})
            return True
        if 'held' in run and 'passed' not in run:
            if app.app not in self.clients:
                raise AppDown('qbittorrent')
            self.clients[app.app].delete(run['held'])
            return True
        download = next((r[4] for r in rows if r[1] == GRABBED and plain(r[3]) == plain(run['title'])), None)
        records = self.queues[app.app].pop(download, None)
        if records:
            app.api('DELETE', 'queue/%d?removeFromClient=true&blocklist=false&skipRedownload=true' % records[0]['id'], allowed=(404,))
        return True

    def put_back(self, app, key, item):
        """The new file goes into the recycle bin and the old one to its place; False when that is not possible."""
        first, new = item['first'], self.files.get(key)
        old, folder = '%s/%s' % (MEDIA, first['path']), str(self.config[app.app].get('recycleBin')).rstrip('/')
        if not folder.startswith(IN_APPS + '/') or not os.path.isdir(os.path.dirname(old)) or os.path.lexists(old) and not (new and new.path == first['path']):
            return False
        stem, ending = os.path.splitext(os.path.basename(old))
        # The app adds a number when the name is there already.
        found = [p for p in glob.glob('%s/**/%s*' % (glob.escape(MEDIA + folder[len(IN_APPS):]), glob.escape(stem)), recursive=True)
                 if re.fullmatch(re.escape(stem) + r'(_\d+)?' + re.escape(ending), os.path.basename(p)) and os.path.getsize(p) == first['size']]
        if not found:
            return False
        kept = max(found, key=os.path.getmtime)
        if new:
            name, ending = os.path.splitext(os.path.basename(new.path))
            place, n = '%s/%s%s' % (os.path.dirname(kept), name, ending), 1
            while os.path.lexists(place):
                n += 1
                place = '%s/%s_%d%s' % (os.path.dirname(kept), name, n, ending)
            os.rename('%s/%s' % (MEDIA, new.path), place)
            os.utime(place)                 # the recycle bin counts its days from here
        os.rename(kept, old)
        try:
            app.api('POST', 'command', {'name': 'RescanSeries', 'seriesId': first['parent']} if app.app == 'sonarr' else {'name': 'RescanMovie', 'movieId': first['parent']})
        except AppDown:
            self.say('WARN', '%s could not be told that an old file is back; it finds out at its own next scan.' % NAME[app.app])
        return True


def fault_at_first(item):
    """What was wrong before the first new file came."""
    return item.get('first', item)['fault']


def age(text):
    return now() - datetime.datetime.fromisoformat(text)


def size_in(data):
    """The size an app noted in its history, or 0."""
    try:
        return int(json.loads(data or '{}').get('size') or 0)
    except ValueError:
        return 0


def ranks(profile):
    """The place of each quality in a profile. The members of a group count as equal, as in the apps."""
    found = {}
    for i, entry in enumerate(profile['items']):
        for q in [entry] + (entry.get('items') or []):
            if q.get('quality'):
                found[q['quality']['id']] = i
    return found


def revision(quality):
    r = quality.get('revision') or {}
    return r.get('real') or 0, r.get('version') or 1


def says_broken(folder, number):
    """Whether the report of this job of Tdarr calls the film itself broken."""
    if not folder or not number:
        return False
    for path in glob.glob('%s/JobReports/%s/*%s*' % (glob.escape(TDARR), glob.escape(str(folder)), glob.escape(str(number)))):
        try:
            with open(path, errors='replace') as f:
                if any('Error: BROKEN: ' in line for line in f):
                    return True
        except OSError:
            pass
    return False


def runs(container):
    try:
        return subprocess.run(['docker', 'exec', container, 'true'], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=60).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def darkest(path, at):
    """How dark the dark parts of one frame are, from 0 to 255; None when it cannot be read."""
    try:
        r = subprocess.run(['docker', 'exec', 'tdarr-node', 'timeout', '50', 'nice', '-n', '19', 'tdarr-ffmpeg', '-nostdin', '-v', 'error',
                            '-ss', str(at), '-skip_frame', 'nokey', '-i', '%s/%s' % (IN_TDARR, path), '-an', '-sn', '-frames:v', '1',
                            '-vf', 'scale=480:-2,signalstats,metadata=print:file=-', '-f', 'null', '-'],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60, text=True, errors='replace')
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.search(r'signalstats\.YLOW=([\d.]+)', r.stdout)
    return float(m[1]) if m else None


class media_lock:
    """The media search's lock, because both count the same searches. Gives True when it was free in time."""

    def __init__(self, look):
        self.look, self.file = look, None

    def __enter__(self):
        if self.look:
            return True
        os.makedirs(media.STATEDIR, mode=0o700, exist_ok=True)
        self.file = open(media.LOCKFILE, 'w')
        until = time.monotonic() + LOCK_WAIT
        while True:
            try:
                fcntl.flock(self.file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except BlockingIOError:
                if time.monotonic() >= until:
                    return False
                time.sleep(5)

    def __exit__(self, *error):
        if self.file:
            self.file.close()


def write_log(line):
    with open(LOGFILE, 'a') as f:
        f.write(line + '\n')


def replace(path, text, mode, like=None):
    """Writes a file whole or not at all."""
    part = path + '.part'
    if os.path.lexists(part):
        os.remove(part)
    with open(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode), 'w', encoding='utf-8', errors='replace') as f:
        f.write(text)
        if like:
            os.fchown(f.fileno(), like.st_uid, like.st_gid)
            os.fchmod(f.fileno(), mode)
        f.flush()
        os.fsync(f.fileno())
    os.replace(part, path)


def write_list(path, text):
    folder, owner = os.path.dirname(path), os.stat(MEDIA + '/Series')
    if not os.path.isdir(folder):
        os.mkdir(folder, 0o775)
        os.chown(folder, owner.st_uid, owner.st_gid)
    replace(path, text, 0o664, owner)


def read_trial():
    try:
        with open(STATEDIR + '/trial') as f:
            return int(f.read())
    except (OSError, ValueError):
        return 0


def switch(name, count=0):
    """--on, --off and --trial: a file in the state folder is the switch."""
    for other in {'on', 'trial'} - {name[2:]}:
        if os.path.exists('%s/%s' % (STATEDIR, other)):
            os.remove('%s/%s' % (STATEDIR, other))
    if name != '--off':
        with open(STATEDIR + '/' + name[2:], 'w') as f:
            f.write(str(count or ''))
    print({'--on': 'The picture check is on: it works from its next run.',
           '--off': 'The picture check is off: it only writes down what it would do. Downloads that run go on, and are still read before the import.',
           '--trial': 'From its next run the picture check works for %d episodes in all, and for nothing else.' % count}[name])


def main(args):
    trial = len(args) == 2 and args[0] == '--trial' and re.fullmatch(r'[1-9]\d?', args[1])
    if not trial and args not in ([], ['--look'], ['--status'], ['--on'], ['--off'], ['--back']):
        print('Usage: picture-check.py [--look | --status | --trial NUMBER | --on | --off | --back]', file=sys.stderr)
        return 64
    look, back = args in (['--look'], ['--status']), args == ['--back']
    media.LOGFILE = LOGFILE                 # for what the media search's parts say in here
    try:
        if not look:
            os.makedirs(STATEDIR, mode=0o700, exist_ok=True)
        if trial or args in (['--on'], ['--off']):
            switch(args[0], int(args[1]) if trial else 0)
            return 0
        if back:
            switch('--off')
        if os.path.exists(TRANSACTION):
            if args:
                print('A release is being installed, so nothing is done now.')
            return int(back)
        if look:
            job = Job(True)
            job.run() if args == ['--look'] else job.status()
            return 0
        with open(LOCKFILE, 'w') as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if back:
                    print('A run is at work now. Run this again in some minutes.')
                return int(back)
            if back:
                return Job(False).back()
            Job(False).run()
        return 0
    except Exception as e:
        # Never the text of an unforeseen error: it could hold a title or an address.
        if isinstance(e, media.CannotWork):
            text = str(e)
        elif isinstance(e, PermissionError):
            text = 'it needs root'
        else:
            trace = e.__traceback__
            while trace.tb_next and trace.tb_next.tb_frame.f_code.co_filename == __file__:
                trace = trace.tb_next
            text = '%s in line %d' % (type(e).__name__, trace.tb_lineno)
        line = '[ERROR] [%s] picture-check cannot work: %s.' % (now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line, file=sys.stderr)
        if not look:
            try:
                write_log(line)
            except OSError:
                pass
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
