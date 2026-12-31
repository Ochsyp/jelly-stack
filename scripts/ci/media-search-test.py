#!/usr/bin/env python3
"""Media search harness

Runs host/media-search.py against stand-ins for Prowlarr, Sonarr and Radarr on 127.0.0.1, with its
files in a scratch folder and a clock the cases move. The stand-ins refuse as the real apps do: a
wrong key gets 401, a source is tested by asking for its feed, a failed test pauses it for longer,
and a feed without an entry in the app's categories fails that test. Needs no root, no Docker and
no network. Exits 1 on a failed check.

    python3 scripts/ci/media-search-test.py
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
import stat
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / 'host/media-search.py'
SCRATCH = pathlib.Path(tempfile.mkdtemp())
KEYS = {'prowlarr': 'made-up-key-p', 'sonarr': 'made-up-key-s', 'radarr': 'made-up-key-r'}
TITLE = 'Made Up Title'      # in every answer of the stand-ins, and never in the log
GB = 10**9
failures = 0


def check(what, good, seen=''):
    global failures
    failures += not good
    print('PASS ' if good else 'FAIL ', what, '' if good else '-- got %s' % str(seen)[:900])


class World:
    """What the three apps know, and what they were asked."""

    def __init__(self):
        self.sources = {1: 'Alpha', 2: 'Big Alpha', 3: 'Beta'}
        self.off = set()                    # sources switched off in Prowlarr
        self.dead = set()                   # sources whose site does not answer
        self.slow = set()                   # sources whose site takes longer than the job waits
        self.no_commands = set()            # apps that refuse to start a search
        self.no_feed = {('radarr', 3)}      # Beta's feed names no films, as a real source's does
        self.paused = {'prowlarr': set(), 'sonarr': set(), 'radarr': set()}
        self.long = set()                   # apps that report their pauses as older than 6 hours
        self.queue = {'sonarr': [], 'radarr': []}
        self.missing = {'sonarr': [], 'radarr': []}
        self.below = {'sonarr': [], 'radarr': []}
        self.files = {}                     # episodes with a file, by series and season
        self.no_lists = set()               # apps that do not give the list of what is below the target
        self.asked, self.commands, self.removed = [], [], []
        self.down, self.hang = set(), set()
        self.cut = set()                    # apps that close the connection in the middle of an answer

    def site(self, who, source):
        """One request to a source's site."""
        self.asked.append((who, source))
        if source in self.slow:
            time.sleep(3)
        return source not in self.dead

    def feed(self, app, source):
        """What an app gets from Prowlarr without a search word: a status and the number of entries."""
        if source in self.paused['prowlarr']:
            return 429, 0
        if not self.site('feed for ' + app, source):
            self.paused['prowlarr'].add(source)
            return 500, 0
        return 200, 0 if (app, source) in self.no_feed else 2

    def tests(self, kind=''):
        return [x for x in self.asked if x[0].startswith(kind)]


world = World()


