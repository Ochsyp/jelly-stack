#!/usr/bin/env python3
"""Media check harness

Runs host/media-check.py against stand-ins for Prowlarr, Sonarr and Radarr on 127.0.0.1 and a made-up
Tdarr database, with its files in a scratch folder and a clock the cases move. Needs no root, no
Docker and no network. Exits 1 on a failed check.

    python3 scripts/ci/media-check-test.py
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
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRATCH = pathlib.Path(tempfile.mkdtemp())
KEYS = {'prowlarr': 'made-up-key-p', 'sonarr': 'made-up-key-s', 'radarr': 'made-up-key-r'}
TITLE = 'Made Up Title'      # in every answer of the stand-ins, and never in the log
UTC = datetime.timezone.utc
failures = 0


def check(what, seen, want=True):
    global failures
    good = seen == want
    failures += not good
    print('PASS ' if good else 'FAIL ', what, '' if good else '-- got %s, expected %s' % (str(seen)[:900], str(want)[:300]))


class World:
    """What the three apps know."""

    def __init__(self):
        self.sources = {1: 'Alpha', 2: 'Beta | two', 3: 'Gamma'}
        self.paused = {}                    # source -> hours, in Prowlarr
        self.out = set()                    # apps that report every source as out
        self.queue = {'sonarr': [], 'radarr': []}
        self.missing = {'sonarr': 0, 'radarr': 0}
        self.new = {'sonarr': [], 'radarr': []}
        self.down, self.wrote = set(), []


class App(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        world.wrote.append(self.path)
        self.send_error(405)

    do_PUT = do_DELETE = do_POST

    def do_GET(self):
        app, url = self.server.app, urllib.parse.urlparse(self.path)
        if app in world.down:
            return self.send_error(503)
        if self.headers.get('X-Api-Key') != KEYS[app]:
            return self.send_error(401)
        path = url.path.split('/', 3)[3]
        rows = [{'id': i, 'name': n, 'enable': True, 'enableRss': True, 'enableAutomaticSearch': True, 'enableInteractiveSearch': True}
                for i, n in world.sources.items()]
        if path == 'indexer':
            data = rows
        elif path == 'indexerstatus':
            data = [{'indexerId': i, 'initialFailure': (clock.now(UTC) - datetime.timedelta(hours=h)).strftime('%Y-%m-%dT%H:%M:%S.123Z')}
                    for i, h in world.paused.items()]
        elif path == 'health':
            data = [{'source': 'UpdateCheck', 'type': 'warning', 'message': TITLE}]
            data += [{'source': 'IndexerStatusCheck', 'type': 'error', 'message': 'All out'}] if app in world.out else []
        elif path == 'queue':
            data = {'records': [dict({'id': i, 'title': TITLE}, **r) for i, r in enumerate(world.queue[app])]}
        elif path == 'wanted/missing':
            data = {'records': [{'id': i, 'title': TITLE, 'isAvailable': i != 0} for i in range(world.missing[app])]}
        elif path == 'history/since':
            query = urllib.parse.parse_qs(url.query)
            assert datetime.datetime.fromisoformat(query['date'][0].replace('Z', '+00:00')) == (clock.now(UTC) - datetime.timedelta(days=1)).replace(microsecond=0)
            data = [{'eventType': kind, 'episodeId' if app == 'sonarr' else 'movieId': i, 'sourceTitle': TITLE} for i, kind in world.new[app]]
        else:
            return self.send_error(404)
        body = json.dumps(data).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(body)


class Clock(datetime.datetime):
    at = datetime.datetime(2030, 1, 7, 10, 0, 0)

    @classmethod
    def now(cls, tz=None):
        return cls.at.astimezone(tz) if tz else cls.at


clock = Clock
ports = {}
for app in KEYS:
    server = ThreadingHTTPServer(('127.0.0.1', 0), App)
    server.app = app
    ports[app] = server.server_port
    threading.Thread(target=server.serve_forever, daemon=True).start()

spec = importlib.util.spec_from_file_location('media_check', ROOT / 'host/media-check.py')
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)
job.now = clock.now
job.media.address = lambda app: 'http://127.0.0.1:%d' % ports[app]
job.media.key = lambda app: KEYS[app]
job.LOGFILE, job.STATEDIR = str(SCRATCH / 'log'), str(SCRATCH / 'state')
job.MARKER = str(SCRATCH / 'library-mounted')
job.VERSION, job.PICTURES = str(SCRATCH / 'VERSION'), str(SCRATCH / 'pictures')
job.media.GUARD = str(SCRATCH / 'guard')
job.media.STATEDIR = str(SCRATCH / 'media-search')
job.SUBTITLES = str(SCRATCH / 'subtitles')
job.LOCKFILE, job.TRANSACTION, job.TDARR_DB = str(SCRATCH / 'lock'), str(SCRATCH / 'transaction'), str(SCRATCH / 'tdarr.db')


class Fake(datetime.datetime):
    """The module's datetime, for the one place that asks for UTC."""
    now = clock.now


