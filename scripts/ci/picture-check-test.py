#!/usr/bin/env python3
"""Picture check harness

Runs host/picture-check.py on a made-up media disk, with made-up databases of Sonarr, Radarr and
Tdarr and stand-ins for the apps on 127.0.0.1 that refuse as the real ones do. Its files lie in a
scratch folder, and the cases move the clock. Needs no root, no Docker and no network. Exits 1 on a
failed check.

    python3 scripts/ci/picture-check-test.py
"""
import contextlib
import datetime
import importlib.util
import io
import json
import os
import pathlib
import re
import shutil
import sqlite3
import stat
import struct
import sys
import tempfile
import threading
import types
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRATCH = pathlib.Path(tempfile.mkdtemp())
MEDIA = SCRATCH / 'media'
LOGIN = {'username': 'made-up-user', 'password': 'made-up-word'}
KEYS = {'prowlarr': 'made-up-key-p', 'sonarr': 'made-up-key-s', 'radarr': 'made-up-key-r'}
CATEGORY = {'sonarr': 'tv-made-up', 'radarr': 'films-made-up'}
TITLE = 'Made Up Title'         # in every name, and never in the log
GB = 10**9
UTC = datetime.timezone.utc
START = datetime.datetime(2030, 1, 8, 10, 50)
LENGTH = 2000                   # seconds of every made-up film
# The bytes of LENGTH seconds of 1080p with this many bits per pixel.
bits = lambda bpp: int(bpp * 1920 * 1080 * 25 * LENGTH / 8)
THIN, FINE = bits(.015), bits(.06)
failures = 0


def check(what, good, seen=''):
    global failures
    failures += not good
    print('PASS ' if good else 'FAIL ', what, '' if good else '-- %s' % str(seen)[:1500])


class Clock(datetime.datetime):
    at = START

    @classmethod
    def now(cls, tz=None):
        return cls.at.astimezone(tz) if tz else cls.at


def stamp():
    return Clock.now(UTC).strftime('%Y-%m-%d %H:%M:%S.1234567Z')


SCHEMA = {
    'sonarr': ('create table Series(Id integer primary key, Path, Title, SeriesType, QualityProfileId);'
               'create table Episodes(Id integer primary key, SeriesId, SeasonNumber, EpisodeNumber, EpisodeFileId);'
               'create table DownloadClients(Id integer primary key, Implementation, Enable, Settings);'
               'create table EpisodeFiles(Id integer primary key autoincrement, SeriesId, SeasonNumber, RelativePath, Size, DateAdded, MediaInfo, Score, Quality);'
               'create table History(Id integer primary key autoincrement, EpisodeId, EventType, Date, SourceTitle, DownloadId, Data);'),
    'radarr': ('create table Movies(Id integer primary key, Path, MovieMetadataId, QualityProfileId);'
               'create table MovieMetadata(Id integer primary key, Title, Year);'
               'create table DownloadClients(Id integer primary key, Implementation, Enable, Settings);'
               'create table MovieFiles(Id integer primary key autoincrement, MovieId, RelativePath, Size, DateAdded, MediaInfo, Score, Quality);'
               'create table History(Id integer primary key autoincrement, MovieId, EventType, Date, SourceTitle, DownloadId, Data);'),
    'tdarr': 'create table filejsondb(id primary key, json_data, transcode_decision_maker); create table jobsjsondb(id integer primary key, json_data);'}
QUALITY = {3: 1080, 5: 720, 7: 1080, 19: 2160}      # id -> lines; 3 and 7 are one group in the profile


def sql(app, text, *values):
    db = sqlite3.connect(DB[app])
    try:
        rows = db.execute(text, values)
        rows = rows.fetchall() if rows.description else rows.lastrowid
        db.commit()
        return rows
    finally:
        db.close()