def row(world, app, source):
    return {'id': source + 10, 'name': world.sources[source] + ' (Prowlarr)', 'enableRss': True, 'enableAutomaticSearch': True, 'enableInteractiveSearch': True,
            'implementation': 'Torznab', 'fields': [
                {'name': 'baseUrl', 'value': 'http://prowlarr:9696/%d/' % source}, {'name': 'apiPath', 'value': '/api'}, {'name': 'apiKey', 'value': '********'},
                {'name': 'categories', 'value': [5000, 5040] if app == 'sonarr' else [2000]}]}


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def answer(self, status, body):
        world = self.world
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        with contextlib.suppress(OSError):
            self.send_response(status)
            cut = self.server.app in world.cut
            self.send_header('Content-Length', str(len(data) + 100 * cut))
            self.close_connection = self.close_connection or cut
            self.end_headers()
            self.wfile.write(data)

    def handle_any(self):
        # A slow request can end after its case. It must then change that case's world, not the next one's.
        world = self.world = globals()['world']
        app = self.server.app
        url = urllib.parse.urlsplit(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        data = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        if app in world.hang:
            time.sleep(3)
        if app in world.down:
            return self.answer(503, {})
        if any(k in self.path for k in KEYS.values()):
            return self.answer(400, {'message': 'a key in the address'})
        if self.headers.get('X-Api-Key') != KEYS[app]:
            return self.answer(401, {})
        part = url.path.strip('/').split('/')
        body = json.loads(data) if data else None
        if part[0] == 'api':
            if part[1] != ('v1' if app == 'prowlarr' else 'v3'):
                return self.answer(404, {})
            return getattr(self, app if app == 'prowlarr' else 'arr')(app, self.command, part[2:], query, body)
        if app == 'prowlarr' and part[1:] == ['api']:
            status, count = world.feed('sonarr' if query['cat'].startswith('5') else 'radarr', int(part[0]))
            items = b'<item><title>%s</title></item>' % TITLE.encode() * count
            return self.answer(status, b'<?xml version="1.0"?><rss><channel>' + items + b'</channel></rss>')
        self.answer(404, {})

    do_GET = do_POST = do_PUT = do_DELETE = handle_any

    def prowlarr(self, app, method, part, query, body):
        world = self.world
        if (method, part) == ('GET', ['indexer']):
            return self.answer(200, [{'id': i, 'name': n, 'enable': i not in world.off, 'fields': []} for i, n in world.sources.items()])
        if (method, part) == ('GET', ['indexerstatus']):
            # Only what is paused now, as the real one.
            return self.answer(200, [{'indexerId': i, 'disabledTill': '2030-01-01T00:00:00Z'} for i in sorted(world.paused[app])])
        if (method, part) == ('POST', ['indexer', 'test']):
            if world.site('test in prowlarr', body['id']):
                world.paused[app].discard(body['id'])
                return self.answer(200, {})
            world.paused[app].add(body['id'])
            return self.answer(400, [{'errorMessage': 'Unable to connect to indexer'}])
        self.answer(405, {})

    def arr(self, app, method, part, query, body):
        world = self.world
        rows = [row(world, app, i) for i in world.sources if i not in world.off]
        if (method, part) == ('GET', ['indexer']):
            return self.answer(200, rows)
        if (method, part) == ('GET', ['health']):
            names = [r['name'] for r in rows if r['id'] - 10 in world.paused[app]]
            kind = 'IndexerLongTermStatusCheck' if app in world.long else 'IndexerStatusCheck'
            out = [{'source': 'UpdateCheck', 'type': 'warning', 'message': 'Alpha (Prowlarr) is only named here'}]
            if names and len(names) == len(rows):
                out.append({'source': kind, 'type': 'error', 'message': 'Alle Quellen fehlen'})
            elif names:
                out.append({'source': kind, 'type': 'warning', 'message': 'Quellen fehlen: ' + ', '.join(names)})
            return self.answer(200, out)
        if (method, part) == ('POST', ['indexer', 'test']):
            source = body['id'] - 10
            world.asked.append(('test in ' + app, source))
            status, count = world.feed(app, source)
            if status == 200 and count:
                world.paused[app].discard(source)
                return self.answer(200, {})
            world.paused[app].add(source)
            return self.answer(400, [{'errorMessage': 'Query successful, but no results in the configured categories'}])
        if (method, part) == ('GET', ['queue']):
            return self.answer(200, {'totalRecords': len(world.queue[app]), 'records': world.queue[app]})
        if (method, part) == ('GET', ['wanted', 'missing']):
            if query.get('monitored') != 'true':
                return self.answer(400, {})
            return self.answer(200, {'totalRecords': len(world.missing[app]), 'records': world.missing[app]})
        if (method, part) == ('GET', ['wanted', 'cutoff']):
            if query.get('monitored') != 'true' or app in world.no_lists:
                return self.answer(400, {})
            return self.answer(200, {'totalRecords': len(world.below[app]), 'records': world.below[app]})
        if (app, method, part) == ('sonarr', 'GET', ['series']):
            kinds = {e['seriesId']: e['series']['seriesType'] for e in world.below[app]}
            return self.answer(200, [{'id': i, 'title': TITLE, 'seriesType': kinds.get(i, 'standard'), 'seasons': [
                {'seasonNumber': season, 'monitored': True, 'statistics': {'episodeFileCount': n}} for (series, season), n in world.files.items() if series == i] + [
                {'seasonNumber': 99, 'monitored': False}]} for i in sorted({i for i, _ in world.files})])
        if (method, part) == ('POST', ['command']):
            if app in world.no_commands:
                return self.answer(500, {})
            wanted = {'SeasonSearch': {'seriesId', 'seasonNumber'}, 'EpisodeSearch': {'episodeIds'}, 'MoviesSearch': {'movieIds'}}
            if set(body) != wanted.get(body.get('name'), set()) | {'name'} or (app == 'radarr') != (body['name'] == 'MoviesSearch'):
                return self.answer(400, {})
            world.commands.append(body)
            return self.answer(201, {'id': 1})
        if method == 'DELETE' and part[0] == 'queue':
            hit = [r for r in world.queue[app] if r['id'] == int(part[1])]
            if not hit:
                return self.answer(404, {})
            world.queue[app] = [r for r in world.queue[app] if r['downloadId'] != hit[0]['downloadId']]
            world.removed.append((hit[0]['downloadId'], query))
            return self.answer(200, {})
        self.answer(405, {})


PORTS = {}
for name in KEYS:
    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    server.app, server.daemon_threads = name, True
    PORTS[name] = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()


def episode(series, season, number, kind='standard'):
    return {'id': series * 10000 + season * 100 + number, 'seriesId': series, 'seasonNumber': season, 'title': TITLE, 'series': {'title': TITLE, 'seriesType': kind}}


def entry(app, n, status='downloading', size=2 * GB, left=GB, items=1, state='downloading'):
    """One download in an app's queue: one record per episode in it."""
    return [{'id': n * 100 + i, 'downloadId': 'D%d' % n, 'title': TITLE, 'status': status, 'size': size, 'sizeleft': left, 'trackedDownloadState': state,
             ('episodeId' if app == 'sonarr' else 'movieId'): 900000 + n * 100 + i} for i in range(items)]


def empty(app, n, items=1):
    return entry(app, n, 'completed', 0, 0, items, 'importPending')


# --- the job, with its fixed values pointing here --------------------------------------------------
if not SCRIPT.exists():
    sys.exit('FAIL  host/media-search.py does not exist')
spec = importlib.util.spec_from_file_location('media_search', SCRIPT)
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)
FIXED = {'LOGFILE': '/var/log/media-search.log', 'TRANSACTION': '/var/lib/jelly-stack/transaction', 'STATEDIR': '/var/lib/jelly-stack/media-search',
         'LOCKFILE': '/run/media-search.lock', 'PICTURES': '/var/lib/jelly-stack/picture-check/state.json', 'GUARD': '/var/lib/jelly-stack/download-guard/state.json', 'STACKDIR': '/srv/jelly-stack', 'DOWNLOADS': '/mnt/downloads'}
