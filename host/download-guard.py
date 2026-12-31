#!/usr/bin/env python3

# -------------------------------------------------------
# Download guard
#
# A full system disk stops every app, because their databases lie there. The downloads fill it: they
# lie in an image file on that disk, and the file grows with each new part of it that is written.
# What is deleted inside comes back only with fstrim. So this job, from cron every 5 minutes, looks at
# both: what is free on the system disk, and what is free inside the image.
#   - Below PAUSE on one of them, it stops the downloads that run. If the system disk is the one that
#     is low, it first lets the image give back what was deleted in it.
#   - Once the one that was low has GO_ON again, it starts exactly those again.
# It marks each one it stops with a tag in qBittorrent. So a download that you stopped stays stopped,
# and the marks outlive a restart of the host and of qBittorrent. Take the tag off, and that download
# stays stopped too. Downloads that are finished, or are being read again, are left alone: once they are in the
# library, they make room.
#
# While the downloads are paused it writes one line at each run; Grafana makes one message of them, and
# one when they stop coming. The media search and the picture check start nothing new meanwhile.
# The log holds numbers only, never a title or a key. A disk that cannot be read is a [WARN], and then
# nothing is stopped or started. An [ERROR], which pages, means this job cannot work.
# scripts/ci/download-guard-test.py tests it.
#
#   sudo /srv/jelly-stack/host/download-guard.py          # what cron runs
#   sudo /srv/jelly-stack/host/download-guard.py --look   # show what it sees now, change nothing
#   sudo /srv/jelly-stack/host/download-guard.py --on     # switch it on
#   sudo /srv/jelly-stack/host/download-guard.py --off    # start what it stopped, and only watch
# -------------------------------------------------------

import datetime
import fcntl
import importlib.util
import json
import os
import shutil
import subprocess
import sys

# Without spaces: scripts/check-consistency.sh reads this line in every host script.
LOGFILE="/var/log/download-guard.log"
# An unfinished install of a release: every job stands still meanwhile.
TRANSACTION = '/var/lib/jelly-stack/transaction'
STATEDIR = '/var/lib/jelly-stack/download-guard'
LOCKFILE = '/run/download-guard.lock'

GB = 10**9
# Above the 10 % at which Grafana warns of a full disk, 47 and 37 GB. The system disk lost at most 9 GB in an
# hour of a month, so that warning is an hour away even then.
PAUSE = 60 * GB
# The media search starts nothing below 100 GB either. The gap keeps the downloads from starting and stopping in turn.
GO_ON = 100 * GB
SYSTEM, DOWNLOADS = '/', '/mnt/downloads'
DISKS = {SYSTEM: 'the system disk', DOWNLOADS: 'the download disk'}
TAG = 'low-disk'        # what qBittorrent's page shows on a download that this job stopped
# qBittorrent's words for a download that still loads, or would. One that is being read again is not among them.
RUNS = ('downloading', 'stalledDL', 'queuedDL', 'forcedDL', 'metaDL', 'forcedMetaDL', 'allocating')
FORCED = ('forcedDL', 'forcedMetaDL')
# Why the downloads are paused, the disks that were too full during that, whether the message is out, what had a forced
# start, and what the log was told last.
EMPTY = {'paused': '', 'low': [], 'said': False, 'forced': [], 'told': ''}

now = datetime.datetime.now


def free_bytes(path):
    """Free space on a disk, or None when it cannot be read or is not mounted."""
    try:
        return shutil.disk_usage(path).free if os.path.ismount(path) else None
    except OSError:
        return None


def trim():
    """Let the image give its deleted blocks back to the system disk, as fstrim.timer does once a week."""
    try:
        subprocess.run(['fstrim', DOWNLOADS], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=240)
    except (OSError, subprocess.SubprocessError):
        pass                # the free space is measured again, and that decides


