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
# What does not fit goes into a list with titles on the media disk. The log holds numbers only. A
# disk or an app that is not there is a [WARN]; an [ERROR], which pages, means this job cannot work.
# It stops at 02:30, works on one file at a time with the lowest priority, and goes on the next night.
#
# It can also repair such a file, once you switch that on. It fits a copy to the other language, with
# the program that Bazarr brings, or to the sound alone. Only a copy that then fits the sound at 17
# places replaces the file, and only the times in it change. The old file is kept for KEEP_OLD days.
# scripts/ci/subtitle-check-test.py tests it all (docs/subtitle-check.md).
#
#   sudo /srv/jelly-stack/host/subtitle-check.py               # what cron runs
#   sudo /srv/jelly-stack/host/subtitle-check.py --look        # show how far it is, change nothing
#   sudo /srv/jelly-stack/host/subtitle-check.py --trial 10    # repair ten files now
#   sudo /srv/jelly-stack/host/subtitle-check.py --status      # the files of the last trial or night
#   sudo /srv/jelly-stack/host/subtitle-check.py --on          # from now on repair every night
#   sudo /srv/jelly-stack/host/subtitle-check.py --off         # no longer
#   sudo /srv/jelly-stack/host/subtitle-check.py --back        # off, and every kept old file back
# --sound-trial 10, --sound-on and --sound-off are the same for the repair by the sound alone.
# -------------------------------------------------------

import array
import collections
import datetime
import errno
import fcntl
import hashlib
import json
import math
import operator
import os
import re
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import threading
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

# --- the repair ---
# While one of these is held, an image is written or an update runs, and no trial goes on.
OTHERS = ('/run/image-backup.lock', '/var/lock/jelly-stack-docker.lock')
PAUSE = 5               # seconds between twelve looks at them
DAY = datetime.time(6, 30), datetime.time(22, 45)   # when a trial may work
LAST_REPAIR = datetime.time(2, 15)                  # none begins later in a night
TRIAL_MINUTES = 90
SETTLED = 8 * 86400     # seconds; Bazarr looks for a better file for 7 days
KEEP_OLD = 2            # days
FIRST_NIGHTS, NIGHTLY = 10, 40      # files in each of the first two nights, and in the later ones
HANGS = 660             # seconds until the program or the sound of one film is given up
# Measured on 60 films at nine places: a file is right when three of them surely say so. For the sound
# alone it takes five, and at most four parts: none of 323 files of other films came through.
SURE, SURE_BY_SOUND, PARTS = 3, 5, 4
STEP, JUMP = 300, 1.2   # a look at the sound every 30 seconds, and what another offset costs there
DISK = (errno.ENOSPC, errno.EDQUOT, errno.EROFS, errno.EIO, errno.ENODEV, errno.ESTALE)     # not about one file
FFSUBSYNC = 'import sys; from ffsubsync import main; sys.exit(main())'

VIDEO = ('.mkv', '.mp4', '.m4v', '.avi', '.ts')
SUBTITLE = re.compile(r'(.+)\.(en|de)(?:\.(?:hi|sdh|cc))?\.srt')
LINE = re.compile(rb'(\d{1,2}):(\d\d):(\d\d)[,.](\d{1,3})[ \t]{0,9}-->[ \t]{0,9}(\d{1,2}):(\d\d):(\d\d)[,.](\d{1,3})')
LANGUAGE = {'en': 'English', 'de': 'German'}
UTF_16 = (b'\xff\xfe', b'\xfe\xff')
LARGEST = 5_000_000     # bytes of a subtitle file

now = datetime.datetime.now
Place = collections.namedtuple('Place', 'offset height lead')
# A file against the sound at 17 places: how many of nine are sure and right; the sure ones that are off; whether each
# third of the film has a sure and right one; the nine together; and (begin, size, Place) of each.
Heard = collections.namedtuple('Heard', 'right off thirds together places')


class NoSound(Exception):
    """The sound of this film cannot be read."""


class BazarrDown(Exception):
    """Bazarr's container does not run, so no sound can be read."""


# --- comparing: a file becomes a row of bits, one for each tenth of a second, 1 while a line shows ---

def stamps(text):
    """Each line's place in the text, its start and its end."""
    found = []
    for m in LINE.finditer(text):
        h, mi, s, ms, h2, mi2, s2, ms2 = m.groups()
        found.append((m, (int(h) * 3600 + int(mi) * 60 + int(s)) * 10 + int(ms.ljust(3, b'0')) / 100,
                      (int(h2) * 3600 + int(mi2) * 60 + int(s2)) * 10 + int(ms2.ljust(3, b'0')) / 100))
    return found