for name, value in FIXED.items():
    check('%s is %s' % (name, value), getattr(job, name) == value, getattr(job, name))
    setattr(job, name, str(SCRATCH / value.strip('/')))
real_address = job.address
job.address = lambda app: 'http://127.0.0.1:%d' % PORTS[app]
job.free_bytes = lambda: 257 * GB
job.TIMEOUT = 1
job.TEST_TIMEOUT = 2
SATURDAY = datetime.datetime(2026, 12, 26, 7, 20)
clock = [SATURDAY]
job.now = lambda: clock[0]


def fresh(on=True):
    """A new world, a new host, and the job switched on."""
    global world
    world = World()
    for path in ('var', 'run', 'srv', 'mnt'):
        shutil.rmtree(SCRATCH / path, ignore_errors=True)
    for path in ('var/log', 'var/lib/jelly-stack', 'run', 'mnt/downloads'):
        (SCRATCH / path).mkdir(parents=True)
    for app, key in KEYS.items():
        (SCRATCH / 'srv/jelly-stack' / app).mkdir(parents=True)
        (SCRATCH / 'srv/jelly-stack' / app / 'config.xml').write_text('<Config><ApiKey>%s</ApiKey></Config>' % key)
    job.free_bytes = lambda: 257 * GB
    clock[0] = SATURDAY
    if on:
        run('--on')


def run(*args, hours=0):
    """One run, and what it wrote to the terminal and to its log."""
    clock[0] += datetime.timedelta(hours=hours)
    log = pathlib.Path(job.LOGFILE)
    before = log.read_text() if log.exists() else ''
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        status = job.main(list(args))
    run.log = (log.read_text() if log.exists() else '')[len(before):]
    run.out = out.getvalue()
    everything.append(run.out + run.log)
    return status


everything = []


def quiet_week():
    """Marks this week's search as done, so that a case sees only what it is about."""
    run()
    world.asked.clear()
    world.commands.clear()


SEASON = [episode(1, 2, n) for n in range(1, 15)]

# --- the paused sources ----------------------------------------------------------------------------
fresh()
check('nothing paused: the run ends well', run() == 0, run.out)
check('nothing paused: no request to a site', world.asked == [], world.asked)
check('every line in the log has its level and time', all(re.match(r'\[(INFO|WARN|ERROR)\] {1,2}\[\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\] \S', x) for x in run.log.splitlines()) and run.log, run.log)

fresh()
quiet_week()
world.paused = {'prowlarr': {1}, 'sonarr': {1}, 'radarr': {1}}
run(hours=3)
first = [x for x in world.asked if x[0].startswith('test')]
check('Prowlarr is tested first, then the apps', first == [('test in prowlarr', 1), ('test in sonarr', 1), ('test in radarr', 1)], first)
check('the source is awake everywhere', not any(world.paused.values()), world.paused)

fresh()
quiet_week()
world.paused = {'prowlarr': {1}, 'sonarr': {1}, 'radarr': set()}
world.dead = {1}
run(hours=3)
check('a source that does not answer is tested once, and never in the apps', world.asked == [('test in prowlarr', 1)], world.asked)
check('that is no error', '[ERROR]' not in run.log, run.log)
for _ in range(9):
    run()
check('never more than 8 tests of one source on one day', len(world.asked) == 8, len(world.asked))
run(hours=24)
check('the next day it is tested again', len(world.asked) == 9, len(world.asked))