def pictures():
    """The picture check, which knows how to talk to qBittorrent. Loaded only when a run needs it."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location('picture_check', os.path.join(os.path.dirname(os.path.realpath(__file__)), 'picture-check.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def plural(count):
    return '%d download%s' % (count, '' if count == 1 else 's')


class NoAnswer(Exception):
    """qBittorrent does not answer, or not as expected."""


class Client:
    """qBittorrent, with the login that Sonarr or Radarr uses for it."""

    def __init__(self):
        module = pictures()
        self.down = module.AppDown
        for app in module.APPS:
            try:
                self.client = module.Client(app)
                return
            except (self.down, module.CannotRead):
                pass            # the other app has the same login
        raise NoAnswer

    def downloads(self):
        try:
            rows = self.client.get('info')
        except self.down:
            raise NoAnswer from None
        for t in rows:
            t['marked'] = TAG in [x.strip() for x in t['tags'].split(',')]
        return rows

    def tell(self, what, hashes, **form):
        if hashes:
            try:
                self.client.send('torrents/' + what, dict(form, hashes='|'.join(hashes)))
            except self.down:
                raise NoAnswer from None


class Job:
    def __init__(self, live, look=False):
        self.live, self.look = live, look
        self.free = {}
        # None: nobody knows whether downloads are paused, so qBittorrent is asked.
        self.state = None
        try:
            with open(STATEDIR + '/state.json') as f:
                state = json.load(f)
            if all(isinstance(state[k], kind) for k, kind in (('paused', str), ('low', list), ('said', bool), ('forced', list), ('told', str))):
                self.state = state
        except (OSError, ValueError, KeyError, TypeError):
            pass

    def say(self, level, text):
        line = '%-7s [%s] %s' % ('[%s]' % level, now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line)
        if not self.look:
            write_log(line)

    def save(self, **news):
        self.state.update(news)
        part = STATEDIR + '/.state.json'
        with open(part, 'w') as f:
            json.dump(self.state, f)
        os.replace(part, STATEDIR + '/state.json')

    def once(self, level, key, text):
        """Say a thing when it begins, and not at every run."""
        if self.state['told'] != key:
            self.say(level, text)
            self.save(told=key)

    # --- one run -----------------------------------------------------------------------------------
    def run(self):
        if self.state is None:
            # Taken for a pause until qBittorrent has answered: go_on starts what has the mark, if anything has.
            self.state = dict(EMPTY, paused='a disk had less than %d GB free' % (PAUSE // GB) if self.live else '')
            self.save()
        free = self.free = {disk: free_bytes(disk) for disk in DISKS}
        unread = [DISKS[d] for d in DISKS if free[d] is None]
        if unread:
            self.once('WARN', 'unread', 'The free space of %s cannot be read, so nothing is paused and nothing is started.' % ' and '.join(unread))
            self.paused_line()
            return
        low = min(free.values()) < PAUSE
        if not self.live:
            if low:
                self.once('INFO', 'would', 'Would pause the downloads now: %s. It is not switched on.' % self.why(free))
            elif self.state['told']:
                self.save(told='')
            return
        if self.state['told']:
            self.save(told='')
        if free[SYSTEM] < self.wanted(SYSTEM):
            before = free[SYSTEM]
            trim()
            free[SYSTEM] = free_bytes(SYSTEM) or before
            if free[SYSTEM] - before >= GB:
                self.say('INFO', 'The download image gave %d GB back to the system disk.' % ((free[SYSTEM] - before) // GB))
            low = min(free.values()) < PAUSE
        if low and not self.state['said']:
            self.save(paused=self.why(free), said=False)        # first, so that no search starts from here on
        if not self.state['paused']:
            return
        self.save(low=[d for d in DISKS if d in self.state['low'] or free[d] < PAUSE])
        if all(free[d] >= self.wanted(d) for d in DISKS):
            self.go_on(Client())
            return
        self.pause(Client(), low)
        self.save(said=True)
        self.paused_line()

    def wanted(self, disk):
        """The free space a disk needs. One that was never too full during this pause holds nothing back."""
        return GO_ON if self.state['paused'] and disk in self.state['low'] else PAUSE

    def why(self, free):
        return '%s had less than %d GB free' % (' and '.join(DISKS[d] for d in DISKS if free[d] < PAUSE), PAUSE // GB)

    def paused_line(self):
        """The line that keeps the message in Discord alive: at every run of a pause that has begun, also at one that can do
        nothing. Its text before the | never changes during one pause."""
        if self.live and self.state and self.state['paused'] and self.state['said']:
            known = [x for x in self.free.values() if x is not None]
            self.say('INFO', 'Downloads are paused: %s | free_gb=%s' % (self.state['paused'], min(known) // GB if known else 'unknown'))

    def pause(self, client, low):
        """Stop what runs. One that has the mark and runs was started by hand, and may go on while there is some room."""
        rows = [t for t in client.downloads() if t['state'] in RUNS and (low or not t['marked'])]
        if not rows:
            return
        forced = {t['hash'] for t in rows if t['state'] in FORCED or t.get('force_start')}
        self.save(forced=sorted(forced | set(self.state['forced'])))
        hashes = [t['hash'] for t in rows]
        client.tell('addTags', hashes, tags=TAG)    # first, so that no download is stopped without its mark
        client.tell('stop', hashes)
        self.say('INFO', 'Paused %s.' % plural(len(rows)))

    def go_on(self, client):
        """Start what has the mark, and take the mark off last, so that a run that is cut off is made good by the next."""
        rows = [t for t in client.downloads() if t['marked']]
        # Not only what shows as stopped: qBittorrent shows a new state a second or two late, and a start does no harm
        # to what runs. Only a forced start would be lost. A finished one stays as it is: forced, it would upload for good.
        loads = [t for t in rows if not t['state'].endswith('UP')]
        forced = [t['hash'] for t in loads if t['state'] in FORCED or t['hash'] in self.state['forced']]
        client.tell('start', [t['hash'] for t in loads if t['hash'] not in forced])
        client.tell('setForceStart', forced, value='true')
        client.tell('removeTags', [t['hash'] for t in rows], tags=TAG)
        said = self.state['said']
        self.save(paused='', low=[], said=False, forced=[])
        if rows or said:
            self.say('INFO', 'Started %s again.' % plural(len(rows)))

    def show(self):
        """--look: what it sees now, and what the next run would do."""
        free = {disk: free_bytes(disk) for disk in DISKS}
        for disk, name in DISKS.items():
            print('Free on %s: %s' % (name, 'cannot be read' if free[disk] is None else '%d GB' % (free[disk] // GB)))
        print('It pauses below %d GB on one of them, and goes on once each one that was below that has %d GB again.' % (PAUSE // GB, GO_ON // GB))
        print('It is switched %s.' % ('on' if self.live else 'off, so it only says what it would do'))
        rows = Client().downloads()
        print('%s run now, and %d are paused by this job.' % (plural(sum(t['state'] in RUNS for t in rows)), sum(t['marked'] for t in rows)))
        if None in free.values():
            print('Now: nothing is paused and nothing is started, because a disk cannot be read.')
        elif self.state and self.state['paused'] and any(free[d] < self.wanted(d) for d in DISKS):
            print('Now: the downloads stay paused.')
        elif min(free.values()) >= GO_ON:
            print('Now: there is enough room.')
        else:
            print('Now: the downloads would be paused.' if min(free.values()) < PAUSE else 'Now: nothing would change.')


def write_log(line):
    with open(LOGFILE, 'a') as f:
        f.write(line + '\n')


def switch(on):
    path = STATEDIR + '/on'
    if on:
        open(path, 'w').close()
        print('The download guard is on: it works from its next run.')
        return 0
    if os.path.exists(path):
        try:
            job = Job(live=True)
            if job.state is None:
                job.state = dict(EMPTY, said=True)
            job.go_on(Client())
        except NoAnswer:
            print('qBittorrent does not answer, so the paused downloads cannot be started. The download guard is still on. Please try again.', file=sys.stderr)
            return 1
        os.remove(path)
    print('The download guard is off: it only writes down what it would do.')
    return 0


def main(args):
    if args not in ([], ['--look'], ['--on'], ['--off']):
        print('Usage: download-guard.py [--look | --on | --off]', file=sys.stderr)
        return 64
    look = args == ['--look']
    try:
        if look:
            try:
                Job(os.path.exists(STATEDIR + '/on'), look).show()
            except NoAnswer:
                print('qBittorrent does not answer.')
            return 0
        os.makedirs(STATEDIR, mode=0o700, exist_ok=True)
        with open(LOCKFILE, 'w') as lock:
            try:
                # Someone at the switch waits for the run; the run after this one is only 5 minutes away.
                fcntl.flock(lock, fcntl.LOCK_EX | (0 if args else fcntl.LOCK_NB))
            except BlockingIOError:
                return 0
            if args:
                return switch(args == ['--on'])
            job = Job(os.path.exists(STATEDIR + '/on'))     # only now: --off may have been at work until here
            if os.path.exists(TRANSACTION):
                job.free = {disk: free_bytes(disk) for disk in DISKS}
                job.paused_line()
                return 0
            try:
                job.run()
            except NoAnswer:
                job.say('WARN', 'qBittorrent did not answer as expected; the next run tries again.')
                job.paused_line()
        return 0
    except Exception as e:
        # Never the text of an unforeseen error: it could hold a title or an address.
        if isinstance(e, PermissionError):
            text = 'it needs root'
        else:
            trace = e.__traceback__
            while trace.tb_next and trace.tb_next.tb_frame.f_code.co_filename == __file__:
                trace = trace.tb_next
            text = '%s in line %d' % (type(e).__name__, trace.tb_lineno)
        line = '[ERROR] [%s] download-guard cannot work: %s.' % (now().strftime('%Y-%m-%d %H:%M:%S'), text)
        print(line, file=sys.stderr)
        if not look:
            try:
                write_log(line)
            except OSError:
                pass
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
