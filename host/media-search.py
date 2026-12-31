#!/usr/bin/env python3

# -------------------------------------------------------
# Media search
#
# Sonarr and Radarr find new releases by themselves, but they do not look again for what they once
# missed, and a source they paused after failures can stay paused for days. This job, from cron
# seven times a day, does in this order:
#   - test each source that Prowlarr has paused, also when the pause has run out since, then the
#     same source in an app that has paused it itself: a good test ends a pause at once, a failed
#     one makes it longer, so Prowlarr comes first and nothing is tested more than MAX_TESTS times
#     a day;
#   - remove downloads that are finished with 0 bytes, block that release and search again. They
#     held only programs, which qBittorrent leaves out, and the app would wait for ever;
#   - search for what is missing: one round a week, from Sunday on, and one more when a paused
#     source works again, at most once a day;
#   - search for a better version of what is below the target quality, each once in 30 days. It has
#     a switch of its own and takes only what the others leave.
# All searches together stay below MAX_SEARCHES a day. It holds back while an app has many
# downloads waiting, no source works, or the download disk would run full.
#
# After the install it only writes down what it would do. It finds the sources itself and depends on
# none of them. Its log holds numbers and the names of sources, never a title or a key. A source or
# an app that does not answer is a [WARN]; an [ERROR], which pages, means this job cannot work.
# scripts/ci/media-search-test.py tests it.
#
#   sudo /srv/jelly-stack/host/media-search.py           # what cron runs
#   sudo /srv/jelly-stack/host/media-search.py --look    # show what it would do now, change nothing
#   sudo /srv/jelly-stack/host/media-search.py --on      # from now on it works
#   sudo /srv/jelly-stack/host/media-search.py --off     # from now on it only writes down
#   sudo /srv/jelly-stack/host/media-search.py --better-on     # from now on also better versions
#   sudo /srv/jelly-stack/host/media-search.py --better-off    # no better versions any more
# -------------------------------------------------------

import datetime
import fcntl
import http.client
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

# Without spaces: scripts/check-consistency.sh reads this line in every host script.
LOGFILE="/var/log/media-search.log"
# An unfinished install of a release: every job that changes something stands still meanwhile.
TRANSACTION = '/var/lib/jelly-stack/transaction'
# The two switches, today's counters, the paused sources, the last searches and the empty downloads.
STATEDIR = '/var/lib/jelly-stack/media-search'
LOCKFILE = '/run/media-search.lock'
STACKDIR = '/srv/jelly-stack'
DOWNLOADS = '/mnt/downloads'
# What the picture check has started. The apps' queues do not show what it holds back.
PICTURES = '/var/lib/jelly-stack/picture-check/state.json'
# Whether the download guard holds the downloads.
GUARD = '/var/lib/jelly-stack/download-guard/state.json'
# The apps are asked by address on this network: the host resolves no container names.
NETWORK = 'jelly-stack_jelly_internal'

MAX_SEARCHES = 20       # a day, for everything together
MAX_PER_RUN = 3         # searches for missing items and better versions in one run
KEEP_FOR_REST = 5       # searches a day that better versions leave for the others
BETTER_AFTER = 30       # days until the same better version is searched for again
MAX_TESTS = 8           # a day, for one source in one app
MAX_EMPTY = 5           # more empty downloads at once mean something else is wrong
EMPTY_AFTER = 2.5       # hours; the runs are 3 hours apart
QUEUE_FULL = 20         # downloads in one app
KEEP_FREE = 100 * 10**9
TIMEOUT = 30            # seconds
TEST_TIMEOUT = 180      # a source behind a browser check answers slowly

# Only the picture check asks qBittorrent.
PORT = {'prowlarr': 9696, 'sonarr': 8989, 'radarr': 7878, 'qbittorrent': 8090}
NAME = {'prowlarr': 'Prowlarr', 'sonarr': 'Sonarr', 'radarr': 'Radarr', 'qbittorrent': 'qBittorrent'}
APPS = ('sonarr', 'radarr')
# How each app asks for its feed when it tests a source.
FEED = {'sonarr': 'tvsearch', 'radarr': 'movie'}


class AppDown(Exception):
    """An app does not answer, or not as expected."""


class CannotWork(Exception):
    """This job itself is broken. Its text goes into an [ERROR]."""


opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
now = datetime.datetime.now


