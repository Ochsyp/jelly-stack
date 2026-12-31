#!/usr/bin/env python3

# -------------------------------------------------------
# Media check
#
# Sonarr, Radarr, Prowlarr and Tdarr show on their own pages when something needs a hand, and nobody
# looks there every day. This job, from cron once an hour, only reads, and writes into its log:
#   - "Needs a hand": an app without a source that works, downloads that cannot be imported, files
#     Tdarr could not convert, a Tdarr that stands still, a download disk that is almost full.
#     Grafana makes a message of each. What ends by itself is not named: each has its own time;
#   - "State" and "Source": the numbers for Grafana's home page;
#   - "Daily", once a day at 08:00: one line for Discord.
#
# It finds the sources itself and depends on none of them. Its log holds numbers and the names of
# sources, never a title or a key. An app that does not answer is a [WARN]; an [ERROR], which
# pages, means this job cannot work. scripts/ci/media-check-test.py tests it.
#
#   sudo /srv/jelly-stack/host/media-check.py              # what cron runs
#   sudo /srv/jelly-stack/host/media-check.py --look       # show what it sees now, change nothing
#   sudo /srv/jelly-stack/host/media-check.py --tdarr-on   # from now on also say when Tdarr stands still
#   sudo /srv/jelly-stack/host/media-check.py --tdarr-off  # no longer, such as while files wait on purpose
# -------------------------------------------------------

import collections
import datetime
import fcntl
import importlib.util
import json
import os
import re
import sqlite3
import sys

# Without spaces: scripts/check-consistency.sh reads this line in every host script.
LOGFILE="/var/log/media-check.log"
# An unfinished install of a release: every job stands still meanwhile.
TRANSACTION = '/var/lib/jelly-stack/transaction'
# What the picture check found and replaced.
PICTURES = '/var/lib/jelly-stack/picture-check'
# Since when something is wrong, and the switch for Tdarr.
STATEDIR = '/var/lib/jelly-stack/media-check'
LOCKFILE = '/run/media-check.lock'
SUBTITLES = '/var/lib/jelly-stack/subtitle-check'
# The installed release. By day it is newer here than in the log of the nightly release check.
VERSION = '/srv/jelly-stack/VERSION'
# The marker youtube-worker looks for (LIBRARY_SENTINEL in docker-compose.yml). Without it the worker
# files nothing, and says so only once an hour, which no alert on the logs would notice.
MARKER = '/mnt/media/Videos/.library-mounted'
TDARR_DB = '/srv/jelly-stack/tdarr/server/Tdarr/DB2/SQL/database.db'

# How long something must last before it needs a hand, in hours. The runs are an hour apart.
WAIT = {'sources': 2, 'import': 2, 'disk': 1}
TDARR_STILL = 24
DAILY_HOUR = 8

# How the apps are asked, and which sources they report as paused, is the media search's.
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    'media_search', os.path.join(os.path.dirname(os.path.realpath(__file__)), 'media-search.py'))
media = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(media)

NAME, APPS = media.NAME, media.APPS
now = datetime.datetime.now


def plural(count, one):
    return '%d %s%s' % (count, one, '' if count == 1 else 's')


def when(text):
    """A time of an app, which is UTC, as local time without a zone; now, when it cannot be read."""
    try:
        t = datetime.datetime.fromisoformat(re.sub(r'\.\d+', '', str(text)).replace('Z', '+00:00'))
    except ValueError:
        return now()
    if t.tzinfo is None:
        t = t.replace(tzinfo=datetime.timezone.utc)
    return t.astimezone().replace(tzinfo=None)


