#!/usr/bin/env python3

# -------------------------------------------------------
# Subtitle check
#
# A subtitle file made for another version of an episode comes too early or too late, and Bazarr
# marks it as done all the same. This job, from cron at 23:00, finds such files:
#   - it compares the English with the German file of an episode or a film, in three parts and at
#     the usual speeds. Two files that fit each other are taken as right;
#   - where they do not fit, a file Bazarr took out of the film itself is right. Otherwise three
#     pieces of sound of 4 minutes tell which one is wrong;
#   - where there is only one of the two languages, it compares that file with the sound.
# Each file is looked at once, and again when it or the film has changed.
#
# It changes no subtitle. What does not fit goes into a list with titles on the media disk. The log
# holds numbers only. A disk or an app that is not there is a [WARN]; an [ERROR], which pages, means
# this job cannot work. It stops at 02:30, works on one file at a time with the lowest priority, and
# goes on the next night. scripts/ci/subtitle-check-test.py tests it.
#
#   sudo /srv/jelly-stack/host/subtitle-check.py           # what cron runs
#   sudo /srv/jelly-stack/host/subtitle-check.py --look    # show how far it is, change nothing
# -------------------------------------------------------

import array
import collections
import datetime
import fcntl
import json
import math
import operator
import os
import re
import sqlite3
import subprocess
import sys
import time

# Without spaces: scripts/check-consistency.sh reads this line in every host script.
LOGFILE="/var/log/subtitle-check.log"
# An unfinished install of a release: every job stands still meanwhile.
TRANSACTION = '/var/lib/jelly-stack/transaction'
# What it found so far, with the names of the files: readable by root only.
STATEDIR = '/var/lib/jelly-stack/subtitle-check'
LOCKFILE = '/run/subtitle-check.lock'
MEDIA = '/mnt/media'
FOLDERS = ('Series', 'Movies')
LISTFILE = MEDIA + '/Review/subtitles-that-do-not-fit.txt'
BAZARR_DB = '/srv/jelly-stack/bazarr/db/bazarr.db'
# Bazarr's container brings ffmpeg and sees the media disk here.
INSIDE = '/data/media'

FROM, UNTIL = datetime.time(23, 0), datetime.time(2, 30)
MIN_AGE = 86400         # seconds; younger files may still be worked on
SAVE_EVERY = 60         # seconds
METHOD = 1              # a higher number has everything looked at again

# All times below are in tenths of a second.
REACH = 600             # how far a file may be off to be found
PIECE = 2400            # one piece of sound
NEAR = 7                # what nobody notices
FITS = 10
# How alike two rows must be (HEIGHT), and how much more than at any other place (LEAD). Measured on
# real files: 184 good pairs all fit, and none of 551 pairs of different episodes did.
HEIGHT, LEAD = .30, .10
# The same against the sound, for the three pieces together and for one alone. Of 600 pairings with
# the sound of another film the best reached .11 and .05 together, and .10 as the lead of one piece.
ALL_HEIGHT, ALL_LEAD = .10, .055
ONE_HEIGHT, ONE_LEAD = .15, .11
FEW = 30                # lines; fewer say nothing
SPEEDS = (25 / 23.976, 23.976 / 25, 25 / 24, 24 / 25)

VIDEO = ('.mkv', '.mp4', '.m4v', '.avi', '.ts')
SUBTITLE = re.compile(r'(.+)\.(en|de)(?:\.(?:hi|sdh|cc))?\.srt')
LINE = re.compile(rb'(\d{1,2}):(\d\d):(\d\d)[,.](\d{1,3})[ \t]{0,9}-->[ \t]{0,9}(\d{1,2}):(\d\d):(\d\d)[,.](\d{1,3})')
LANGUAGE = {'en': 'English', 'de': 'German'}

now = datetime.datetime.now
Place = collections.namedtuple('Place', 'offset height lead')


class NoSound(Exception):
    """The sound of this film cannot be read."""


class BazarrDown(Exception):
    """Bazarr's container does not run, so no sound can be read."""


# --- comparing: a file becomes a row of bits, one for each tenth of a second, 1 while a line shows ---