def address(app):
    """The app's address, from Docker."""
    try:
        r = subprocess.run(['docker', 'inspect', '-f', '{{with index .NetworkSettings.Networks "%s"}}{{.IPAddress}}{{end}}' % NETWORK, app],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        raise AppDown(app) from None
    ip = r.stdout.strip()
    if r.returncode or not re.fullmatch(r'[0-9.]+', ip):
        raise AppDown(app)
    return 'http://%s:%d' % (ip, PORT[app])


def key(app):
    try:
        value = ET.parse('%s/%s/config.xml' % (STACKDIR, app)).findtext('ApiKey')
    except (OSError, ET.ParseError):
        value = None
    if not value:
        raise CannotWork('the key of %s cannot be read' % NAME[app])
    return value


def free_bytes():
    """Free space on the download disk, or None while it is not mounted."""
    return shutil.disk_usage(DOWNLOADS).free if os.path.ismount(DOWNLOADS) else None


def downloads_paused():
    """Whether the download guard holds the downloads, because a disk is nearly full."""
    try:
        with open(GUARD) as f:
            return bool(json.load(f)['paused'])
    except (OSError, ValueError, KeyError, TypeError):
        return False


class App:
    def __init__(self, app):
        self.app, self.name = app, NAME[app]
        self.key = key(app)
        self.url = address(app)

    def ask(self, method, path, body=None, timeout=None, allowed=()):
        """The status and the bytes of the answer. The key is only ever in a header."""
        request = urllib.request.Request(self.url + path, None if body is None else json.dumps(body).encode(), method=method,
                                         headers={'X-Api-Key': self.key, 'Content-Type': 'application/json'})
        try:
            with opener.open(request, timeout=timeout or TIMEOUT) as answer:
                return answer.status, answer.read()
        except urllib.error.HTTPError as e:
            if e.code in allowed:
                return e.code, b''
        except (OSError, ValueError, http.client.HTTPException):
            pass
        raise AppDown(self.app)

    def api(self, method, path, body=None, **options):
        status, data = self.ask(method, '/api/%s/%s' % ('v1' if self.app == 'prowlarr' else 'v3', path), body, **options)
        try:
            return status, json.loads(data) if data.strip() else None
        except ValueError:
            raise AppDown(self.app) from None

    def get(self, path):
        return self.api('GET', path)[1]


class Job:
    def __init__(self, live, look):
        self.live, self.look = live, look       # live: it acts; look: it writes no file at all
        self.better = os.path.exists(STATEDIR + '/better-on')
        self.today = now().date().isoformat()
        self.apps, self.paused, self.back = {}, 0, False
        self.load()

    # --- the log and the state ---------------------------------------------------------------------
    def say(self, level, text):
        line = '%-7s [%s] %s' % ('[%s]' % level, now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line)
        if not self.look:
            write_log(line)

    def load(self):
        empty = {'day': self.today, 'searches': 0, 'tests': {}, 'paused': [], 'week': '', 'extra': '', 'round': '', 'searched': {}, 'better': {}, 'empty': {}, 'alarm': ''}
        self.state = dict(empty)
        try:
            with open(STATEDIR + '/state.json') as f:
                self.state.update({k: v for k, v in json.load(f).items() if k in empty and isinstance(v, type(empty[k]))})
        except FileNotFoundError:
            pass
        except (ValueError, AttributeError):
            # Nobody knows how many searches ran today, so none is left.
            self.state = dict(empty, searches=MAX_SEARCHES)
            self.say('WARN', 'The state file was damaged. The searches go on tomorrow.')
        if self.state['day'] != self.today:
            self.state.update(day=self.today, searches=0, tests={})

    def save(self):
        if self.look:
            return
        part = STATEDIR + '/.state.json'
        with open(part, 'w') as f:
            json.dump(self.state, f)
        os.replace(part, STATEDIR + '/state.json')

    def left(self):
        return MAX_SEARCHES - self.state['searches']

    def spend(self, count):
        """Counted and saved before the search starts, so that a crash cannot lead to more."""
        self.state['searches'] += count
        self.save()

    def reachable(self, app, work):
        """Run WORK for an app; when the app does not answer, say so once and leave it out."""
        if app not in self.apps:
            return None
        try:
            return work(self.apps[app])
        except AppDown as e:
            down = e.args[0]
            self.say('WARN', '%s did not answer as expected; the next run tries again.' % NAME[down])
            self.apps.pop(down, None)
            return None

    # --- the paused sources ------------------------------------------------------------------------
    def may_test(self, app, name):
        count = self.state['tests'].get(app + ' ' + name, 0)
        if count >= MAX_TESTS:
            return False
        if self.live:
            self.state['tests'][app + ' ' + name] = count + 1
            self.save()
        return True

    def test(self, app, source, name):
        """True when the source answers the app again."""
        if not self.may_test(app.app, name):
            return False
        if not self.live:
            self.say('INFO', 'Would test the paused source %s in %s.' % (name, app.name))
            return False
        try:
            good = app.api('POST', 'indexer/test', source, timeout=TEST_TIMEOUT, allowed=(400,))[0] != 400
        except AppDown:
            # Too slow is the source's fault here. An app that is really gone shows at the next call.
            good = False
        self.say('INFO', '%s in %s: %s.' % (name, app.name, 'works again' if good else 'does not answer yet'))
        self.back = self.back or good
        return good

    def wake_prowlarr(self, prowlarr):
        """The sources by id, and the ids of those that work."""
        sources = {s['id']: s for s in prowlarr.get('indexer') if s['enable']}
        # Prowlarr names a pause only while it runs. A source whose pause ran out has not shown yet that it works,
        # and its next failure starts the next long pause, so it stays on this list until a test succeeds.
        paused = ({s['indexerId'] for s in prowlarr.get('indexerstatus')} | set(self.state['paused'])) & set(sources)
        self.paused = len(paused)
        awake = {i for i in sorted(paused) if self.test(prowlarr, sources[i], sources[i]['name'])}
        self.state['paused'] = sorted(paused - awake)
        self.save()
        return sources, set(sources) - paused | awake

    def wake_app(self, app, prowlarr, works):
        rows = [r for r in app.get('indexer') if r['enableRss'] or r['enableAutomaticSearch'] or r['enableInteractiveSearch']]
        for row in paused_rows(rows, app.get('health')):
            fields = {f['name']: f.get('value') for f in row['fields']}
            number = re.search(r'/(\d+)/?$', str(fields.get('baseUrl')))
            if not number or int(number[1]) not in works:
                continue
            if self.live and not self.has_feed(app, prowlarr, int(number[1]), fields.get('categories') or []):
                self.say('INFO', '%s in %s: nothing to test it with; it comes back by itself.' % (row['name'], app.name))
                continue
            self.test(app, row, row['name'])

    def has_feed(self, app, prowlarr, source, categories):
        """Whether the app's own test can pass. It asks for the feed in the app's categories and fails when nothing
        comes, which makes the pause longer; the feed of some sources names no category at all."""
        query = urllib.parse.urlencode({'t': FEED[app.app], 'cat': ','.join(map(str, categories)), 'extended': 1, 'offset': 0, 'limit': 100})
        try:
            data = prowlarr.ask('GET', '/%d/api?%s' % (source, query), timeout=TEST_TIMEOUT)[1]
            return next(ET.fromstring(data).iter('item'), None) is not None
        except (AppDown, ET.ParseError):
            return False

    # --- downloads of 0 bytes ----------------------------------------------------------------------
    def read_queue(self, app):
        """The downloads in an app's queue by their id, each as the list of its records."""
        downloads = {}
        for record in app.get('queue?page=1&pageSize=1000')['records']:
            downloads.setdefault(record.get('downloadId') or 'record %d' % record['id'], []).append(record)
        try:
            with open(PICTURES) as f:
                items = json.load(f)['items'].items()
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            items = ()
        for key, item in items:
            name, number = key.split(' ')
            run = item.get('run', {})
            if name == app.app and 'held' in run and 'passed' not in run:
                downloads.setdefault(run['held'], []).append({'episodeId' if name == 'sonarr' else 'movieId': int(number), 'sizeleft': run.get('left', 0)})
        return downloads

    def clear_empty(self, queues, held):
        # A download still looking for its file list has 0 bytes too, but is not finished.
        empty = {app + ' ' + download: (app, records) for app, queue in queues.items() for download, records in queue.items()
                 if records[0].get('downloadId') and str(records[0].get('status')).lower() == 'completed' and records[0].get('size') == 0
                 and str(records[0].get('trackedDownloadState')).lower() in ('downloading', 'importpending', 'importblocked')}
        seen, stamp = self.state['empty'], now()
        self.state['empty'] = {k: seen.get(k, stamp.isoformat()) for k in empty}
        # An app that did not answer keeps what was seen in it.
        self.state['empty'].update({k: v for k, v in seen.items() if k.split(' ')[0] not in queues})
        self.save()
        if len(empty) > MAX_EMPTY:
            if self.state['alarm'] != self.today:
                self.say('ERROR' if self.live else 'WARN', '%d downloads are finished with 0 bytes at once, so something else is wrong, such as the download disk. None was touched.' % len(empty))
                self.state['alarm'] = self.today
                self.save()
            return
        for k, (app, records) in empty.items():
            if app in self.apps and stamp - datetime.datetime.fromisoformat(self.state['empty'][k]) >= datetime.timedelta(hours=EMPTY_AFTER):
                self.reachable(app, lambda a, r=records, h=held.get(app): self.clear(a, r, h))

    def clear(self, app, records, held):
        """The app itself searches again, once per episode at most, unless no search may start now."""
        again = not held and self.left() >= len(records)
        if not self.live:
            self.say('INFO', 'Would remove a download of 0 bytes in %s and block that release%s.' % (app.name, ', then search again' if again else ''))
            return
        if again:
            self.spend(len(records))
        path = 'queue/%d?removeFromClient=true&blocklist=true&skipRedownload=%s' % (records[0]['id'], 'false' if again else 'true')
        status, _ = app.api('DELETE', path, allowed=(404,))
        if status != 404:
            self.say('INFO', 'Removed a download of 0 bytes in %s and blocked that release%s.' % (app.name, '; it searches again' if again else ''))

    # --- the missing items -------------------------------------------------------------------------
    def open_round(self):
        """A round is the time after which everything missing is searched for once."""
        sunday = (now().date() - datetime.timedelta(days=now().isoweekday() % 7)).isoformat()
        if self.state['week'] != sunday:
            self.state.update(week=sunday, round=now().isoformat())
        elif self.back and self.state['extra'] != self.today:
            self.state.update(extra=self.today, round=now().isoformat())

    def missing(self, app, queue):
        """The searches that would cover what is missing: what to remember each by, and the command."""
        if app.app == 'radarr':
            waiting = {r.get('movieId') for records in queue.values() for r in records}
            return {'radarr %d' % m['id']: {'name': 'MoviesSearch', 'movieIds': [m['id']]}
                    for m in app.get('wanted/missing?page=1&pageSize=1000&monitored=true')['records'] if m.get('isAvailable') and m['id'] not in waiting}
        waiting = {r.get('episodeId') for records in queue.values() for r in records}
        seasons = {}
        for e in app.get('wanted/missing?page=1&pageSize=1000&monitored=true&includeSeries=true')['records']:
            if e['id'] not in waiting:
                seasons.setdefault((e['seriesId'], e['seasonNumber']), []).append(e)
        searches = {}
        for (series, season), episodes in seasons.items():
            # Sonarr itself searches specials and anime episode by episode, so each one counts.
            if len(episodes) > 1 and season > 0 and str((episodes[0].get('series') or {}).get('seriesType')).lower() != 'anime':
                searches['sonarr %d season %d' % (series, season)] = {'name': 'SeasonSearch', 'seriesId': series, 'seasonNumber': season}
            else:
                searches.update({'sonarr episode %d' % e['id']: {'name': 'EpisodeSearch', 'episodeIds': [e['id']]} for e in episodes})
        return searches

    def hold(self, queues, works):
        """Why no search may start in an app now, by app; an app without an entry may search."""
        # Every record of a download carries the size of the whole download.
        coming = sum(max(float(r.get('sizeleft') or 0) for r in records) for queue in queues.values() for records in queue.values())
        free = free_bytes()
        reason = ''
        if not works:
            reason = 'no source works'
        elif free is None:
            reason = 'the download disk is not mounted'
        elif downloads_paused():
            reason = 'the downloads are paused, because a disk is nearly full'
        elif free - coming < KEEP_FREE:
            reason = 'the download disk would have less than %d GB free' % (KEEP_FREE // 10**9)
        return {app: reason or '%d downloads are waiting there' % len(queue) for app, queue in queues.items() if reason or len(queue) >= QUEUE_FULL}

    def search(self, queues, held):
        self.open_round()
        searches = {}
        for app, queue in queues.items():
            searches.update(self.reachable(app, lambda a, q=queue: self.missing(a, q)) or {})
        # Of an app that did not answer nothing is forgotten.
        done = self.state['searched'] = {k: v for k, v in self.state['searched'].items() if k in searches or k.split(' ')[0] not in self.apps}
        due = sorted((k for k in searches if done.get(k, '') < self.state['round']), key=lambda k: (done.get(k, ''), k))
        self.save()
        for app, reason in held.items():
            if any(k.startswith(app) for k in due):
                self.say('INFO', 'Not searching in %s now: %s.' % (NAME[app], reason))
                due = [k for k in due if not k.startswith(app)]
        count = self.start(due[:MAX_PER_RUN], searches, 'searched', self.live)
        if count:
            self.say('INFO', '%s %d of %d searches for missing items that are due.' % ('Started' if self.live else 'Would start', count, len(due)))
        return len(searches), count

    def start(self, keys, searches, kind, live):
        """Start these searches while the day has some left, and remember when; the number started."""
        count = 0
        for k in keys[:max(0, self.left())]:
            app = k.split(' ')[0]
            if app not in self.apps:
                continue
            if live:
                self.spend(1)
                if self.reachable(app, lambda a, c=searches[k]: a.api('POST', 'command', c)) is None:
                    continue
                self.state[kind][k] = now().isoformat()
                self.save()
            count += 1
        return count

    # --- better versions ---------------------------------------------------------------------------
    def below_target(self, app, queue):
        """The searches for what is below the target quality, by what to remember each by: the command, the key of
        its season, and when the app itself last searched for it."""
        records = app.get('wanted/cutoff?page=1&pageSize=5000&monitored=true')['records']
        if app.app == 'radarr':
            waiting = {r.get('movieId') for records_ in queue.values() for r in records_}
            return {'radarr %d' % m['id']: ({'name': 'MoviesSearch', 'movieIds': [m['id']]}, '', m.get('lastSearchTime') or '') for m in records if m['id'] not in waiting}
        waiting = {r.get('episodeId') for records_ in queue.values() for r in records_}
        kinds, files, seasons = {}, {}, {}
        for s in app.get('series') if records else []:
            kinds[s['id']] = str(s.get('seriesType')).lower()
            files.update({(s['id'], n['seasonNumber']): (n.get('statistics') or {}).get('episodeFileCount') for n in s.get('seasons') or []})
        for e in records:
            seasons.setdefault((e['seriesId'], e['seasonNumber']), []).append(e)
        searches = {}
        for (series, season), episodes in seasons.items():
            whole = 'sonarr %d season %d' % (series, season)
            free = [e for e in episodes if e['id'] not in waiting]
            # Sonarr takes a season's pack only when it improves every file, and a season search would also bring
            # other versions of the episodes that are good enough.
            if len(episodes) > 1 and season > 0 and kinds.get(series) != 'anime' and files.get((series, season)) == len(episodes):
                if len(free) == len(episodes):
                    searches[whole] = ({'name': 'SeasonSearch', 'seriesId': series, 'seasonNumber': season}, whole, min(e.get('lastSearchTime') or '' for e in episodes))
            else:
                searches.update({'sonarr episode %d' % e['id']: ({'name': 'EpisodeSearch', 'episodeIds': [e['id']]}, whole, e.get('lastSearchTime') or '') for e in free})
        return searches

    def improve(self, queues, held, started):
        room = min(MAX_PER_RUN - started, self.left() - KEEP_FOR_REST)
        if room <= 0:
            return
        for app, reason in held.items():
            if self.better:
                self.say('INFO', 'No search for better versions in %s now: %s.' % (NAME[app], reason))
        found = {}
        for app, queue in queues.items():
            if app not in held:
                found.update(self.reachable(app, lambda a, q=queue: self.below_target(a, q)) or {})
        # What is improved leaves the list by itself. Its time stays, because it can come back when a download fails.
        limit = (now() - datetime.timedelta(days=BETTER_AFTER)).isoformat()
        done = self.state['better'] = {k: v for k, v in self.state['better'].items() if v > limit}
        due = sorted((k for k, (_, season, _) in found.items() if k not in done and season not in done), key=lambda k: (found[k][2], k))
        self.save()
        live = self.live and self.better
        count = self.start(due[:room], {k: command for k, (command, _, _) in found.items()}, 'better', live)
        if count:
            self.say('INFO', '%s %d of %d searches for better versions that are due%s.' % (
                'Started' if live else 'Would start', count, len(due), '' if self.better else '; --better-on switches that on'))

    # --- one run -----------------------------------------------------------------------------------
    def run(self):
        if not self.live:
            self.say('INFO', 'Not switched on: it only says what it would do.' if not self.look else 'This only shows what a run would do now.')
        for app in ('prowlarr',) + APPS:
            try:
                self.apps[app] = App(app)
            except AppDown:
                self.say('WARN', '%s is not running; the next run tries again.' % NAME[app])
        prowlarr = self.apps.get('prowlarr')
        sources, works = self.reachable('prowlarr', self.wake_prowlarr) or ({}, set())
        for app in APPS:
            if works:
                self.reachable(app, lambda a: self.wake_app(a, prowlarr, works))
        queues = {app: self.reachable(app, self.read_queue) for app in APPS}
        queues = {app: queue for app, queue in queues.items() if queue is not None}
        held = self.hold(queues, works)
        self.clear_empty(queues, held)
        missing, started = self.search(queues, held)
        self.improve(queues, held, started)
        self.say('INFO', 'Run finished: %d of %d sources paused at the start, %d searches missing items need, %d of %d searches used today.' % (
            self.paused, len(sources), missing, self.state['searches'], MAX_SEARCHES))


def paused_rows(rows, health):
    """The sources an app reports as paused. It gives their names only inside a message in its own language, and
    none when all are paused."""
    paused = {}
    for h in health:
        if h.get('source') not in ('IndexerStatusCheck', 'IndexerLongTermStatusCheck'):
            continue
        message = str(h.get('message'))
        # The longest first, so that a name inside another one is not taken for it.
        for row in sorted(rows, key=lambda r: len(r['name']), reverse=True):
            if str(h.get('type')).lower() == 'error' or row['name'] in message:
                paused[row['id']] = row
                message = message.replace(row['name'], '')
    return [paused[i] for i in sorted(paused)]


def write_log(line):
    with open(LOGFILE, 'a') as f:
        f.write(line + '\n')


def switch(name):
    """--on, --off, --better-on and --better-off: a file in the state folder is the switch."""
    path = STATEDIR + ('/better-on' if name.startswith('--better') else '/on')
    if name.endswith('on'):
        open(path, 'w').close()
    elif os.path.exists(path):
        os.remove(path)
    print({'--on': 'The media search is on: it works from its next run.',
           '--off': 'The media search is off: it only writes down what it would do. Downloads that run go on.',
           '--better-on': 'The search for better versions is on, from the next run.',
           '--better-off': 'The search for better versions is off. Downloads that run go on.'}[name])
    if name == '--better-on' and not os.path.exists(STATEDIR + '/on'):
        print('The media search itself is off, so nothing is searched for until you run it with --on.')


def main(args):
    switches = (['--on'], ['--off'], ['--better-on'], ['--better-off'])
    if args not in ([], ['--look']) + switches:
        print('Usage: media-search.py [--look | --on | --off | --better-on | --better-off]', file=sys.stderr)
        return 64
    look = args == ['--look']
    try:
        os.makedirs(STATEDIR, mode=0o700, exist_ok=True)
        if args in switches:
            switch(args[0])
            return 0
        if os.path.exists(TRANSACTION):
            if look:
                print('A release is being installed, so a run would do nothing now.')
            return 0
        with open(LOCKFILE, 'w') as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if look:
                    print('A run is at work now; look again in some minutes.')
                return 0
            Job(live=not look and os.path.exists(STATEDIR + '/on'), look=look).run()
        return 0
    except Exception as e:
        # Never the text of an unforeseen error: it could hold a title or an address.
        if isinstance(e, CannotWork):
            text = str(e)
        elif isinstance(e, PermissionError):
            text = 'it needs root'
        else:
            trace = e.__traceback__
            while trace.tb_next and trace.tb_next.tb_frame.f_code.co_filename == __file__:
                trace = trace.tb_next
            text = '%s in line %d' % (type(e).__name__, trace.tb_lineno)
        line = '[ERROR] [%s] media-search cannot work: %s.' % (now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line, file=sys.stderr)
        if not look:
            try:
                write_log(line)
            except OSError:
                pass
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