class Job:
    def __init__(self, look):
        self.look = look
        self.since = {}         # what is wrong, as 'kind app more' -> since when
        self.daily = ''         # the day of the last daily line
        self.unsure = set()     # apps that did not answer now, so nothing about them is forgotten
        self.hands = {}         # what needs a hand -> how many
        self.numbers = {}       # for the page; a number that is not known is left out
        self.sources = {}       # name of a source -> since when it is paused, or None
        self.load()

    def say(self, level, text):
        line = '%-7s [%s] %s' % ('[%s]' % level, now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line)
        if not self.look:
            write_log(line)

    def load(self):
        try:
            with open(STATEDIR + '/state.json') as f:
                data = json.load(f)
            self.since = {str(k): datetime.datetime.fromisoformat(v) for k, v in data['since'].items()}
            self.daily = str(data['daily'])
        except FileNotFoundError:
            pass
        except (ValueError, KeyError, TypeError, AttributeError):
            self.since = {}
            self.say('WARN', 'The state file was damaged. What is wrong counts from now on.')

    def save(self):
        if self.look:
            return
        part = STATEDIR + '/.state.json'
        with open(part, 'w') as f:
            json.dump({'since': {k: v.isoformat() for k, v in self.since.items()}, 'daily': self.daily}, f)
        os.replace(part, STATEDIR + '/state.json')

    def lasting(self, kind, keys):
        """Those of KEYS that have been wrong for long enough. What is no longer wrong is forgotten,
        and what an app that does not answer now had before stays."""
        for k in list(self.since):
            its_kind, key = k.split(' ', 1)
            if its_kind == kind and key not in keys:
                if key.split(' ')[0] in self.unsure:
                    keys = keys | {key}
                else:
                    del self.since[k]
        # Five minutes less, because a run may start a little earlier than the one before.
        limit = now() - datetime.timedelta(hours=WAIT[kind], minutes=-5)
        return sorted(k for k in keys if self.since.setdefault('%s %s' % (kind, k), now()) <= limit)

    # --- what the apps know --------------------------------------------------------------------------
    def reach(self, app, work):
        """Run WORK for an app; when it does not answer, say so and leave out what it alone knows."""
        try:
            return work(media.App(app))
        except media.AppDown:
            self.say('WARN', '%s did not answer as expected; the next run tries again.' % NAME[app])
            self.unsure.add(app)
            return None

    def prowlarr(self, app):
        """Whether no source works in Prowlarr. A source stays in this list until it has answered again."""
        sources = {s['id']: s['name'] for s in app.get('indexer') if s['enable']}
        paused = {s['indexerId']: when(s.get('initialFailure') or s.get('mostRecentFailure')) for s in app.get('indexerstatus')}
        self.sources = {name: paused.get(i) for i, name in sources.items()}
        self.numbers.update(sources=len(sources), sources_paused=sum(v is not None for v in self.sources.values()))
        return bool(sources) and None not in self.sources.values()

    def arr(self, app):
        """Whether no source works in this app, and its downloads that cannot be imported."""
        rows = [r for r in app.get('indexer') if r['enableRss'] or r['enableAutomaticSearch'] or r['enableInteractiveSearch']]
        out = bool(rows) and len(media.paused_rows(rows, app.get('health'))) == len(rows)
        stuck = set()
        for r in app.get('queue?page=1&pageSize=1000')['records']:
            state, status = str(r.get('trackedDownloadState')).lower(), str(r.get('trackedDownloadStatus')).lower()
            if state == 'importblocked' or state == 'importpending' and status in ('warning', 'error'):
                stuck.add('%s %s' % (app.app, r.get('downloadId') or 'record %d' % r['id']))
        what, number = ('episodes', 'episodeId') if app.app == 'sonarr' else ('films', 'movieId')
        wanted = app.get('wanted/missing?page=1&pageSize=1000&monitored=true')['records']
        yesterday = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=1)).strftime('%Y-%m-%dT%H:%M:%SZ')
        history = app.get('history/since?date=%s&eventType=downloadFolderImported' % yesterday)
        # A film that is not out yet is not missing.
        self.numbers['missing_' + what] = sum(what == 'episodes' or bool(x.get('isAvailable')) for x in wanted)
        self.numbers['new_' + what] = len({x[number] for x in history if str(x.get('eventType')).lower() == 'downloadfolderimported'})
        return out, stuck

    def tdarr(self):
        """What waits, what failed, what was done in 24 hours and when a conversion last ended. A file that waits for another node on purpose is on hold."""
        yesterday = (now().timestamp() - 86400) * 1000
        try:
            db = sqlite3.connect('file:%s?mode=ro' % TDARR_DB, uri=True, timeout=30)
            try:
                kinds = dict(db.execute('select transcode_decision_maker, count(*) from filejsondb '
                                        'where coalesce(hold_until, 0) <= ? group by 1', (now().timestamp() * 1000,)))
                last, done = db.execute(
                    "select max(ended), sum(ended >= ? and status = 'Transcode success') from (select json_extract(json_data, '$.end') as ended, "
                    "json_extract(json_data, '$.status') as status from jobsjsondb "
                    "where json_valid(json_data) and json_extract(json_data, '$.job.type') = 'transcode')", (yesterday,)).fetchone()
            finally:
                db.close()
        except sqlite3.Error:
            self.say('WARN', "Tdarr's database cannot be read; the next run tries again.")
            return
        waiting, failed = kinds.get('Queued', 0), kinds.get('Transcode error', 0)
        self.numbers.update(tdarr_waiting=waiting, tdarr_failed=failed, tdarr_done=done or 0)
        if failed:
            self.hands['Tdarr could not convert a file'] = failed
        if waiting and os.path.exists(STATEDIR + '/tdarr') and now().timestamp() - (last or 0) / 1000 > TDARR_STILL * 3600:
            self.hands['Tdarr stands still while files wait'] = waiting

    # --- one run -------------------------------------------------------------------------------------
    def run(self):
        out, stuck = set(), set()
        if self.reach('prowlarr', self.prowlarr):
            out.add('prowlarr')
        for app in APPS:
            found = self.reach(app, self.arr)
            if found:
                out |= {app} if found[0] else set()
                stuck |= found[1]
        for app in self.lasting('sources', out):
            self.hands['%s has no source that works' % NAME[app]] = 1
        imports = collections.Counter(k.split(' ')[0] for k in self.lasting('import', stuck))
        for app, count in imports.items():
            self.hands['%s cannot import a download' % NAME[app]] = count
        if not self.unsure & set(APPS):
            self.numbers['imports'] = sum(imports.values())
        self.tdarr()
        if not os.path.exists(MARKER):
            self.hands['No YouTube video is filed, because the media disk or its marker file is missing'] = 1
        free = media.free_bytes()
        if free is not None:
            self.numbers['free_gb'] = free // 10**9
            if self.lasting('disk', {'downloads'} if free < media.KEEP_FREE else set()):
                self.hands['The download disk has less than %d GB free, so the media search stands still' % (media.KEEP_FREE // 10**9)] = 1
        self.report()

    def report(self):
        for name, since in sorted(self.sources.items()):
            hours = 0 if since is None else max(1, (now() - since).total_seconds() // 3600)
            self.say('INFO', 'Source: %s | paused_hours=%d' % (name.replace('|', ' '), hours))
        for what, count in sorted(self.hands.items()):
            self.say('INFO', 'Needs a hand: %s | count=%d' % (what, count))
        today = now().date().isoformat()
        if self.look or now().hour == DAILY_HOUR and self.daily != today:
            self.say('INFO', 'Daily: ' + self.daily_line())
            self.daily = today
        # The last line of a run: when it no longer comes, this job no longer works.
        self.numbers['hands'] = len(self.hands)
        state = ' '.join('%s=%d' % x for x in sorted(self.numbers.items()))
        try:
            with open(VERSION) as f:
                release = re.fullmatch(r'\d+\.\d+\.\d+', f.read().strip())
        except OSError:
            release = None
        self.say('INFO', 'State: ' + state + (' release=v' + release[0] if release else ''))
        self.save()

    def pictures(self):
        """What the picture check says in the daily line: nothing while it is off."""
        if not any(os.path.exists('%s/%s' % (PICTURES, x)) for x in ('on', 'trial')):
            return []
        try:
            with open(PICTURES + '/state.json') as f:
                state = json.load(f)
            yesterday = (now() - datetime.timedelta(days=1)).isoformat()
            better = sum(x.get('better', '') > yesterday for x in state['items'].values())
            return ['Poor pictures: %d left, %d replaced.' % (state['poor'], better)]
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            return []

    def removed(self):
        """How many downloads that stood still the media search has removed since yesterday: nothing on most days."""
        try:
            with open(media.STATEDIR + '/state.json') as f:
                times = json.load(f)['cleared']
            yesterday = (now() - datetime.timedelta(days=1)).isoformat()
            count = sum(x > yesterday for x in times)
            return ['Old downloads removed: %d.' % count] if count else []
        except (OSError, ValueError, KeyError, TypeError):
            return []

    def repaired(self):
        """How many subtitle files the subtitle check has repaired since yesterday: nothing on most days."""
        try:
            with open(SUBTITLES + '/repairs.json') as f:
                files = json.load(f)['files'].values()
            yesterday = (now() - datetime.timedelta(days=1)).isoformat()
            count = sum(x['result'] == 'done' and x['at'] > yesterday for x in files)
            return ['Subtitles repaired: %d.' % count] if count else []
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            return []

    def daily_line(self):
        n = self.numbers

        def count(key, one):
            return plural(n[key], one) if key in n else 'not known'

        parts = ['New since yesterday: %s, %s.' % (count('new_episodes', 'episode'), count('new_films', 'film')),
                 'Missing: %s, %s.' % (count('missing_episodes', 'episode'), count('missing_films', 'film'))]
        if 'sources' in n:
            text = 'Sources: %d of %d work' % (n['sources'] - n['sources_paused'], n['sources'])
            for name, since in sorted(self.sources.items()):
                if since is not None:
                    days = (now() - since).days
                    text += ', %s paused for %s' % (name, plural(days, 'day') if days else 'less than a day')
            parts.append(text + '.')
        else:
            parts.append('Sources: not known.')
        parts.append('Tdarr: %d done, %d waiting.' % (n['tdarr_done'], n['tdarr_waiting']) if 'tdarr_done' in n else 'Tdarr: not known.')
        parts += self.pictures() + self.repaired() + self.removed()
        parts.append('Free for downloads: %s.' % ('%d GB' % n['free_gb'] if 'free_gb' in n else 'not known'))
        if media.downloads_paused():
            parts.append('The downloads are paused.')
        parts.append('Needs a hand: %s.' % '; '.join(sorted(self.hands)) if self.hands else 'Nothing needs a hand.')
        return ' '.join(parts)


def write_log(line):
    with open(LOGFILE, 'a') as f:
        f.write(line + '\n')


def switch(on):
    path = STATEDIR + '/tdarr'
    if on:
        open(path, 'w').close()
        print('From now on it says when Tdarr stands still for %d hours while files wait.' % TDARR_STILL)
    else:
        if os.path.exists(path):
            os.remove(path)
        print('It no longer says when Tdarr stands still.')


def main(args):
    if args not in ([], ['--look'], ['--tdarr-on'], ['--tdarr-off']):
        print('Usage: media-check.py [--look | --tdarr-on | --tdarr-off]', file=sys.stderr)
        return 64
    look = args == ['--look']
    try:
        if not look:
            os.makedirs(STATEDIR, mode=0o700, exist_ok=True)
        if args and not look:
            switch(args == ['--tdarr-on'])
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
        line = '[ERROR] [%s] media-check cannot work: %s.' % (now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line, file=sys.stderr)
        if not look:
            try:
                write_log(line)
            except OSError:
                pass
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
