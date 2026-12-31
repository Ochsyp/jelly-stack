#!/usr/bin/env python3
"""Download guard harness

Runs host/download-guard.py against a stand-in for qBittorrent on 127.0.0.1 that keeps what a real
one keeps: the state, the tags and the forced start of each download. The free space, the clock and
fstrim are the cases' own. Its files lie in a scratch folder. Needs no root, no Docker and no
network. Exits 1 on a failed check.

    python3 scripts/ci/download-guard-test.py
"""
import contextlib
import datetime
import fcntl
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
import types
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRATCH = pathlib.Path(tempfile.mkdtemp())
LOGIN = {'username': 'made-up-user', 'password': 'made-up-word'}
TITLE = 'Made Up Title'         # the name of every download, and never in the log
GB = 10**9
SYSTEM, DOWNLOADS = '/', '/mnt/downloads'
failures = 0


def check(what, good, seen=''):
    global failures
    failures += not good
    print('PASS ' if good else 'FAIL ', what, '' if good else '-- %s' % str(seen)[:1500])


class World:
    def __init__(self, **torrents):
        self.torrents = {h: {'hash': h, 'name': TITLE, 'state': state, 'tags': '', 'force_start': state.startswith('forced')} for h, state in torrents.items()}
        self.free = {SYSTEM: 300 * GB, DOWNLOADS: 250 * GB}
        self.gain = 0                       # what fstrim gives back to the system disk
        self.down, self.logins, self.trims, self.asked, self.break_at = False, 0, 0, [], ''
        self.late = {}                      # the state that info still shows, by hash: a real one needs a second or two

    def states(self):
        return {h: t['state'] for h, t in self.torrents.items()}

    def tagged(self):
        return {h for h, t in self.torrents.items() if t['tags']}