job.datetime = type('datetime', (), {'datetime': Fake, 'timedelta': datetime.timedelta, 'timezone': datetime.timezone})
free = [250 * 10**9]
job.media.free_bytes = lambda: free[0]


def tdarr(files=(), jobs=()):
    """files: (decision, hours on hold); jobs: (hours ago or None while it runs, status, 'healthcheck' for one)."""
    pathlib.Path(job.TDARR_DB).unlink(missing_ok=True)
    db = sqlite3.connect(job.TDARR_DB)
    db.execute('create table filejsondb(id, transcode_decision_maker, hold_until)')
    db.execute('create table jobsjsondb(id, json_data)')
    at = clock.now().timestamp()
    db.executemany('insert into filejsondb values (?, ?, ?)', [(TITLE, d, (at + h * 3600) * 1000 if h else None) for d, h in files])
    db.executemany('insert into jobsjsondb values (1, ?)', [(json.dumps({'file': TITLE, 'end': 0 if h is None else int((at - h * 3600) * 1000), 'status': s, 'job': {'type': (kind or ['transcode'])[0]}}),) for h, s, *kind in jobs])
    db.execute("insert into jobsjsondb values (2, 'not json')")
    db.commit()
    db.close()


def begin(at='2030-01-07 10:00'):
    global world
    world = World()
    shutil.rmtree(SCRATCH / 'state', ignore_errors=True)
    for name in ('log', 'transaction'):
        (SCRATCH / name).unlink(missing_ok=True)
    clock.at = datetime.datetime.fromisoformat(at)
    free[0] = 250 * 10**9
    (SCRATCH / 'VERSION').write_text('1.2.3\n')
    (SCRATCH / 'library-mounted').touch()
    tdarr()


def run(*args, hours=0):
    """One run HOURS later: the exit status and the lines it wrote or, for --look, printed."""
    clock.at += datetime.timedelta(hours=hours)
    log = SCRATCH / 'log'
    before = log.read_text() if log.exists() else ''
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        code = job.main(list(args))
    new = log.read_text()[len(before):] if log.exists() else ''
    for text in (out.getvalue(), new):
        if TITLE in text or 'made-up-key' in text:
            check('no title and no key', text, '')
    run.text = out.getvalue() if args else new
    return code


def hands():
    return re.findall(r'Needs a hand: (.*) \| count=(\d+)', run.text)


def state():
    return dict(x.split('=') for x in re.findall(r' State: (.*)', run.text)[-1].split())


begin()
world.missing, world.new = {'sonarr': 22, 'radarr': 4}, {'sonarr': [(1, 'downloadFolderImported'), (1, 'downloadFolderImported'), (2, 'downloadFolderImported'), (3, 'grabbed')], 'radarr': [(9, 'downloadFolderImported')]}
tdarr([('Queued', 0), ('Queued', 5), ('Transcode success', 0)], [(1, 'Transcode success'), (30, 'Transcode success'), (2, 'Not required'), (None, '')])
check('all is well: exit status', run(), 0)
check('all is well: the numbers', state(), {'missing_episodes': '22', 'missing_films': '3', 'new_episodes': '2', 'new_films': '1', 'sources': '3', 'sources_paused': '0', 'imports': '0',
                                          'tdarr_waiting': '1', 'tdarr_failed': '0', 'tdarr_done': '1', 'free_gb': '250', 'hands': '0', 'release': 'v1.2.3'})
check('all is well: nothing needs a hand, no daily line', (hands(), 'Daily:' in run.text), ([], False))
check('each source has its line', re.findall(r'Source: (.*) \| paused_hours=(\d+)', run.text), [('Alpha', '0'), ('Beta   two', '0'), ('Gamma', '0')])
check('every line can be read by Alloy', [x for x in run.text.splitlines() if not re.match(r'^\[INFO\]  \[2030-01-07 10:00:00\] \S', x)], [])
check('the state is for root only', stat.S_IMODE(os.stat(job.STATEDIR).st_mode), 0o700)
check('it wrote to no app', world.wrote, [])

begin('2030-01-07 07:00')
world.paused = {1: 99, 3: .5}
world.missing = {'sonarr': 1, 'radarr': 2}
run()
check('07:00: no daily line', 'Daily:' in run.text, False)
run(hours=1)
check('08:00: the daily line', re.findall(r'Daily: (.*)', run.text), [
    'New since yesterday: 0 episodes, 0 films. Missing: 1 episode, 1 film. Sources: 1 of 3 work, Alpha paused for 4 days, Gamma paused for less than a day. '
    'Tdarr: 0 done, 0 waiting. Free for downloads: 250 GB. Nothing needs a hand.'])