# Prowlarr names a pause only while it runs, although one more failure starts the next one.
fresh()
quiet_week()
run('--off')
world.paused['prowlarr'] = {1}
run(hours=3)
run('--on')
world.paused['prowlarr'] = set()
world.dead = {1}
world.missing['sonarr'] = SEASON
run(hours=24 * 7)
check('a source whose pause ran out is tested before the first search', world.asked == [('test in prowlarr', 1)] and len(world.commands) == 1, (world.asked, world.commands))
check('and counts as paused until a test succeeds', '1 of 3 sources paused' in run.log and world.paused['prowlarr'] == {1}, run.log)
world.dead = set()
run(hours=3)
check('a good test brings it back and starts one more round', world.asked[1:] == [('test in prowlarr', 1)] and len(world.commands) == 2, (world.asked, world.commands))
run(hours=3)
check('after that it is not tested again', len(world.asked) == 2, world.asked)

fresh()
quiet_week()
world.paused['prowlarr'] = {1}
world.dead = {1}
run(hours=3)
del world.sources[1]
world.paused['prowlarr'] = set()
run(hours=3)
check('a source that was removed is forgotten', world.asked == [('test in prowlarr', 1)] and '0 of 2 sources paused' in run.log and '[WARN]' not in run.log, (world.asked, run.log))

fresh()
world.missing['sonarr'] = SEASON
world.paused = {'prowlarr': {1}, 'sonarr': set(), 'radarr': {2}}
world.slow = {1}
run()
check('a source that takes too long stops neither the other tests nor the searches', ('test in radarr', 2) in world.asked and len(world.commands) == 1 and '[WARN]' not in run.log, (world.asked, run.log))

fresh()
quiet_week()
world.paused['sonarr'] = {1, 2}
run(hours=3)
check('paused only in one app: tested only there', world.tests('test') == [('test in sonarr', 1), ('test in sonarr', 2)] or
      sorted(world.tests('test')) == [('test in sonarr', 1), ('test in sonarr', 2)], world.asked)

fresh()
quiet_week()
world.paused['sonarr'] = {2}
run(hours=3)
check('a name inside another name is not taken for it', world.tests('test') == [('test in sonarr', 2)], world.asked)

fresh()
quiet_week()
world.paused['sonarr'] = {1}
world.long = {'sonarr'}
run(hours=3)
check('a pause older than 6 hours counts too', world.tests('test') == [('test in sonarr', 1)], world.asked)

fresh()
quiet_week()
world.paused['sonarr'] = {1, 2, 3}
run(hours=3)
check('an app that has paused all names none: all are tested', sorted(world.tests('test')) == [('test in sonarr', i) for i in (1, 2, 3)], world.asked)

fresh()
quiet_week()
world.paused['radarr'] = {3}
run(hours=3)
check('a source whose feed is empty for an app is not tested there', world.tests('test') == [] and world.tests('feed') == [('feed for radarr', 3)], world.asked)

fresh()
quiet_week()
world.off = {1}
world.paused['prowlarr'] = {1}
run(hours=3)
check('a source that is switched off is left alone', world.asked == [], world.asked)



def guard(text):
    path = pathlib.Path(job.GUARD)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)


# When no search may start.
HOLDS = (
    ('the downloads are paused', lambda: guard('{"paused": "the system disk had less than 60 GB free", "forced": [], "told": ""}')),
    ('20 downloads wait', lambda: world.queue['sonarr'].extend(r for n in range(20) for r in entry('sonarr', n))),
    ('no source works', lambda: (world.paused.update(prowlarr={1, 2, 3}), world.dead.update({1, 2, 3}))),
    ('the disk would have less than 100 GB free', lambda: world.queue['sonarr'].extend(entry('sonarr', 1, size=200 * GB, left=158 * GB, items=8))),
    ('the download disk is not there', lambda: setattr(job, 'free_bytes', lambda: None)))

# What the download guard left behind holds nothing back when it says so, or says nothing that can be read.
for text in ('{"paused": "", "forced": [], "told": ""}', '{"paused": tr', '[]'):
    guard(text)
    check('the state %s holds nothing back' % text[:14], not job.downloads_paused())

# --- downloads of 0 bytes --------------------------------------------------------------------------
fresh()
quiet_week()
world.queue['sonarr'] = empty('sonarr', 1) + entry('sonarr', 2, 'downloading', 0, 0) + entry('sonarr', 3, 'completed', GB, 0) + entry('sonarr', 4, 'completed', 0, 0, state='importing')
world.queue['radarr'] = empty('radarr', 5)
run(hours=3)
check('0 bytes at first sight: nothing removed', world.removed == [], world.removed)
run(hours=1)
check('0 bytes an hour later: nothing removed', world.removed == [], world.removed)
run(hours=2)
check('0 bytes three hours later: removed, blocked and searched again', sorted(world.removed) == [
    (d, {'removeFromClient': 'true', 'blocklist': 'true', 'skipRedownload': 'false'}) for d in ('D1', 'D5')], world.removed)