class World:
    """The media disk, the three apps and Tdarr."""

    def __init__(self):
        self.releases = []                  # what a search finds
        self.queue = {'sonarr': [], 'radarr': []}
        self.blocklist = {'sonarr': [], 'radarr': []}
        self.missing = []
        self.searches, self.grabs, self.failed, self.removed, self.commands = [], [], [], [], []
        self.down, self.refuse, self.hang = set(), 0, set()
        self.paused, self.recycle, self.again = set(), '/data/media/.recycle/%s', True
        self.dark = {}                      # path -> the dark parts of its three frames
        self.frames, self.node = [], True
        self.propers = 'doNotPrefer'
        self.torrents, self.tags = {}, {}   # what qBittorrent has, by hash, and the tag of each
        self.films = {}                     # path in the apps -> what ffprobe says; a whole film without an entry
        self.probed, self.logins, self.deleted, self.probe = [], [], [], True

    def write(self, path, size):
        """A file that has this size and takes no space."""
        full = MEDIA / path
        full.parent.mkdir(parents=True, exist_ok=True)
        with open(full, 'wb') as f:
            f.truncate(size)
        os.utime(full, (Clock.at.timestamp(),) * 2)

    def tdarr(self, path, comment=None, decision='Not required'):
        sql('tdarr', 'insert or replace into filejsondb values (?, ?, ?)', path, json.dumps(
            {'_id': '/media/' + path, 'ffProbeData': {'format': {'tags': {'comment': comment}}} if comment else {}}), decision)

    def job(self, path, text, status='Transcode error', hours=0):
        n = len(sql('tdarr', 'select id from jobsjsondb')) + 1
        end = (Clock.at + datetime.timedelta(hours=hours)).timestamp() * 1000
        sql('tdarr', 'insert into jobsjsondb values (?, ?)', n, json.dumps(
            {'file': '/media/' + path, 'end': end, 'status': status, 'job': {'type': 'transcode', 'footprintId': 'foot%d' % n, 'jobId': 'job%d' % n}}))
        folder = pathlib.Path(job.TDARR) / 'JobReports' / ('foot%d' % n)
        folder.mkdir(parents=True)
        (folder / ('x()job%d()log.txt' % n)).write_text('2030-01-08T10:00:00.000Z x[Step W00]:Error: %s\n' % text)

    def info(self, size, app, **more):
        m = {'width': 1920, 'height': 1080, 'videoFps': 25, 'runTime': '00:33:20.1230000', 'videoBitrate': size * 8 // LENGTH, 'videoBitDepth': 8}
        m.update({'audioFormat': 'aac', 'audioStreamCount': 1} if app == 'sonarr' else {'audioStreams': [{'format': 'aac'}]})
        m.update(more)
        return json.dumps(m)

    def put(self, app, ids, size, name='old', score=0, quality=3, known=True, comment=None, **more):
        """A file comes in, as after an import: the old one is gone, and the app and Tdarr know the new one."""
        if app == 'sonarr':
            series, season, first = sql(app, 'select SeriesId, SeasonNumber, EpisodeNumber from Episodes where Id = ?', ids[0])[0]
            folder, path = '%s %d' % (TITLE, series), 'Season %d/%s S%02dE%02d %s.mkv' % (season, TITLE, season, first, name)
            number = sql(app, 'insert into EpisodeFiles(SeriesId, SeasonNumber, RelativePath, Size, DateAdded, MediaInfo, Score, Quality) values (?, ?, ?, ?, ?, ?, ?, ?)',
                         series, season, path, size, stamp(), self.info(size, app, **more), score, quality)
            old = sql(app, 'select EpisodeFileId from Episodes where Id = ?', ids[0])[0][0]
            for i in ids:
                sql(app, 'update Episodes set EpisodeFileId = ? where Id = ?', number, i)
            sql(app, 'delete from EpisodeFiles where Id = ?', old)
            path = 'Series/%s/%s' % (folder, path)
        else:
            sql(app, 'delete from MovieFiles where MovieId = ?', ids[0])
            path = '%s %s.mkv' % (TITLE, name)
            sql(app, 'insert into MovieFiles(MovieId, RelativePath, Size, DateAdded, MediaInfo, Score, Quality) values (?, ?, ?, ?, ?, ?, ?)',
                ids[0], path, size, stamp(), self.info(size, app, **more), score, quality)
            path = 'Movies/%s %d/%s' % (TITLE, ids[0], path)
        self.write(path, size)
        if known:
            self.tdarr(path, comment)
        return path

    def path(self, app, i):
        if app == 'sonarr':
            return 'Series/%s/%s' % sql(app, "select replace(s.Path, '/data/media/Series/', ''), f.RelativePath from Episodes e join EpisodeFiles f on f.Id = e.EpisodeFileId "
                                             'join Series s on s.Id = e.SeriesId where e.Id = ?', i)[0]
        return 'Movies/%s/%s' % sql(app, "select replace(m.Path, '/data/media/Movies/', ''), f.RelativePath from Movies m join MovieFiles f on f.MovieId = m.Id where m.Id = ?", i)[0]

    def event(self, app, i, kind, title, download, **data):
        return sql(app, 'insert into History(%s, EventType, Date, SourceTitle, DownloadId, Data) values (?, ?, ?, ?, ?, ?)' % ('EpisodeId' if app == 'sonarr' else 'MovieId'),
                   i, kind, stamp(), title, download, json.dumps(data))

    def add_torrent(self, app, download, size):
        self.torrents[download.lower()] = {'hash': download.lower(), 'category': CATEGORY[app], 'state': 'downloading', 'progress': .5, 'amount_left': size // 2,
                                           'save_path': '/data/torrents/completed', 'files': [{'name': '%s/film.mkv' % download, 'size': size, 'priority': 1}]}

    def finish(self, app='sonarr', film=None):
        """The oldest download in the queue is complete, and FILM is what ffprobe says of it."""
        t = self.torrents[self.queue[app][0]['downloadId'].lower()]
        t.update(state='stoppedUP', progress=1, amount_left=0)
        if film is not None:
            self.films.update({'%s/%s' % (t['save_path'], f['name']): film for f in t['files']})
        return t

    def import_it(self, app='sonarr', size=None, count=1, name='new', **more):
        """The oldest download in the queue ends, and a run finds it whole. Then the app moves the old files into its
        recycle bin and takes the new ones."""
        t = self.finish(app)
        if t['category'] != CATEGORY[app]:
            with contextlib.redirect_stdout(io.StringIO()):
                job.main([])
        assert t['category'] == CATEGORY[app], 'the download was not given back'
        records = [r for r in self.queue[app] if r['downloadId'] == self.queue[app][0]['downloadId']]
        self.queue[app] = [r for r in self.queue[app] if r not in records]
        for r in records:
            i = r['episodeId' if app == 'sonarr' else 'movieId']
            old = self.path(app, i)
            bin_ = MEDIA / '.recycle' / app / pathlib.Path(old).parent.name
            bin_.mkdir(parents=True, exist_ok=True)
            os.rename(MEDIA / old, bin_ / pathlib.Path(old).name)
            full = size if size is not None else r['size'] // len(records)
            self.put(app, [i], full, name=name, **more)
            self.event(app, i, 3, r['title'], r['downloadId'], size=str(full))


def series(number=1, count=1, size=THIN, season=1, kind=0, **more):
    """A series with COUNT episodes of one season; episode n of season s of series i has the id i*10000 + s*100 + n."""
    sql('sonarr', 'insert or ignore into Series values (?, ?, ?, ?, 1)', number, '/data/media/Series/%s %d' % (TITLE, number), '%s %d' % (TITLE, number), kind)
    ids = [number * 10000 + season * 100 + n for n in range(1, count + 1)]
    for n, i in enumerate(ids, 1):
        sql('sonarr', 'insert into Episodes values (?, ?, ?, ?, 0)', i, number, season, n)
        world.put('sonarr', [i], size, **more)
    return ids


def film(number=7, size=THIN, year=2001, title=None, **more):
    sql('radarr', 'insert into Movies values (?, ?, ?, 1)', number, '/data/media/Movies/%s %d' % (TITLE, number), number)
    sql('radarr', 'insert into MovieMetadata values (?, ?, ?)', number, title or '%s %d' % (TITLE, number), year)
    world.put('radarr', [number], size, **more)


def release(episodes=(), size=FINE, name='Good', movie=None, quality=3, score=0, rejections=('Existing file on disk is of equal or higher preference: x',), version=1, **more):
    title = '%s.%s.%s' % (TITLE.replace(' ', '.'), '-'.join(map(str, episodes)) or movie, name)
    r = {'guid': 'guid ' + title, 'indexerId': 4, 'title': title, 'size': size, 'releaseWeight': len(world.releases), 'customFormatScore': score, 'downloadAllowed': True,
         'quality': {'quality': {'id': quality, 'resolution': QUALITY[quality]}, 'revision': {'version': version, 'real': 0}},
         'rejected': bool(rejections), 'rejections': list(rejections), 'mappedEpisodeInfo': [{'id': i} for i in episodes], 'mappedMovieId': movie}
    r.update(more)
    world.releases.append(r)
    return r


class App(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, data, status=200):
        self.send_response(status)
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def handle_one(self):
        app, url = self.server.app, urllib.parse.urlparse(self.path)
        length = int(self.headers.get('Content-Length') or 0)
        if app == 'qbittorrent':
            return self.client(url.path.split('/api/v2/')[1], dict(urllib.parse.parse_qsl(self.rfile.read(length).decode() if length else url.query, keep_blank_values=True)))
        body = json.loads(self.rfile.read(length)) if length else None
        if self.headers.get('X-Api-Key') != KEYS[app]:
            return self.send_error(401)
        path, query = url.path.split('/', 3)[3], {k: v[0] for k, v in urllib.parse.parse_qs(url.query).items()}
        if app in world.down or (app, path) in world.hang:
            return self.send_error(503)
        call = self.command, re.sub(r'/\d+$', '/N', path)
        if call == ('GET', 'indexer'):
            return self.answer([{'id': i, 'name': 'Alpha', 'enable': True} for i in (1, 2)])
        if call == ('GET', 'indexerstatus'):
            return self.answer([{'indexerId': i} for i in world.paused])
        if call == ('GET', 'queue'):
            return self.answer({'records': [r for r in world.queue[app] if world.torrents.get(r['downloadId'].lower(), {}).get('category', CATEGORY[app]) == CATEGORY[app]]})
        if call == ('GET', 'config/mediamanagement'):
            return self.answer({'recycleBin': world.recycle % app if world.recycle else '', 'downloadPropersAndRepacks': world.propers})
        if call == ('GET', 'config/downloadclient'):
            return self.answer({'autoRedownloadFailed': world.again, 'autoRedownloadFailedFromInteractiveSearch': True})
        if call == ('GET', 'wanted/missing'):
            return self.answer({'records': world.missing if app == 'sonarr' else []})
        if call == ('GET', 'blocklist'):
            return self.answer({'records': [{'sourceTitle': t} for t in world.blocklist[app]]})
        if call == ('GET', 'qualityprofile/N'):
            name = lambda q: {'quality': {'id': q}, 'items': []}
            return self.answer({'items': [name(5), {'id': 1000, 'items': [name(3), name(7)]}, name(19)]})
        if call in (('GET', 'episodefile'), ('GET', 'moviefile')):
            where = ('EpisodeFiles', 'SeriesId', query.get('seriesId')) if app == 'sonarr' else ('MovieFiles', 'MovieId', query.get('movieId'))
            return self.answer([{'id': i, 'customFormatScore': score, 'quality': {'quality': {'id': q, 'resolution': QUALITY[q]}, 'revision': {'version': 2, 'real': 0}}}
                                for i, score, q in sql(app, 'select Id, Score, Quality from %s where %s = ?' % where[:2], int(where[2]))])
        if call == ('GET', 'release'):
            world.searches.append(query)
            return self.answer(world.releases)
        if call == ('POST', 'release'):
            if world.refuse:
                world.refuse -= 1
                return self.send_error(409)
            r = next(r for r in world.releases if (r['guid'], r['indexerId']) == (body['guid'], body['indexerId']))
            world.grabs.append(r['title'])
            download, what = 'D%d' % len(world.grabs), 'episodeId' if app == 'sonarr' else 'movieId'
            for i in [e['id'] for e in r['mappedEpisodeInfo']] if app == 'sonarr' else [r['mappedMovieId']]:
                world.event(app, i, 1, r['title'], download, size=str(r['size']))
                world.queue[app].append({'id': len(world.grabs) * 100 + i % 100, 'downloadId': download, what: i, 'title': r['title'], 'size': r['size'], 'sizeleft': r['size'],
                                         'status': 'downloading', 'trackedDownloadState': 'downloading', 'trackedDownloadStatus': 'ok'})
            world.add_torrent(app, download, r['size'])
            if (app, 'cut') in world.hang:
                return self.send_error(503)
            return self.answer({})
        if call == ('POST', 'history/failed/N'):
            row = sql(app, 'select SourceTitle from History where Id = ? and EventType = 1', int(path.split('/')[-1]))
            if not row:
                return self.send_error(404)
            world.failed.append(row[0][0])
            world.blocklist[app].append(row[0][0])
            return self.answer({})
        if call == ('DELETE', 'queue/N'):
            download = next(r['downloadId'] for r in world.queue[app] if r['id'] == int(path.split('/')[-1]))
            world.queue[app] = [r for r in world.queue[app] if r['downloadId'] != download]
            world.removed.append((download, query))
            return self.answer({})
        if call == ('POST', 'command'):
            world.commands.append(body)
            return self.answer({}, 201)
        world.unknown = call
        self.send_error(404)

    def client(self, path, form):
        """qBittorrent: a login, then the cookie; it knows no app's key."""
        if 'qbittorrent' in world.down or ('qbittorrent', path) in world.hang:
            return self.send_error(503)
        if path == 'auth/login':
            world.logins.append(self.command)
            if form != LOGIN:
                return self.send_error(401)
            self.send_response(200)
            self.send_header('Set-Cookie', 'QBT_SID_8090=made-up-session; HttpOnly; path=/')
            self.end_headers()
            return
        if self.headers.get('Cookie') != 'QBT_SID_8090=made-up-session' and self.headers.get('Authorization') != 'Bearer made-up-key-q':
            return self.send_error(403)
        found = [world.torrents[h] for h in (form.get('hashes') or form.get('hash')).split('|') if h in world.torrents]
        if (self.command, path) == ('GET', 'torrents/info'):
            return self.answer([{k: v for k, v in t.items() if k != 'files'} for t in found])
        if (self.command, path) == ('GET', 'torrents/files'):
            return self.answer(found[0]['files'])
        for t in found:
            if (self.command, path) == ('POST', 'torrents/setCategory'):
                t['category'] = form['category']
            elif (self.command, path) == ('POST', 'torrents/addTags'):
                world.tags[t['hash']] = form['tags']
            elif (self.command, path) == ('POST', 'torrents/removeTags'):
                world.tags.pop(t['hash'], None)
            elif (self.command, path) == ('POST', 'torrents/delete') and form['deleteFiles'] == 'true':
                del world.torrents[t['hash']]
                world.deleted.append(t['hash'])
            else:
                world.unknown = path
        self.send_response(200)
        self.end_headers()

    do_GET = do_POST = do_DELETE = do_PUT = handle_one


ports = {}
for app in (*KEYS, 'qbittorrent'):
    server = ThreadingHTTPServer(('127.0.0.1', 0), App)
    server.app = app
    ports[app] = server.server_port
    threading.Thread(target=server.serve_forever, daemon=True).start()

spec = importlib.util.spec_from_file_location('picture_check', ROOT / 'host/picture-check.py')
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)
for name in ('LOGFILE', 'TRANSACTION', 'STATEDIR', 'LOCKFILE', 'TDARR', 'APP_DB'):
    setattr(job, name, str(SCRATCH) + getattr(job, name))
