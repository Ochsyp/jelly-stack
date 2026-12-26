#!/usr/bin/env python3
"""App settings harness

Runs host/app-settings.py on made-up files and databases of the six apps, in a scratch folder. They
hold what host/app-settings.json says, and private values beside it: keys, passwords, accounts,
addresses, names of sources. None of them may show up, whatever goes wrong. Needs no root, no app and
no network. Exits 1 on a failed check.

    python3 scripts/ci/app-settings-test.py
"""
import json
import pathlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT, LIST = ROOT / 'host/app-settings.py', ROOT / 'host/app-settings.json'
SCRATCH = pathlib.Path(tempfile.mkdtemp())
SRV = SCRATCH / 'srv'
PRIVATE = 'planted'                     # in every made-up private value, and in no output
failures = 0


def ok(what, got, want=True):
    global failures
    if got == want:
        print('ok   ' + what)
    else:
        failures += 1
        print('FAIL %s: got %r, expected %r' % (what, got, want))


def run(*args, listfile=LIST, srv=SRV):
    r = subprocess.run([sys.executable, '-I', '-B', SCRIPT, *args, '--list', listfile, '--srv', srv],
                       capture_output=True, text=True, timeout=60)
    out = r.stdout + r.stderr
    if PRIVATE in out or 'Traceback' in out:
        ok('no private value and no traceback in the output', out, '')
    return r.returncode, out


def wanted(app):
    """{setting: value} of one app, from the list."""
    out = {}
    for row in json.loads(LIST.read_text())[app]['settings']:
        for name in row['read'] if isinstance(row['read'], list) else [row['read']]:
            out[name] = row['is']
    return out


def part(want, kind):
    return {k.split(':', 1)[1]: v for k, v in want.items() if k.startswith(kind + ':')}


def table(db, name, rows):
    cols = list(dict.fromkeys(c for r in rows for c in r)) or ['Id']
    db.execute('create table %s (%s)' % (name, ', '.join('"%s"' % c for c in cols)))
    for r in rows:
        db.execute('insert into %s values (%s)' % (name, ','.join('?' * len(cols))), [r.get(c) for c in cols])


def xml(app, want):
    rows = {'ApiKey': PRIVATE, 'InstanceName': PRIVATE, 'BindAddress': PRIVATE, **part(want, 'xml')}
    (SRV / app / 'config.xml').write_text('<Config>%s</Config>' % ''.join(
        '<%s>%s</%s>' % (k, '' if v is None else v, k) for k, v in rows.items()))


def arr(app):
    want, films = wanted(app), app == 'radarr'
    (SRV / app).mkdir(parents=True)
    xml(app, want)
    db = sqlite3.connect(SRV / app / (app + '.db'))
    table(db, 'Config', [{'Key': 'rijndaelpassphrase', 'Value': PRIVATE}, {'Key': 'hmacsalt', 'Value': PRIVATE}]
          + [{'Key': k, 'Value': str(v)} for k, v in part(want, 'config').items()])
    table(db, 'NamingConfig', [{'Id': 1, **part(want, 'naming')}])
    sizes = part(want, 'size')
    groups = {'WEB 720p': [14, 5], 'WEB + Bluray 1080p': [15, 3, 7]}
    single = {'HDTV-720p': 4, 'HDTV-1080p': 9, 'Bluray-720p': 6}
    ids = {**single, 'WEBRip-720p': 14, 'WEBDL-720p': 5, 'WEBRip-1080p': 15, 'WEBDL-1080p': 3, 'Bluray-1080p': 7, 'SDTV': 1}
    table(db, 'QualityDefinitions', [{'Quality': i, 'Title': t, 'MinSize': sizes.get(t, 0)} for t, i in ids.items()])
    p, scores = part(want, 'profile'), part(want, 'score')
    items = [{'quality': 1, 'items': [], 'allowed': False}] + [
        {'id': 1000, 'name': q, 'allowed': True, 'items': [{'quality': i, 'allowed': True} for i in groups[q]]}
        if q in groups else {'quality': single[q], 'items': [], 'allowed': True} for q in reversed(p['qualities'])]
    table(db, 'CustomFormats', [{'Id': n, 'Name': f} for n, f in enumerate([*scores, PRIVATE], 1)])
    table(db, 'QualityProfiles', [
        {'Id': 1, 'Name': 'Any', 'Items': '[]', 'FormatItems': '[]'},
        {'Id': 7, 'Name': p['Name'], 'Items': json.dumps(items), 'MinFormatScore': p['MinFormatScore'],
         'CutoffFormatScore': p['CutoffFormatScore'], 'UpgradeAllowed': int(p['UpgradeAllowed']), 'Language': p.get('Language'),
         'FormatItems': json.dumps([{'format': n, 'score': s} for n, s in enumerate([*scores.values(), 0], 1)])}])
    table(db, 'Movies' if films else 'Series', [{'Title': PRIVATE, 'QualityProfileId': 7}] * 3)
    table(db, 'ReleaseProfiles', [{'Name': PRIVATE, 'Enabled': 1}] * want['count:rules'])
    table(db, 'ImportLists', []), table(db, 'Tags', [])
    table(db, 'DelayProfiles', [{'Id': 1, **part(want, 'delay')}])
    table(db, 'DownloadClients', [{'Name': PRIVATE, 'Settings': json.dumps({'password': PRIVATE, 'username': PRIVATE, **part(want, 'client')}),
                                   **{k: int(v) for k, v in part(want, 'clientrow').items()}}])
    table(db, 'Indexers', [{'Name': PRIVATE, 'EnableRss': 1, 'Settings': json.dumps(
        {'apiKey': PRIVATE, 'baseUrl': PRIVATE, **part(want, 'sources')})}] * 3)
    table(db, 'Notifications', [{'Name': PRIVATE, 'Settings': json.dumps({'apiKey': PRIVATE, 'host': PRIVATE, **part(want, 'notify')}),
                                 **{k: int(v) for k, v in part(want, 'notifyrow').items()}}])
    table(db, 'ScheduledTasks', [{'TypeName': 'NzbDrone.Core.Indexers.' + k, 'Interval': v} for k, v in part(want, 'task').items()])
    db.commit(), db.close()