def is_line(start, end):
    return 0 < end - start < 200        # a line of 20 seconds is no speech


def read_lines(path):
    """The start and end of each line of a subtitle file."""
    with open(path, 'rb') as f:
        text = f.read(LARGEST)
    if text[:2] in UTF_16:
        text = text.decode('utf-16', 'replace').encode()
    return [(start, end) for _, start, end in stamps(text) if is_line(start, end)]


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

def powers(samples):
    """One number for each tenth of a second, from 8,000 samples a second."""
    return [sum(map(operator.mul, samples[i:i + 800], samples[i:i + 800])) for i in range(0, len(samples) - 799, 800)]


def loud(power):
    """A row: 1 where it is louder than it mostly is in the 20 seconds around."""
    bits = 0
    for i, p in enumerate(power):
        around = sorted(power[max(0, i - 100):i + 100])
        if p > around[len(around) * 6 // 10]:
            bits |= 1 << i
    return bits, len(power)


def bazarr_runs():
    try:
        return subprocess.run(['docker', 'exec', '--user', 'nobody', 'bazarr', 'true'], stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60, start_new_session=True).returncode == 0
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


def whole_sound(film):
    """The row of a whole film. The sound itself is never all in the memory."""
    try:
        # In a session of its own, so that Ctrl-C ends the trial and not this.
        p = subprocess.Popen(['docker', 'exec', '--user', 'nobody', 'bazarr', 'timeout', str(HANGS - 20), 'nice', '-n', '19', 'ionice', '-c3',
                              'ffmpeg', '-nostdin', '-v', 'quiet', '-vn', '-sn', '-i', INSIDE + film[len(MEDIA):],
                              '-map', '0:a:0', '-ac', '1', '-af', 'highpass=f=250,lowpass=f=3000', '-ar', '8000', '-f', 's16le', '-'],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        raise BazarrDown from None
    clock = threading.Timer(HANGS, p.kill)
    clock.start()
    power = []
    try:
        while minute := p.stdout.read(960_000):
            power += powers(array.array('h', minute[:len(minute) // 2 * 2]))
        code = p.wait()
    finally:
        clock.cancel()
        p.kill()
        p.stdout.close()
        p.wait()
    if code or len(power) < PIECE:
        raise NoSound if bazarr_runs() else BazarrDown
    return loud(power)


def measure(sound, lines):
    """One file against the whole sound."""
    heard, length = sound
    end = min(max(e for _, e in lines), length)
    late = row(lines)[0] << REACH
    curves, places = [], []
    for i in range(1, 18):
        a = max(int(end * i / 18) - PIECE // 2, 0)
        size = min(PIECE, length - a)
        curves.append(alike(heard >> a, late >> a, size))
        places.append((a, size, best(curves[-1])))
    sure = [is_sure(p, ONE_HEIGHT, ONE_LEAD) for _, _, p in places]
    right = [s and abs(p.offset) <= FITS for s, (_, _, p) in zip(sure, places)]
    # The odd ones are the nine that the limits were measured with; those between them can only say no.
    return Heard(sum(right[::2]), [p for s, r, (_, _, p) in zip(sure, right, places) if s and not r],
                 all(map(any, (right[:6], right[6:11], right[11:]))), best([sum(v) / 9 for v in zip(*curves[::2])]), places)


def is_good(heard, sure=SURE):
    return heard.right >= sure and not heard.off and abs(heard.together.offset) <= FITS and heard.together.lead >= ALL_LEAD


def by_sound(sound, lines):
    """The lines moved to where the speech is, and in how many parts: the path through the film along which file and
    sound are most alike, where each change of the offset has its price."""
    heard, length = sound
    late, places = row(lines)[0] << REACH, range(2 * REACH + 1)
    middles, back, total = [], [], None
    for a in range(0, max(length - PIECE, 1), STEP):
        middles.append(a + PIECE // 2)
        curve = alike(heard >> a, late >> a, PIECE)
        if total:
            top = max(places, key=total.__getitem__)
            floor = total[top] - JUMP
            back.append([k if v >= floor else top for k, v in enumerate(total)])
            curve = [max(v, floor) + c for v, c in zip(total, curve)]
        total = curve
    at = [max(places, key=total.__getitem__)]
    for step in reversed(back):
        at.append(step[at[-1]])
    offsets = [k - REACH for k in reversed(at)]
    moved = []
    for start, end in lines:
        o = offsets[min(range(len(middles)), key=lambda i: abs(middles[i] - start + offsets[i]))]
        moved.append((start - o, end - o))
    return moved, 1 + sum(a != b for a, b in zip(offsets, offsets[1:]))


# --- the program that Bazarr brings ---

def bazarr_python(code, *args, given=b''):
    """Runs CODE in Bazarr's container with the programs of its image. Gives the output, or None."""
    try:
        r = subprocess.run(['docker', 'exec', '-i', '--user', 'nobody', '-e', 'PYTHONPATH=/app/bin/libs', '-e', 'HOME=/tmp', 'bazarr',
                            'timeout', str(HANGS - 20), 'nice', '-n', '19', 'ionice', '-c3', 'python3', '-c', code, *args],
                           input=given, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=HANGS, start_new_session=True)
    except (OSError, subprocess.SubprocessError):
        return None
    return None if r.returncode else r.stdout


def stamp(tenths, point=b','):
    ms = max(round(tenths * 100), 0)
    return b'%02d:%02d:%02d%s%03d' % (ms // 3600000, ms // 60000 % 60, ms // 1000 % 60, point, ms % 1000)


def numbered(lines):
    """A subtitle file whose words are the numbers of its lines."""
    return b''.join(b'%d\n%s --> %s\n%d\n\n' % (i + 1, stamp(a), stamp(b), i) for i, (a, b) in enumerate(lines))


def by_other(reference, lines, options):
    """The lines as the program fits them to another file; None when one is missing. It gets no words, only numbers, so
    nothing it does with a text or its order matters."""
    text = bazarr_python(FFSUBSYNC, INSIDE + reference[len(MEDIA):], *options, given=numbered(lines))
    found = {}
    for m, start, end in stamps(text or b''):
        number = re.match(rb'[^\n]{0,80}\n(\d{1,6})\r?(?:\n|$)', text[m.end():m.end() + 100])
        if number and end > start:
            found[int(number[1])] = (start, end)
    return [found[i] for i in range(len(lines))] if set(found) == set(range(len(lines))) else None


def rewritten(text, new):
    """The same bytes with other times: NEW holds those of the lines that are speech, the others move with the one before."""
    out, at, new, move = [], 0, iter(new), None
    old = stamps(text)
    for m, start, end in old:
        if is_line(start, end):
            a, b = next(new)
            move = a - start
        else:
            a, b = start + (move or 0), end + (move or 0)
        point = text[m.start(4) - 1:m.start(4)]
        a = max(a, 0)
        out += text[at:m.start(1)], stamp(a, point), text[m.end(4):m.start(5)], stamp(max(b, a + 1), point)
        at = m.end(8)
    return b''.join(out) + text[at:]


def with_sound(film, files):
    """For each file its place in the three pieces of sound together, and in each of them."""
    end = min(max(e for _, e in lines) for lines in files.values())
    rows = {lang: row(lines)[0] << REACH for lang, lines in files.items()}
    pieces = {lang: [] for lang in files}
    for i in range(3):
        start = max(int(end * (2 * i + 1) / 6) - PIECE // 2, 0) // 10 * 10
        heard, length = loud(powers(read_sound(film, start)))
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
    part = os.path.dirname(path) + '/.subtitle-check.part'      # short: the name of a film may have all 255 bytes
    if os.path.lexists(part):
        os.remove(part)
    try:
        with open(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode), 'wb') as f:
            f.write(text if isinstance(text, bytes) else text.encode('utf-8', 'replace'))
            if like:
                os.fchown(f.fileno(), like.st_uid, like.st_gid)
                os.fchmod(f.fileno(), mode)
            f.flush()
            os.fsync(f.fileno())
        os.replace(part, path)
    except OSError:
        if os.path.lexists(part):
            os.remove(part)
        raise


def tell(text):
    """For the terminal. One that is gone must not end the work in the middle."""
    try:
        print(text, flush=True)
    except OSError:
        sys.stdout = open(os.devnull, 'w')


def digest(path):
    """The hash of a plain file, or None."""
    try:
        if not stat.S_ISREG(os.lstat(path).st_mode):
            return None
        with open(path, 'rb') as f:
            return hashlib.sha256(f.read()).hexdigest()
    except OSError:
        return None


def others_at_work():
    """Whether an image is written or an update runs. The watchdogs of host/cron.d/jelly-stack hold the same lock for a
    moment every few minutes, so it counts only when it is held for a minute."""
    for _ in range(12):
        if not is_held():
            return False
        time.sleep(PAUSE)
    return is_held()


def is_held():
    """Only looks: to take the lock of the others, even for a moment, could turn them away."""
    try:
        with open('/proc/locks') as f:
            held = {line.split()[5] for line in f if 'FLOCK' in line and '->' not in line}
    except (OSError, IndexError):
        return False
    for path in OTHERS:
        try:
            s = os.stat(path)
        except OSError:
            continue
        if '%02x:%02x:%d' % (os.major(s.st_dev), os.minor(s.st_dev), s.st_ino) in held:
            return True
    return False


def media_there():
    return all(os.path.isdir('%s/%s' % (MEDIA, folder)) for folder in FOLDERS)


class Job:
    def __init__(self, look):
        self.look = look
        self.state = {}         # name of the film without its ending -> what was found
        self.saved = time.monotonic()
        self.until = datetime.datetime.combine(now().date(), UNTIL)
        if now().time() >= UNTIL:
            self.until += datetime.timedelta(days=1)
        self.new = 0
        self.stop = ''          # why a trial ends early
        self.tried = 0
        self.repairs = {'files': {}, 'last': [], 'nights': []}      # by the path of the subtitle file
        self.unknown = False    # the record of the repairs cannot be read

    def say(self, level, text):
        line = '[%s] [%s] %s' % (level, now().strftime('%Y-%m-%d %H:%M:%S'), text)
        if self.look or sys.stdout.isatty():
            tell(line)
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
        if not media_there():
            self.say('WARN', 'The media disk is not there; nothing was looked at.')
            return
        self.load()
        self.load_repairs()
        if not self.look:
            self.tend()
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
            self.report_repairs(found)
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
        else:
            self.repair_tonight(found)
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
                'Written by the nightly subtitle check.',
                'The numbers are seconds for the parts of the film: + is too late, - is too early.', '']
        for name, e in sorted(self.state.items()):
            if e['wrong']:
                text.append(name)
                text += ['    %s: %s%s' % (LANGUAGE[lang], describe(e, lang), self.why_not(name, e, lang)) for lang in e['wrong']]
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


    # --- the repair ---

    def load_repairs(self):
        try:
            with open(STATEDIR + '/repairs.json') as f:
                data = json.load(f)
            self.repairs = {k: data[k] for k in self.repairs}
        except FileNotFoundError:
            pass
        except (ValueError, KeyError, TypeError):
            # Without it nobody knows which old files are ours, so none is deleted and none is made.
            self.unknown = True
            self.say('WARN', 'The record of the repairs cannot be read. Nothing is repaired, put back or deleted.')

    def save_repairs(self):
        replace(STATEDIR + '/repairs.json', json.dumps(self.repairs), 0o600)

    def why_not(self, name, entry, lang):
        done = next((e for e in self.repairs['files'].values() if e['name'] == name and e['lang'] == lang and e['marks'] == entry['marks']), None)
        return {'failed': ' (could not be repaired)', 'back': ' (put back as it was)'}.get(done and done['result'], '')

    def drop_old(self, file):
        """Deletes an old file, unless somebody has changed it, and the folders that are empty then."""
        if digest(KEPT() + file) == self.repairs['files'][file]['old']:
            os.remove(KEPT() + file)
        folder = os.path.dirname(KEPT() + file)
        while len(folder) >= len(KEPT()) - 1:
            try:
                os.rmdir(folder)
            except OSError:
                break
            folder = os.path.dirname(folder)

    def tend(self):
        """Finishes what was cut off, looks at the repairs of the last night, and deletes old files that are due."""
        if self.unknown or not self.repairs['files']:
            return
        due = (now() - datetime.timedelta(days=KEEP_OLD)).isoformat()
        for file, e in list(self.repairs['files'].items()):
            try:
                if e['result'] == 'begun':
                    if digest(MEDIA + '/' + file) == e['new']:
                        e['result'] = 'done'
                    else:
                        self.drop_old(file)
                        del self.repairs['files'][file]
                        continue
                if e['result'] != 'done' or not e['kept']:
                    continue
                if 'later' not in e:
                    film = e['marks']['film']
                    try:
                        s = os.stat('%s/%s' % (MEDIA, e['film']))
                        same = [s.st_size, int(s.st_mtime)] == film
                    except OSError:
                        same = False
                    e['later'] = 'the file changed' if digest(MEDIA + '/' + file) != e['new'] else 'the same' if same else 'the film changed'
                if e['at'] < due:
                    self.drop_old(file)
                    e['kept'] = False
            except OSError as error:
                self.say('WARN', 'An old subtitle file could not be deleted (%s); the next night tries again.' % type(error).__name__)
                break
        self.save_repairs()

    def waiting(self, found, way):
        """The files that WAY could try, the most promising first: (name, language, path in MEDIA, the other file or None)."""
        settled, taken, rows = time.time() - SETTLED, self.from_the_film() if way == 'other' else set(), []
        for name, e in self.state.items():
            if not e['wrong'] or name not in found or found[name][1] != e['marks']:
                continue
            files, marks = found[name]
            for lang in e['wrong']:
                file, other = files[lang][len(MEDIA) + 1:], 'de' if lang == 'en' else 'en'
                old = self.repairs['files'].get(file)
                if marks[lang][1] > settled or old and old['marks'] == marks and (old['result'] != 'failed' or way in old['tried']):
                    continue
                own = (name, other) in taken
                if way == 'other' and (other not in files or other in e['wrong'] and not own):
                    continue
                rows.append(((own or other not in e.get('unclear', [])) and way == 'other', max(t for _, t in marks.values()), name, lang, own))
        rows.sort(key=lambda r: r[:2], reverse=True)
        return [r[2:] for r in rows]

    def fitted(self, files, lang, text, way, own):
        """The new times of one file, or None when no way gives any that stand the test."""
        old = [(a, b) for _, a, b in stamps(text) if is_line(a, b)]
        if text[:2] in UTF_16 or len(text) >= LARGEST or len(old) < FEW:
            return None
        if way == 'other':
            with_other = read_lines(files['de' if lang == 'en' else 'en'])
            if len(with_other) < FEW:
                return None
        sound = whole_sound(files['film'])
        before = measure(sound, old)
        if is_good(before) and before.thirds:
            return None             # it fits after all
        if way == 'sound':
            new, parts = by_sound(sound, old)
            tries = [new] if parts <= PARTS else []
        else:
            known = measure(sound, with_other)
            # It may be right at first and late afterwards, so each third of the film must say that it is right.
            if known.off or not own and not (is_good(known) and known.thirds):
                return None
            tries = (by_other(files['de' if lang == 'en' else 'en'], old, options) for options in (['--split-penalty', '10'], []))
        for new in tries:
            if new and self.stands(sound, old, new, before) and (is_good(measure(sound, new), SURE_BY_SOUND) if way == 'sound' else self.agrees(sound, new, with_other)):
                return new
        return None

    def agrees(self, sound, new, other):
        kind, late = compare(other, new)
        return kind == 'fit' and len(late) == 3 and not measure(sound, new).off

    def stands(self, sound, old, new, before):
        """Whether it moves anything at all, and nothing that surely fitted before."""
        moves = [b[0] - a[0] for a, b in zip(old, new)]
        if max(map(abs, moves)) <= NEAR:
            return False
        for a, size, place in before.places:
            if is_sure(place, ONE_HEIGHT, ONE_LEAD) and abs(place.offset) <= FITS:
                here = sorted(abs(m) for m, (start, _) in zip(moves, old) if a <= start < a + size)
                if here and here[len(here) // 2] > FITS:
                    return False
        return True

    def try_one(self, found, name, lang, own, way):
        """Tries one file. True when it was repaired."""
        files, marks = found[name]
        path = files[lang]
        file = path[len(MEDIA) + 1:]

        def unchanged():
            try:
                return all(stat.S_ISREG(s.st_mode) and [s.st_size, int(s.st_mtime)] == marks[k] for k, s in ((k, os.lstat(p)) for k, p in files.items()))
            except OSError:
                return False

        if not unchanged():
            return False
        like = os.lstat(path)
        with open(path, 'rb') as f:
            text = f.read()
        try:
            new = self.fitted(files, lang, text, way, own)
        except (NoSound, FileNotFoundError):
            new = None
        if way == 'other' and new is None and not bazarr_runs():
            raise BazarrDown
        if not unchanged():
            return False
        old = self.repairs['files'].get(file, {})
        ways = [w for w in old.get('tried', []) if old['marks'] == marks] + [way]
        entry = {'name': name, 'lang': lang, 'film': files['film'][len(MEDIA) + 1:], 'marks': marks, 'tried': ways, 'way': way,
                 'at': now().isoformat(), 'result': 'failed', 'kept': False}
        self.tried += 1
        if new is None:
            self.repairs['files'][file] = entry
            self.save_repairs()
            return False
        after = rewritten(text, new)
        times = [(a, b) for _, a, b in stamps(text) if is_line(a, b)]
        moved = [b[0] for a, b in zip(times, new) if abs(b[0] - a[0]) > FITS] or [b[0] for b in new]
        entry.update(result='begun', kept=True, old=hashlib.sha256(text).hexdigest(), new=hashlib.sha256(after).hexdigest(), time=like.st_mtime,
                     look=[int(moved[len(moved) * i // 6] / 10) for i in (1, 3, 5)])
        self.repairs['files'][file] = entry
        self.save_repairs()
        try:
            self.put(file, path, text, after, like)
        except OSError as error:
            if error.errno in DISK or digest(path) != entry['old']:
                raise
            # Something about this file alone. It is noted, so that it does not end every night for the others.
            self.say('WARN', 'One subtitle file could not be written (%s) and stays as it was.' % type(error).__name__)
            self.drop_old(file)
            entry.update(result='failed', kept=False)
            self.save_repairs()
            return False
        s = os.stat(path)
        entry.update(result='done', marks=dict(marks, **{lang: [s.st_size, int(s.st_mtime)]}))
        self.repairs['last'].append(file)
        self.save_repairs()
        state = self.state[name]
        state['wrong'] = [w for w in state['wrong'] if w != lang]
        self.save()
        return True

    def put(self, file, path, text, after, like):
        """Keeps the old file, then puts the new one in its place."""
        owner = os.stat('%s/%s' % (MEDIA, FOLDERS[0]))
        folder = MEDIA
        for part in os.path.dirname(KEPT()[len(MEDIA) + 1:] + file).split('/'):
            folder += '/' + part
            if not os.path.isdir(folder) or os.path.islink(folder):
                os.mkdir(folder, 0o775)
                os.chown(folder, owner.st_uid, owner.st_gid)
        mode = stat.S_IMODE(like.st_mode)
        replace(KEPT() + file, text, mode, like)
        replace(path, after, mode, like)

    def work(self, found, way, room, ends, series=None, after=lambda done: None):
        """Repairs up to ROOM files, until ENDS says why not to go on. With SERIES, one of each only. Gives how many."""
        done = 0
        if room <= 0 or self.unknown:
            return done
        rows = self.waiting(found, way)
        if rows and way == 'other' and bazarr_python('import ffsubsync') is None:
            if not bazarr_runs():
                raise BazarrDown
            self.say('WARN', "Bazarr's container no longer has the program that fits subtitles, so nothing can be repaired with it.")
            return done
        for name, lang, own in rows:
            self.stop = ends()
            if self.stop or done >= room:
                break
            if series is not None and name.split('/')[1] in series:
                continue
            before = self.tried
            if self.try_one(found, name, lang, own, way):
                done += 1
                if series is not None:
                    series.add(name.split('/')[1])
            if self.tried > before:
                after(done)
        return done

    def repair_tonight(self, found):
        ways = [way for way, name in (('other', 'repair-on'), ('sound', 'sound-on')) if os.path.exists('%s/%s' % (STATEDIR, name))]
        if not ways:
            return
        night, last = self.until.date().isoformat(), datetime.datetime.combine(self.until.date(), LAST_REPAIR)
        room = FIRST_NIGHTS if len([n for n in self.repairs['nights'] if n != night]) < 2 else NIGHTLY
        self.repairs['last'], done = [], 0
        try:
            for way in ways:
                done += self.work(found, way, room - done, lambda: 'late' if self.time_is_up() or now() >= last else '')
        except BazarrDown:
            self.say('WARN', "Bazarr's container does not run, so nothing can be repaired. It goes on the next night.")
        except OSError as error:
            self.say('WARN', 'A subtitle file could not be written (%s); the repair goes on the next night.' % type(error).__name__)
        if done and night not in self.repairs['nights']:
            self.repairs['nights'] = (self.repairs['nights'] + [night])[-3:]
        if not self.unknown:
            self.save_repairs()
        self.say('INFO', 'Repair: %d tried now, %d repaired.' % (self.tried, done))

    def trial(self, way, count):
        """Repairs COUNT files at once, by day, each of another series. Gives the exit code."""
        if not media_there():
            tell('The media disk is not there, so nothing can be repaired.')
            return 1
        self.load()
        self.load_repairs()
        if self.unknown:
            return 1
        self.tend()
        began, night = now(), datetime.datetime.combine(now().date(), DAY[1])

        def ends():
            if self.stop or os.path.exists(TRANSACTION):
                return self.stop or 'A release is being installed.'
            if now() >= night:
                return 'It is 22:45, and the nightly check needs the time.'
            if now() - began >= datetime.timedelta(minutes=TRIAL_MINUTES):
                return 'The %d minutes are over.' % TRIAL_MINUTES
            busy = others_at_work()
            return self.stop or ('An image is being written or an update runs.' if busy else '')

        def interrupted(number, frame):
            self.stop = 'You ended it.'
            tell('It ends after this file.')

        def progress(done):
            minutes = (now() - began).total_seconds() / 60
            rest = ', about %d to go' % math.ceil(minutes / done * (count - done)) if done else ''
            tell('%d tried, %d of %d repaired, %d minutes%s' % (self.tried, done, count, minutes, rest))

        tell('%d repairs need about %d tries, so %d to %d minutes, and %d at most. Ctrl-C ends it after the file it is at.' % (
            count, count * (7 if way == 'other' else 10) // 2, min(count * 5 // 2, TRIAL_MINUTES), min(count * 5, TRIAL_MINUTES), TRIAL_MINUTES))
        before = {s: signal.signal(s, interrupted) for s in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM)}
        self.repairs['last'], self.stop, code = [], '', 0
        try:
            done = self.work(self.library(), way, count, ends, set(), progress)
        except BazarrDown:
            self.say('WARN', "Bazarr's container does not run, so nothing can be repaired.")
            code = 1
        except OSError as error:
            self.say('WARN', 'A subtitle file could not be written (%s), so the trial ends.' % type(error).__name__)
            code = 1
        finally:
            for s, handler in before.items():
                signal.signal(s, handler)
        done = len(self.repairs['last'])
        self.save_repairs()
        self.write_list()
        if not code:
            tell(self.stop or ('' if done >= count else 'There is nothing left that could be tried now.'))
        self.say('INFO', 'Trial: %d tried, %d repaired.' % (self.tried, done))
        self.status()
        return code

    def status(self):
        """What the last trial or night repaired, with titles: for the terminal only."""
        rows = [(file, self.repairs['files'][file]) for file in self.repairs['last'] if self.repairs['files'].get(file, {}).get('result') == 'done']
        kept = [e['at'] for e in self.repairs['files'].values() if e['result'] == 'done' and e['kept']]
        tell('Repaired in the last trial or night: %d. Old files that are kept: %d.' % (len(rows), len(kept)))
        changed = sum(e.get('later', 'the same') != 'the same' for _, e in rows)
        if changed:
            tell('File or film changed since: %d.' % changed)
        if not rows:
            return
        tell('--back puts the old files back until %s.' % (
            datetime.datetime.fromisoformat(min(e['at'] for _, e in rows)) + datetime.timedelta(days=KEEP_OLD)).strftime('%Y-%m-%d %H:%M'))
        shown, seen = [], set()
        for file, e in rows:
            series = file.split('/')[1]
            if e['way'] == 'sound' or series not in seen and len(shown) < 3:
                shown.append(e)
                seen.add(series)
        tell('Look at these, at three minutes each. Does the text come with the speech?')
        for e in shown:
            tell('  %s\n    %s, at %s' % (os.path.basename(e['name']).encode('utf-8', 'replace').decode(), LANGUAGE[e['lang']],
                                         ', '.join('%d:%02d:%02d' % (s // 3600, s // 60 % 60, s % 60) for s in e['look'])))

    def back(self):
        """Puts every old file back that is still kept, except where the file has changed since. Gives the exit code."""
        self.load_repairs()
        if self.unknown or not media_there():
            tell('Nothing was put back: %s.' % ('the record of the repairs cannot be read' if self.unknown else 'the media disk is not there'))
            return 1
        self.load()
        count = left = failed = 0
        for file, e in self.repairs['files'].items():
            if e['result'] not in ('begun', 'done') or not e['kept'] or digest(KEPT() + file) != e['old']:
                continue
            path = MEDIA + '/' + file
            if digest(path) != e['new']:
                left += 1
                continue
            try:
                with open(KEPT() + file, 'rb') as f:
                    text = f.read()
                like = os.lstat(path)
                replace(path, text, stat.S_IMODE(like.st_mode), like)
                os.utime(path, (e['time'], e['time']))
                s = os.stat(path)
                e.update(result='back', kept=False, marks=dict(e['marks'], **{e['lang']: [s.st_size, int(s.st_mtime)]}))
                self.save_repairs()
                self.drop_old(file)
            except OSError as error:
                self.say('WARN', 'A subtitle file could not be put back (%s). Run --back again.' % type(error).__name__)
                failed = 1
                break
            # The next night looks at it again.
            self.state.pop(e['name'], None)
            count += 1
        self.save_repairs()
        self.save()
        self.say('INFO', 'Put back: %d. Left as they are, because the file has changed since: %d.' % (count, left))
        if not sys.stdout.isatty():
            tell('Put back: %d. Left as they are, because the file has changed since: %d.' % (count, left))
        return failed

    def report_repairs(self, found):
        done = [e for e in self.repairs['files'].values() if e['result'] == 'done']
        tell('Repair: %s. %d files could be tried with the other language, %d by the sound alone. Repaired so far: %d. Old files that are kept: %d.' % (
            ' and '.join(text for name, text in (('repair-on', 'on'), ('sound-on', 'on for the sound')) if os.path.exists('%s/%s' % (STATEDIR, name))) or 'off',
            len(self.waiting(found, 'other')), len(self.waiting(found, 'sound')), len(done), sum(e['kept'] for e in done)))


def KEPT():
    """Where the old files lie. Not beside the films, so that no app takes them for a second subtitle."""
    return os.path.dirname(LISTFILE) + '/old-subtitles/'


def switch(name):
    """A file in the state folder is the switch."""
    path = '%s/%s' % (STATEDIR, 'sound-on' if name.startswith('--sound') else 'repair-on')
    if name.endswith('on'):
        open(path, 'w').close()
    elif os.path.exists(path):
        os.remove(path)
    tell({'--on': 'The repair is on: %d files in each of the next two nights, then up to %d.' % (FIRST_NIGHTS, NIGHTLY),
          '--off': 'The repair is off. What is repaired stays; --back puts the old files back that are still kept.',
          '--sound-on': 'The repair by the sound alone is on, from the next night.',
          '--sound-off': 'The repair by the sound alone is off. What is repaired stays.'}[name])


def by_hand(args):
    """--trial, --sound-trial and --back. Gives the exit code."""
    if os.path.exists(TRANSACTION):
        tell('A release is being installed, so nothing is done now.')
        return 1
    if args[0] != '--back':
        if not DAY[0] <= now().time() < DAY[1]:
            tell('A trial works from %s to %s only.' % tuple(x.strftime('%H:%M') for x in DAY))
            return 1
        if others_at_work():
            tell('An image is being written or an update runs. Try again later.')
            return 1
    with open(LOCKFILE, 'w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            tell('The subtitle check is at work now. Try again later.')
            return 1
        if args[0] == '--back':
            switch('--off')
            switch('--sound-off')
            return Job(False).back()
        os.nice(19)
        return Job(False).trial('sound' if args[0] == '--sound-trial' else 'other', int(args[1]))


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
    trial = len(args) == 2 and args[0] in ('--trial', '--sound-trial') and re.fullmatch(r'[1-9]\d?', args[1])
    switches = (['--on'], ['--off'], ['--sound-on'], ['--sound-off'])
    if not trial and args not in ([], ['--look'], ['--status'], ['--back']) + switches:
        print('Usage: subtitle-check.py [--look | --status | --trial NUMBER | --on | --off | --sound-trial NUMBER | --sound-on | --sound-off | --back]', file=sys.stderr)
        return 64
    look = args in (['--look'], ['--status'])
    try:
        if not look:
            os.makedirs(STATEDIR, mode=0o700, exist_ok=True)
        if args in switches:
            switch(args[0])
            return 0
        if trial or args == ['--back']:
            return by_hand(args)
        if args == ['--status']:
            job = Job(look)
            job.load_repairs()
            job.status()
            return int(job.unknown)
        if not look:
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