run()
check('a second run at 08:00: not again', 'Daily:' in run.text, False)
pathlib.Path(job.media.GUARD).write_text('{"paused": "the system disk had less than 60 GB free", "forced": [], "told": ""}')
run(hours=24)
check('the next day again', run.text.count('Daily:'), 1)
check('it says that the downloads are paused', 'Free for downloads: 250 GB. The downloads are paused.' in run.text, True)
pathlib.Path(job.media.GUARD).unlink()

(SCRATCH / 'media-search').mkdir()
begin('2030-01-07 08:00')
for text, words in (('{"cleared": ["2030-01-06T07:20:00", "2030-01-06T10:20:00", "2030-01-07T01:20:00"]}', ['Old downloads removed: 2.']),
                    ('{"cleared": ["2030-01-06T07:20:00"]}', []), ('{"searches": 3}', []), ('{"cle', []), ('[]', [])):
    (SCRATCH / 'media-search/state.json').write_text(text)
    run('--look')
    check('downloads that stood still and were removed, with the state ' + text, re.findall(r'Old downloads removed: [^.]*\.', run.text), words)
    check('and the daily line comes with the state ' + text, 'Daily:' in run.text)
shutil.rmtree(SCRATCH / 'media-search')

(SCRATCH / 'subtitles').mkdir()
begin('2030-01-07 08:00')
done = lambda at, result='done': {'at': at, 'result': result}
for text, words in ((json.dumps({'files': {'a': done('2030-01-07T00:20:00'), 'b': done('2030-01-06T09:00:00'), 'c': done('2030-01-06T07:00:00'),
                                           'd': done('2030-01-07T00:30:00', 'failed')}}), ['Subtitles repaired: 2.']),
                    (json.dumps({'files': {'c': done('2030-01-06T07:00:00')}}), []), ('{"files', []), ('[]', []), ('{"files": {"a": 3}}', [])):
    (SCRATCH / 'subtitles/repairs.json').write_text(text)
    run('--look')
    check('repaired subtitles, with the record ' + text, re.findall(r'Subtitles repaired: [^.]*\.', run.text), words)
    check('and the daily line comes with the record ' + text, 'Daily:' in run.text)
shutil.rmtree(SCRATCH / 'subtitles')

(SCRATCH / 'pictures').mkdir()
begin('2030-01-07 08:00')
(SCRATCH / 'pictures/state.json').write_text(json.dumps({'poor': 214, 'items': {'a': {'better': '2030-01-06T09:00:00'}, 'b': {'better': '2030-01-06T07:00:00'}, 'c': {}}}))
run()
check('the picture check is off: not in the daily line', 'Daily:' in run.text and 'ictures' not in run.text)
for name in ('on', 'trial'):
    (SCRATCH / 'pictures' / name).touch()
    run(hours=24 if name == 'trial' else 0, *['--look'])
    check('the picture check is %s: one part of the daily line' % name, re.findall(r'Poor pictures: [^.]*\.', run.text), ['Poor pictures: 214 left, %d replaced.' % (name == 'on')])
    (SCRATCH / 'pictures' / name).unlink()
(SCRATCH / 'pictures/on').touch()
(SCRATCH / 'pictures/state.json').write_text('{"poor')
run('--look')
check('its state cannot be read: the daily line comes without it', 'Daily:' in run.text and 'ictures' not in run.text)
shutil.rmtree(SCRATCH / 'pictures')

begin('2030-01-07 08:00')
world.down = {'prowlarr', 'sonarr', 'radarr'}
free[0] = None
pathlib.Path(job.TDARR_DB).unlink()
(SCRATCH / 'VERSION').unlink()
check('nothing answers: exit status', run(), 0)
check('nothing answers: warnings, no error', (run.text.count('[WARN]'), run.text.count('[ERROR]')), (4, 0))
check('nothing answers: the daily line says so', re.findall(r'Daily: (.*)', run.text), [
    'New since yesterday: not known, not known. Missing: not known, not known. Sources: not known. Tdarr: not known. Free for downloads: not known. Nothing needs a hand.'])
check('nothing answers: no made-up zero', state(), {'hands': '0'})

begin()
world.out = {'sonarr'}
run()
check('no source for a moment: no hand', hands(), [])
run(hours=1)
check('for an hour: no hand', hands(), [])
run(hours=1)
check('for two hours: a hand', hands(), [('Sonarr has no source that works', '1')])
world.down = {'sonarr'}
run(hours=1)
check('Sonarr does not answer: still named', hands(), [('Sonarr has no source that works', '1')])
world.down = set()
run(hours=1)
check('it answers again, still without a source: named', hands(), [('Sonarr has no source that works', '1')])
world.out = set()
run(hours=1)
world.out = {'sonarr'}
run(hours=1)
check('it worked in between: the time starts again', hands(), [])