check('a download without its file list, one with data and one being imported stay', {r['downloadId'] for r in world.queue['sonarr']} == {'D2', 'D3', 'D4'}, world.queue)
check('both searches are counted', '2 of 20' in run.log, run.log)

fresh()
quiet_week()
world.queue['sonarr'] = empty('sonarr', 1)
run(hours=3)
world.queue['sonarr'] = []
run(hours=3)
world.queue['sonarr'] = empty('sonarr', 1)
run(hours=3)
check('0 bytes that went away and came back count from the start', world.removed == [], world.removed)

fresh()
quiet_week()
world.queue['sonarr'] = [r for n in range(1, 5) for r in empty('sonarr', n)]
world.queue['radarr'] = [r for n in range(5, 7) for r in empty('radarr', n)]
run(hours=3)
check('6 at once: an error', run.log.count('[ERROR]') == 1, run.log)
run(hours=3)
check('6 at once: none is touched', world.removed == [], world.removed)
check('6 at once: only one error a day', '[ERROR]' not in run.log, run.log)
world.queue['radarr'] = empty('radarr', 5)
run(hours=3)
check('5 at once are cleared', len(world.removed) == 5, world.removed)

for what, change in HOLDS:
    fresh()
    quiet_week()
    world.queue['sonarr'] = empty('sonarr', 100)
    run(hours=3)
    change()
    run(hours=3)
    check('0 bytes while %s: removed and blocked, not searched again' % what, [x[1]['skipRedownload'] for x in world.removed] == ['true'] and '0 of 20' in run.log, (world.removed, run.log))

# --- the weekly search -----------------------------------------------------------------------------
fresh()
world.missing['sonarr'] = SEASON + [episode(2, 3, 4)] + [episode(3, 0, n) for n in (1, 2)] + [episode(4, 1, n, 'anime') for n in (1, 2)]
world.missing['radarr'] = [{'id': 7, 'title': TITLE, 'isAvailable': True}, {'id': 8, 'title': TITLE, 'isAvailable': False}]
run()
check('at most 3 searches for missing items in one run', len(world.commands) == 3, world.commands)
for _ in range(4):
    run(hours=3)
check('each missing item once: a season in one go, a single episode, specials and anime one by one, a film', sorted(map(str, world.commands)) == sorted(map(str, [
    {'name': 'SeasonSearch', 'seriesId': 1, 'seasonNumber': 2}, {'name': 'EpisodeSearch', 'episodeIds': [20304]},
    {'name': 'EpisodeSearch', 'episodeIds': [30001]}, {'name': 'EpisodeSearch', 'episodeIds': [30002]},
    {'name': 'EpisodeSearch', 'episodeIds': [40101]}, {'name': 'EpisodeSearch', 'episodeIds': [40102]}, {'name': 'MoviesSearch', 'movieIds': [7]}])), world.commands)
check('sources that work are not tested', world.asked == [], world.asked)
world.commands.clear()
run(hours=24 + 3 - 12)
check('Sunday: the next round starts', clock[0].weekday() == 6 and len(world.commands) == 3, (clock[0], world.commands))
for _ in range(4):
    run(hours=3)
world.commands.clear()
for _ in range(5):
    run(hours=24)
check('no search from Monday to Friday', world.commands == [], (clock[0], world.commands))
run(hours=24 * 9)
check('a Sunday the host was off is made up for', len(world.commands) == 3, (clock[0], world.commands))

fresh()
world.missing['sonarr'] = SEASON
quiet_week()
world.paused['prowlarr'] = {1}
run(hours=3)
check('a source that came back starts one more round', world.commands == [{'name': 'SeasonSearch', 'seriesId': 1, 'seasonNumber': 2}], world.commands)
world.paused['prowlarr'] = {1}
run(hours=3)
check('but only once a day', len(world.commands) == 1, world.commands)
world.paused['prowlarr'] = {1}
run(hours=24)
check('and again on the next day', len(world.commands) == 2, world.commands)

fresh()
world.missing['sonarr'] = SEASON
world.queue['sonarr'] = [dict(r, episodeId=e['id']) for r, e in zip(entry('sonarr', 1, items=14), SEASON)]
run()
check('what is being downloaded is not searched for', world.commands == [], world.commands)

fresh()
world.missing['sonarr'] = [episode(s, 1, 1) for s in range(1, 60)]
world.queue['radarr'] = [r for n in (1, 2) for r in empty('radarr', n)]
for _ in range(12):
    run(hours=1)
    if clock[0].date() != SATURDAY.date():
        break
used = len(world.commands) + sum(r[1]['skipRedownload'] == 'false' for r in world.removed)
check('never more than 20 searches on one day, empty downloads included', used == 20, (used, len(world.commands), world.removed))
fresh()
world.missing['sonarr'] = [episode(s, 1, 1) for s in range(1, 60)]
for _ in range(7):
    run(hours=1)
world.queue['sonarr'] = empty('sonarr', 1)
run()
run(hours=3)
check('with the 20 used up an empty download is only removed and blocked', [r[1]['skipRedownload'] for r in world.removed] == ['true'], world.removed)