def read_lines(path):
    """The start and end of each line of a subtitle file."""
    with open(path, 'rb') as f:
        text = f.read(5_000_000)
    if text[:2] in (b'\xff\xfe', b'\xfe\xff'):
        text = text.decode('utf-16', 'replace').encode()
    found = []
    for m in LINE.finditer(text):
        h, mi, s, ms, h2, mi2, s2, ms2 = m.groups()
        start = (int(h) * 3600 + int(mi) * 60 + int(s)) * 10 + int(ms.ljust(3, b'0')) / 100
        end = (int(h2) * 3600 + int(mi2) * 60 + int(s2)) * 10 + int(ms2.ljust(3, b'0')) / 100
        if 0 < end - start < 200:       # a line of 20 seconds is no speech
            found.append((start, end))
    return found


def row(lines, speed=1.0):
    marks = bytearray(b'0') * (int(max(end for _, end in lines) * speed) + 1)
    for start, end in lines:
        i, j = int(start * speed), int(end * speed)
        marks[i:j] = b'1' * (j - i)
    marks.reverse()
    return int(marks, 2), len(marks)


def alike(a, b, length):
    """How alike two rows are, for each place of b. b begins REACH earlier than a, so the middle one is 'not moved'."""
    mask = (1 << length) - 1
    a &= mask
    ones = a.bit_count()
    found = []
    for k in range(2 * REACH + 1):
        there = (b >> k) & mask
        n = there.bit_count()
        spread = ones * (length - ones) * n * (length - n)
        found.append(((a & there).bit_count() * length - ones * n) / math.sqrt(spread) if spread else 0.0)
    return found


def best(values):
    top = max(range(len(values)), key=values.__getitem__)
    others = max(v for k, v in enumerate(values) if abs(k - top) > 20)
    return Place(top - REACH, values[top], values[top] - others)


def is_sure(place, height=HEIGHT, lead=LEAD):
    return place.height >= height and place.lead >= lead