def prowlarr():
    want = wanted('prowlarr')
    (SRV / 'prowlarr').mkdir(parents=True)
    xml('prowlarr', want)
    s, db = part(want, 'sources'), sqlite3.connect(SRV / 'prowlarr/prowlarr.db')
    rows = []
    for n, prio in enumerate(s['priorities']):
        tags = [1] * (n < s['solver']) + [2] * (n < s['films'])
        rows.append({'Name': PRIVATE, 'Enable': 1, 'Priority': prio, 'Tags': json.dumps(tags), 'AppProfileId': 1 if n else 2,
                     'Settings': json.dumps({'apiKey': PRIVATE, 'baseUrl': PRIVATE, 'baseSettings': {'queryLimit': s['own_limit'], 'queryTimeout': s['own_timeout']},
                                             'definitionFile': 'json-by-imdb' if n < s['own'] else PRIVATE})})
    table(db, 'Indexers', rows)
    table(db, 'Tags', [{'Id': 1, 'Label': 'flaresolverr'}, {'Id': 2, 'Label': 'movies'}])
    table(db, 'AppSyncProfiles', [{'Id': 1, 'EnableRss': 1}, {'Id': 2, 'EnableRss': int(s['first_feed'])}])
    table(db, 'Applications', [{'Implementation': a, 'SyncLevel': v, 'Settings': json.dumps({'apiKey': PRIVATE})} for a, v in part(want, 'sync').items()])
    table(db, 'IndexerProxies', [{'Implementation': 'FlareSolverr', 'Settings': json.dumps({'host': PRIVATE, **part(want, 'solver')})}])
    db.commit(), db.close()


def qbittorrent():
    want = wanted('qbittorrent')
    d = SRV / 'qbittorrent/qBittorrent'
    d.mkdir(parents=True)
    # The last line is the one qBittorrent does not know: it must never stand in for the real switch.
    lines = ['%s=%s' % (k, {True: 'true', False: 'false'}.get(v, v) if isinstance(v, bool) else v) for k, v in part(want, 'conf').items() if not k.endswith(('UseAlternativeGlobalSpeedLimit', 'BandwidthSchedulerEnabled'))]
    (d / 'qBittorrent.conf').write_text('\n'.join(['[Preferences]', 'WebUI\\Password_PBKDF2="%s"' % PRIVATE, 'WebUI\\Username=' + PRIVATE, *lines,
                                                   'Session\\ExcludedFileNames=' + ', '.join(want['excluded:names']),
                                                   'Session\\ExcludedFileNamesEnabled=true']) + '\n')
    (d / 'categories.json').write_text(json.dumps({c: {'save_path': ''} for c in want['categories:names']}))