# --- when it holds back ----------------------------------------------------------------------------
for what, change in HOLDS:
    fresh()
    world.missing['sonarr'] = SEASON
    change()
    run()
    check('no search while %s' % what, world.commands == [] and '[ERROR]' not in run.log, (world.commands, run.log))
fresh()
world.missing['sonarr'] = SEASON
world.queue['sonarr'] = entry('sonarr', 1, size=200 * GB, left=156 * GB, items=8)
run()
check('a pack in the queue counts once, not once per episode', len(world.commands) == 1, run.log)
fresh()
world.missing['sonarr'], world.missing['radarr'] = SEASON, [{'id': 7, 'title': TITLE, 'isAvailable': True}]
world.queue['sonarr'] = [r for n in range(20) for r in entry('sonarr', n)]
run()
check('a full queue in one app does not hold the other', world.commands == [{'name': 'MoviesSearch', 'movieIds': [7]}], world.commands)
world.queue['sonarr'] = []
run(hours=3)
check('and what was held back is made up for', world.commands[1:] == [{'name': 'SeasonSearch', 'seriesId': 1, 'seasonNumber': 2}], world.commands)

# --- better versions -------------------------------------------------------------------------------
def season(series, number, below, files=None, kind='standard', searched=None):
    """A season with FILES files, of which the first BELOW are below the target quality."""
    world.files[series, number] = files or below
    world.below['sonarr'] += [dict(episode(series, number, n, kind), **({'lastSearchTime': searched} if searched else {})) for n in range(1, below + 1)]


def film(number, searched=None):
    world.below['radarr'].append(dict({'id': number, 'title': TITLE}, **({'lastSearchTime': searched} if searched else {})))


def better(*args, on=True):
    fresh()
    if on:
        run('--better-on')


SEASONS = lambda numbers: [{'name': 'SeasonSearch', 'seriesId': i, 'seasonNumber': 1} for i in numbers]

better(on=False)
season(1, 1, 10)
film(7)
run()
check('better versions: after the install it only says what it would do', world.commands == [] and 'Would start 2 of 2 searches for better versions' in run.log and '--better-on' in run.log, (world.commands, run.log))
run('--better-on')
check('--better-on says so', 'on' in run.out, run.out)
run('--look')
check('better versions: --look starts nothing', world.commands == [] and 'Would start 2 of 2 searches for better versions' in run.out and '--better-on' not in run.out, run.out)
run(hours=3)
check('switched on, it searches for them', len(world.commands) == 2 and 'Started 2 of 2 searches for better versions' in run.log, (world.commands, run.log))
run('--better-off')
season(2, 1, 5)
run(hours=3)
check('--better-off stops it', len(world.commands) == 2, world.commands)

better()
run('--off')
season(1, 1, 10)
run()
check('with the media search off nothing better is searched for', world.commands == [], world.commands)
run('--better-on')
check('--better-on says when the media search itself is off', '--on' in run.out.replace('--better-on', ''), run.out)

def held(*records):
    """What the picture check says about its downloads: the key of an episode or a film, and more of the download."""
    path = pathlib.Path(job.PICTURES)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({'items': {k: {'run': dict(v, title=TITLE)} for k, v in records}}))


better()
season(1, 1, 1, files=5)
film(7)
film(8)
held(('sonarr 10101', {'held': 'D1', 'left': GB}), ('radarr 7', {'held': 'D2', 'left': GB}), ('radarr 8', {'held': 'D3', 'passed': True}))
run()
check('what the picture check holds back is not searched for', world.commands == [{'name': 'MoviesSearch', 'movieIds': [8]}], world.commands)
better()
film(8)
job.free_bytes = lambda: 101 * GB
held(('radarr 7', {'held': 'D2', 'left': 2 * GB}))
run()
check('and what is still to come of it counts as space that is taken', world.commands == [] and 'less than 100 GB free' in run.log, run.log)
better()
film(8)
for text in ('{"broken', '[]', '{}', '{"items": []}'):
    held()
    pathlib.Path(job.PICTURES).write_text(text)
    run('--look')
    check('a state of the picture check that cannot be read does no harm: ' + text, 'Would start 1 of 1' in run.out, run.out)

better()
season(1, 1, 10)
season(2, 1, 2, files=8)
season(3, 1, 1)
season(4, 0, 2)
season(5, 1, 2, kind='anime')
film(7)
for _ in range(4):
    run(hours=3)
check('a season in one go only where every file is below the target', sorted(map(str, world.commands)) == sorted(map(str, SEASONS([1]) + [
    {'name': 'EpisodeSearch', 'episodeIds': [i]} for i in (20101, 20102, 30101, 40001, 40002, 50101, 50102)] + [{'name': 'MoviesSearch', 'movieIds': [7]}])), world.commands)

better()
for i in range(1, 50):
    season(i, 1, 10)