def compare(english, german):
    """How two files fit: ('fit', 'shift', 'speed', 'breaks' or 'unclear') and how much later the German one is."""
    if min(len(english), len(german)) < FEW:
        return 'unclear', []
    a, end_a = row(english)

    def places(speed):
        b, end_b = row(german, speed)
        end = min(end_a, end_b)
        cuts = [end * i // 3 for i in range(4)]
        return [best(alike(a >> lo, (b << REACH) >> lo, hi - lo)) for lo, hi in zip(cuts, cuts[1:])]

    found, speed = places(1.0), 1.0
    if not all(map(is_sure, found)):
        total = sum(p.height for p in found)
        for other in SPEEDS:
            tried = places(other)
            if sum(p.height for p in tried) >= total + .3 and sum(map(is_sure, tried)) >= 2:
                found, speed, total = tried, other, sum(p.height for p in tried)
    offsets = [p.offset for p in found if is_sure(p)]
    if len(offsets) < 2:
        return 'unclear', []
    if speed != 1.0:
        return 'speed', offsets
    if max(map(abs, offsets)) <= FITS:
        return 'fit', offsets
    return 'shift' if max(offsets) - min(offsets) <= NEAR else 'breaks', offsets


# --- the sound ---

def loud(samples):
    """A row from 8,000 samples a second: 1 where it is louder than it mostly is in the 20 seconds around."""
    power = [sum(map(operator.mul, samples[i:i + 800], samples[i:i + 800])) for i in range(0, len(samples) - 799, 800)]
    bits = 0
    for i, p in enumerate(power):
        around = sorted(power[max(0, i - 100):i + 100])
        if p > around[len(around) * 6 // 10]:
            bits |= 1 << i
    return bits, len(power)


def bazarr_runs():
    try:
        return subprocess.run(['docker', 'exec', '--user', 'nobody', 'bazarr', 'true'], stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def read_sound(film, start):
    inside = INSIDE + film[len(MEDIA):]
    try:
        r = subprocess.run(['docker', 'exec', '--user', 'nobody', 'bazarr', 'timeout', '100', 'nice', '-n', '19', 'ionice', '-c3',
                            'ffmpeg', '-nostdin', '-v', 'quiet', '-ss', str(start // 10), '-t', str(PIECE // 10), '-i', inside,
                            '-map', '0:a:0', '-ac', '1', '-af', 'highpass=f=250,lowpass=f=3000', '-ar', '8000', '-f', 's16le', '-'],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=120)
    except (OSError, subprocess.SubprocessError):
        raise (NoSound if bazarr_runs() else BazarrDown) from None
    samples = array.array('h', r.stdout[:len(r.stdout) // 2 * 2])
    if r.returncode or len(samples) < PIECE * 800 // 2:
        raise NoSound if bazarr_runs() else BazarrDown
    return samples


def with_sound(film, files):
    """For each file its place in the three pieces of sound together, and in each of them."""
    end = min(max(e for _, e in lines) for lines in files.values())
    rows = {lang: row(lines)[0] << REACH for lang, lines in files.items()}
    pieces = {lang: [] for lang in files}
    for i in range(3):
        start = max(int(end * (2 * i + 1) / 6) - PIECE // 2, 0) // 10 * 10
        heard, length = loud(read_sound(film, start))
        for lang in files:
            pieces[lang].append(alike(heard, rows[lang] >> start, length))
    return {lang: (best([sum(v) / 3 for v in zip(*three)]), [best(v) for v in three]) for lang, three in pieces.items()}


def judge(places, others=()):
    """One file against the sound: 'right', 'wrong' or 'unclear', and how much later than the sound its parts are."""
    def is_right(together, pieces):
        far = [p for p in pieces if is_sure(p, ONE_HEIGHT, ONE_LEAD) and abs(p.offset) > FITS]
        return is_sure(together, ALL_HEIGHT, ALL_LEAD) and abs(together.offset) <= FITS and not far

    together, pieces = places
    late = [p.offset for p in pieces if is_sure(p, ONE_HEIGHT, ONE_LEAD)]
    if is_right(*places):
        return 'right', late
    # At home somewhere else; or nowhere, where the other language proves that the speech can be heard.
    if is_sure(together, ALL_HEIGHT, ALL_LEAD) or late or any(is_right(*other) for other in others):
        return 'wrong', late or ([together.offset] if is_sure(together, ALL_HEIGHT, ALL_LEAD) else [])
    return 'unclear', late


# --- the run ---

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


class Job:
    def __init__(self, look):
        self.look = look
        self.state = {}         # name of the film without its ending -> what was found
        self.saved = time.monotonic()
        self.until = datetime.datetime.combine(now().date(), UNTIL)
        if now().time() >= UNTIL:
            self.until += datetime.timedelta(days=1)
        self.new = 0

    def say(self, level, text):
        line = '[%s] [%s] %s' % (level, now().strftime('%Y-%m-%d %H:%M:%S'), text)
        if self.look or sys.stdout.isatty():
            print(line)
        if not self.look:
            write_log(line)

    def load(self):
        try:
            with open(STATEDIR + '/state.json') as f:
                data = json.load(f)
            if data['method'] == METHOD:
                self.state = data['files']
        except FileNotFoundError:
            pass
        except (ValueError, KeyError, TypeError):
            self.say('WARN', 'What was found before cannot be read; everything is looked at again.')

    def save(self):
        if not self.look:
            replace(STATEDIR + '/state.json', json.dumps({'method': METHOD, 'files': self.state}), 0o600)
        self.saved = time.monotonic()

    def time_is_up(self):
        return now() >= self.until or os.path.exists(TRANSACTION)

    def library(self):
        """Every film with an English or German subtitle file: its name, its files and what tells a change."""
        found = {}

        def broken(error):
            if not isinstance(error, FileNotFoundError):    # a folder that was renamed just now
                raise error

        for top in FOLDERS:
            for folder, _, names in os.walk('%s/%s' % (MEDIA, top), onerror=broken):
                films, texts = {}, {}
                for name in sorted(names):
                    stem, ending = os.path.splitext(name)
                    m = SUBTITLE.fullmatch(name)
                    if ending.lower() in VIDEO:
                        films[stem] = name
                    elif m:
                        # 'x.en.srt' before 'x.en.hi.srt'.
                        texts.setdefault(m[1], {}).setdefault(m[2], []).append(name)
                for stem, langs in texts.items():
                    if stem not in films:
                        continue
                    files = {lang: '%s/%s' % (folder, min(n, key=len)) for lang, n in langs.items()}
                    files['film'] = '%s/%s' % (folder, films[stem])
                    try:
                        stats = {k: os.stat(p) for k, p in files.items()}
                    except FileNotFoundError:
                        continue        # renamed or replaced just now
                    found[('%s/%s' % (folder, stem))[len(MEDIA) + 1:]] = (
                        files, {k: [s.st_size, int(s.st_mtime)] for k, s in stats.items()})
        return found

    def from_the_film(self):
        """The subtitle files Bazarr took out of the film itself, as (name, language)."""
        taken = set()
        try:
            db = sqlite3.connect('file:%s?mode=ro' % BAZARR_DB, uri=True, timeout=30)
            try:
                for history, films, number in (('table_history', 'table_episodes', 'sonarrEpisodeId'),
                                               ('table_history_movie', 'table_movies', 'radarrId')):
                    newest = {}
                    for i, lang, source in db.execute(
                            'select %s, language, provider from %s where action in (1, 2, 3, 4, 6) order by id' % (number, history)):
                        newest[i, (lang or '')[:2]] = source
                    for i, path in db.execute('select %s, path from %s' % (number, films)):
                        for lang in LANGUAGE:
                            if newest.get((i, lang)) == 'embeddedsubtitles' and path.startswith(INSIDE + '/'):
                                taken.add((os.path.splitext(path[len(INSIDE) + 1:])[0], lang))
            finally:
                db.close()
        except sqlite3.Error:
            self.say('WARN', "Bazarr's database cannot be read; tonight the sound alone tells which file is right.")
        return taken

    def check(self, files, taken):
        """What is wrong with the subtitles of one film."""
        langs = [lang for lang in LANGUAGE if lang in files]
        lines = {lang: read_lines(files[lang]) for lang in langs}
        few = [lang for lang in langs if len(lines[lang]) < FEW]
        kind, late = 'alone', []
        if len(langs) == 2:
            kind, late = compare(lines['en'], lines['de'])
            if kind == 'fit':
                return {'kind': 'fit', 'wrong': []}
            if kind != 'unclear' and len(taken) == 1:
                return {'kind': kind, 'late': late, 'wrong': [lang for lang in langs if lang not in taken]}
        result = {'kind': kind, 'late': late, 'wrong': [], 'unclear': few}
        heard = {lang: lines[lang] for lang in langs if lang not in few}
        if heard:
            places = with_sound(files['film'], heard)
            for lang in heard:
                verdict, late = judge(places[lang], [places[other] for other in heard if other != lang])
                if verdict != 'right':
                    result[verdict].append(lang)
                if verdict == 'wrong':
                    result.setdefault('by sound', {})[lang] = late
        return result

    def step(self, name, files, marks, taken):
        old = self.state.get(name, {})
        entry = {'marks': marks}
        try:
            entry.update(self.check(files, taken))
        except NoSound:
            tries = old.get('tries', 0) + 1 if old.get('marks') == marks else 1
            entry.update({'kind': 'no sound', 'wrong': [], 'tries': tries})
        except FileNotFoundError:
            return              # renamed or replaced just now
        self.state[name] = entry
        self.new += 1

    def run(self):
        for folder in FOLDERS:
            if not os.path.isdir('%s/%s' % (MEDIA, folder)):
                self.say('WARN', 'The media disk is not there; nothing was looked at.')
                return
        self.load()
        found = self.library()
        self.state = {name: entry for name, entry in self.state.items() if name in found}

        def is_done(name, marks):
            old = self.state.get(name)
            return old and old['marks'] == marks and not 0 < old.get('tries', 0) < 3

        yesterday = time.time() - MIN_AGE
        todo = [n for n, (_, marks) in found.items() if not is_done(n, marks) and max(t for _, t in marks.values()) < yesterday]
        # Both languages first, then the newest.
        todo.sort(key=lambda n: (len(found[n][0]), max(t for _, t in found[n][1].values())), reverse=True)
        if self.look:
            self.report(len(todo))
            return
        taken = self.from_the_film() if todo else set()
        left = len(todo)
        for name in todo:
            if self.time_is_up():
                break
            files, marks = found[name]
            try:
                self.step(name, files, marks, {lang for lang in LANGUAGE if (name, lang) in taken})
            except BazarrDown:
                self.say('WARN', "Bazarr's container does not run, so no sound can be read. It goes on the next night.")
                break
            left -= 1
            if time.monotonic() - self.saved > SAVE_EVERY:
                self.save()
        self.save()
        self.write_list()
        self.report(left)

    def report(self, left):
        kinds = collections.Counter(e['kind'] for e in self.state.values())
        wrong = [e for e in self.state.values() if e['wrong']]
        self.say('INFO', '%s: %d looked at now, %d in all, %d left. Both languages: %d fit, %d with one shift, %d with several, '
                         '%d with another speed, %d not comparable. One language: %d. Wrong: %d English, %d German, %d of these films have '
                         'both wrong. Unclear: %d. No sound: %d.' % (
                             'So far' if self.look else 'Run finished', self.new, len(self.state), left,
                             kinds['fit'], kinds['shift'], kinds['breaks'], kinds['speed'], kinds['unclear'], kinds['alone'], sum('en' in e['wrong'] for e in wrong), sum('de' in e['wrong'] for e in wrong),
                             sum(len(e['wrong']) == 2 for e in wrong), sum(bool(e.get('unclear')) for e in self.state.values()),
                             kinds['no sound']))

    def write_list(self):
        text = ['Subtitles that do not fit, as of %s.' % now().strftime('%Y-%m-%d'),
                'Written by the nightly subtitle check. Nothing was changed.',
                'The numbers are seconds for the parts of the film: + is too late, - is too early.', '']
        for name, e in sorted(self.state.items()):
            if e['wrong']:
                text.append(name)
                text += ['    %s: %s' % (LANGUAGE[lang], describe(e, lang)) for lang in e['wrong']]
        if len(text) == 4:
            text.append('None.')
        folder = os.path.dirname(LISTFILE)
        owner = os.stat('%s/%s' % (MEDIA, FOLDERS[0]))
        try:
            if not os.path.isdir(folder):
                os.mkdir(folder, 0o775)
                os.chown(folder, owner.st_uid, owner.st_gid)
            replace(LISTFILE, '\n'.join(text) + '\n', 0o664, owner)
        except OSError as e:
            self.say('WARN', 'The list on the media disk could not be written (%s).' % type(e).__name__)


def describe(entry, lang):
    kind = {'shift': 'the whole file is off', 'breaks': 'the parts are off by different amounts', 'speed': 'made for another speed',
            'unclear': 'may belong to another version', 'alone': 'does not fit the sound'}[entry['kind']]
    late, other = entry.get('by sound', {}).get(lang), 'the sound'
    if not late and entry.get('late'):
        late, other = [o if lang == 'de' else -o for o in entry['late']], LANGUAGE['en' if lang == 'de' else 'de']
    if not late:
        return kind
    return '%s: %s against %s' % (kind, ', '.join('%+.1f' % (o / 10) for o in late), other)


def main(args):
    if args not in ([], ['--look']):
        print('Usage: subtitle-check.py [--look]', file=sys.stderr)
        return 64
    look = bool(args)
    try:
        if not look:
            os.makedirs(STATEDIR, mode=0o700, exist_ok=True)
            if UNTIL <= now().time() < FROM:
                print('It works from %s to %s only.' % (FROM.strftime('%H:%M'), UNTIL.strftime('%H:%M')))
                return 0
        if os.path.exists(TRANSACTION):
            if look:
                print('A release is being installed, so a run would do nothing now.')
            return 0
        if look:
            Job(look).run()
            return 0
        with open(LOCKFILE, 'w') as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return 0
            Job(look).run()
        return 0
    except Exception as e:
        # Never the text of an unforeseen error: it could hold a title.
        if isinstance(e, PermissionError):
            text = 'it needs root'
        else:
            trace = e.__traceback__
            while trace.tb_next and trace.tb_next.tb_frame.f_code.co_filename == __file__:
                trace = trace.tb_next
            text = '%s in line %d' % (type(e).__name__, trace.tb_lineno)
        line = '[ERROR] [%s] subtitle-check cannot work: %s.' % (now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line, file=sys.stderr)
        if not look:
            try:
                write_log(line)
            except OSError:
                pass
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
