#!/usr/bin/env python3
"""Subtitle check harness

Runs host/subtitle-check.py on a made-up library in a scratch folder. Its subtitles are made from one
random talk per film, with every fault the check knows; a stand-in for docker plays the sound of that
talk and is the program that fits a file, and a database has the form of Bazarr's. Needs no root, no Docker and no network. Exits 1 on a
failed check.

    python3 scripts/ci/subtitle-check-test.py
"""
import contextlib
import datetime
import hashlib
import importlib.util
import io
import json
import os
import pathlib
import random
import re
import shutil
import signal
import sqlite3
import stat
import sys
import tempfile
import threading
import time

sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRATCH = pathlib.Path(tempfile.mkdtemp())
MEDIA = SCRATCH / 'media'
STATE = SCRATCH / 'state/state.json'
LOG = SCRATCH / 'log'
LIST = MEDIA / 'Review/subtitles-that-do-not-fit.txt'
TITLE = 'Übergröße & Söhne [x] 100% "It\'s"'      # in every name of the library, and never in the log
OLD = time.time() - 10 * 86400
failures = 0

spec = importlib.util.spec_from_file_location('subtitle_check', ROOT / 'host/subtitle-check.py')
job = importlib.util.module_from_spec(spec)
spec.loader.exec_module(job)


def check(what, good, seen=''):
    global failures
    failures += not good
    print('PASS ' if good else 'FAIL ', what, '' if good else '-- got %s' % str(seen)[:900])


# --- made-up films ---

def talk(seed, minutes=26):
    """When somebody speaks, in seconds."""
    dice, at, found = random.Random(seed), 20.0, []
    while at < minutes * 60:
        long = dice.uniform(.9, 4)
        found.append((at, at + long))
        at += long + (dice.uniform(.2, 2) if dice.random() < .75 else dice.uniform(4, 20))
    return found


def translated(lines, seed):
    """The same talk in another language: a little earlier or later, and some lines are missing or joined."""
    dice, found = random.Random(seed), []
    for a, b in lines:
        if dice.random() < .08:
            continue
        a, b = a + dice.uniform(-.15, .15), b + dice.uniform(-.2, .3)
        if found and dice.random() < .1 and a - found[-1][1] < 1:
            found[-1] = (found[-1][0], b)
        else:
            found.append((a, b))
    return found


def moved(lines, seconds):
    return [(a + seconds, b + seconds) for a, b in lines if a + seconds > 0]


def faster(lines, factor):
    return [(a * factor, b * factor) for a, b in lines]


def other_breaks(lines, first=0.0, second=3.5, third=8.0):
    end = lines[-1][1]
    return [(a + s, b + s) for a, b in lines for s in [first if a < end / 3 else second if a < end * 2 / 3 else third]]