for name in ('STATEDIR', 'LOCKFILE'):
    setattr(job.media, name, str(SCRATCH) + getattr(job.media, name))
job.MEDIA, job.WISHES, job.LISTFILE = str(MEDIA), str(MEDIA / 'Review/looks-bad.txt'), str(MEDIA / 'Review/pictures.txt')
job.media.PICTURES, job.media.GUARD = job.STATEDIR + '/state.json', str(SCRATCH / 'guard.json')
job.LOCK_WAIT = job.HOLD_WAIT = job.READ_AGAIN = 0
job.now = job.media.now = Clock.now
job.utc = lambda: Clock.now(UTC).replace(tzinfo=None, microsecond=0)
job.media.address = lambda app: 'http://127.0.0.1:%d' % ports[app]
job.media.key = lambda app: KEYS[app]
free = [900 * GB]
job.media.free_bytes = lambda: free[0]
DB = {'sonarr': job.APP_DB % ('sonarr', 'sonarr'), 'radarr': job.APP_DB % ('radarr', 'radarr'), 'tdarr': job.TDARR + '/SQL/database.db'}
(SCRATCH / 'run').mkdir()
(SCRATCH / 'var/log').mkdir(parents=True)
real = job.subprocess


def ffprobe(picture=((0, LENGTH),), sound=((0, LENGTH),), length=LENGTH, cover=False, more=''):
    """What ffprobe prints for a film whose picture and sound are there from one second to the other; None is no such track."""
    lines, tracks = [], [('video', picture, 0)] * (picture is not None) + [('video', ((0, .1),), 1)] * cover + [('audio', sound, 0)] * (sound is not None)
    for i, (_, parts, _) in enumerate(tracks):
        lines += ['packet|stream_index=%d|pts_time=%.6f|dts_time=N/A' % (i, a + n * .5 / 5) for a, b in parts for n in range(round((b - a) * 10))]
    lines += ['stream|index=%d|codec_type=%s|disposition:attached_pic=%d' % (i, kind, c) for i, (kind, _, c) in enumerate(tracks)]
    return '\n'.join(lines + [more or 'packet|stream_index=9|pts_time=0|duration_time=N/A', 'format|duration=%s' % length]) + '\n'


WHOLE = ffprobe()


def docker(args, **more):
    """An app's ffprobe on a download, or Tdarr's node: one frame of a file, as ffmpeg describes it."""
    if args[2] in ('sonarr', 'radarr'):
        if args[3:] == ['true']:
            return types.SimpleNamespace(returncode=int(not world.probe))
        assert args[3:7] == ['nice', '-n', '19', '/app/bin/ffprobe'] and args[-1].startswith('/data/')
        world.probed.append(args[-1])
        if world.probe:
            more['stdout'].write(world.films.get(args[-1], WHOLE))
        return types.SimpleNamespace(returncode=int(not world.probe))
    assert args[:3] == ['docker', 'exec', 'tdarr-node']
    if not world.node:
        return types.SimpleNamespace(returncode=1, stdout='')
    if args[3:] == ['true']:
        return types.SimpleNamespace(returncode=0, stdout='')
    path, at = args[args.index('-i') + 1], int(args[args.index('-ss') + 1])
    assert path.startswith('/media/') and (MEDIA / path[7:]).is_file()
    world.frames.append(path[7:])
    dark = world.dark.get(path[7:], (16, 17, 20))
    dark = dark and dark[{.2: 0, .5: 1, .8: 2}[at / LENGTH]]
    return types.SimpleNamespace(returncode=0, stdout='' if dark is None else 'lavfi.signalstats.YLOW=%s\n' % dark)


job.subprocess = types.SimpleNamespace(run=docker, SubprocessError=real.SubprocessError, DEVNULL=real.DEVNULL, PIPE=real.PIPE)
everything = []


def fresh(*args):
    """A new world; ARGS switch the job on."""
    global world
    world = World()
    for p in ('var/lib', 'srv', 'media'):
        shutil.rmtree(SCRATCH / p, ignore_errors=True)
    for app, path in DB.items():
        pathlib.Path(path).parent.mkdir(parents=True)
        db = sqlite3.connect(path)
        db.executescript(SCHEMA[app])
        if app in CATEGORY:
            db.execute("insert into DownloadClients values (1, 'QBittorrent', 1, ?)", (json.dumps(dict(
                LOGIN, host='qbittorrent', port=8090, **{'tvCategory' if app == 'sonarr' else 'movieCategory': CATEGORY[app]})),))
            db.commit()
        db.close()
    (MEDIA / 'Series').mkdir(parents=True)
    (MEDIA / 'Movies').mkdir()
    pathlib.Path(job.STATEDIR).parent.mkdir(parents=True)
    pathlib.Path(job.LOGFILE).unlink(missing_ok=True)
    Clock.at, free[0] = START, 900 * GB
    if args:
        run(*args)


def run(*args, hours=0):
    """One run, HOURS after the last one: its exit status, with the new log lines in run.log and the terminal in run.out."""
    Clock.at += datetime.timedelta(hours=hours)
    log = pathlib.Path(job.LOGFILE)
    before = len(log.read_text()) if log.exists() else 0
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        status = job.main(list(args))
    run.out = out.getvalue()
    run.log = log.read_text()[before:] if log.exists() else ''
    everything.append(run.log)
    if args not in (('--status',), ('--back',)):
        everything.append(run.out)
    if '[ERROR]' in run.log and not run.error_wanted:
        check('no error', False, run.log)
    return status


run.error_wanted = False


def settle():
    """The first run sees what is there, and a day later it may act."""
    run()
    run(hours=24)


def items():
    return json.loads(pathlib.Path(job.STATEDIR, 'state.json').read_text())['items']


def used():
    return json.loads(pathlib.Path(job.media.STATEDIR, 'state.json').read_text())['searches']


def counts():
    m = re.search(r'Run finished: (\d+) broken, (\d+) grey, (\d+) with too little data, (\d+) from your list, (\d+) green', run.log or run.out)
    return tuple(map(int, m.groups()))


HDR = {'videoTransferCharacteristics': 'smpte2084'}