run()
check('better versions: at most 3 searches in one run', len(world.commands) == 3, world.commands)
for _ in range(7):
    run(hours=2)
check('better versions leave 5 of the 20 searches for the rest of the day', clock[0].date() == SATURDAY.date() and len(world.commands) == 15, (clock[0], len(world.commands)))
world.queue['sonarr'] = empty('sonarr', 1)
run(hours=0.1)
run(hours=2.6)
check('so an empty download is still searched for again', [r[1]['skipRedownload'] for r in world.removed] == ['false'], (clock[0], world.removed))

better()
world.missing['sonarr'] = [episode(i, 1, 1) for i in (91, 92)]
season(1, 1, 10)
season(2, 1, 10)
run()
check('what is missing goes first, 3 searches together', len(world.commands) == 3 and [c['name'] for c in world.commands] == ['EpisodeSearch', 'EpisodeSearch', 'SeasonSearch'], world.commands)

better()
season(1, 1, 10)
run()
run(hours=24 * 29)
check('each one again only after 30 days', len(world.commands) == 1, world.commands)
run(hours=24)
check('and then again', len(world.commands) == 2, world.commands)
world.below['sonarr'] = world.below['sonarr'][:6]
run(hours=24)
check('the rest of a season that has just been searched for waits too', len(world.commands) == 2, world.commands)
run(hours=24 * 30)
check('and is then searched for one by one', len(world.commands) == 5, world.commands)

better()
season(1, 1, 10)
run()
below, world.below['sonarr'] = world.below['sonarr'], []
run(hours=3)
world.below['sonarr'] = below
run(hours=3)
check('one that left the list and came back is not searched for at once', len(world.commands) == 1, world.commands)

better()
season(1, 1, 5, searched='2026-12-23T10:00:00Z')
season(2, 1, 5, searched='2026-02-01T10:00:00Z')
season(3, 1, 5)
season(4, 1, 5, searched='2026-10-01T10:00:00Z')
run()
check('the ones the app has not searched for longest come first', world.commands == SEASONS([3, 2, 4]), world.commands)

better()
season(1, 1, 5)
season(2, 1, 2, files=8)
film(7)
film(8)
world.queue['sonarr'] = [dict(entry('sonarr', 1)[0], episodeId=10103), dict(entry('sonarr', 2)[0], episodeId=20101)]
world.queue['radarr'] = [dict(entry('radarr', 3)[0], movieId=7)]
run()
check('what is being downloaded is left out, and so is its whole season', sorted(map(str, world.commands)) == sorted(map(str, [{'name': 'EpisodeSearch', 'episodeIds': [20102]}, {'name': 'MoviesSearch', 'movieIds': [8]}])), world.commands)

for what, change in HOLDS:
    better()
    season(1, 1, 5)
    change()
    run()
    check('nothing better is searched for while %s, and the log says why' % what, world.commands == [] and 'No search for better versions in Sonarr now: ' in run.log and '[ERROR]' not in run.log, (world.commands, run.log))

for fault, change in (('gives no list', lambda: world.no_lists.add('sonarr')), ('is down', lambda: world.down.add('sonarr')), ('refuses the search', lambda: world.no_commands.add('sonarr'))):
    better()
    season(1, 1, 5)
    film(7)
    change()
    run()
    check('Sonarr %s: a warning, and the film is searched for' % fault, world.commands == [{'name': 'MoviesSearch', 'movieIds': [7]}] and '[WARN]' in run.log and '[ERROR]' not in run.log, (world.commands, run.log))
    world.no_lists.clear(), world.down.clear(), world.no_commands.clear()
    run(hours=3)
    check('Sonarr %s: later the season too' % fault, world.commands[1:] == SEASONS([1]), world.commands)

better()
season(1, 1, 10)
state = SCRATCH / 'var/lib/jelly-stack/media-search/state.json'
state.write_text(json.dumps({'day': SATURDAY.date().isoformat(), 'searches': 14, 'week': '2026-12-20', 'round': '2026-12-20T07:20:00', 'searched': {}}))
run()
check('the state of the release before is read on', len(world.commands) == 1 and '15 of 20' in run.log, (world.commands, run.log))

# --- faults ----------------------------------------------------------------------------------------
for app in KEYS:
    for fault in ('down', 'hang', 'cut'):
        fresh()
        world.missing['sonarr'], world.missing['radarr'] = SEASON, [{'id': 7, 'title': TITLE, 'isAvailable': True}]
        getattr(world, fault).add(app)
        started = time.monotonic()
        status = run()
        check('%s, %s: a warning, no error, and soon over' % (app, fault), status == 0 and '[WARN]' in run.log and '[ERROR]' not in run.log and time.monotonic() - started < 20, (status, run.log))
        want = {'prowlarr': 0, 'sonarr': 1, 'radarr': 1}[app]
        world.hang.clear(), world.down.clear(), world.cut.clear()
        check('%s, %s: %d search in the other app' % (app, fault, want), len(world.commands) == want, world.commands)
        world.commands.clear()
        run(hours=3)
        check('%s, %s: later the rest is searched' % (app, fault), len(world.commands) == 2 - want, world.commands)