begin()
world.paused = {1: 5, 2: 5, 3: 5}
run()
run(hours=2)
check('every source of Prowlarr is out', hands(), [('Prowlarr has no source that works', '1')])
world.paused = {1: 5, 2: 5}
run(hours=1)
check('one works again', (hands(), state()['sources_paused']), ([], '2'))

begin()
stuck = {'trackedDownloadState': 'importBlocked', 'trackedDownloadStatus': 'warning'}
world.queue['sonarr'] = [dict(stuck, downloadId='A'), dict(stuck, downloadId='A'), dict(stuck, downloadId='B', trackedDownloadState='importPending'),
                         {'downloadId': 'C', 'trackedDownloadState': 'importPending', 'trackedDownloadStatus': 'ok'},
                         {'downloadId': 'D', 'trackedDownloadState': 'downloading', 'trackedDownloadStatus': 'warning'}]
world.queue['radarr'] = [dict(stuck, downloadId='E')]
run()
check('a stuck import, just now: no hand', (hands(), state()['imports']), ([], '0'))
run(hours=2)
check('after two hours: each download once', (hands(), state()['imports']), ([('Radarr cannot import a download', '1'), ('Sonarr cannot import a download', '2')], '3'))
world.queue['sonarr'] = [dict(stuck, downloadId='N')]
run(hours=1)
check('a new one starts its own time', hands(), [('Radarr cannot import a download', '1')])

begin()
free[0] = 99 * 10**9
run()
check('little space for a moment: no hand', hands(), [])
run(hours=1)
check('for an hour: a hand', hands(), [('The download disk has less than 100 GB free, so the media search stands still', '1')])

begin()
(SCRATCH / 'library-mounted').unlink()
run()
check('no marker on the media disk: at once', hands(), [('No YouTube video is filed, because the media disk or its marker file is missing', '1')])

begin()
tdarr([('Transcode error', 0), ('Transcode error', 0)])
run()
check('Tdarr failed: at once', (hands(), state()['tdarr_failed']), ([('Tdarr could not convert a file', '2')], '2'))

begin()
tdarr([('Queued', 0)], [(25, 'Transcode success'), (None, '')])
run()
check('Tdarr stands still, not switched on: no hand', hands(), [])
check('--tdarr-on', run('--tdarr-on'), 0)
run()
check('switched on: a hand', hands(), [('Tdarr stands still while files wait', '1')])
tdarr([('Queued', 0)], [(25, 'Transcode success'), (1, 'Success', 'healthcheck')])
run()
check('only health checks run: still a hand', hands(), [('Tdarr stands still while files wait', '1')])
tdarr([('Queued', 0)], [(23, 'Transcode cancelled')])
run()
check('a job ended 23 hours ago: no hand', hands(), [])
tdarr([('Queued', 9)], [(99, 'Transcode success')])
run()
check('the file is on hold on purpose: no hand', hands(), [])
tdarr([('Queued', 0)], [(99, 'Transcode success')])
run('--tdarr-off')
run()
check('--tdarr-off: no hand', hands(), [])

begin()
world.out = {'radarr'}
run()
clock.at += datetime.timedelta(hours=3)
before = {p.name: p.read_bytes() for p in (SCRATCH / 'state').iterdir()}, (SCRATCH / 'log').read_text()
check('--look: exit status', run('--look'), 0)
check('--look shows the hand and the daily line', (hands(), run.text.count('Daily:')), ([('Radarr has no source that works', '1')], 1))
check('--look writes nothing', ({p.name: p.read_bytes() for p in (SCRATCH / 'state').iterdir()}, (SCRATCH / 'log').read_text()), before)
(SCRATCH / 'state/state.json').write_text('{"since": 5')
run()
check('a damaged state: a warning, and it goes on', (run.text.count('[WARN]'), 'State:' in run.text, hands()), (1, True, []))

begin()
(SCRATCH / 'transaction').touch()
check('during an install: nothing', (run(), run.text), (0, ''))
check('a wrong option', run('--on'), 64)

begin()
job.media.key = lambda app: (_ for _ in ()).throw(job.media.CannotWork('the key of %s cannot be read' % app))
check('no key: exit status', run(), 1)
check('no key: one error that says so', re.findall(r'\[ERROR\] .*: (.*)', run.text), ['the key of prowlarr cannot be read.'])
job.media.key = lambda app: KEYS[app]
world.sources = {1: None}
check('something unforeseen: exit status', run(), 1)
check('something unforeseen: the kind and the line only', bool(re.search(r'\[ERROR\] .*cannot work: \w+ in line \d+\.\n$', run.text)))

shutil.rmtree(SCRATCH, ignore_errors=True)
print()
if failures:
    print('%d check(s) of the media check failed.' % failures)
    sys.exit(1)
print('All checks of the media check passed.')