# --- what is found ---------------------------------------------------------------------------------
fresh()
series(1, 1)
series(2, 1, bits(.031))
series(3, 1, bits(.029))
series(5, 1, bits(.025), kind=2)
series(6, 1, FINE, audioFormat='', audioStreamCount=0)
series(8, 1, FINE, videoTransferCharacteristics='arib-std-b67')
series(9, 1, FINE, videoBitDepth=10, **HDR)
series(10, 1, THIN // 4, width=1280, height=720)
film(1, FINE, audioStreams=[])
film(2, FINE, **HDR)
film(3, bits(.029))
film(4, FINE)
world.write('Series/%s 1/Season 1/Extras/%s.mkv' % (TITLE, TITLE), 1000)
world.tdarr('Series/%s 1/Season 1/Extras/%s.mkv' % (TITLE, TITLE))
run()
check('broken without sound, grey, and too little data, anime like all others', counts() == (2, 2, 4, 0, 0), run.log)
check('found: what is above the limit, real HDR, 720p and extras stay out', len(items()) == 8, items())
check('the first run changes nothing and says that it is off', not world.searches and 'Not switched on' in run.log, run.log)

fresh()
ids = series(1, 4, FINE)
paths = [world.path('sonarr', i) for i in ids]
world.job(paths[0], 'BROKEN: the film has no sound', hours=1)
world.job(paths[1], 'Something else', hours=1)
world.job(paths[2], 'BROKEN: the film has no sound', hours=1)
world.job(paths[2], '', status='Transcode success', hours=2)
world.job(paths[3], 'BROKEN: the film has no sound', hours=-1)
run()
check("broken only when Tdarr's last job says so, and only for the file that is there now", counts()[0] == 1 and list(items()) == ['sonarr 10101'], (run.log, items()))

fresh()
a, b, c = series(1, 3, bits(.02), comment='converted by 2 - Convert, version 1')
world.event('sonarr', a, 3, 'x', 'A', size=str(THIN))
world.event('sonarr', b, 3, 'x', 'B', size=str(FINE))
run()
check("a file of Tdarr's present flow is judged by its download, and is good without a note of it", list(items()) == ['sonarr %d' % a], items())

fresh()
ids = series(1, 2)
world.put('sonarr', ids[:1], THIN, name='fresh', known=False)
world.write(world.path('sonarr', ids[1]), THIN + 5)
run()
check('a file Tdarr has not looked at, or that has just changed, waits', counts() == (0, 0, 0, 0, 0), run.log)

# --- the user's list -------------------------------------------------------------------------------
fresh('--on')
ids = series(1, 3, FINE)
film(1, FINE, title='Same Name', year=1990)
film(2, FINE, title='Same Name', year=2005)
film(3, FINE, title='Only One: The Film', year=2007)
(MEDIA / 'Review').mkdir()
(MEDIA / 'Review/looks-bad.txt').write_text('# a note\n\n%s 1 S01E02\nmade up title 1 - s1e3\nSame Name (2005)\nSame Name\nonly one the film\nNo Such Film (1999)\n%s 1 S09E09\n' % (TITLE, TITLE))
run()
check("the user's list: an episode in two ways of writing, films with and without the year", sorted(items()) == ['radarr 2', 'radarr 3', 'sonarr 10102', 'sonarr 10103'], items())
text = (MEDIA / 'Review/pictures.txt').read_text()
check('a line that fits nothing, or two films, is named in the list', text.count('Same Name') == 1 and 'No Such Film (1999)' in text and 'S09E09' in text, text)
release([10102], int(FINE * 1.4), 'Small')
release([10102], int(FINE * 1.6), 'Large')
run(hours=24)
check('such a file is replaced too, by one with half as much data again', any('Large' in g for g in world.grabs) and not any('Small' in g for g in world.grabs), world.grabs)
(MEDIA / 'Review/looks-bad.txt').write_text('')
run(hours=3)
check('a line that is gone is forgotten, but not its download', sorted(items()) == ['sonarr 10102'], items())

# --- one file, from the search to the new file -----------------------------------------------------
fresh('--on')
series()
release([10101], int(THIN * 1.4), 'TooSmall')
release([10101], int(THIN * 1.7), 'BelowTheLimit')
release([10101], FINE, 'Blocked', rejections=['Release is blocklisted'])
release([10101], FINE, 'WrongLanguage', rejections=['Existing file meets cutoff: x', 'Language is not wanted'])
release([10101], FINE, 'NotAllowed', downloadAllowed=False)
release([10101], FINE, '720p', quality=5)
release([10101], FINE, 'OtherEpisode', mappedEpisodeInfo=[{'id': 999}])
release([10101], FINE, 'OnTheBlocklist')
release([10101], bits(.1), '2160pTooSmall', quality=19)
good = release([10101], FINE, 'Good', quality=7)
release([10101], FINE * 2, 'LargerButLater')
world.blocklist['sonarr'] = [world.releases[7]['title']]
old = world.path('sonarr', 10101)
run()
check('at first sight nothing is searched for', not world.searches, world.searches)
run(hours=10)
check('nor after 10 hours', not world.searches, world.searches)
run(hours=14)
check('a day later one search, for this episode', world.searches == [{'episodeId': '10101'}], world.searches)
check("it takes the first release in the app's order that is right in everything", world.grabs == [good['title']], world.grabs)
check('the search counts among the 20 of the media search', used() == 1 and '1 of 20 searches used' in run.log, run.log)
run(hours=3)
check('while the download runs it searches no more', len(world.searches) == 1 and (MEDIA / old).exists(), world.searches)
world.import_it()
run(hours=3)
check('the new file is in, and better', '1 are better now' in run.log and counts()[2] == 0 and not world.failed, run.log)
run(hours=24)
check('and nothing goes on after that', len(world.searches) == 1 and len(world.grabs) == 1, world.searches)
path = world.put('sonarr', [10101], THIN, name='squeezed')
run(hours=3)
run(hours=48)
check('also when Tdarr makes a small file of it', len(world.searches) == 1 and counts()[2] == 0, run.log)

fresh('--on')
film(7)
release(movie=8, name='OtherFilm')
release(movie=7, name='LowerScore', score=-5)
release(movie=7, name='Film')
settle()
check('a film is searched for in Radarr', world.searches == [{'movieId': '7'}] and [g.split('.')[-1] for g in world.grabs] == ['Film'], (world.searches, world.grabs))
world.import_it('radarr')
run(hours=3)
check('and its new file is good', '1 are better now' in run.log, run.log)

fresh('--on')
series(score=10)
release([10101], FINE, 'LowerScore', score=9)
settle()
check('the same quality with a lower score is left out, because the app would refuse the file', not world.grabs, world.grabs)
check('nothing better found is a failed try, and the next one comes after 30 days', items()['sonarr 10101']['tries'] == 1, items())
release([10101], bits(.15), 'HigherQuality', quality=19)
run(hours=24 * 29)
check('not before', len(world.searches) == 1, world.searches)
run(hours=24)
check('a higher quality may have a lower score', len(world.searches) == 2 and len(world.grabs) == 1, (world.searches, world.grabs))

fresh('--on')
series()
world.propers = 'preferAndUpgrade'
release([10101], FINE, 'OldRevision', version=1)
release([10101], FINE, 'SameRevision', version=2)
settle()
check('where the app prefers propers, an older revision is left out', world.grabs and world.grabs[0].endswith('SameRevision'), world.grabs)

# --- held back until it is read --------------------------------------------------------------------
def grabbed(count=3, *more):
    """A series whose one poor episode has a download, and COUNT releases to choose from."""
    fresh('--on')
    series(*more)
    for n in range(1, count + 1):
        release([10101], FINE, 'Try%d' % n)
    settle()


HOLE = (0, 900), (912, LENGTH)
grabbed()
torrent, queue = world.torrents['d1'], lambda: [x['downloadId'] for x in world.queue['sonarr'] if world.torrents[x['downloadId'].lower()]['category'] == CATEGORY['sonarr']]
check('a new download is held back at once, and its tag says by whom', not queue() and torrent['category'] == '' and world.tags == {'d1': 'picture-check'}, (torrent, world.tags))
free[0] = 100 * GB + FINE // 4
series(2)
run()
run(hours=24)
check('what is still to come of it counts as space that is taken', 'less than 100 GB free' in run.log, run.log)
free[0] = 900 * GB
check('while it runs nothing is read', not world.probed and torrent['category'] == '', world.probed)
world.finish()
run(hours=3)
check('finished, it is read once, and the app gets it back', world.probed == ['/data/torrents/completed/D1/film.mkv'] and queue() == ['D1'] and not world.tags and 'is whole' in run.log, (world.probed, run.log))
run(hours=3)
check('and it is not taken away again', queue() == ['D1'] and len(world.probed) == 1, (world.probed, world.torrents))

for what, told, said in (
        ('missing scenes', ffprobe(HOLE, HOLE), 'missing scenes, 12 seconds in all'),
        ('missing scenes in several places', ffprobe(((0, 100), (104, 200), (204, 300), (304, LENGTH)), ((0, 100), (104, 200), (204, 300), (304, LENGTH))), 'missing scenes, 12 seconds'),
        ('a missing end', ffprobe(((0, 1500),), ((0, 1500),)), 'missing scenes, 500 seconds'),
        ('no sound', ffprobe(sound=None), 'no sound'),
        ('a sound track with nothing in it', ffprobe(sound=()), 'no sound'),
        ('no picture but a cover', ffprobe(picture=None, cover=True), 'no picture'),
        ('a file that cannot be read', '', 'nothing that can be read')):
    grabbed()
    before = world.path('sonarr', 10101)
    world.finish(film=told)
    run(hours=3)
    check('%s: deleted and blocked, and the old file has never moved' % what, world.deleted == ['d1'] and world.failed == world.grabs[:1] and (MEDIA / before).exists()
          and world.path('sonarr', 10101) == before and 'A download has ' + said in run.log and 'old file is still there' in run.log, (run.log, world.deleted, world.failed))
    check('%s: the next release is taken' % what, len(world.grabs) == 2 and items()['sonarr 10101']['tries'] == 1 and world.torrents['d2']['category'] == '', (world.grabs, items()))

for what, told in (
        ('9 seconds missing', ffprobe(((0, 900), (909, LENGTH)), ((0, 900), (909, LENGTH)))),
        ('a picture that stands still while the sound goes on', ffprobe(HOLE)),
        ('a pause in the sound', ffprobe(sound=HOLE)),
        ('a sound that ends long before the picture', ffprobe(sound=((0, 1900),))),
        ('a subtitle that stays after the end', ffprobe(length=LENGTH + 30, more='packet|stream_index=5|pts_time=%d|dts_time=N/A|duration_time=25.5' % (LENGTH + 4))),
        ('a cover', ffprobe(cover=True))):
    grabbed()
    world.finish(film=told)
    run(hours=3)
    check('%s: that is no fault' % what, queue() == ['D1'] and not world.failed, run.log)

grabbed()
world.finish()['files'] += [{'name': 'D1/sample.mkv', 'size': FINE // 50, 'priority': 1}, {'name': 'D1/left out.mkv', 'size': FINE, 'priority': 0},
                            {'name': 'D1/second.mkv', 'size': FINE // 2, 'priority': 1}, {'name': 'D1/film.nfo', 'size': FINE, 'priority': 1}]
world.films['/data/torrents/completed/D1/second.mkv'] = ffprobe(HOLE, HOLE)
run(hours=3)
check('every film of a download is read, without samples and what was left out', [p.split('/')[-1] for p in world.probed] == ['film.mkv', 'second.mkv'] and len(world.failed) == 1, world.probed)
grabbed()
world.finish()['state'] = 'checkingUP'
run(hours=3)
check('while qBittorrent still checks a finished download, it waits', not world.probed and torrent is not world.torrents['d1'] and not queue(), world.probed)

grabbed()
world.finish()['files'][0]['name'] = 'D1/film.rar'
run(hours=3)
check('a download without a film is no good', 'no film in it' in run.log and len(world.failed) == 1, run.log)

fresh('--on')
ids = series(1, 3)
release(ids, FINE * 3, 'Pack')
settle()
world.finish()
run(hours=3)
check('a pack is read once and given back once for all its episodes', len(world.probed) == 1 and queue() == ['D1'] * 3 and run.log.count('is whole') == 1, (world.probed, run.log))
fresh('--on')
ids = series(1, 3)
release(ids, FINE * 3, 'Pack')
settle()
world.finish(film=ffprobe(HOLE, HOLE))
run(hours=3)
check('a bad pack is blocked once, and is a try for each episode', len(world.failed) == 1 and [items()['sonarr %d' % i]['tries'] for i in ids] == [2, 2, 2], (world.failed, items()))

grabbed()
world.probe = False
world.finish()
run(hours=3)
check('the app does not run: nothing is decided', '[WARN]' in run.log and world.torrents['d1']['category'] == '' and not world.failed, run.log)
world.probe = True
run(hours=3)
check('and the next run reads it', queue() == ['D1'], run.log)

grabbed()
world.finish(film='\n'.join(WHOLE.splitlines()[:5000]) + '\n')
run(hours=3)
check('cut off while it is read: nothing is decided', '[WARN]' in run.log and not world.deleted and not world.failed, run.log)
grabbed()
world.finish(film='')
free[0] = None
run(hours=3)
check('the download disk is away: nothing is decided', '[WARN]' in run.log and not world.deleted and not world.failed, run.log)
free[0] = 900 * GB
run(hours=3)
check('the disk is there, and it still cannot be read: read twice, then it is no good', len(world.probed) == 3 and world.deleted == ['d1'], (world.probed, world.deleted))
grabbed()
run(hours=24 * 6)
world.finish()
world.probe = False
run(hours=36)
check('a slow download that cannot be read once is kept', not world.deleted and not world.failed, run.log)
run(hours=24 * 7)
check('after 7 days without a reading it is no good', world.deleted == ['d1'], run.log)

fresh('--on')
series(1)
series(2)
release([10101])
release([20101])
seen, find = [], job.Job.find
job.Job.find = lambda self, app, unit: (seen.append([t['category'] for t in world.torrents.values()]), find(self, app, unit))[1]
settle()
check('each download is held back before the next search starts', seen == [[], ['']], seen)
grabbed()
series(2)
run()
world.hang = {('qbittorrent', 'torrents/info')}
real_meet = job.Job.meet_client
job.Job.meet_client = lambda self, app: self.clients.update({app.app: job.Client(app.app)})
run(hours=24)
check('qBittorrent is lost in the middle of a run: no search starts', len(world.searches) == 1 and '[WARN]' in run.log, (world.searches, run.log))
job.Job.find, job.Job.meet_client = find, real_meet

grabbed()
world.finish(film=ffprobe(HOLE, HOLE))
world.hang = {('sonarr', 'history/failed/%d' % sql('sonarr', 'select max(Id) from History')[0][0])}
run(hours=3)
check('cut off between deleting and blocking: that is remembered', world.deleted == ['d1'] and not world.failed and 'run' in items()['sonarr 10101'], (world.deleted, run.log))
world.hang = set()
run(hours=3)
check('and done by the next run', world.failed == world.grabs[:1] and items()['sonarr 10101']['tries'] == 1, (world.failed, items()))

grabbed()
world.down = {'qbittorrent'}
world.finish()
run(hours=3)
check('qBittorrent does not answer: a warning, and nothing is forgotten', '[WARN]' in run.log and 'run' in items()['sonarr 10101'] and not world.probed, run.log)
world.down = set()
run(hours=3)
check('and the next run goes on', queue() == ['D1'], run.log)
fresh('--on')
series()
release([10101])
world.down = {'qbittorrent'}
settle()
check('without qBittorrent no search starts, and the log says why', not world.searches and 'qBittorrent does not answer' in run.log, run.log)
world.down, world.hang = set(), {('qbittorrent', 'torrents/setCategory')}
run(hours=3)
check('a download that cannot be held back: a warning', 'could not be held back' in run.log and world.torrents['d1']['category'], run.log)
world.hang = set()
run(hours=3)
check('the next run holds it back', world.torrents['d1']['category'] == '', world.torrents)

fresh('--on')
series()
for n in range(2):
    release([10101], FINE, 'Try%d' % n)
world.hang = {('qbittorrent', 'torrents/setCategory')}
settle()
world.films['/data/media/' + world.path('sonarr', 10101).replace('old', 'new')] = ffprobe(HOLE, HOLE)
world.import_it()
world.hang = set()
run(hours=3)
check('imported before it could be held back: it is read then, and blocked', world.failed == world.grabs[:1] and 'A new file has missing scenes' in run.log, (run.log, world.probed))

grabbed()
del world.torrents['d1']
run(hours=3)
check('someone deleted it in qBittorrent: a failed try', 'is gone from qBittorrent' in run.log and items()['sonarr 10101']['bad'] == world.grabs[:1], (run.log, items()))
grabbed()
world.put('sonarr', [10101], FINE, name='other')
world.event('sonarr', 10101, 3, 'another', 'X', size=str(FINE))
run(hours=3)
check('another download was first: the one that is held back is deleted', world.deleted == ['d1'] and not items() and not world.failed, (world.deleted, items()))
grabbed()
sql('sonarr', 'delete from History')
world.finish(film=ffprobe(HOLE, HOLE))
run(hours=3)
check('the app has forgotten the download: it is still read, and deleted', world.deleted == ['d1'] and 'run' in items()['sonarr 10101'], (world.deleted, items()))

grabbed()
run('--off')
world.finish()
run(hours=3)
check('--off: what is held back is still read and given back, and no search starts', queue() == ['D1'] and len(world.searches) == 1, (queue(), run.log))

fresh('--on')
sql('sonarr', 'update DownloadClients set Settings = ?', json.dumps(dict(LOGIN, apiKey='made-up-key-q', tvCategory=CATEGORY['sonarr'])))
series()
release([10101])
settle()
check('where the app has a key for qBittorrent, that is used', world.torrents['d1']['category'] == '' and len(world.logins) == 2, world.logins)    # Radarr's, twice

# --- missing scenes in the library -----------------------------------------------------------------
def mp4(*tracks, empty=0):
    """An MP4 with nothing in it but its index. Each track: its kind, and how many pieces last how long, in thousandths, and of how many bytes."""
    make = lambda name, *parts: struct.pack('>I4s', 8 + sum(map(len, parts)), name) + b''.join(parts)
    made = [make(b'mvhd', struct.pack('>5I', 0, 0, 0, 600, 0))]
    for kind, *steps in tracks:
        sizes = [y for x in steps for y in [(x + (400,))[2]] * min(x[0], 20000)]
        tables = make(b'stts', struct.pack('>II', 0, len(steps)), *(struct.pack('>II', *x[:2]) for x in steps)) + make(b'stsz', struct.pack('>III%dI' % len(sizes), 0, 0, len(sizes), *sizes))
        edits = make(b'edts', make(b'elst', struct.pack('>II', 0, 2), struct.pack('>IiI', empty * 600, -1, 1 << 16), struct.pack('>IiI', 600, 0, 1 << 16))) if empty and kind == b'soun' else b''
        made.append(make(b'trak', edits, make(b'mdia', make(b'mdhd', struct.pack('>5I', 0, 0, 0, 1000, 0)), make(b'hdlr', bytes(8), kind, bytes(12)), make(b'minf', make(b'stbl', tables)))))
    return make(b'ftyp', b'isom') + make(b'mdat', bytes(100)) + make(b'moov', *made)


def library(data, size=FINE):
    """One good episode, whose file is this MP4."""
    series(1, 1, size)
    path = world.path('sonarr', 10101)
    sql('sonarr', 'update EpisodeFiles set RelativePath = replace(RelativePath, ?, ?)', '.mkv', '.mp4')
    sql('tdarr', 'update filejsondb set id = replace(id, ?, ?), json_data = replace(json_data, ?, ?)', '.mkv', '.mp4', '.mkv', '.mp4')
    os.remove(MEDIA / path)
    with open(MEDIA / path.replace('.mkv', '.mp4'), 'wb') as f:
        f.write(data)
        f.truncate(size)


SILENT = b'soun', (2000, 20), (610, 20, 19), (9390, 20)
VIDEO, SOUND = (b'vide', (1000, 40), (1, 12040), (5000, 40)), (b'soun', (2000, 20), (1, 12020), (10000, 20))
for what, data, broken in (
        ('12 seconds missing', mp4(VIDEO, SOUND), 1),
        ('missing in the picture and both sound tracks', mp4(VIDEO, SOUND, SOUND), 1),
        ('missing in the picture and one of two sound tracks', mp4(VIDEO, SOUND, (b'soun', (12000, 20))), 0),
        ('a picture that stands still', mp4(VIDEO, (b'soun', (12000, 20))), 0),
        ('picture and sound missing at different times', mp4(VIDEO, SOUND, empty=30), 0),
        ('9 seconds missing', mp4((b'vide', (1000, 40), (1, 9040), (5000, 40)), (b'soun', (2000, 20), (1, 9020), (10000, 20))), 0),
        ('a cover beside a whole film', mp4((b'vide', (6000, 40)), (b'vide', (1, 40)), (b'soun', (12000, 20))), 0),
        ('a picture that stands still, with silence', mp4(VIDEO, SILENT), 0),
        ('no index', b'nothing', 0),
        ('a damaged index', mp4(VIDEO, SOUND)[:300], 0),
        ('an index that names far too many pieces', mp4(VIDEO, SOUND).replace(b'stts' + struct.pack('>II', 0, 3), b'stts' + struct.pack('>II', 0, 2**32 - 1)), 0),
        ('an index with one piece far too often', mp4((b'vide', (2**31, 300)), SOUND), 0)):
    fresh('--on')
    library(data)
    run()
    check('MP4 in the library, %s: %s' % (what, 'broken' if broken else 'no fault'), counts() == (broken, 0, 0, 0, 0), run.log)
for sound, broken in ((SILENT, 1), ((b'soun', (12000, 20)), 0)):
    fresh()
    library(mp4(VIDEO, sound))
    (MEDIA / 'Review').mkdir()
    (MEDIA / 'Review/looks-bad.txt').write_text('%s 1 S01E01\n' % TITLE)
    run()
    check('named by the user, with %s where the picture is missing: %s' % (('silence', 'broken') if broken else ('sound', 'the user\'s word')), counts() == (broken, 0, 0, 1 - broken, 0), run.log)
fresh('--on')
library(mp4(VIDEO, SOUND))
release([10101], THIN, 'Small')
settle()
check('such a file is replaced, also by one with less data', [g.split('.')[-1] for g in world.grabs] == ['Small'], world.grabs)
world.import_it()
run(hours=3)
check('and is good then', '1 are better now' in run.log and counts()[0] == 0, run.log)
fresh('--on')
series(1, 1, FINE)
release([10101], FINE * 2)
(MEDIA / 'Review').mkdir()
(MEDIA / 'Review/looks-bad.txt').write_text('%s 1 S01E01\n' % TITLE)
settle()
world.import_it()
run(hours=3)
path = world.path('sonarr', 10101)
sql('sonarr', 'update EpisodeFiles set RelativePath = replace(RelativePath, ?, ?)', '.mkv', '.mp4')
os.remove(MEDIA / path)
with open(MEDIA / path.replace('.mkv', '.mp4'), 'wb') as f:
    f.write(mp4(VIDEO, SILENT))
    f.truncate(FINE * 2)
world.tdarr(path.replace('.mkv', '.mp4'))
run(hours=24)
check('silence in the new file of a named film says nothing, while its line stays', not world.failed and counts()[0] == 0 and '1 are better now' in run.log, run.log)
fresh('--on')
library(mp4(VIDEO, SOUND))
reads, read = [], job.missing_in_mp4
job.missing_in_mp4 = lambda path: reads.append(path) or read(path)
run()
run(hours=3)
check('each index is read once', len(reads) == 1 and counts()[0] == 1, reads)
job.INDEX_SECONDS = -1
series(2)
library_two = world.path('sonarr', 20101)
os.rename(MEDIA / library_two, MEDIA / library_two.replace('.mkv', '.mp4'))
sql('sonarr', 'update EpisodeFiles set RelativePath = replace(RelativePath, ?, ?)', '.mkv', '.mp4')
sql('tdarr', 'insert or replace into filejsondb values (?, ?, ?)', library_two.replace('.mkv', '.mp4'), json.dumps({'_id': '/media/' + library_two.replace('.mkv', '.mp4')}), 'Not required')
run(hours=3)
check('when the time is up, the rest waits for the next run', '1 files are not read for missing scenes yet' in run.log, run.log)
job.INDEX_SECONDS, job.missing_in_mp4 = 600, read

# --- several episodes of one season ----------------------------------------------------------------
fresh('--on')
ids = series(1, 4)
series(2, 2, kind=2)
series(3, 2, season=0)
release(ids[:1], FINE, 'One')
release(ids, FINE * 4, 'Pack')
release(ids[1:2], FINE, 'Two')
release(ids[1:], FINE * 3, 'Rest')
settle()
check('one search covers a season; anime and specials have their own', world.searches[0] == {'seriesId': '1', 'seasonNumber': '1'} and all('episodeId' in s for s in world.searches[1:]) and len(world.searches) == 3, world.searches)
check('each episode gets one download', [g.split('.')[-1] for g in world.grabs][:2] == ['One', 'Two'], world.grabs)
check('the others count a failed try', [items()['sonarr %d' % i]['tries'] for i in ids] == [0, 0, 1, 1], items())

fresh('--on')
ids = series(1, 3)
release(ids, FINE * 3 - 9, 'Pack')
settle()
world.import_it()
run(hours=3)
check('a pack replaces a season whose files are all poor', len(world.grabs) == 1 and '3 are better now' in run.log, (world.grabs, run.log))

fresh('--on')
ids = series(1, 3)
world.put('sonarr', ids[2:], FINE)
release(ids, FINE * 3, 'Pack')
settle()
check('a pack that would also replace a good file is left out', not world.grabs, world.grabs)

# --- the order and the limits ----------------------------------------------------------------------
fresh('--on')
series(1, 1)
series(2, 1, FINE, videoTransferCharacteristics='smpte2084')
series(3, 1, FINE, audioFormat='')
series(4, 1, FINE)
(MEDIA / 'Review').mkdir(exist_ok=True)
(MEDIA / 'Review/looks-bad.txt').write_text('%s 4 S01E01\n' % TITLE)
settle()
run(hours=3)
check("broken first, then grey, then the user's list, then too little data; 3 searches in one run", [s['episodeId'] for s in world.searches] == ['30101', '20101', '40101', '10101'], world.searches)

fresh('--on')
for i in range(1, 40):
    series(i)
settle()
Clock.at = Clock.at.replace(hour=0, minute=50) + datetime.timedelta(days=1)
world.searches.clear()
for _ in range(8):
    run(hours=2.8)
check('5 of the 20 searches a day are left for the media search', len(world.searches) == 15, (Clock.at, len(world.searches)))

for what, change in (
        ('20 downloads wait', lambda: world.queue['sonarr'].extend({'id': n, 'downloadId': 'Q%d' % n, 'episodeId': n} for n in range(20))),
        ('no source works', lambda: world.paused.update({1, 2})),
        ('the disk is nearly full', lambda: free.__setitem__(0, 99 * GB)),
        ('the app has no recycle bin', lambda: setattr(world, 'recycle', ''))):
    fresh('--on')
    series()
    release([10101])
    change()
    settle()
    check('no search while %s, and the log says why' % what, not world.searches and 'Not searching in Sonarr now: ' in run.log, run.log)

fresh('--on')
series()
release([10101], 60 * GB, 'Huge')
free[0] = 150 * GB
settle()
check('a release that would fill the disk is left out', not world.grabs and world.searches, world.grabs)

fresh('--on')
ids = series(1, 3)
for i in ids:
    release([i])
world.queue['sonarr'] = [{'id': n, 'downloadId': 'Q%d' % n, 'episodeId': n} for n in range(18)]
settle()
check('it never fills the queue beyond 20', len(world.grabs) == 2, world.grabs)

fresh('--on')
series()
release([10101])
pathlib.Path(job.media.STATEDIR).mkdir()
pathlib.Path(job.media.STATEDIR, 'on').touch()
pathlib.Path(job.media.STATEDIR, 'state.json').write_text(json.dumps({'week': 'x', 'round': START.isoformat(), 'searched': {}}))
world.missing = [{'id': 5, 'seriesId': 9, 'seasonNumber': 1}]
settle()
check('what is missing goes first', not world.searches and 'not through with what is missing' in run.log, run.log)
pathlib.Path(job.media.STATEDIR, 'state.json').write_text(json.dumps({'week': 'x', 'round': START.isoformat(), 'searched': {'sonarr episode 5': Clock.at.isoformat()}, 'day': Clock.at.date().isoformat(), 'searches': 15}))
run(hours=3)
check('with 15 of the 20 used up it waits', not world.searches, world.searches)
run(hours=24)
check('once that is searched for, it is its turn', len(world.searches) == 1, (world.searches, run.log))

fresh('--on')
series(1)
series(2)
release([10101])
world.tdarr(world.path('sonarr', 10101), decision='Queued')
world.queue['sonarr'] = [{'id': 1, 'downloadId': 'Q', 'episodeId': 20101}]
settle()
check('a file Tdarr works on, and one that is being downloaded, are left alone', not world.searches, world.searches)

fresh('--on')
series()
release([10101])
import fcntl
with open(job.media.LOCKFILE, 'w') as held:
    fcntl.flock(held, fcntl.LOCK_EX)
    settle()
check('while the media search is at work nothing is searched for', not world.searches and 'still at work' in run.log, run.log)
with open(job.LOCKFILE, 'w') as held:
    fcntl.flock(held, fcntl.LOCK_EX)
    check('only one run at a time', run() == 0 and not run.log, run.log)
pathlib.Path(job.TRANSACTION).touch()
check('during an unfinished install it stands still', run() == 0 and not run.log, run.log)

# --- when the new file is no good ------------------------------------------------------------------
fresh('--on')
series()
for n in range(1, 6):
    release([10101], FINE, 'Try%d' % n)
settle()
world.import_it(size=THIN + 1, name='t1')
run(hours=3)
check('less data than promised: that release is blocked', world.failed == [world.releases[0]['title']] and 'less data than promised' in run.log, (world.failed, run.log))
check("the app's own search after that counts too", used() == 2, used())
run(hours=24)
check('and another one is tried', [g.split('.')[-1] for g in world.grabs] == ['Try1', 'Try2'], world.grabs)
world.import_it(size=FINE, name='t2', audioFormat='', audioStreamCount=0)
run(hours=3)
check('a new file without sound counts as failed too', len(world.failed) == 2 and 'no sound' in run.log, run.log)
run(hours=24)
world.again = False
before = used()
world.import_it(size=THIN + 2, name='t3')
run(hours=3)
check('three tries, then it is given up', items()['sonarr 10101']['tries'] == 3 and '1 were given up' in run.log, run.log)
check('where the app does not search again, nothing is counted', used() == before, (used(), before))
run(hours=24 * 40)
check('and only listed', len(world.grabs) == 3 and 'Given up after 3 tries:\n    %s 1 S01E01' % TITLE in (MEDIA / 'Review/pictures.txt').read_text(), world.grabs)

fresh('--on')
series()
release([10101], FINE, 'Try1')
release([10101], FINE, 'Try2')
settle()
world.import_it()
run(hours=3)
world.job(world.path('sonarr', 10101), 'BROKEN: the film has no sound', hours=5)
run(hours=6)
check('a new file that Tdarr calls broken later is blocked as well', world.failed == [world.releases[0]['title']] and '1 broken' in run.log, run.log)
run(hours=24)
check('and another one is tried for it', len(world.grabs) == 2 and world.grabs[1].endswith('Try2'), world.grabs)

fresh('--on')
series(1, 1, FINE, audioFormat='')
world.event('sonarr', 10101, 1, 'Made.Up.Title.10101.Silent', 'OLD', size='5')
release([10101], FINE * 2, 'Silent')
release([10101], THIN, 'Small')
settle()
check('a broken file: any release the app allows, but not the one it came from', [g.split('.')[-1] for g in world.grabs] == ['Small'], world.grabs)
world.import_it()
run(hours=3)
check('and it is good when it has sound', '1 are better now' in run.log and not world.failed, run.log)

fresh('--on')
series()
release([10101], FINE, 'Try1')
release([10101], FINE, 'Try2')
settle()
world.finish()
run()
world.queue['sonarr'][0].update(trackedDownloadState='importBlocked', trackedDownloadStatus='warning')
run(hours=3)
check('an import the app refuses: at first it waits', not world.removed, world.removed)
run(hours=3)
check('then the download is removed and blocked, without a new search by the app', world.removed == [('D1', {'removeFromClient': 'true', 'blocklist': 'true', 'skipRedownload': 'true'})], world.removed)
check('the old file is still there, and the next release is taken in the same run', (MEDIA / old).exists() and len(world.grabs) == 2, world.grabs)
run(hours=24 * 6)
check('a download may take 6 days', not world.deleted, world.deleted)
run(hours=24 * 2)
check('after 7 days it counts as failed, and is deleted and blocked', world.deleted == ['d2'] and world.failed == world.grabs[1:2] and items()['sonarr 10101']['tries'] == 3, (world.removed, items()))

# The download guard stops the downloads while a disk is nearly full.
fresh('--on')
series()
release([10101], FINE, 'Try1')
release([10101], FINE, 'Try2')
pathlib.Path(job.media.GUARD).write_text('{"paused": "the system disk had less than 60 GB free", "forced": [], "told": ""}')
settle()
check('while the downloads are paused no search starts', not world.grabs and not world.searches, world.grabs)
pathlib.Path(job.media.GUARD).unlink()
run(hours=3)
check('once they go on it does', len(world.grabs) == 1, world.grabs)
pathlib.Path(job.media.GUARD).write_text('{"paused": "the system disk had less than 60 GB free", "forced": [], "told": ""}')
for _ in range(4):
    run(hours=24 * 3)
check('a download that is paused for 12 days does not fail', not world.deleted, world.deleted)
pathlib.Path(job.media.GUARD).unlink()
run(hours=24 * 6)
check('nor within 6 days after that', not world.deleted, world.deleted)
run(hours=24 * 2)
check('the 7 days count from there', world.deleted == ['d1'], world.deleted)

fresh('--on')
series()
release([10101], FINE, 'Try1')
settle()
world.finish()
run()
world.queue['sonarr'] = []
world.event('sonarr', 10101, 4, world.grabs[0], 'D1')
run(hours=3)
check('a download that failed in the app is a failed try', items()['sonarr 10101']['tries'] >= 1 and 'A download failed' in run.log, run.log)
check('and the same release is not taken again', len(world.grabs) == 1, world.grabs)

fresh('--on')
series()
release([10101], FINE, 'Try1')
settle()
world.queue['sonarr'] = []
world.put('sonarr', [10101], FINE, name='other')
world.event('sonarr', 10101, 3, 'another', 'X', size=str(FINE))
run(hours=3)
check('a file from another download is not taken for its own', items() == {} and not world.failed, items())

# --- cut off at each step --------------------------------------------------------------------------
fresh('--on')
series()
release([10101])
run()
world.hang = {('sonarr', 'release')}
run(hours=24)
check('no answer to a search: a warning, no try, and not again at once', '[WARN]' in run.log and items()['sonarr 10101']['tries'] == 0 and used() == 1, (run.log, items()))
world.hang = set()
run(hours=3)
check('not in the next run', not world.searches, world.searches)
run(hours=24)
check('but the next day', len(world.grabs) == 1, world.grabs)

fresh('--on')
series()
release([10101])
run()
world.hang = {('sonarr', 'cut')}
run(hours=24)
world.hang = set()
check('no answer to a download that did start: it is remembered', 'run' in items()['sonarr 10101'], items())
world.import_it()
run(hours=3)
check('and followed to its end', '1 are better now' in run.log and len(world.grabs) == 1, run.log)

fresh('--on')
series()
release([10101])
run()
state = pathlib.Path(job.STATEDIR, 'state.json')
run(hours=24)
data = json.loads(state.read_text())
world.queue['sonarr'], world.grabs, world.torrents = [], [], {}
sql('sonarr', 'delete from History')
for word in ('held', 'grab'):
    del data['items']['sonarr 10101']['run'][word]
state.write_text(json.dumps(data))
run(hours=3)
check('cut off before the download started: it begins again a day later', 'run' not in items()['sonarr 10101'] and items()['sonarr 10101']['tries'] == 0, items())
run(hours=24)
check('and then takes it', len(world.grabs) == 1, world.grabs)

fresh('--on')
series()
for n in range(4):
    release([10101], FINE, 'Try%d' % n)
world.refuse = 1
settle()
check('a release the source no longer gives: the next one is taken', len(world.grabs) == 1 and world.grabs[0].endswith('Try1'), world.grabs)
fresh('--on')
series()
for n in range(6):
    release([10101], FINE, 'Try%d' % n)
world.refuse = 3
settle()
check('after three refusals it stops', not world.grabs and 'run' not in items()['sonarr 10101'], world.grabs)

for app in KEYS:
    fresh('--on')
    series()
    film(7)
    release([10101])
    release(movie=7)
    run()
    world.down = {app}
    status = run(hours=24)
    check('%s is down: a warning, no error, the other app goes on' % app, status == 0 and '[WARN]' in run.log and len(world.grabs) == (0 if app == 'prowlarr' else 1), (world.grabs, run.log))
    world.down = set()
    run(hours=3)
    check('%s is back: the rest follows' % app, len(world.grabs) == 2, (world.grabs, run.log))

for name in DB:
    fresh('--on')
    series()
    run()
    kept = items()
    pathlib.Path(DB[name]).write_bytes(b'no database' * 100)
    check("%s's database cannot be read: a warning, and nothing is forgotten" % name, run(hours=24) == 0 and '[WARN]' in run.log and items() == kept and not world.searches, run.log)

fresh('--on')
series()
run()
os.rename(MEDIA / 'Series', MEDIA / 'gone')
check('no media disk: a warning, and nothing is forgotten', run(hours=24) == 0 and '[WARN]' in run.log and len(items()) == 1, run.log)

fresh('--on')
series()
release([10101])
run()
pathlib.Path(job.STATEDIR, 'state.json').write_text('{"broken')
run(hours=24)
check('a damaged state: a warning, and it starts again', '[WARN]' in run.log and not world.searches and len(items()) == 1, run.log)

# --- grey ------------------------------------------------------------------------------------------
fresh('--on')
series(1, 1, FINE, **HDR)
release([10101], int(FINE * 1.2), 'Small')
run()
world.put('sonarr', [10101], FINE // 2, name='repaired', comment='converted by 2 - Convert, version 1')
run(hours=3)
check('a grey file stays on the list after Tdarr gave it its colours back', counts()[1] == 1, run.log)
run(hours=24)
check('and is replaced by one with more data', len(world.grabs) == 1, world.grabs)

fresh('--on')
series(1, 1, FINE, **HDR)
run()
Clock.at += datetime.timedelta(hours=1)
world.event('sonarr', 10101, 3, 'From another search', 'D77', size=str(FINE))
world.put('sonarr', [10101], FINE, name='fetched')
settle()
check('a grey file that another download replaced is no longer on the list', not items() and not world.searches, (items(), run.log))

# --- green -----------------------------------------------------------------------------------------
fresh('--on')
a, b, c, d = series(1, 4, FINE)
series(2, 1, FINE, videoBitDepth=10)
world.dark = {world.path('sonarr', a): (0, 0, 1), world.path('sonarr', b): (0, 16, 0), world.path('sonarr', c): (0, None, 0)}
release([a], FINE * 3)
run()
check('green only when all three frames are too dark; 10 bit is not looked at', len(world.frames) == 12 and json.loads(state.read_text())['green'] == ['sonarr %d' % a], (len(world.frames), run.log))
run(hours=24)
check('green is shown to the user', counts()[4] == 1 and '    %s 1 S01E01\n' % TITLE in (MEDIA / 'Review/pictures.txt').read_text().split('on its way')[0], run.log)
run(hours=24 * 5)
check('each file is looked at once, and green is never searched for', len(world.frames) == 12 and not world.searches, world.searches)
(MEDIA / 'Review/looks-bad.txt').write_text('%s 1 S01E01\n' % TITLE)
run(hours=3)
check("with the user's word it is replaced", len(world.grabs) == 1 and counts()[3:] == (1, 0), (world.grabs, run.log))
world.import_it()
run(hours=3)
run(hours=3)
check('the new file is looked at as well', len(world.frames) == 15 and counts()[4] == 0, (len(world.frames), run.log))

# --- still bad ---------------------------------------------------------------------------------------
def name(*lines):
    (MEDIA / 'Review').mkdir(exist_ok=True)
    (MEDIA / 'Review/looks-bad.txt').write_text(''.join('%s 1 S01E01\n' % TITLE for _ in range(*lines)))


fresh('--on')
series(1, 1, FINE)
for n in range(2, 5):
    release([10101], FINE * 2 ** n, 'Try%d' % n)
name(1)
settle()
world.import_it()
run(hours=3)
run(hours=48)
check('a named file that got a new one is left alone while its line stays', len(world.grabs) == 1 and not world.failed and '1 are better now' in run.log, run.log)
check('the list says how to say that it is still bad', 'write its line once more' in (MEDIA / 'Review/pictures.txt').read_text())
name(2)
run(hours=3)
check('the line once more: that release is blocked and another one is taken', world.failed == world.grabs[:1] and len(world.grabs) == 2 and world.grabs[1].endswith('Try3'), (world.failed, world.grabs, run.log))
run(hours=3)
check('that counts once', len(world.failed) == 1 and len(world.grabs) == 2, (world.failed, world.grabs))
name(3)
run(hours=3)
world.import_it(name='newer')
run(hours=3)
run(hours=48)
check('a line written while the download runs is about the old file', len(world.failed) == 1 and '1 are better now' in run.log, (world.failed, run.log))
name(0)
run(hours=3)
name(1)
run(hours=3)
check('all lines gone and one written again counts too', len(world.failed) == 2 and len(world.grabs) == 3, (world.failed, world.grabs))

fresh('--on')
series()
release([10101])
settle()
world.import_it()
run(hours=48)
name(1)
world.releases[:] = []
release([10101], FINE * 3, 'Larger')
run(hours=3)
run(hours=24)
check('a file replaced for too little data can be named as well', len(world.failed) == 1 and world.grabs[-1].endswith('Larger'), (world.failed, world.grabs, run.log))

fresh('--on')
series(1, 1, FINE)
name(1)
settle()
for _ in range(3):
    run(hours=24 * 31)
check('given up after three searches without a result', len(world.searches) == 3 and '1 were given up' in run.log, (world.searches, run.log))
name(2)
run(hours=3)
check('named once more, it is searched for again', len(world.searches) == 4 and '0 were given up' in run.log, (world.searches, run.log))

fresh('--on')
series(1, 1, FINE)
release([10101], FINE * 2)
name(1)
settle()
world.import_it()
run(hours=3)
world.down = {'sonarr'}
name(2)
run(hours=48)
world.down = set()
check('the app is down: nothing is forgotten', not world.failed, run.log)
run(hours=3)
check('and the next run does it', len(world.failed) == 1, (world.failed, run.log))

fresh()
series(1, 2, FINE)
world.node = False
run()
check("Tdarr's node does not run: that waits", not json.loads(state.read_text())['looked'] and 'node does not run' in run.log and '2 files not looked at yet' in run.log, run.log)
world.node = True
Clock.at = Clock.at.replace(hour=1)
run(hours=24)
check('at night no picture is looked at', not world.frames, world.frames)

# --- the switch, the trial and the way back --------------------------------------------------------
fresh()
series()
release([10101])
settle()
check('off after the install: it only says what it would do', not world.searches and 'Would start 1 of 1 searches' in run.log, run.log)
saved = state.read_text(), (MEDIA / 'Review/pictures.txt').read_text()
run('--look')
check('--look shows the same and writes nothing', 'Would start 1 of 1 searches' in run.out and not run.log and (state.read_text(), (MEDIA / 'Review/pictures.txt').read_text()) == saved, run.out)
run('--status')
check('--status names the titles on the terminal only', 'is off' in run.out and '1 with too little data' in run.out and not run.log, run.out)
run('--on')
run()
check('switched on, it works', len(world.grabs) == 1 and 'is on' in (run('--status'), run.out)[1], run.out)
run('--off')
world.import_it()
run(hours=3)
check('--off: it does nothing more', len(world.searches) == 1 and 'Not switched on' in run.log, run.log)
for args in (['--now'], ['--trial'], ['--trial', '0'], ['--trial', 'x'], ['--on', '--off']):
    check('%s is refused' % ' '.join(args), run(*args) == 64, run.out)

fresh('--trial', '2')
film(7)
ids = series(1, 5)
for i in ids:
    release([i])
release(movie=7)
settle()
check('a trial: only episodes, each with its own search', [s.get('episodeId') for s in world.searches] == ['10101', '10102'] and len(world.grabs) == 2, world.searches)
world.import_it()
for _ in range(3):
    run(hours=24)
check('a trial: no more than asked for', len(world.searches) == 2 and 'Trial: 2 of 2 episodes begun, 1 of them have a better file' in run.log, (world.searches, run.log))
run('--trial', '3')
run()
check('a longer trial goes on from there', len(world.searches) == 3, world.searches)

fresh('--trial', '3')
ids = series(1, 3)
for i in ids:
    release([i])
old = [world.path('sonarr', i) for i in ids]
settle()
run(hours=3)
world.import_it()
world.import_it()
run(hours=3)
new = [world.path('sonarr', i) for i in ids]
shutil.rmtree(MEDIA / '.recycle/sonarr')
(MEDIA / '.recycle/sonarr/x').mkdir(parents=True)
world.write('.recycle/sonarr/x/' + os.path.basename(old[0]).replace('.mkv', '_2.mkv'), THIN)
world.write('.recycle/sonarr/x/' + os.path.basename(old[0]), THIN + 7)
status = run('--back')
check('--back: the old file is in its place again, the new one in the recycle bin', status == 0 and (MEDIA / old[0]).stat().st_size == THIN and not (MEDIA / new[0]).exists()
      and (MEDIA / '.recycle/sonarr/x' / os.path.basename(new[0])).exists(), run.out)
check('--back: the app is told to look', world.commands == [{'name': 'RescanSeries', 'seriesId': 1}], world.commands)
check('--back: a file that is no longer in the recycle bin keeps its new one', (MEDIA / new[1]).exists() and '1 could not be put back' in run.log and 'S01E02' in run.out, run.out)
check('--back: the download that is held back is deleted, and not blocked', world.deleted == ['d3'] and not world.removed and not world.failed, (world.deleted, world.removed))
check('--back: it is off, and does not start again', 'Not switched on' in (run(hours=3), run.log)[1], run.log)
sql('sonarr', 'update EpisodeFiles set RelativePath = ?, Size = ? where Id = (select EpisodeFileId from Episodes where Id = ?)', old[0].split('/', 2)[2], THIN, ids[0])
run('--on')
searches = len(world.searches)
run(hours=48)
run(hours=48)
check('what was put back is not replaced again', len(world.searches) == searches, world.searches)
name(1)
run(hours=3)
run(hours=24)
check('unless the user names it', len(world.searches) == searches + 1, world.searches)

fresh('--on')
film(7)
release(movie=7)
settle()
world.import_it('radarr', name='old')
run(hours=3)
check('--back with the same name for both files', run('--back') == 0 and (MEDIA / world.path('radarr', 7)).stat().st_size == THIN and world.commands == [{'name': 'RescanMovie', 'movieId': 7}], (run.out, world.commands))

fresh('--on')
series()
release([10101])
settle()
world.down = {'sonarr'}
check('--back while the app is down: it says that something is left', run('--back') == 1 and '1 must wait' in run.out, run.out)
world.down = set()
check('and a second one does it', run('--back') == 0 and world.deleted == ['d1'], run.out)

fresh('--on')
series()
release([10101])
settle()
world.finish()
run()
check('--back: a download that the app has again is taken out of its queue', run('--back') == 0 and [r[1]['blocklist'] for r in world.removed] == ['false'] and not world.deleted, (world.removed, run.out))

fresh('--trial', '1')
series(1, 1)
release([10101])
settle()
world.import_it()
run(hours=3)
world.hang = {('sonarr', 'command')}
check('--back: the app cannot be told to look, but the file is back', run('--back') == 0 and '1 old files are back' in run.log and '[WARN]' in run.log, run.out)
world.hang = set()
series(2, 1)
run('--trial', '1')
settle()
check('a new trial after --back starts from none', [s['episodeId'] for s in world.searches] == ['10101', '20101'], world.searches)

check('the state is for root only', stat.S_IMODE(os.stat(job.STATEDIR).st_mode) == 0o700 and stat.S_IMODE(os.stat(state).st_mode) == 0o600)

# --- errors, secrets, titles, rights ---------------------------------------------------------------
fresh('--on')
series()
run.error_wanted = True
job.media.key = lambda app: (_ for _ in ()).throw(job.media.CannotWork('the key of %s cannot be read' % app))
check('a key that cannot be read is one error', run() == 1 and re.findall(r'\[ERROR\] .*: (.*)', run.log) == ['the key of prowlarr cannot be read.'], run.log)
job.media.key = lambda app: KEYS[app]
sql('sonarr', 'update EpisodeFiles set MediaInfo = ?', '{"%s"' % TITLE)
check('something unforeseen: the kind and the line only', run() == 1 and bool(re.search(r'\[ERROR\] .*cannot work: \w+ in line \d+\.\n$', run.log)), run.log)
run.error_wanted = False

text = '\n'.join(everything)
check('no title and no key in the log', TITLE not in text and TITLE.replace(' ', '.') not in text and not any(k in text for k in (*KEYS.values(), *LOGIN.values(), 'made-up-key-q', 'made-up-session')))
lines = [x for x in '\n'.join(everything).splitlines() if x.startswith('[')]
check('every line can be read by Alloy', all(re.match(r'\[(INFO|WARN|ERROR)\] +\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\] \S', x) for x in lines), lines[:3])
check('it asked the apps for nothing unknown', not hasattr(world, 'unknown'), getattr(world, 'unknown', ''))
cron = (ROOT / 'host/cron.d/jelly-stack').read_text()
check('cron runs it half an hour after each media search', '\n50 1,7,10,13,16,19,22 * * * root nice -n 19 /srv/jelly-stack/host/picture-check.py\n' in cron)

shutil.rmtree(SCRATCH)
print()
if failures:
    sys.exit('%d check(s) failed.' % failures)
print('All picture check checks passed.')