world = World()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def answer(self, status, body=b'', **headers):
        self.send_response(status)
        self.send_header('Content-Length', str(len(body)))
        for k, v in headers.items():
            self.send_header(k.replace('_', '-'), v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        form = dict(urllib.parse.parse_qsl(self.rfile.read(int(self.headers.get('Content-Length') or 0)).decode()))
        if world.down:
            return self.answer(503)
        if path == '/api/v2/auth/login':
            world.logins += 1
            good = form == LOGIN
            return self.answer(200 if good else 403, b'Ok.' if good else b'Fails.', **({'Set_Cookie': 'SID=made-up-session; HttpOnly'} if good else {}))
        if self.headers.get('Cookie') != 'SID=made-up-session':
            return self.answer(403)
        what = path.rsplit('/', 1)[1]
        if what == 'info':
            return self.answer(200, json.dumps([dict(t, state=world.late.get(h, t['state'])) for h, t in world.torrents.items()]).encode())
        world.asked.append(what)
        if world.break_at == what:
            return self.answer(503)
        for h in form['hashes'].split('|'):
            t = world.torrents.get(h)
            if not t:
                continue
            if what == 'stop':
                t.update(state='stoppedUP' if t['state'].endswith('UP') else 'stoppedDL', force_start=False)
            elif what == 'start':
                t.update(state='stalledUP' if t['state'].endswith('UP') else 'queuedDL' if t['state'] in ('stoppedDL', 'forcedDL') else t['state'], force_start=False)
            elif what == 'setForceStart':
                t.update(state='forcedDL', force_start=form['value'] == 'true')
            elif what in ('addTags', 'removeTags'):
                tags = {x for x in t['tags'].split(', ') if x}
                t['tags'] = ', '.join(sorted(tags | {form['tags']} if what == 'addTags' else tags - {form['tags']}))
            else:
                return self.answer(404)
        self.answer(200)

    do_POST = do_GET


server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()


class Clock(datetime.datetime):
    at = datetime.datetime(2030, 1, 8, 10, 3)

    @classmethod
    def now(cls, tz=None):
        return cls.at


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace('-', '_'), ROOT / 'host' / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


job = load('download-guard')
SET = {'LOGFILE': '/var/log/download-guard.log', 'STATEDIR': '/var/lib/jelly-stack/download-guard', 'LOCKFILE': '/run/download-guard.lock',
       'TRANSACTION': '/var/lib/jelly-stack/transaction'}
check('the paths of the job are the ones the host has', all(getattr(job, k) == v for k, v in SET.items()), SET)
check('the media search looks at the same state file', load('media-search').GUARD == SET['STATEDIR'] + '/state.json')
for k, v in SET.items():
    setattr(job, k, str(SCRATCH / v.strip('/').replace('/', '-')))
STATE, LOG = pathlib.Path(job.STATEDIR), pathlib.Path(job.LOGFILE)
job.now = Clock.now


def free(path):
    return world.free[path]


def trim():
    world.trims += 1
    if world.free[SYSTEM] is not None:
        world.free[SYSTEM] += world.gain
    world.gain = 0


job.free_bytes, job.trim = free, trim
pictures = job.pictures()
pictures.APP_DB = str(SCRATCH / '%s-%s.db')
pictures.media.address = lambda app: 'http://127.0.0.1:%d' % server.server_port
job.pictures = lambda: pictures


def database(app, **settings):
    path = pictures.APP_DB % (app, app)
    if os.path.exists(path):
        os.remove(path)
    with contextlib.closing(sqlite3.connect(path)) as db:
        db.execute('create table DownloadClients(Id integer primary key, Implementation, Enable, Settings)')
        if settings:
            db.execute("insert into DownloadClients(Implementation, Enable, Settings) values ('QBittorrent', 1, ?)", (json.dumps(settings),))
        db.commit()


def run(*args, minutes=5):
    """One run; what it wrote into the log, and what it printed."""
    Clock.at += datetime.timedelta(minutes=minutes)
    before = LOG.read_text() if LOG.exists() else ''
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        run.code = job.main(list(args))
    run.out = out.getvalue() + err.getvalue()
    return (LOG.read_text() if LOG.exists() else '')[len(before):]


def fresh(on=True, **torrents):
    global world
    world = World(**torrents)
    shutil.rmtree(STATE, ignore_errors=True)
    LOG.unlink(missing_ok=True)
    database('sonarr', tvCategory='tv', **LOGIN)
    database('radarr', movieCategory='films', **LOGIN)
    if on:
        run('--on')
    return world


def paused():
    module = load('media-search')
    module.GUARD = str(STATE / 'state.json')
    return module.downloads_paused()


MANY = dict(a='downloading', b='stalledDL', c='queuedDL', d='forcedDL', e='metaDL', mine='stoppedDL', done='stoppedUP', seed='stalledUP',
            reads='checkingDL', back='checkingResumeData', moves='moving', bad='error')
RUNNING = {'a', 'b', 'c', 'd', 'e'}

# --- enough space
w = fresh(**MANY)
run()
first = w.logins
text = run() + run()
check('with enough space it is silent and changes nothing', not text and not w.asked and not w.trims, text)
check('it does not log in again at every run', w.logins == first <= 1, w.logins)
check('nothing is held back', not paused())

# --- the pause
for disk, name in ((SYSTEM, 'the system disk'), (DOWNLOADS, 'the download disk')):
    w = fresh(**MANY)
    before = w.states()
    w.free[disk] = 60 * GB
    check('%s: at the limit itself nothing happens' % name, not run() and w.states() == before)
    w.free[disk] = 60 * GB - 1
    text = run()
    check('%s: every download that runs is stopped and marked' % name, w.tagged() == RUNNING and all(w.states()[h] == 'stoppedDL' for h in RUNNING), w.torrents)
    check('%s: no other one is touched' % name, all(w.states()[h] == before[h] for h in set(MANY) - RUNNING), w.states())
    check('%s: the log says how many and why' % name, 'Paused 5 downloads.' in text and 'Downloads are paused: %s had less than 60 GB free | free_gb=' % name in text, text)
    check('%s: the media search starts nothing meanwhile' % name, paused())
    # The gap.
    w.free[disk] = 100 * GB - 1
    text = run()
    check('%s: below the second limit they stay paused' % name, w.tagged() == RUNNING and paused() and 'Paused' not in text, text)
    check('%s: the line for the message stays the same' % name, re.search(r'Downloads are paused: %s had less than 60 GB free \| free_gb=99' % name, text), text)
    w.free[disk] = 100 * GB
    text = run()
    check('%s: from the second limit on they go on' % name, w.states() == dict(before, a='queuedDL', b='queuedDL', e='queuedDL'), w.states())
    check('%s: the forced one is forced again, and no mark is left' % name, w.torrents['d']['force_start'] and not w.tagged() and not w.torrents['a']['force_start'], w.torrents)
    check('%s: the log says so once' % name, 'Started 5 downloads again' in text and 'are paused' not in text and not run(), text)
    check('%s: the media search may go on' % name, not paused())

# --- both disks must have room again
w = fresh(a='downloading')
w.free.update({SYSTEM: 50 * GB, DOWNLOADS: 50 * GB})
text = run()
check('both disks low: one line names both', 'the system disk and the download disk had less than 60 GB free' in text, text)
w.free[SYSTEM] = 200 * GB
run()
check('one disk with room is not enough', w.states() == {'a': 'stoppedDL'})
w.free[DOWNLOADS] = 200 * GB
run()
check('both with room are', w.states() == {'a': 'queuedDL'})

# A disk that was never low does not hold anything back.
for low, other in ((DOWNLOADS, SYSTEM), (SYSTEM, DOWNLOADS)):
    w = fresh(a='downloading')
    w.free.update({low: 59 * GB, other: 80 * GB})
    run()
    w.free[low] = 250 * GB
    run()
    check('%s stays at 80 GB: that does not keep the pause' % other, w.states() == {'a': 'queuedDL'} and not paused(), w.states())
    w.free.update({low: 59 * GB})
    text = run()
    w.free.update({low: 80 * GB, other: 59 * GB})
    text += run()
    w.free[low] = 250 * GB
    text += run()
    check('one that gets low during the pause counts too, and the line stays the same', w.states() == {'a': 'stoppedDL'} and len(set(re.findall(r'are paused: (.*) \|', text))) == 1, text)
    w.free[other] = 100 * GB
    run()
    check('until it has room as well', w.states() == {'a': 'queuedDL'}, w.states())

# --- while it is paused
w = fresh(a='downloading', b='downloading')
w.free[SYSTEM] = 50 * GB
run()
w.torrents['new'] = {'hash': 'new', 'name': TITLE, 'state': 'downloading', 'tags': 'picture-check', 'force_start': False}
w.free[SYSTEM] = 80 * GB
text = run()
check('a new download is paused too, and keeps its other mark', w.torrents['new']['state'] == 'stoppedDL' and w.torrents['new']['tags'] == 'low-disk, picture-check' and 'Paused 1 download.' in text, text)
w.torrents['a'].update(state='downloading')
run()
check('one that the user starts again runs on while there is some room', w.states()['a'] == 'downloading', w.states())
w.free[SYSTEM] = 59 * GB
run()
check('and is stopped again below the first limit', w.states()['a'] == 'stoppedDL', w.states())
w.torrents['b']['tags'] = ''
w.free[SYSTEM] = 200 * GB
run()
check('one whose mark the user took off stays stopped', w.states() == {'a': 'queuedDL', 'b': 'stoppedDL', 'new': 'queuedDL'}, w.states())
check('the other mark stays', w.torrents['new']['tags'] == 'picture-check')

# --- the image gives back what was deleted in it
w = fresh(a='downloading')
w.free[SYSTEM], w.gain = 50 * GB, 30 * GB
text = run()
check('when that is enough, nothing is paused', w.trims == 1 and w.states() == {'a': 'downloading'} and 'gave 30 GB back' in text and not paused(), text)
w.free[SYSTEM], w.gain = 40 * GB, 5 * GB
run()
check('when it is not, they are paused', w.states() == {'a': 'stoppedDL'} and w.trims == 2)
w.gain = 70 * GB
run()
check('it is asked for again while they are paused', w.trims == 3 and w.states() == {'a': 'queuedDL'}, (w.trims, w.states()))
w = fresh(a='downloading')
w.free[DOWNLOADS] = 50 * GB
run()
check('a full image needs no such thing', w.trims == 0 and w.states() == {'a': 'stoppedDL'})

# --- what cannot be read
for disk in (SYSTEM, DOWNLOADS):
    w = fresh(a='downloading')
    w.free[disk] = None
    w.free[DOWNLOADS if disk == SYSTEM else SYSTEM] = 1 * GB
    text = run()
    check('a disk that cannot be read: nothing is paused, and the log says so', w.states() == {'a': 'downloading'} and not w.trims and '[WARN]' in text
          and 'cannot be read, so nothing is paused and nothing is started' in text, text)
    check('it says so once', not run())
    w.free[disk] = 300 * GB
    run()
    check('once it can be read, the pause comes', w.states() == {'a': 'stoppedDL'}, w.states())
    w.free.update({SYSTEM: 300 * GB, DOWNLOADS: 300 * GB, disk: None})
    text = run() + run()
    check('and nothing is started while it cannot be read again', w.states() == {'a': 'stoppedDL'} and paused(), w.states())
    check('the line for the message goes on, so that no false all-clear comes', text.count('Downloads are paused: ') == 2 and text.count('[WARN]') == 1, text)

# --- qBittorrent does not answer
w = fresh(a='downloading')
run()
w.free[SYSTEM], w.down = 50 * GB, True
text = run()
check('without qBittorrent the searches wait already, and no line says that something is paused', paused() and '[WARN]' in text and 'are paused' not in text and run.code == 0, text)
w.down = False
check('the next run pauses', 'Paused 1 download.' in run() and w.states() == {'a': 'stoppedDL'})
w.free[SYSTEM], w.down = 200 * GB, True
run()
check('without qBittorrent nothing is forgotten', paused())
w = fresh(a='downloading')
w.free[SYSTEM] = 50 * GB
run()
w.down = True
text = run()
check('gone during a pause: the line for the message goes on', '[WARN]' in text and 'Downloads are paused: the system disk had less than 60 GB free | free_gb=50' in text, text)
w.down = False
pathlib.Path(job.TRANSACTION).touch()
w.free[SYSTEM] = 200 * GB
text = run()
check('and during an install, which starts nothing', 'Downloads are paused: ' in text and w.states() == {'a': 'stoppedDL'}, text)
pathlib.Path(job.TRANSACTION).unlink()
run()
check('and the next run starts them', w.states() == {'a': 'queuedDL'} and not paused())
for step in ('addTags', 'stop'):
    w = fresh(a='forcedDL', mine='stoppedDL')
    w.free[SYSTEM], w.break_at = 50 * GB, step
    run()
    w.break_at = ''
    run()
    w.free[SYSTEM] = 200 * GB
    run()
    check('cut off at %s: it is made good, and the forced start is not lost' % step, w.states() == {'a': 'forcedDL', 'mine': 'stoppedDL'} and not w.tagged(), w.torrents)
for step in ('start', 'setForceStart', 'removeTags'):
    w = fresh(a='forcedDL', b='downloading', mine='stoppedDL')
    w.free[SYSTEM] = 50 * GB
    run()
    w.free[SYSTEM], w.break_at = 200 * GB, step
    run()
    w.break_at = ''
    run()
    check('cut off at %s: the next run ends it' % step, w.states() == {'a': 'forcedDL', 'b': 'queuedDL', 'mine': 'stoppedDL'} and not w.tagged() and not paused(), w.torrents)

# --- qBittorrent shows the old state for a moment
w = fresh(a='downloading', b='forcedDL', mine='stoppedDL')
w.free[SYSTEM] = 50 * GB
run()
w.late = dict(a='downloading', b='forcedDL')
run('--off')
check('started at once after the pause: they really run', w.states() == {'a': 'queuedDL', 'b': 'forcedDL', 'mine': 'stoppedDL'} and not w.tagged(), w.torrents)
w = fresh(a='downloading', b='downloading', c='downloading')
w.free[SYSTEM] = 50 * GB
run()
w.torrents['a'].update(state='stoppedUP')
w.torrents['b'].update(state='forcedDL', force_start=True)
w.free[SYSTEM] = 200 * GB
run()
check('what is finished meanwhile is not started, and what the user forced stays forced', w.states() == {'a': 'stoppedUP', 'b': 'forcedDL', 'c': 'queuedDL'} and not w.tagged(), w.torrents)

w = fresh(a='forcedDL')
w.free[SYSTEM] = 50 * GB
run()
w.torrents['a'].update(state='stoppedUP')
w.free[SYSTEM] = 200 * GB
run()
check('a forced one that is finished meanwhile gets no forced start: it would upload for good', w.states() == {'a': 'stoppedUP'} and not w.torrents['a']['force_start'] and not w.tagged(), w.torrents)

# --- the state file
for harm in ('gone', '{"paused": tr', '[]', '{"paused": 5, "forced": 7}'):
    w = fresh(a='downloading', mine='stoppedDL')
    w.free[SYSTEM] = 50 * GB
    run()
    (STATE / 'state.json').unlink() if harm == 'gone' else (STATE / 'state.json').write_text(harm)
    w.free[SYSTEM] = 200 * GB
    run()
    check('state %s: the marks in qBittorrent are enough' % harm[:12], w.states() == {'a': 'queuedDL', 'mine': 'stoppedDL'} and not w.tagged(), w.torrents)
w = fresh(a='downloading')
w.free[SYSTEM], w.down = 40 * GB, True
text = run() + run()
check('no state and no qBittorrent: the searches wait all the same', paused() and '[WARN]' in text and 'are paused' not in text, text)
check('only root may read the state', stat.S_IMODE(os.stat(STATE).st_mode) == 0o700)

# --- the switch
w = fresh(on=False, a='downloading')
w.free[SYSTEM] = 50 * GB
text = run() + run()
check('switched off it says once what it would do, and does nothing', text.count('Would pause the downloads now') == 1 and w.states() == {'a': 'downloading'} and not w.trims and not w.logins and not paused(), text)
w.free[SYSTEM] = 200 * GB
run()
w.free[SYSTEM] = 50 * GB
check('and again the next time', 'Would pause' in run())
run('--on')
run()
check('--on switches it on', w.states() == {'a': 'stoppedDL'})
w.down = True
run('--off')
check('--off without qBittorrent changes nothing and says so', run.code == 1 and 'still on' in run.out and paused(), run.out)
real_lock = job.fcntl.flock
def late(lock, how):
    """--off was at work until just before this run got the lock."""
    real_lock(lock, how)
    (STATE / 'on').unlink()
w.down = False
job.fcntl = types.SimpleNamespace(flock=late, LOCK_EX=fcntl.LOCK_EX, LOCK_NB=fcntl.LOCK_NB)
w.torrents['a'].update(state='downloading', tags='')
run()
check('a run that waited for --off does nothing any more', w.states() == {'a': 'downloading'}, w.states())
job.fcntl = fcntl
run('--on')
run()
run('--off')
check('--off starts what it had paused', run.code == 0 and w.states() == {'a': 'queuedDL'} and not w.tagged() and not paused() and 'Started 1 download again' in run.out, run.out)
check('and then it only watches', w.states() == (run(), w.states())[1] and w.states() == {'a': 'queuedDL'})

# --- --look
w = fresh(**MANY)
w.free[SYSTEM] = 50 * GB
kept = sorted((p.name, p.read_bytes()) for p in STATE.iterdir())
text = run('--look')
check('--look writes and changes nothing', not text and not w.asked and not w.trims and kept == sorted((p.name, p.read_bytes()) for p in STATE.iterdir()), text)
check('--look shows the free space, the limits and the downloads', all(x in run.out for x in ('50 GB', '250 GB', '60 GB', '100 GB', '5 downloads run', 'would be paused')), run.out)

# --- the rest
w = fresh(a='downloading')
w.free[SYSTEM] = 50 * GB
pathlib.Path(job.TRANSACTION).touch()
check('it does nothing while a release is being installed', not run() and w.states() == {'a': 'downloading'})
pathlib.Path(job.TRANSACTION).unlink()
database('sonarr')
run()
check('the login of Radarr is enough', w.states() == {'a': 'stoppedDL'})
database('radarr')
w.free[SYSTEM] = 200 * GB
text = run()
check('without any login it says that qBittorrent does not answer', '[WARN]' in text and w.states() == {'a': 'stoppedDL'}, text)
check('a wrong word is refused', (run('--wrong'), run.code)[1] == 64)
for harm in ('is gone', 'is damaged'):
    for apps in (['sonarr'], ['sonarr', 'radarr']):
        w = fresh(a='downloading')
        for app in apps:
            path = pathlib.Path(pictures.APP_DB % (app, app))
            path.unlink() if harm == 'is gone' else path.write_text('no database at all ' * 99)
        w.free[SYSTEM] = 50 * GB
        text = run()
        if apps == ['sonarr']:
            check('the database of Sonarr %s: the login of Radarr is enough' % harm, w.states() == {'a': 'stoppedDL'}, text)
        else:
            check('no database to read, it %s: a warning, not an error' % harm, run.code == 0 and '[WARN]' in text and '[ERROR]' not in text, text)
            check('and --off says so', (run('--off'), run.code)[1] == 1 and 'still on' in run.out, run.out)
fresh()
job.free_bytes = lambda path: 1 / 0
text = run()
check('an unforeseen error is one [ERROR] without its text', run.code == 1 and re.search(r'\[ERROR\] \[.*\] download-guard cannot work: ZeroDivisionError in line \d+\.', text), text)
job.free_bytes = free
whole = run.out + LOG.read_text()
check('no title, no hash and no login in the log', not any(x in whole for x in (TITLE, *LOGIN.values())), whole)

server.shutdown()
shutil.rmtree(SCRATCH)
print('%d failed' % failures if failures else 'All checks passed.')
sys.exit(bool(failures))