def srt(lines, point=','):
    def stamp(s):
        ms = max(int(round(s * 1000)), 0)
        return '%02d:%02d:%02d%s%03d' % (ms // 3600000, ms // 60000 % 60, ms // 1000 % 60, point, ms % 1000)
    return ''.join('%d\n%s --> %s\nWords %d\n\n' % (i, stamp(a), stamp(b), i) for i, (a, b) in enumerate(lines, 1))


def put(path, data, age=OLD):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    os.utime(path, (age, age))


def film(name, spoken, en=None, de=None, top='Series', ending='.mkv'):
    """A film whose sound is the talk 'spoken', with its subtitle files. Returns its name in the job's memory."""
    stem = '%s/%s %s/Season 01/%s - %s' % (top, TITLE, name, TITLE, name)
    put(MEDIA / (stem + ending), json.dumps(spoken))
    for lang, lines in (('en', en), ('de', de)):
        if lines is not None:
            put(MEDIA / ('%s.%s.srt' % (stem, lang)), lines if isinstance(lines, (str, bytes)) else srt(lines))
    return stem


# The program that Bazarr brings knows the answer from the folder 'truth'; the file 'program' says how it fails.
# Otherwise it plays a film: a loud tenth of a second where somebody speaks, with noise of changing strength under it.
DOCKER = r'''#!/usr/bin/env python3
import hashlib, json, os, random, sys, time
here = os.path.dirname(os.path.abspath(__file__))
args = sys.argv[1:]
if os.getpgid(0) == os.getpgid(os.getppid()):
    open(here + '/shared', 'w').close()
open(here + '/calls', 'a').write(json.dumps(args) + '\n')
if os.path.exists(here + '/down'):
    sys.exit(1)
if args[-1] == 'true':
    sys.exit(0)
if 'python3' in args:
    mode = open(here + '/program').read() if os.path.exists(here + '/program') else 'good'
    if 'import ffsubsync' in args:
        sys.exit(mode == 'gone')
    given, split = sys.stdin.buffer.read(), '--split-penalty' in args
    times = json.load(open(here + '/truth/' + hashlib.sha256(given).hexdigest()))
    if mode == 'worse' or mode == 'plain only' and split:
        times = [[a + 3 * (i > len(times) * .7), b + 3 * (i > len(times) * .7)] for i, (a, b) in enumerate(times)]
    lines = list(enumerate(times))
    if mode == 'short':
        lines.pop()
    if mode == 'reversed':
        lines.reverse()
    if mode == 'crash':
        sys.exit(3)
    if mode == 'hangs':
        time.sleep(20)
    stamp = lambda s: '%02d:%02d:%02d,%03d' % (s // 3600, s // 60 % 60, s % 60, round(s % 1 * 1000) % 1000)
    print('nothing useful' if mode == 'rubbish' else ''.join('%d\n%s --> %s\n%d\n\n' % (n, stamp(a), stamp(b), i) for n, (i, (a, b)) in enumerate(lines, 1)))
    sys.exit(0)
film = args[args.index('-i') + 1]
assert film.startswith('/data/media/')
start, long = (int(args[args.index(x) + 1]) for x in ('-ss', '-t')) if '-ss' in args else (0, 10 ** 6)
spoken = json.load(open(MEDIA + film[len('/data/media'):]))
if not spoken:
    sys.exit(1)
dice = random.Random(start)
block = {n: b''.join(dice.randrange(-n, n + 1).to_bytes(2, 'little', signed=True) for _ in range(800)) for n in (150, 300, 500, 900, 2500, 4000)}
speech = set()
for a, b in spoken:
    speech.update(range(int(a * 10), int(b * 10)))
end = min(start + long, int(spoken[-1][1]) + 30)
for i in range(start * 10, end * 10):
    talks = i in speech if dice.random() > .12 else dice.random() < .4
    sys.stdout.buffer.write(block[dice.choice((900, 2500, 4000) if talks else (150, 300, 500))])
'''.replace('MEDIA +', repr(str(MEDIA)) + ' +')


def calls():
    p = SCRATCH / 'bin/calls'
    return [json.loads(line) for line in p.read_text().splitlines()] if p.exists() else []


def database(rows):
    """rows: (number, name, language, provider), oldest first."""
    path = SCRATCH / 'bazarr.db'
    path.unlink(missing_ok=True)
    db = sqlite3.connect(path)
    db.executescript('''create table table_history (id integer primary key, action int, language text, provider text, sonarrEpisodeId int);
        create table table_episodes (sonarrEpisodeId int, path text);
        create table table_history_movie (id integer primary key, action int, language text, provider text, radarrId int);
        create table table_movies (radarrId int, path text);''')
    for number, name, lang, provider in rows:
        history, films, column = (('table_history_movie', 'table_movies', 'radarrId') if name.startswith('Movies')
                                  else ('table_history', 'table_episodes', 'sonarrEpisodeId'))
        db.execute('insert into %s (action, language, provider, %s) values (1, ?, ?, ?)' % (history, column), (lang, provider, number))
        if not db.execute('select 1 from %s where %s = ?' % (films, column), (number,)).fetchone():
            db.execute('insert into %s values (?, ?)' % films, (number, '/data/media/%s.mkv' % name))
    db.commit()
    db.close()


class Clock(datetime.datetime):
    at = datetime.datetime(2030, 3, 5, 23, 0)
    tick = datetime.timedelta(0)

    @classmethod
    def now(cls, tz=None):
        Clock.at += cls.tick
        return Clock.at


def run(*args, at=(5, 23, 0), tick=0):
    """One run at that day, hour and minute; each look at the clock moves it by 'tick' seconds."""
    Clock.at, Clock.tick = datetime.datetime(2030, 3, *at), datetime.timedelta(seconds=tick)
    (SCRATCH / 'bin/calls').unlink(missing_ok=True)
    before = LOG.read_text() if LOG.exists() else ''
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        code = job.main(list(args))
    log = (LOG.read_text() if LOG.exists() else '')[len(before):]
    if TITLE[:9] in log or 'bergr' in log:
        check('no title in the log', False, log)
    return code, log, out.getvalue()


def state():
    return json.loads(STATE.read_text())['files']


def library():
    """What must never change: every file but the list."""
    return {str(p): (hashlib.sha256(p.read_bytes()).hexdigest(), p.stat().st_mtime) for p in MEDIA.rglob('*') if p.is_file() and p != LIST}


def fresh():
    for p in (MEDIA, SCRATCH / 'state', SCRATCH / 'bin'):
        shutil.rmtree(p, ignore_errors=True)
    for p in (LOG, SCRATCH / 'transaction', SCRATCH / 'bazarr.db'):
        p.unlink(missing_ok=True)
    for top in ('Series', 'Movies'):
        (MEDIA / top).mkdir(parents=True)
    (SCRATCH / 'bin').mkdir()
    (SCRATCH / 'bin/docker').write_text(DOCKER)
    (SCRATCH / 'bin/docker').chmod(0o755)
    database([])


job.LOGFILE, job.STATEDIR, job.LOCKFILE = str(LOG), str(SCRATCH / 'state'), str(SCRATCH / 'lock')
job.TRANSACTION, job.MEDIA, job.LISTFILE, job.BAZARR_DB = str(SCRATCH / 'transaction'), str(MEDIA), str(LIST), str(SCRATCH / 'bazarr.db')
job.now = Clock.now
known, real_powers = {}, job.powers


def powers(samples):
    """The same films are heard often in here, so each minute is counted once."""
    data = hashlib.sha256(samples).digest()
    if data not in known:
        known[data] = real_powers(samples)
    return known[data]


job.powers = powers
os.environ['PATH'] = '%s:%s' % (SCRATCH / 'bin', os.environ['PATH'])

A = talk(1)
B = translated(A, 2)


def tenths(lines):
    return [(a * 10, b * 10) for a, b in lines]


# --- comparing two files ---
def kind(en, de):
    return job.compare(tenths(en), tenths(de))


check('two good files fit', kind(A, B)[0] == 'fit', kind(A, B))
for seconds in (5, -5, 0.5, 45, -45):
    k, late = kind(A, moved(B, seconds))
    want = 'fit' if abs(seconds) < 1 else 'shift'
    check('one shift of %s s: %s' % (seconds, want), k == want and all(abs(x / 10 - seconds) <= .3 for x in late), (k, late))
for name, factor in (('25 for 23.976', 25 / 23.976), ('23.976 for 25', 23.976 / 25), ('25 for 24', 25 / 24), ('24 for 25', 24 / 25)):
    k = kind(A, faster(B, factor))
    check('another speed, %s' % name, k[0] == 'speed', k)
k, late = kind(A, other_breaks(B))
check('several shifts', k == 'breaks' and len(late) >= 2, (k, late))
k = kind(A, moved(B, 75))
check('a shift out of reach is not guessed', k[0] == 'unclear', k)
seen = [kind(talk(n), translated(talk(n + 100), n))[0] for n in range(3, 23)]
check('20 pairs of different films are never called a fit or a shift', set(seen) == {'unclear'}, seen)
check('a file with few lines says nothing', kind(A, B[:20])[0] == 'unclear')

# --- reading a file ---
good = tenths(A)[:40]
for name, data in (('with a mark at the start', b'\xef\xbb\xbf' + srt(A[:40]).encode()), ('with Windows line ends', srt(A[:40]).replace('\n', '\r\n').encode()),
                   ('in UTF-16', srt(A[:40]).encode('utf-16')), ('with points', srt(A[:40], '.').encode()),
                   ('with bytes that are no text', srt(A[:40]).replace('Words', 'W\udcfc').encode('utf-8', 'surrogateescape'))):
    put(SCRATCH / 'one.srt', data)
    got = job.read_lines(SCRATCH / 'one.srt')
    check('a file %s is read' % name, len(got) == 40 and all(abs(x[0] - y[0]) < .1 for x, y in zip(got, good)), got[:3])
start = time.monotonic()
put(SCRATCH / 'one.srt', b'1' * 2_000_000 + b'00:00:01,000' + b' ' * 2_000_000 + b'00:00:01,000 --> 00:00:00,500\n00:00:01,000 --> 99:00:00,000')
check('a file of rubbish is read fast and gives nothing', job.read_lines(SCRATCH / 'one.srt') == [] and time.monotonic() - start < 5)

# --- a whole library ---
fresh()
late = moved(B, 6)
n = {
    'good': film('good', A, A, B),
    'shift': film('shift', A, A, late),
    'breaks': film('breaks', A, other_breaks(A), B),
    'speed': film('speed', A, A, faster(B, 25 / 23.976)),
    'both': film('both', A, moved(A, 4), other_breaks(moved(B, -9))),
    'taken': film('taken', A, A, late),
    'taken en': film('taken en', A, A, moved(B, 9)),
    'renamed': film('renamed', A, A, late),
    'alien': film('alien', A, A, translated(talk(50), 1)),
    'tail': film('tail', A, A, other_breaks(B, 0, 0, 8)),
    'movie': film('movie', A, other_breaks(A), B, top='Movies', ending='.mp4'),
    'one good': film('one good', A, None, B),
    'one bad': film('one bad', A, late),
    'empty': film('empty', A, A, b''),
    'rubbish': film('rubbish', A, os.urandom(4000), B),
}
for ending in ('.en.hi.srt', '.de.forced.srt', '.fr.srt'):
    put(MEDIA / (n['good'] + ending), srt(late))
put(MEDIA / 'Series/no film here.en.srt', srt(A))
put(MEDIA / 'Series/no film here.de.srt', srt(late))
young = film('young', A, A, late)
os.utime(MEDIA / (young + '.de.srt'), (time.time() - 3600,) * 2)
young_film = film('young film', A, A, late)
os.utime(MEDIA / (young_film + '.mkv'), (time.time() - 3600,) * 2)
raw = os.fsencode(str(MEDIA)) + b'/Series/raw \xfc name'
for ending, data in ((b'.mkv', json.dumps(A)), (b'.en.srt', srt(A)), (b'.de.srt', srt(late))):
    put(pathlib.Path(os.fsdecode(raw + ending)), data)
database([(1, n['taken'], 'de', 'embeddedsubtitles'), (3, n['taken en'], 'en', 'embeddedsubtitles'), (2, n['renamed'], 'de', 'embeddedsubtitles'), (2, n['renamed'], 'de', 'somewhere')])
before = library()
code, log, out = run('--look')
check('--look changes nothing', code == 0 and not STATE.exists() and not LIST.exists() and not LOG.exists() and library() == before and not calls(), out)
check('--look tells how much there is to do', '16 left' in out, out)
code, log, out = run()
s = state()


def result(name):
    e = s.get(n[name], {})
    return e.get('kind'), e.get('wrong'), e.get('unclear', [])


for name, want in (('good', ('fit', [], [])), ('shift', ('shift', ['de'], [])), ('breaks', ('breaks', ['en'], [])), ('speed', ('speed', ['de'], [])),
                   ('both', ('breaks', ['en', 'de'], [])), ('renamed', ('shift', ['de'], [])), ('alien', ('unclear', ['de'], [])),
                   ('tail', ('breaks', ['de'], [])), ('movie', ('breaks', ['en'], [])), ('one good', ('alone', [], [])), ('one bad', ('alone', ['en'], [])),
                   ('empty', ('unclear', [], ['de'])), ('rubbish', ('unclear', [], ['en']))):
    check('%s: %s, wrong %s' % (name, want[0], want[1] or 'none'), result(name) == want, s.get(n[name]))
check('a file taken from the film is right, without its sound', result('taken')[:2] == ('shift', ['en']) and not any('taken' in c[c.index('-i') + 1] for c in calls()), s.get(n['taken']))
check('a name that is no text works too', s.get(os.fsdecode(b'Series/raw \xfc name'), {}).get('wrong') == ['de'], list(s))
check('files changed in the last day and subtitles without a film are left out', len(s) == 16, sorted(s))
check('the run changes no file of the library', library() == before)
check('the run ends with one line of numbers', code == 0 and log.count('\n') == 1 and '[INFO]' in log and '16 looked at now, 16 in all, 0 left' in log, log)
check("the sound is read as nobody, with the lowest priority, from Bazarr's container",
      all(c[:4] == ['exec', '--user', 'nobody', 'bazarr'] and {'timeout', 'nice', 'ionice'} <= set(c) for c in calls()) and calls(), calls()[:1])
check('what it found is for root only', stat.S_IMODE(STATE.stat().st_mode) == 0o600 and stat.S_IMODE(STATE.parent.stat().st_mode) == 0o700)
text = LIST.read_text(errors='surrogateescape')
check('the list names the wrong files and how far off they are', text.count('    English: ') == 5 and text.count('    German: ') == 8 and text.count(n['both']) == 1 and 'German: the whole file is off: +6.0, +6.0, +6.0 against the sound' in text and n['good'] not in text, text)
signs = re.findall(r'(English|German): the whole file is off: ([+-]).* against (?:English|German)', text)
check('too late is +, too early is -', sorted(signs) == [('English', '-'), ('German', '+')], signs)
check("the list belongs to the owner of the library", LIST.stat().st_uid == MEDIA.stat().st_uid and stat.S_IMODE(LIST.stat().st_mode) == 0o664)
code, log, out = run(at=(6, 23, 0))
check('the next night nothing is looked at again', '0 looked at now, 16 in all, 0 left' in log and not calls(), log)

put(MEDIA / (n['shift'] + '.de.srt'), srt(B), OLD + 5)
for ending in ('.mkv', '.en.srt', '.de.srt'):
    os.remove(MEDIA / (n['both'] + ending))
os.utime(MEDIA / (young + '.de.srt'), (OLD, OLD))
code, log, out = run(at=(7, 23, 0))
s = state()
check('a repaired file is looked at again and leaves the list', result('shift')[0] == 'fit' and n['shift'] not in LIST.read_text(errors='surrogateescape'), s.get(n['shift']))
check('a film that is gone is forgotten, one that has settled is looked at', n['both'] not in s and young in s and '2 looked at now' in log, log)
STATE.write_text('{"files": ')
code, log, out = run(at=(8, 23, 0))
check('a damaged memory is a [WARN], and everything is looked at again', code == 0 and '[WARN]' in log and '16 looked at now' in log, log)
job.METHOD += 1
code, log, out = run(at=(9, 23, 0))
check('a new method looks at everything again', '16 looked at now' in log, log)

# --- time, installs, and what is missing ---
fresh()
names = [film('f%d' % i, A, A, late if i % 2 else B) for i in range(6)]
code, log, out = run(at=(5, 12, 0))
check('by day it does nothing', code == 0 and not log and not STATE.exists() and '23:00' in out, out)
code, log, out = run(at=(5, 2, 30))
check('at 02:30 it does nothing', code == 0 and not STATE.exists())
code, log, out = run(at=(5, 2, 28), tick=20)
check('it stops at 02:30 and says what is left', 0 < len(state()) < 6 and '%d left' % (6 - len(state())) in log, log)
code, log, out = run(at=(5, 23, 0))
check('it goes on the next night', len(state()) == 6 and '0 left' in log, log)
STATE.unlink()
(SCRATCH / 'transaction').touch()
code, log, out = run()
check('it stands still during an install', code == 0 and not log and not STATE.exists())
code, log, out = run('--look')
check('--look says so', 'being installed' in out, out)
(SCRATCH / 'transaction').unlink()
real = job.Job.step
job.Job.step = lambda self, *a: (real(self, *a), (SCRATCH / 'transaction').touch())
code, log, out = run()
job.Job.step = real
check('an install that begins during a run stops it after one film', len(state()) == 1 and '5 left' in log, log)
(SCRATCH / 'transaction').unlink()
code, log, out = run()

job.SAVE_EVERY = 0
STATE.unlink()


def cut(self, *a):
    if len(self.state) == 3:
        raise KeyboardInterrupt
    real(self, *a)


job.Job.step = cut
with contextlib.suppress(KeyboardInterrupt):
    run()
job.Job.step, job.SAVE_EVERY = real, 60
check('a run that is cut off keeps what it found', len(state()) == 3, len(state()))
code, log, out = run()
check('and the next one does the rest', '3 looked at now, 6 in all' in log, log)

(SCRATCH / 'bazarr.db').unlink()
STATE.unlink()
code, log, out = run()
check("without Bazarr's database: a [WARN], and the sound decides", code == 0 and '[WARN]' in log and state()[names[1]]['wrong'] == ['de'], log)
database([])

silent = film('silent', [], A, late)
for night in range(6, 9):
    code, log, out = run(at=(night, 23, 0))
    check('a film without sound is tried again, night %d' % (night - 5), '1 looked at now' in log and state()[silent]['kind'] == 'no sound', log)
code, log, out = run(at=(9, 23, 0))
check('and not a fourth time', '0 looked at now' in log and '0 left' in log, log)
for i in range(12):
    film('more %02d' % i, A, A, late)
(SCRATCH / 'bin/down').touch()
code, log, out = run(at=(10, 23, 0))
check("Bazarr's container down: a [WARN], and nothing is noted", code == 0 and '[WARN]' in log and '0 looked at now' in log and '12 left' in log, log)
(SCRATCH / 'bin/down').unlink()
code, log, out = run(at=(11, 23, 0))
check('and all of them the next night', '12 looked at now' in log and '0 left' in log, log)

shutil.move(MEDIA / 'Series', SCRATCH / 'away')
kept = STATE.read_text()
code, log, out = run(at=(12, 23, 0))
check('without the media disk: a [WARN], and nothing is forgotten', code == 0 and '[WARN]' in log and STATE.read_text() == kept, log)
shutil.move(SCRATCH / 'away', MEDIA / 'Series')
shutil.rmtree(MEDIA / 'Review')
put(MEDIA / 'Review', b'a file in its place')
code, log, out = run(at=(13, 23, 0))
check('a list that cannot be written is a [WARN]', code == 0 and '[WARN]' in log and 'Run finished' in log, log)
os.remove(MEDIA / 'Review')

broken = job.compare
job.compare = lambda *a: 1 / 0
put(MEDIA / (names[0] + '.de.srt'), srt(B), OLD + 9)
code, log, out = run(at=(14, 23, 0))
job.compare = broken
check('an error of its own is one [ERROR] without details', code == 1 and log.count('[ERROR]') == 1 and 'ZeroDivisionError in line' in log, log)
check('a wrong argument is refused', all(run(*a)[0] == 64 for a in (['--now'], ['--trial'], ['--trial', '0'], ['--trial', 'x'], ['--on', '--back'])))
with open(job.LOCKFILE, 'w') as held:
    job.fcntl.flock(held, job.fcntl.LOCK_EX)
    code, log, out = run(at=(15, 23, 0))
check('two runs never work at the same time', code == 0 and not log, log)

# --- the repair --------------------------------------------------------------------------------------
REPAIRS = SCRATCH / 'state/repairs.json'
KEPT = MEDIA / 'Review/old-subtitles'
NOON = (4, 12, 0)
job.HANGS = 3
job.PAUSE = .05


def spoiled(name, right, wrong, lang='de', data=None, spoken=A, other=None, **more):
    """A film with one file that does not fit; the program knows the right times of each of its lines."""
    other = other if other is not None else (A if lang == 'de' else B)
    texts = {lang: data or srt(wrong), 'de' if lang == 'en' else 'en': other}
    stem = film(name, spoken, **texts, **more)
    folder = SCRATCH / 'bin/truth'
    folder.mkdir(exist_ok=True)
    given = job.numbered([(m[1], m[2]) for m in job.stamps((MEDIA / ('%s.%s.srt' % (stem, lang))).read_bytes()) if job.is_line(m[1], m[2])])
    (folder / hashlib.sha256(given).hexdigest()).write_text(json.dumps(right))
    return stem


def path(stem, lang='de'):
    return MEDIA / ('%s.%s.srt' % (stem, lang))


def share(stem, right, lang='de'):
    """How many lines are within half a second of the right time."""
    found = [(m[1] / 10, m[2] / 10) for m in job.stamps(path(stem, lang).read_bytes())]
    return sum(abs(a - c) <= .5 and abs(b - d) <= .5 for (a, b), (c, d) in zip(found, right)) / len(right) if len(found) == len(right) else 0


def without_times(data):
    return re.sub(rb'\d\d:\d\d:\d\d[,.]\d+', b'T', data)


def program(mode):
    (SCRATCH / 'bin/program').write_text(mode)


def record():
    return json.loads(REPAIRS.read_text()) if REPAIRS.exists() else {}


def entry(stem, lang='de'):
    return record().get('files', {}).get('%s.%s.srt' % (stem, lang), {})


def one(right, wrong, *args, mode='good', check_first=True, **more):
    """One film in a library of its own, checked in the night, then a trial by day. Gives its name and the bytes before."""
    fresh()
    stem = spoiled('x', right, wrong, **more)
    if check_first:
        run(at=(3, 23, 0))
    program(mode)
    was = path(stem, more.get('lang', 'de')).read_bytes()
    one.code, one.log, one.out = run(*(args or ('--trial', '10')), at=NOON)
    return stem, was


# What the job changes, and what it never changes.
for what, wrong in (('one shift', moved(B, 6)), ('several shifts', other_breaks(B)), ('another speed', faster(B, 25 / 23.976)), ('only the last third off', other_breaks(B, 0, 0, 8))):
    stem, was = one(B, wrong)
    check('%s: put right' % what, share(stem, B) >= .95 and entry(stem).get('result') == 'done', (share(stem, B), entry(stem), one.out))
    check('%s: only the times changed' % what, without_times(path(stem).read_bytes()) == without_times(was) and path(stem).read_bytes() != was)
stem, was = one(A, other_breaks(A), lang='en')
check('the English file by the German one', share(stem, A, 'en') >= .95, one.out)
check('the program gets the other file, by numbers alone, and writes nothing itself', [c for c in calls() if 'python3' in c and 'import ffsubsync' not in c][0][:3] == ['exec', '-i', '--user']
      and any(x.endswith('.de.srt') and x.startswith('/data/media/') for c in calls() for x in c) and not any(x in ('-o', '--srtout') for c in calls() for x in c), calls())
odd = b'\xef\xbb\xbf' + srt(moved(B, 6), '.').replace('\n', '\r\n').replace('Words 7\r', '<i>Gr\xfc\xdfe</i> {\\an8}\r').encode('latin-1')
stem, was = one(B, moved(B, 6), data=odd)
now_is = path(stem).read_bytes()
check('line ends, marks, tags, the point and an old encoding stay byte for byte', share(stem, B) >= .95 and without_times(now_is) == without_times(was) and b'.' in now_is[:40] and b'Gr\xfc\xdfe' in now_is, now_is[:80])
long = srt(moved(B, 6)) + '999\n00:20:00,000 --> 00:25:00,000\nA note\n\n'
stem, was = one(B, moved(B, 6), data=long)
check('a line too long for speech moves with the others', b'00:19:54,000 --> 00:24:54,000' in path(stem).read_bytes(), path(stem).read_bytes()[-80:])
check('the kept file is the old one, and lies in the review folder', (KEPT / (stem + '.de.srt')).read_bytes() == was)
check('the trial says how many, how long and until when', 'Ctrl-C' in one.out and '1 tried, 1 of 10 repaired' in one.out and '2030-03-06 12:00' in one.out and TITLE in one.out, one.out)
check('the log has numbers only', one.log.count('\n') == 1 and 'repaired' in one.log and '[INFO]' in one.log, one.log)
check('the repaired file leaves the list', run(at=(4, 23, 0))[0] == 0 and stem not in LIST.read_text(errors='surrogateescape'), LIST.read_text(errors='surrogateescape'))
minutes = re.findall(r'\b0:\d\d:\d\d\b', one.out)
check('three minutes to look at', len(minutes) == 3 and len(set(minutes)) == 3, one.out)

# What is thrown away.
for mode in ('worse', 'crash', 'short', 'rubbish', 'hangs'):
    stem, was = one(B, other_breaks(B), mode=mode)
    check('the program: %s -> nothing changes' % mode, path(stem).read_bytes() == was and entry(stem).get('result') == 'failed' and not KEPT.exists(), (entry(stem), one.out))
    check('the program: %s -> it was tried in parts and plainly' % mode, ['--split-penalty' in c for c in calls() if 'python3' in c and 'import ffsubsync' not in c] == [True, False], calls())
run(at=(4, 23, 0))
check('the list says so', 'could not be repaired' in LIST.read_text(errors='surrogateescape'), LIST.read_text(errors='surrogateescape'))
program('good')
code, log, out = run('--trial', '10', at=(5, 12, 0))
check('it is not tried again', path(stem).read_bytes() == was and not any('python3' in c and 'import ffsubsync' not in c for c in calls()), out)
os.utime(path(stem, 'en'), (OLD + 60,) * 2)
run(at=(5, 23, 0))
run('--trial', '10', at=(6, 12, 0))
check('until one of the files changes', share(stem, B) >= .95, entry(stem))
stem, was = one(B, moved(B, 6), mode='plain only')
check('fitted plainly where the parts fail', share(stem, B) >= .95, entry(stem))
stem, was = one(B, moved(B, 6), mode='reversed')
check('another order of the lines does no harm', share(stem, B) >= .95, entry(stem))


def never(what, right=B, wrong=None, **more):
    stem, was = one(right, wrong if wrong is not None else moved(right, 6), **more)
    check('%s: it stays as it is' % what, path(stem, more.get('lang', 'de')).read_bytes() == was and not KEPT.exists(), (entry(stem), one.out))
    return stem


# What it compares with.
halfway = [(a + 3 * (a > A[-1][1] / 2), b + 3 * (a > A[-1][1] / 2)) for a, b in A]
follows = [(a + 3 * (a > A[-1][1] / 2), b + 3 * (a > A[-1][1] / 2)) for a, b in B]
never('the English file is late itself from the middle on', right=follows, wrong=other_breaks(B, -5, 0, -4), other=halfway)
music = A[:len(A) // 2] + [(A[len(A) // 2][0], A[-1][1])]
never('the same, and music over the second half hides it', right=follows, wrong=other_breaks(B, -5, 0, -4), other=halfway, spoken=music)
last = [(a + 3 * (a > B[-1][1] * 2 / 3), b + 3 * (a > B[-1][1] * 2 / 3)) for a, b in B]
never('the German file is late itself in the last third', right=[(a + 3 * (a > A[-1][1] * 2 / 3), b + 3 * (a > A[-1][1] * 2 / 3)) for a, b in A], wrong=other_breaks(A, -5, 0, -4), lang='en', other=last)
never('the other language has too few lines', other=A[:20])
fresh()
stem = film('x', A, None, moved(B, 6))
was = path(stem).read_bytes()
run(at=(3, 23, 0))
run('--trial', '10', at=NOON)
check('without the other language it stays as it is', path(stem).read_bytes() == was)
fresh()
stem = spoiled('x', B, moved(B, 6))
database([(1, stem, 'en', 'embeddedsubtitles')])
run(at=(3, 23, 0))
run('--trial', '10', at=NOON)
check('a file taken from the film is good to compare with', share(stem, B) >= .95, entry(stem))

# What is left alone.
fresh()
stem = spoiled('x', B, moved(B, 6))
os.utime(path(stem), (time.time() - 5 * 86400,) * 2)
run(at=(3, 23, 0))
was = path(stem).read_bytes()
run('--trial', '10', at=NOON)
check('younger than 8 days: Bazarr may still replace it, so it waits', path(stem).read_bytes() == was and not entry(stem), entry(stem))
fresh()
stem = spoiled('x', B, moved(B, 6))
run('--trial', '10', at=NOON)
check('not looked at yet: nothing happens', not REPAIRS.exists() or not entry(stem))
stem, was = one(B, moved(B, 6), data=srt(moved(B, 6)).encode('utf-16'))
check('UTF-16 is left alone', path(stem).read_bytes() == was, entry(stem))
stem = never('the film is silent', spoken=[], other=A)
fresh()
stem = spoiled('x', B, moved(B, 6))
run(at=(3, 23, 0))
path(stem).rename(SCRATCH / 'elsewhere.srt')
path(stem).symlink_to(SCRATCH / 'elsewhere.srt')
os.utime(SCRATCH / 'elsewhere.srt', (OLD, OLD))
run('--trial', '10', at=NOON)
check('a link is left alone', path(stem).is_symlink() and share(stem, B) == 0, entry(stem))
(SCRATCH / 'elsewhere.srt').unlink()
real_fit = job.Job.fitted
for what, target in (('the file', '.de.srt'), ('the film', '.mkv'), ('the other file', '.en.srt')):
    fresh()
    stem = spoiled('x', B, moved(B, 6))
    run(at=(3, 23, 0))
    was = path(stem).read_bytes()
    job.Job.fitted = lambda self, *a: (real_fit(self, *a), os.utime(MEDIA / (stem + target), (OLD + 99,) * 2))[0]
    run('--trial', '10', at=NOON)
    job.Job.fitted = real_fit
    check('%s changed in the middle: it stays as it is' % what, path(stem).read_bytes() == was and not entry(stem), entry(stem))

# The sound alone.
stem, was = one(B, moved(B, 6), '--sound-trial', '10', other=A[:20])
check('by the sound: one shift', share(stem, B) >= .9 and entry(stem).get('way') == 'sound', (share(stem, B), entry(stem), one.out))
stem, was = one(B, other_breaks(B, 5, -4, 9), '--sound-trial', '10', other=A[:20])
check('by the sound: three parts', share(stem, B) >= .8, (share(stem, B), entry(stem), one.out))
check('by the sound the program is not asked', not any('python3' in c for c in calls()), calls())
end = B[-1][1]
many = [(a + s, b + s) for a, b in B for s in [(4, -5, 6, -4, 5)[min(int(a / end * 5), 4)]]]
stem, was = one(B, many, '--sound-trial', '10', other=A[:20])
check('by the sound: five parts are too many', path(stem).read_bytes() == was, entry(stem))
fresh()
strange = [film('s%02d' % i, talk(200 + i), None, translated(talk(300 + i), i)) for i in range(20)]
run(at=(3, 23, 0))
was = library()
code, log, out = run('--sound-trial', '10', at=NOON)
check('20 files of other films are never fitted by the sound', library() == was, out)
stem, was = one(B, moved(B, 6), other=A[:20])
check('without its own switch or trial the sound alone repairs nothing', path(stem).read_bytes() == was and 'sound' not in str(entry(stem).get('tried')), entry(stem))


# The trial by day.
def shelf(count, **more):
    fresh()
    names = [spoiled('f%02d' % i, B, moved(B, 4 + i / 10), **more) for i in range(count)]
    run(at=(3, 23, 0))
    return names


done = lambda: sum(e['result'] == 'done' for e in record().get('files', {}).values())
names = shelf(14)
code, log, out = run('--trial', '10', at=NOON)
check('ten at once, then it stops', done() == 10 and code == 0 and '10 of 10' in out, out)
check('a line for each, without a title before the end', out.count(' tried, ') == 10 and TITLE not in out[:out.rindex(' tried, ')], out)
check('three films to look at', len(re.findall(r'\b0:\d\d:\d\d\b', out)) == 9, out)
code, status, out = run('--status', at=(4, 18, 0))
check('--status shows them again', out.count(TITLE) >= 3 and not status and '2030-03-06 12:' in out, out)
was = library()
code, log, out = run(at=(4, 23, 0))
check('the night after a trial does not go on by itself', library() == was and done() == 10, log)
code, log, out = run('--trial', '10', at=(5, 12, 0))
check('a second trial takes others, and says when nothing is left', done() == 14 and 'nothing' in out.lower(), out)
names = shelf(4)
for i in range(3):
    folder = MEDIA / os.path.dirname(names[0])
    for ending in ('.mkv', '.en.srt'):
        shutil.copy2(MEDIA / (names[0] + ending), folder / ('%s e%d%s' % (os.path.basename(names[0]), i, ending)))
    put(folder / ('%s e%d.de.srt' % (os.path.basename(names[0]), i)), srt(moved(B, 9 + i)))
    given = job.numbered([(m[1], m[2]) for m in job.stamps(srt(moved(B, 9 + i)).encode())])
    (SCRATCH / 'bin/truth' / hashlib.sha256(given).hexdigest()).write_text(json.dumps(B))
run(at=(3, 23, 0))
run('--trial', '4', at=NOON)
check('one file of each series', len({k.split('/')[1] for k, e in record()['files'].items() if e['result'] == 'done'}) == 4 == done(), record().get('files', {}).keys())
for at, works in (((4, 6, 29), False), ((4, 6, 30), True), ((4, 22, 44), True), ((4, 22, 45), False), ((4, 3, 0), False)):
    names = shelf(1)
    code, log, out = run('--trial', '1', at=at)
    check('at %02d:%02d a trial %s' % (at[1], at[2], 'works' if works else 'says when it can'), (done() == 1) == works and (works or code == 1 and '06:30' in out and not log), (code, out))
names = shelf(6)
code, log, out = run('--trial', '6', at=(4, 22, 43), tick=8)
check('at 22:45 it makes room for the night', 0 < done() < 6 and '22:45' in out, out)
names = shelf(6)
code, log, out = run('--trial', '6', at=NOON, tick=400)
check('after 90 minutes it stops', 0 < done() < 6 and '90 minutes' in out, out)
for what, act in (('Ctrl-C', lambda: os.kill(os.getpid(), signal.SIGINT)), ('a lost connection', lambda: os.kill(os.getpid(), signal.SIGHUP)),
                  ('an install that begins', lambda: (SCRATCH / 'transaction').touch())):
    names = shelf(3)
    job.Job.fitted = lambda self, *a: (act(), real_fit(self, *a))[1]
    code, log, out = run('--trial', '3', at=NOON)
    job.Job.fitted = real_fit
    (SCRATCH / 'transaction').unlink(missing_ok=True)
    check('%s ends it after the file it is at, which is whole' % what, done() == 1 and code == 0 and out.count(TITLE) == 1 and '1 repaired' in log, (done(), code, out, log))
names = shelf(2)
job.OTHERS = (str(SCRATCH / 'image lock'),)
with open(SCRATCH / 'image lock', 'w') as held:
    job.fcntl.flock(held, job.fcntl.LOCK_EX)
    code, log, out = run('--trial', '2', at=NOON)
    check('an image or an update at work: it does not begin', code == 1 and not done() and 'image' in out, out)
held = open(SCRATCH / 'image lock', 'w')
job.fcntl.flock(held, job.fcntl.LOCK_EX)
threading.Timer(.2, held.close).start()
code, log, out = run('--trial', '2', at=NOON)
check('a watchdog that holds the lock for a moment does not stop it', code == 0 and done() == 2, out)
names = shelf(3)
job.Job.fitted = lambda self, *a: (real_fit(self, *a), globals().update(held=open(SCRATCH / 'image lock', 'w')), job.fcntl.flock(held, job.fcntl.LOCK_EX), threading.Timer(.2, held.close).start())[0]
code, log, out = run('--trial', '3', at=NOON)
job.Job.fitted = real_fit
check('nor in the middle of it', done() == 3, out)
names = shelf(1)
with open(job.LOCKFILE, 'w') as held:
    job.fcntl.flock(held, job.fcntl.LOCK_EX)
    code, log, out = run('--trial', '1', at=NOON)
check('while the check is at work it says so', code == 1 and not done() and 'at work' in out, out)
(SCRATCH / 'transaction').touch()
check('during an install it does nothing', run('--trial', '1', at=NOON)[0] == 1 and run('--back', at=NOON)[0] == 1 and not done())
(SCRATCH / 'transaction').unlink()

# The switches and the nights.
names = shelf(3)
was = library()
code, log, out = run(at=(4, 23, 0))
check('off after the install: no file changes', library() == was and not record().get('files'), log)
job.FIRST_NIGHTS, job.NIGHTLY = 2, 4
names = shelf(12)
check('--on says so', run('--on', at=NOON)[0] == 0)
counts = []
for night in range(4, 8):
    code, log, out = run(at=(night, 23, 0))
    counts.append(done())
check('few in the first two nights, more afterwards', counts == [2, 4, 8, 12], counts)
job.FIRST_NIGHTS, job.NIGHTLY = 10, 40
names = shelf(3)
run('--on', at=NOON)
run('--off', at=NOON)
run(at=(4, 23, 0))
check('--off ends it', done() == 0)
run('--on', at=NOON)
code, log, out = run(at=(5, 2, 16))
check('no repair begins after 02:15', done() == 0, log)
stem, was = one(B, moved(B, 6), '--sound-on', other=A[:20])
run(at=(4, 23, 0))
check('--sound-on: the nights use the sound', entry(stem).get('way') == 'sound', entry(stem))
stem, was = one(B, moved(B, 6), '--sound-on', other=A[:20])
run('--sound-off', at=NOON)
run(at=(4, 23, 0))
check('--sound-off ends it', path(stem).read_bytes() == was)
stem, was = one(B, moved(B, 6), '--on', other=A[:20])
run(at=(4, 23, 0))
run('--sound-on', at=(5, 12, 0))
run(at=(5, 23, 0))
check('what the other language could not repair is tried by the sound later', entry(stem).get('way') == 'sound', entry(stem))
stem, was = one(B, moved(B, 6), '--look')
check('--look says how many could be tried', '1 files could be tried with the other language, 1 by the sound' in one.out and path(stem).read_bytes() == was and not REPAIRS.exists(), one.out)

# Two days, and the way back.
two = lambda: one(B, moved(B, 6))
stem, was = two()
old = KEPT / (stem + '.de.srt')
run(at=(5, 23, 0))
check('after 35 hours the old file is there', old.exists())
put(KEPT / 'mine.srt', b'mine')
run(at=(6, 23, 0))
check('after 59 hours it is gone, and what is not ours stays', not old.exists() and (KEPT / 'mine.srt').exists() and not old.parent.exists(), list(KEPT.rglob('*')))
code, log, out = run('--back', at=(7, 12, 0))
check('then --back says that nothing is left', share(stem, B) >= .95 and code == 0 and 'Put back: 0.' in out, out)
stem, was = two()
old = KEPT / (stem + '.de.srt')
put(old, b'changed by somebody')
run(at=(6, 23, 0))
check('a kept file that somebody changed stays', old.read_bytes() == b'changed by somebody')
stem, was = two()
run('--on', at=NOON)
code, log, out = run('--back', at=(5, 12, 0))
check('--back: the old file is in its place again, with its time', path(stem).read_bytes() == was and int(path(stem).stat().st_mtime) == int(OLD) and 'Put back: 1.' in out, out)
check('and nothing is kept, and the repair is off', not (KEPT / (stem + '.de.srt')).exists() and not (SCRATCH / 'state/repair-on').exists())
run(at=(5, 23, 0))
check('it is on the list again, and not repaired again', stem in LIST.read_text(errors='surrogateescape') and run('--trial', '1', at=(6, 12, 0))[0] == 0 and path(stem).read_bytes() == was, entry(stem))
check('--back twice does nothing more', run('--back', at=(6, 13, 0))[0] == 0 and path(stem).read_bytes() == was)
stem, was = two()
put(path(stem), b'a new one from Bazarr')
run('--back', at=(5, 12, 0))
check('--back leaves a file that has changed since', path(stem).read_bytes() == b'a new one from Bazarr' and (KEPT / (stem + '.de.srt')).exists())
stem, was = two()
shutil.move(MEDIA, SCRATCH / 'away')
MEDIA.mkdir()
code, log, out = run(at=(8, 23, 0))
kept = REPAIRS.read_text()
check('without the media disk nothing is deleted or forgotten', '[WARN]' in log and entry(stem)['result'] == 'done', log)
check('and --back says so', run('--back', at=(9, 12, 0))[0] == 1 and REPAIRS.read_text() == kept)
MEDIA.rmdir()
shutil.move(SCRATCH / 'away', MEDIA)
check('the old file is still there', (KEPT / (stem + '.de.srt')).exists())

# The next night looks whether file and film are as they were.
stem, was = two()
run(at=(4, 23, 0))
check('as it was', entry(stem).get('later') == 'the same', entry(stem))
stem, was = two()
put(MEDIA / (stem + '.mkv'), json.dumps(A + [(1700, 1702)]))
run(at=(4, 23, 0))
check('the film has changed', entry(stem).get('later') == 'the film changed', entry(stem))

# Cut off in the middle.
real_replace, real_save = job.replace, job.Job.save_repairs


class Cut(BaseException):
    pass


def cut_at(n):
    """The program ends just before the n-th time that a file is written on the media disk."""
    seen = []

    def stub(where, *a, **k):
        if str(where).startswith(str(MEDIA)) and str(where) != str(LIST):
            seen.append(where)
            if len(seen) == n:
                raise Cut
        real_replace(where, *a, **k)
    return stub


for n, what in ((1, 'before the copy'), (2, 'before the replacement')):
    fresh()
    stem = spoiled('x', B, moved(B, 6))
    run(at=(3, 23, 0))
    was = path(stem).read_bytes()
    job.replace = cut_at(n)
    with contextlib.suppress(Cut):
        run('--trial', '1', at=NOON)
    job.replace = real_replace
    check('cut off %s: the old file is whole' % what, path(stem).read_bytes() == was)
    run(at=(4, 23, 0))
    check('cut off %s: nothing is left behind' % what, not list(KEPT.rglob('*.srt')) and not entry(stem), (list(KEPT.rglob('*')), entry(stem)))
    run('--trial', '1', at=(5, 12, 0))
    check('cut off %s: the next one does it' % what, share(stem, B) >= .95)
fresh()
stem = spoiled('x', B, moved(B, 6))
run(at=(3, 23, 0))
was = path(stem).read_bytes()


def cut_after(self):
    if any(e['result'] == 'done' for e in self.repairs['files'].values()):
        raise Cut
    real_save(self)


job.Job.save_repairs = cut_after
with contextlib.suppress(Cut):
    run('--trial', '1', at=NOON)
job.Job.save_repairs = real_save
check('cut off after the replacement: the new file is whole', share(stem, B) >= .95)
run(at=(4, 23, 0))
check('and the record is finished', entry(stem).get('result') == 'done', entry(stem))
run('--back', at=(5, 12, 0))
check('so that --back works', path(stem).read_bytes() == was, entry(stem))

# Around it.
stem, was = one(B, moved(B, 6), mode='gone')
check('the program is gone from the image: one [WARN], and nothing is noted', one.log.count('[WARN]') == 1 and path(stem).read_bytes() == was and not entry(stem), one.log)
fresh()
stem = spoiled('x', B, moved(B, 6))
run(at=(3, 23, 0))
(SCRATCH / 'bin/down').touch()
code, log, out = run('--trial', '1', at=NOON)
check("Bazarr's container down: one [WARN], and nothing is noted", log.count('[WARN]') == 1 and not entry(stem), log)
(SCRATCH / 'bin/down').unlink()
fresh()
stem = spoiled('x', B, moved(B, 6))
run(at=(3, 23, 0))
program('crash')
(SCRATCH / 'bin/shared').unlink(missing_ok=True)
run('--trial', '1', at=NOON)
check('Ctrl-C reaches none of the calls into the container', any(c[-1] == 'true' for c in calls()) and not (SCRATCH / 'bin/shared').exists(), calls())

# One file that cannot be written does not hold up the others.
folder = MEDIA / 'Series/long'
folder.mkdir()
longest = folder / ('x' * 255)
job.replace(str(longest), 'words', 0o644)
check('a name of 255 letters can be written', longest.read_text() == 'words' and len(list(folder.iterdir())) == 1)
names = shelf(4)
bad = path(names[-1])
was = bad.read_bytes()
for at_the, stubborn in (('kept file', KEPT / (names[-1] + '.de.srt')), ('file itself', bad)):
    def refused(where, *a, **k):
        if str(where) == str(stubborn):
            raise OSError(36, 'File name too long')
        real_replace(where, *a, **k)

    names = shelf(4)
    job.replace = refused
    code, log, out = run('--trial', '4', at=NOON)
    job.replace = real_replace
    check('the %s cannot be written: the others are repaired' % at_the, code == 0 and done() == 3 and bad.read_bytes() == was and '[WARN]' in log, (code, done(), log))
    check('the %s cannot be written: it is noted, and nothing is left behind' % at_the, entry(names[-1]).get('result') == 'failed' and not (KEPT / (names[-1] + '.de.srt')).exists(), entry(names[-1]))


def full(where, *a, **k):
    if str(where).startswith(str(MEDIA)) and str(where) != str(LIST):
        raise OSError(28, 'No space left on device')
    real_replace(where, *a, **k)


fresh()
stem = spoiled('x', B, moved(B, 6))
run(at=(3, 23, 0))
was = path(stem).read_bytes()
job.replace = full
code, log, out = run('--trial', '1', at=NOON)
job.replace = real_replace
check('the disk is full: a [WARN], and the old file stays', '[WARN]' in log and '[ERROR]' not in log and path(stem).read_bytes() == was, log)
stem, was = two()
new = path(stem).read_bytes()
job.replace = full
code, log, out = run('--back', at=(5, 12, 0))
job.replace = real_replace
check('the disk is full during --back: it says so, and nothing is lost', code == 1 and '[WARN]' in log and '[ERROR]' not in log and path(stem).read_bytes() == new and (KEPT / (stem + '.de.srt')).exists(), log)
run('--back', at=(5, 13, 0))
check('and the next --back does it', path(stem).read_bytes() == was)
stem, was = two()
REPAIRS.write_text('{"files"')
code, log, out = run(at=(4, 23, 0))
check('a damaged record is a [WARN], and nothing is deleted', '[WARN]' in log and '[ERROR]' not in log and (KEPT / (stem + '.de.srt')).exists(), log)
check('the record is for root only', stat.S_IMODE(REPAIRS.stat().st_mode) == 0o600 if REPAIRS.exists() else True)
fresh()
stem = spoiled('x', B, moved(B, 6))
os.chmod(path(stem), 0o640)
run(at=(3, 23, 0))
run('--trial', '1', at=NOON)
check('the new file has the rights of the old one', stat.S_IMODE(path(stem).stat().st_mode) == 0o640 and share(stem, B) >= .95)
check('no half file is left anywhere', not list(MEDIA.rglob('*.part')))

shutil.rmtree(SCRATCH)
print('%d failed' % failures if failures else 'All checks passed')
sys.exit(1 if failures else 0)