def jackett():
    want = wanted('jackett')
    d = SRV / 'jackett/config/Jackett'
    (d / 'Indexers').mkdir(parents=True)
    (d / 'ServerConfig.json').write_text(json.dumps({'APIKey': PRIVATE, 'AdminPassword': PRIVATE, **part(want, 'server')}))
    for n in range(want['sites:count']):
        (d / 'Indexers' / ('%s%d.json' % (PRIVATE, n))).write_text('[]')
    e = SRV / 'qbittorrent/qBittorrent/nova3/engines'
    e.mkdir(parents=True)
    (e / 'jackett.json').write_text(json.dumps({'api_key': PRIVATE, 'url': 'http://jackett:9117', **part(want, 'search')}))


def bazarr():
    want = wanted('bazarr')
    (SRV / 'bazarr/config').mkdir(parents=True), (SRV / 'bazarr/db').mkdir()
    sections = {'auth': {'apikey': PRIVATE, 'username': PRIVATE, 'password': PRIVATE}}
    for k, v in part(want, 'yaml').items():
        s, _, name = k.partition('.')
        sections.setdefault(s, {})[name] = v
    for n in range(want['providers:machine_made']):
        sections[PRIVATE + str(n)] = {'password': PRIVATE, 'include_machine_translated': True}
    out = ''
    for s, rows in sections.items():
        out += s + ':\n' + ''.join('  %s: %s\n' % (k, {True: 'true', False: 'false'}.get(v, v) if isinstance(v, bool) else v) for k, v in rows.items())
        if s == 'general':
            out += '  enabled_providers:\n' + ('  - %s\n' % PRIVATE) * want['providers:sites'] + '  - embeddedsubtitles\n'
            out += '  allowed_hosts:\n  - %s\n' % PRIVATE
    (SRV / 'bazarr/config/config.yaml').write_text(out)
    db = sqlite3.connect(SRV / 'bazarr/db/bazarr.db')
    table(db, 'table_languages_profiles', [{'profileId': 1, 'name': PRIVATE, 'items': json.dumps([{'language': x} for x in want['profile:languages']])}])
    table(db, 'table_shows', [{'title': PRIVATE, 'profileId': 1}]), table(db, 'table_movies', [{'title': PRIVATE, 'profileId': 1}])
    db.commit(), db.close()


def fresh():
    if SRV.exists():
        shutil.rmtree(SRV)
    arr('sonarr'), arr('radarr'), prowlarr(), qbittorrent(), jackett(), bazarr()


def sql(app, text, *values):
    with sqlite3.connect(SRV / app / (app + '.db')) as db:
        db.execute(text, values)
    db.close()


data = json.loads(LIST.read_text())
total = sum(len(wanted(a)) for a in data)
fresh()
rc, out = run()
ok('everything as the pages say', (rc, '%d values compared, 0 differ' % total in out, 'DIFFERENT' in out), (0, True, False))
if rc:
    print(out)

sql('sonarr', 'update QualityProfiles set MinFormatScore = 0 where Id = 7')
rc, out = run()
ok('a changed number is named, with both values', (rc, 'the page says -6500, the app has 0' in out, ', 1 differ' in out), (1, True, True))
ok('  and the page', 'docs/apps/sonarr-radarr.md' in out)

fresh()
sql('radarr', "update QualityProfiles set Name = ? where Id = 7", PRIVATE)
sql('radarr', "update NamingConfig set MovieFolderFormat = ?", PRIVATE)
sql('sonarr', "update Config set Value = ? where Key = 'recyclebin'", PRIVATE)
sql('sonarr', 'update DownloadClients set Settings = ?', json.dumps({'tvCategory': PRIVATE, 'password': PRIVATE}))
xml('sonarr', {'xml:AuthenticationRequired': 'Enabled', 'xml:AuthenticationMethod': 'Forms', 'xml:AllowedHosts': PRIVATE})
c = SRV / 'qbittorrent/qBittorrent/qBittorrent.conf'
c.write_text(c.read_text().replace('*.exe', PRIVATE).replace('Session\\MaxUploads=1', 'Session\\MaxUploads=' + PRIVATE))
(SRV / 'qbittorrent/qBittorrent/categories.json').write_text(json.dumps({PRIVATE: {}, 'radarr': {}}))
rc, out = run()
ok('private words in listed settings: they differ, and are not shown', (rc, out.count('something else') >= 6), (1, True))

fresh()
sql('sonarr', 'insert into CustomFormats values (999, ?)', PRIVATE)
sql('sonarr', 'update QualityProfiles set FormatItems = ? where Id = 7', json.dumps([{'format': 999, 'score': 50}]))
rc, out = run()
ok('a format that is not on the list is counted, not named', (rc, 'scores not on the list' in out), (1, True))
fresh()
sql('radarr', 'update Movies set QualityProfileId = 1 where rowid = 1')
ok('a film with another profile is noticed', (run()[0], 'profile:others' in run()[1]), (1, True))

