#!/usr/bin/env python3
"""Subtitle check harness

Runs host/subtitle-check.py on a made-up library in a scratch folder. Its subtitles are made from one
random talk per film, with every fault the check knows; a stand-in for docker plays the sound of that
talk, and a database has the form of Bazarr's. Needs no root, no Docker and no network. Exits 1 on a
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
import sqlite3
import stat
import sys
import tempfile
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


# Plays a film: a loud tenth of a second where somebody speaks, with noise of changing strength under it.
DOCKER = r'''#!/usr/bin/env python3
import json, os, random, sys
here = os.path.dirname(os.path.abspath(__file__))
args = sys.argv[1:]
open(here + '/calls', 'a').write(json.dumps(args) + '\n')
if os.path.exists(here + '/down'):
    sys.exit(1)
if args[-1] == 'true':
    sys.exit(0)
film = args[args.index('-i') + 1]
assert film.startswith('/data/media/')
start, long = int(args[args.index('-ss') + 1]), int(args[args.index('-t') + 1])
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
check('a wrong argument is refused', run('--on')[0] == 64)
with open(job.LOCKFILE, 'w') as held:
    job.fcntl.flock(held, job.fcntl.LOCK_EX)
    code, log, out = run(at=(15, 23, 0))
check('two runs never work at the same time', code == 0 and not log, log)

shutil.rmtree(SCRATCH)
print('%d failed' % failures if failures else 'All checks passed')
sys.exit(1 if failures else 0)