fresh()
world.missing['sonarr'] = SEASON
world.no_commands = {'sonarr'}
run()
world.no_commands = set()
run(hours=3)
check('a search the app refused is started again, and counted twice', len(world.commands) == 1 and '2 of 20' in run.log, (world.commands, run.log))

fresh()
(SCRATCH / 'srv/jelly-stack/sonarr/config.xml').write_text('<Config></Config>')
status = run()
check('a key that cannot be read is an error', status == 1 and run.log.count('[ERROR]') == 1, (status, run.log))

fresh()
world.missing['sonarr'] = [episode(s, 1, 1) for s in range(1, 9)]
run()
state = SCRATCH / 'var/lib/jelly-stack/media-search/state.json'
state.write_text('{"broken')
run()
check('a damaged state file: no search today, and no error', len(world.commands) == 3 and '[WARN]' in run.log and '[ERROR]' not in run.log, (world.commands, run.log))
run(hours=24)
check('a damaged state file: the next day it goes on', len(world.commands) == 6, world.commands)

fresh()
(SCRATCH / 'var/lib/jelly-stack/transaction').write_text('version=1\n')
world.paused['prowlarr'] = {1}
check('during an unfinished install it stands still', run() == 0 and not world.asked and not run.log, (world.asked, run.log))

fresh()
import fcntl
held = open(job.LOCKFILE, 'w')
fcntl.flock(held, fcntl.LOCK_EX)
world.paused['prowlarr'] = {1}
check('only one run at a time', run() == 0 and not world.asked and not run.log, (world.asked, run.log))
held.close()

# --- the switch ------------------------------------------------------------------------------------
fresh(on=False)
world.missing['sonarr'] = SEASON
world.paused = {'prowlarr': {1}, 'sonarr': {2}, 'radarr': set()}
world.queue['radarr'] = empty('radarr', 1)
run()
run(hours=3)
check('before it is switched on it asks no site and changes nothing', not world.asked and not world.commands and not world.removed, (world.asked, world.commands, world.removed))
check('but it writes down what it would do', run.log.lower().count('would') >= 4 and '[ERROR]' not in run.log, run.log)
log = run.log
run('--look')
check('--look shows the same and writes no log', run.out.lower().count('would') >= 4 and not run.log, (run.out, run.log))
check('--on says so', run('--on') == 0 and 'on' in run.out, run.out)
run()
check('switched on, it works', world.asked and world.commands and world.removed, (world.asked, world.commands, world.removed))
asked = len(world.asked), len(world.commands)
world.paused['prowlarr'] = {1}
world.dead = {1}
run('--look')
check('--look changes nothing when it is on', (len(world.asked), len(world.commands)) == asked, world.asked)
run('--off')
run(hours=48)
check('--off stops it', (len(world.asked), len(world.commands)) == asked, world.asked)
check('any other option is refused', run('--now') == 64 and run('--on', '--off') == 64 and run('--look', '--better-on') == 64, run.out)

# --- secrets, titles, rights -----------------------------------------------------------------------
text = '\n'.join(everything) + ''.join(p.read_text() for p in (SCRATCH / 'var').rglob('*') if p.is_file())
check('no key in a log, on the terminal or in the state', not any(k in text for k in KEYS.values()))
check('no title in a log, on the terminal or in the state', TITLE not in text)
check('the state folder is for root only', stat.S_IMODE(os.stat(job.STATEDIR).st_mode) == 0o700, oct(os.stat(job.STATEDIR).st_mode))


class Answer:
    def __init__(self, text, code=0):
        self.stdout, self.returncode = text, code


calls = []
job.subprocess = type('S', (), {'run': staticmethod(lambda args, **kw: calls.append(args) or Answer(reply)), 'SubprocessError': job.subprocess.SubprocessError, 'DEVNULL': job.subprocess.DEVNULL, 'PIPE': job.subprocess.PIPE})
reply = '192.0.2.5\n'
check('an app is asked at its address in the internal network', real_address('sonarr') == 'http://192.0.2.5:8989' and 'jelly-stack_jelly_internal' in calls[0][-2], calls)
reply = '\n'
try:
    check('a container that does not run is no error', real_address('sonarr') and False)
except job.AppDown:
    check('a container that does not run is no error', True)

cron = (ROOT / 'host/cron.d/jelly-stack').read_text()
check('cron runs it seven times a day, away from the backup and the updates', '\n20 1,7,10,13,16,19,22 * * * root /srv/jelly-stack/host/media-search.py\n' in cron)

shutil.rmtree(SCRATCH)
print()
if failures:
    sys.exit('%d check(s) failed.' % failures)
print('All media search checks passed.')