CONF, YAML = SRV / 'qbittorrent/qBittorrent/qBittorrent.conf', SRV / 'bazarr/config/config.yaml'
fresh()
CONF.write_text(CONF.read_text().replace('\nExcludedFileNamesEnabled=true', '\nExcludedFileNamesEnabled=false'))
rc, out = run()
ok('only the switch of the excluded names is off: noticed', (rc, 'ExcludedFileNamesEnabled: the page says on, the app has off' in out, ', 1 differ' in out), (1, True, True))
CONF.write_text(CONF.read_text().replace('\nExcludedFileNamesEnabled=false', ''))
rc, out = run()
ok('  and also when it is missing, which means off', (rc, 'ExcludedFileNamesEnabled: the page says on, the app has off' in out, ', 1 differ' in out), (1, True, True))
fresh()
CONF.write_text(CONF.read_text() + 'Session\\UseAlternativeGlobalSpeedLimit=true\n')
rc, out = run()
ok('the second set of speed limits is on: noticed', (rc, ', 1 differ' in out), (1, True))
for app in ('sonarr', 'radarr'):
    fresh()
    before, after = YAML.read_text().split('\n%s:\n' % app)
    YAML.write_text(before + '\n%s:\n' % app + after.replace('defer_search_signalr: true', 'defer_search_signalr: false', 1))
    rc, out = run()
    ok('Bazarr defers the search only for the other app, not for %s: noticed' % app, (rc, '%s.defer_search_signalr' % app in out, ', 1 differ' in out), (1, True, True))

for what, path in (('config.xml of Sonarr', 'sonarr/config.xml'), ('database of Radarr', 'radarr/radarr.db'), ('database of Prowlarr', 'prowlarr/prowlarr.db'),
                   ('settings of qBittorrent', 'qbittorrent/qBittorrent/categories.json'), ('settings of Jackett', 'jackett/config/Jackett/ServerConfig.json'),
                   ('database of Bazarr', 'bazarr/db/bazarr.db'), ('settings of Bazarr', 'bazarr/config/config.yaml')):
    fresh()
    (SRV / path).write_text('<%s "%s": {' % (PRIVATE, PRIVATE))
    rc, out = run()
    ok('broken %s: said, and the others are still compared' % what, (rc, 'could not be read' in out, out.count('all as the page')), (2, True, 5))
    (SRV / path).unlink()
    rc, out = run()
    ok('missing %s: the same' % what, (rc, 'could not be read' in out), (2, True))

fresh()
before = {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in SRV.rglob('*') if p.is_file()}
run()
ok('it changes nothing', {p: (p.read_bytes(), p.stat().st_mtime_ns) for p in SRV.rglob('*') if p.is_file()} == before)

bad = SCRATCH / 'bad.json'
for app, name in (('sonarr', 'xml:ApiKey'), ('sonarr', 'config:hmacsalt'), ('sonarr', 'client:password'), ('qbittorrent', 'conf:WebUI\\Username'),
                  ('jackett', 'server:AdminPassword'), ('bazarr', 'yaml:auth.apikey'), ('jackett', 'search:url'), ('sonarr', 'sources:baseUrl')):
    bad.write_text(json.dumps({app: {'page': data[app]['page'], 'settings': [{'read': name, 'is': 1, 'page': 'x'}]}}))
    rc, out = run(listfile=bad)
    ok('a list that asks for %s is refused' % name, (rc, 'is private' in out), (2, True))
bad.write_text(json.dumps({'sonarr': {'page': 'x', 'settings': [{'read': 'naming:Id" from sqlite_master --', 'is': 1, 'page': 'x'}]}}))
ok('a list cannot smuggle in another question', run(listfile=bad)[0], 2)

ok('the pages say what the list says', run('--pages'), (0, 'The pages say what the list says: %d values.\n' % total))
for change in ({'page': 'words that stand on no page'}, {'is': 4711}):
    d = json.loads(LIST.read_text())
    next(r for r in d['sonarr']['settings'] if r['read'] == 'profile:MinFormatScore').update(change)
    bad.write_text(json.dumps(d))
    ok('a list and a page that differ: %s' % list(change)[0], run('--pages', listfile=bad)[0], 1)

shutil.rmtree(SCRATCH)
print('FAILED: %d' % failures if failures else 'All checks of the app settings passed.')
sys.exit(1 if failures else 0)
