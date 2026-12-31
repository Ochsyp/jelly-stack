#!/usr/bin/env python3

# -------------------------------------------------------
# App settings
#
# docs/apps/ says how the apps are set up, but the apps keep their settings themselves. This script
# compares the two: host/app-settings.json lists each setting with its value and the words on the
# page. Run it before a release, and correct the page or the app where they differ.
#
# It only reads, and asks no app. Those files also hold keys, accounts and the names of sources. So:
#   - it takes nothing out of them but the settings on the list, and refuses a list with a private one;
#   - it shows a text from an app only when that text stands on the list too, else "something else";
#   - an error names the app and the kind of error, never what was read.
# scripts/ci/app-settings-test.py tests it, with private values in every file.
#
#   sudo /srv/jelly-stack/host/app-settings.py             # compare the apps with the pages
#   host/app-settings.py --pages                           # compare the list with the pages, as CI does
#
# Exits 0 when all is the same, 1 when something differs, 2 when something could not be read.
# -------------------------------------------------------

import argparse
import glob
import ipaddress
import json
import pathlib
import re
import sqlite3
import sys
import tomllib
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[1]
APPS = {'sonarr': 'Sonarr', 'radarr': 'Radarr', 'prowlarr': 'Prowlarr', 'qbittorrent': 'qBittorrent',
        'jackett': 'Jackett', 'bazarr': 'Bazarr', 'tdarr': 'Tdarr', 'jellyfin': 'Jellyfin', 'seerr': 'Seerr',
        'pihole': 'Pi-hole', 'youtube': 'YouTube Manager'}
PRIVATE = re.compile(r'key|pass|token|secret|user|salt|cookie|url|host|address|mail|hook|hash', re.I)
# Two compared with "empty", and two switches. What the first two hold is never shown.
NOT_PRIVATE = {'xml:AllowedHosts', 'themes:ThemeSongUrlTemplate', 'enhanced:JellyseerrAutoImportUsers',
               'home:AllowUserOverride'}
# qBittorrent writes a switch only once someone has touched it. Until then it is off.
SWITCHES = {'ExcludedFileNamesEnabled', 'Session\\UseAlternativeGlobalSpeedLimit', 'Session\\BandwidthSchedulerEnabled',
            'Session\\Preallocation', 'Advanced\\RecheckOnCompletion'}
OWN_SOURCES = ('json-by-imdb', 'json-by-source')        # indexer-definitions/
JELLYFIN_PLUGINS = {'enhanced': 'JellyfinEnhanced', 'tweaks': 'JellyTweaks', 'tmdb': 'Tmdb', 'cleaner': 'SessionCleaner',
                    'boxsets': 'TMDbBoxSets', 'themes': 'ThemeSongs', 'home': 'HomeScreenSections'}
JELLYFIN_RIGHTS = {'hidden': 1, 'delete_media': 10, 'collections': 21, 'subtitles': 22}    # its PermissionKind
BLOCKLISTS = {'/hagezi/dns-blocklists/main/adblock/multi.txt': 'HaGeZi Multi', '//small.oisd.nl/': 'OISD small',
              '/StevenBlack/hosts/master/hosts': 'StevenBlack'}


class BadList(Exception):
    pass


def database(path):
    db = sqlite3.connect('file:%s?mode=ro' % path, uri=True, timeout=30)
    db.row_factory = sqlite3.Row
    return lambda text, *values: db.execute(text, values).fetchall()


def plain(v):
    """The text of a settings file as a value: 'True' and 'false' as bool, '14' as number."""
    if not isinstance(v, str):
        return v
    v = v.strip()
    if v.lower() in ('true', 'false'):
        return v.lower() == 'true'
    if re.fullmatch(r'-?\d+(\.\d+)?', v):
        return float(v) if '.' in v else int(v)
    return v or None


def from_xml(path, name):
    return plain(ET.parse(path).findtext(name) or '')


# --- one reader for each app: (folder, names) -> {name: value}. Each takes only what it is asked for ---

def arr(srv, app, names):
    folder = srv / app
    ask = database(folder / (app + '.db'))
    profiles = {r['Id']: r for r in ask('select * from QualityProfiles')}
    table = {'sonarr': 'Series', 'radarr': 'Movies'}[app]
    used = [r[0] for r in ask('select QualityProfileId from %s group by 1 order by count(*) desc' % table)]
    profile = profiles[used[0]]
    titles = {r['Quality']: r['Title'] for r in ask('select Quality, Title from QualityDefinitions')}
    formats = {r['Id']: r['Name'] for r in ask('select Id, Name from CustomFormats')}
    scores = {formats[f['format']]: f['score'] for f in json.loads(profile['FormatItems'])}
    listed = {n.split(':', 1)[1] for n in names if n.startswith('score:')}

    def the_only(text, column):
        rows = ask(text)
        return plain(rows[0][column]) if len(rows) == 1 else '%d rows' % len(rows)

    def inside(rows, name):
        """The value all of ROWS have in their settings, or None."""
        found = [json.loads(r['Settings']).get(name) for r in rows]
        return found[0] if found and all(f == found[0] for f in found) else None

    def one(name):
        kind, what = name.split(':', 1)
        if kind == 'xml':
            return from_xml(folder / 'config.xml', what)
        if kind == 'config':
            rows = ask('select Value from Config where Key = ?', what)
            return plain(rows[0][0]) if rows else None
        if kind == 'naming':
            return the_only('select * from NamingConfig', what)
        if kind == 'delay':
            return the_only('select * from DelayProfiles', what)
        if kind == 'size':
            rows = ask('select MinSize from QualityDefinitions where Title = ?', what)
            return rows[0][0] if rows else None
        if kind == 'score':
            return scores.get(what)
        if kind == 'scores':
            return sum(1 for f, s in scores.items() if s and f not in listed)
        if kind == 'count':
            return ask({'rules': 'select count(*) from ReleaseProfiles where Enabled', 'lists': 'select count(*) from ImportLists',
                        'tags': 'select count(*) from Tags'}[what])[0][0]
        if kind == 'task':
            rows = ask('select Interval from ScheduledTasks where TypeName like ?', '%.' + what)
            return rows[0][0] if rows else None
        if kind == 'client':
            return inside(ask('select Settings from DownloadClients'), what)
        if kind == 'clientrow':
            return the_only('select * from DownloadClients', what)
        if kind == 'notify':
            return inside(ask('select Settings from Notifications'), what)
        if kind == 'notifyrow':
            return the_only('select * from Notifications', what)
        if kind == 'sources':
            return inside(ask('select Settings from Indexers'), what)
        if kind == 'profile' and what == 'others':
            return len(used) - 1
        if kind == 'profile' and what == 'qualities':
            return [i.get('name') or titles[i['quality']] for i in reversed(json.loads(profile['Items'])) if i['allowed']]
        if kind == 'profile':
            return plain(profile[what])
        raise BadList(name)
    return {n: one(n) for n in names}


def prowlarr(srv, app, names):
    folder = srv / app
    ask = database(folder / 'prowlarr.db')
    rows = ask('select Priority, Tags, AppProfileId, Settings from Indexers where Enable order by Priority')
    tag = {r['Label']: r['Id'] for r in ask('select Id, Label from Tags')}
    feed = {r['Id']: bool(r['EnableRss']) for r in ask('select Id, EnableRss from AppSyncProfiles')}

    def own(name):
        """The value both kinds of source of this repository have, or None."""
        found = {(s.get('baseSettings') or {}).get(name) for s in (json.loads(r['Settings']) for r in rows)
                 if s.get('definitionFile') in OWN_SOURCES}
        return found.pop() if len(found) == 1 else None

    def tagged(label):
        return sum(tag.get(label) in json.loads(r['Tags']) for r in rows)

    def one(name):
        kind, what = name.split(':', 1)
        if kind == 'xml':
            return from_xml(folder / 'config.xml', what)
        if kind == 'sync':
            return {r[0]: r[1] for r in ask('select Implementation, SyncLevel from Applications')}.get(what)
        if kind == 'solver':
            return json.loads(ask('select Settings from IndexerProxies')[0][0]).get(what)
        if kind == 'sources':
            return {'count': lambda: len(rows), 'priorities': lambda: [r['Priority'] for r in rows],
                    'solver': lambda: tagged('flaresolverr'), 'films': lambda: tagged('movies'),
                    'own': lambda: sum(json.loads(r['Settings']).get('definitionFile') in OWN_SOURCES for r in rows),
                    'own_limit': lambda: own('queryLimit'), 'own_timeout': lambda: own('queryTimeout'),
                    'first_feed': lambda: feed[rows[0]['AppProfileId']],
                    'other_feeds_off': lambda: sum(not feed[r['AppProfileId']] for r in rows[1:])}[what]()
        raise BadList(name)
    return {n: one(n) for n in names}


def qbittorrent(srv, app, names):
    folder = srv / app / 'qBittorrent'
    keys = {n[5:] for n in names if n.startswith('conf:')} | {'Session\\ExcludedFileNames'}
    conf = {}
    with open(folder / 'qBittorrent.conf', encoding='utf-8') as f:
        for line in f:
            key, _, value = line.partition('=')
            if key in keys:
                conf[key] = value

    def one(name):
        kind, what = name.split(':', 1)
        if kind == 'conf':
            return plain(conf.get(what, 'false' if what in SWITCHES else None))
        if name == 'excluded:names':
            return sorted(x.strip() for x in conf.get('Session\\ExcludedFileNames', '').split(',') if x.strip())
        if name == 'categories:names':
            return sorted(json.loads((folder / 'categories.json').read_text()))
        raise BadList(name)
    return {n: one(n) for n in names}


def jackett(srv, app, names):
    folder = srv / app / 'config/Jackett'
    server = json.loads((folder / 'ServerConfig.json').read_text())
    search = json.loads((srv / 'qbittorrent/qBittorrent/nova3/engines/jackett.json').read_text())

    def one(name):
        kind, what = name.split(':', 1)
        if name == 'sites:count':
            return len(glob.glob(glob.escape(str(folder)) + '/Indexers/*.json'))
        if kind in ('server', 'search'):
            return {'server': server, 'search': search}[kind].get(what)
        raise BadList(name)
    return {n: one(n) for n in names}


def own_network(text):
    """Whether this is the stack's internal network, whose fixed range squid.conf names too."""
    ranges = re.findall(r'^acl localnet src (\S+)', (ROOT / 'squid/squid.conf').read_text(), re.M)
    try:
        return [ipaddress.ip_network(text)] == [ipaddress.ip_network(r) for r in ranges]
    except ValueError:
        return False


def bazarr(srv, app, names):
    # A line of its settings is "section:", "  name: value" or "  - entry"; nothing else is needed.
    section = name = ''
    values, sites, proxies, machine = {}, [], [], 0
    with open(srv / app / 'config/config.yaml', encoding='utf-8') as f:
        for line in f:
            if m := re.match(r'(\w+):', line):
                section, name = m[1], ''
            elif m := re.match(r'  (\w+): ?(.*)', line):
                name = '%s.%s' % (section, m[1])
                if 'yaml:' + name in names:
                    values[name] = plain(m[2].strip('\'"'))
                machine += m[1] in ('include_ai_translated', 'include_machine_translated') and plain(m[2]) is True
            elif name == 'general.enabled_providers' and line.strip().startswith('- '):
                sites.append(line.strip()[2:])
            elif name == 'general.trusted_proxy' and line.strip().startswith('- '):
                proxies.append(line.strip()[2:].strip('\'"'))
    if not values:
        raise ValueError
    ask = database(srv / app / 'db/bazarr.db')
    profiles = ask('select profileId, items from table_languages_profiles')

    def one(name):
        kind, what = name.split(':', 1)
        if kind == 'yaml':
            return values.get(what)
        if kind == 'providers':
            return {'sites': len([s for s in sites if s != 'embeddedsubtitles']), 'inside': 'embeddedsubtitles' in sites, 'machine_made': machine}[what]
        if name == 'proxy:own_network':  # the address itself is never shown
            return len(proxies) == 1 and own_network(proxies[0])
        if name == 'profile:languages':
            return [i['language'] for i in json.loads(profiles[0]['items'])]
        if name == 'profile:others':
            return len(profiles) - 1 + sum(ask('select count(*) from %s where profileId is not ?' % t, profiles[0]['profileId'])[0][0]
                                           for t in ('table_shows', 'table_movies'))
        raise BadList(name)
    return {n: one(n) for n in names}


def tdarr(srv, app, names):
    folder = srv / app
    ask = database(folder / 'server/Tdarr/DB2/SQL/database.db')
    server = json.loads((folder / 'configs/Tdarr_Server_Config.json').read_text())
    own = json.loads((folder / 'configs/Tdarr_Node_Config.json').read_text())['nodeName']

    def rows(table):
        return [json.loads(r[0]) for r in ask('select json_data from %s' % table)]
    everything, libraries = rows('settingsglobaljsondb')[0], rows('librarysettingsjsondb')
    node = next(n for n in rows('nodejsondb') if own in (n['_id'], n.get('nodeName')))
    limits = {int(h['_id'][:2]): h for h in node['schedule']}
    busy = sorted(h for h in limits if limits[h]['transcodecpu'])

    def the_same(values):
        return values[0] if values and all(v == values[0] for v in values) else None

    def one(name):
        kind, what = name.split(':', 1)
        if kind == 'server':
            return server.get(what)
        if kind == 'global':
            return everything.get(what)
        if name == 'library:names':
            return sorted(x['name'] for x in libraries)
        if name == 'each:all_hours':
            return all(h['checked'] for x in libraries for h in x['schedule'])
        if name == 'flow:shared':
            return all(x['decisionMaker']['settingsFlows'] for x in libraries) and len({x['flowId'] for x in libraries}) == 1
        if kind == 'each':
            return the_same([x.get(what) for x in libraries])
        if name == 'node:hours':        # from, to; or each hour when there are gaps
            return [busy[0], busy[-1] + 1] if busy and len(busy) == busy[-1] - busy[0] + 1 else busy
        if name in ('node:transcodecpu', 'node:healthcheckcpu'):
            return the_same([limits[h][what] for h in busy])
        if kind == 'node':
            return bool(node.get(what))
        raise BadList(name)
    return {n: one(n) for n in names}


def jellyfin(folder, app, names):
    libraries = {pathlib.Path(p).parent.name: ET.parse(p).getroot() for p in glob.glob(glob.escape(str(folder)) + '/root/default/*/options.xml')}
    plugins = [json.loads(pathlib.Path(p).read_text()) for p in glob.glob(glob.escape(str(folder)) + '/plugins/*/meta.json')]
    ask = database(folder / 'data/jellyfin.db')

    def option(library, what):
        """One option of a library: its value, or the entries of a list, or None when it is empty."""
        found = libraries[library].find(what)
        return None if found is None else [e.text for e in found] if len(found) else plain(found.text or '')

    def one(name):
        kind, what = name.split(':', 1)
        if kind in ('system', 'network', 'encoding'):
            return from_xml(folder / ('config/%s.xml' % kind), what)
        if kind in JELLYFIN_PLUGINS:
            return from_xml(folder / ('plugins/configurations/Jellyfin.Plugin.%s.xml' % JELLYFIN_PLUGINS[kind]), what)
        if name == 'branding:imports':
            return (ET.parse(folder / 'config/branding.xml').findtext('CustomCss') or '').count('@import')
        if name == 'libraries:names':
            return sorted(libraries)
        if kind == 'library':
            return option(*what.split('.'))
        if kind == 'every':             # Collections holds no files
            found = [option(x, what) for x in sorted(libraries) if x != 'Collections']
            return found[0] if all(f == found[0] for f in found) else 'not the same in every library'
        if kind == 'fetchers':
            return sorted({e.text for e in libraries[what].iterfind('.//MetadataFetchers/*')})
        if kind == 'rights':
            have = {bool(r[0]) for r in ask('select Value from Permissions where Kind = ?', JELLYFIN_RIGHTS[what])}
            return {(True,): 'everyone', (False,): 'nobody'}.get(tuple(have), 'some')
        if name == 'lock:tries':        # an administrator is left out on purpose
            tries = {r[0] for r in ask('select LoginAttemptsBeforeLockout from Users u where not exists '
                                       '(select 1 from Permissions p where p.UserId = u.Id and p.Kind = 0 and p.Value)')}
            return tries.pop() if len(tries) == 1 else 'not the same for every account'
        if name == 'lock:administrator':
            return any(r[0] is not None and r[0] > 0 for r in ask('select LoginAttemptsBeforeLockout from Users u where exists '
                                                                 '(select 1 from Permissions p where p.UserId = u.Id and p.Kind = 0 and p.Value)'))
        if name == 'sources:count':
            return len(ET.parse(folder / 'config/system.xml').getroot().findall('PluginRepositories/RepositoryInfo'))
        if kind == 'plugins':
            return {'count': len(plugins), 'self_update': sum(p['autoUpdate'] is True for p in plugins),
                    'active': sum(p['status'] == 'Active' for p in plugins)}[what]
        raise BadList(name)
    return {n: one(n) for n in names}


def seerr(srv, app, names):
    all_of_it = json.loads((srv / app / 'config/settings.json').read_text())
    agents = all_of_it['notifications']['agents']

    def one(name):
        kind, what = name.split(':', 1)
        if kind in ('main', 'jellyfin'):
            return all_of_it[kind].get(what)
        if name == 'network:proxy':
            return all_of_it['network']['proxy']['enabled']
        if kind == 'network':
            return all_of_it['network'].get(what)
        if name == 'libraries:on':
            return sorted(x['name'] for x in all_of_it['jellyfin']['libraries'] if x['enabled'])
        if kind == 'quota':             # 0 or missing means no limit
            return all_of_it['main']['defaultQuotas'][what].get('quotaLimit') or 0
        if kind in ('sonarr', 'radarr'):
            servers = all_of_it[kind]
            return servers[0].get(what) if len(servers) == 1 else '%d servers' % len(servers)
        if kind == 'job':
            return all_of_it['jobs'][what]['schedule']
        if name == 'agents:others':
            return sum(bool(a['enabled']) for n, a in agents.items() if n != 'discord')
        if kind == 'discord':
            return agents['discord']['options'].get(what) if what == 'enableMentions' else agents['discord'].get(what)
        raise BadList(name)
    return {n: one(n) for n in names}


def pihole(srv, app, names):
    folder = srv / app / 'etc-pihole'
    values = tomllib.loads((folder / 'pihole.toml').read_text())
    ask = database(folder / 'gravity.db')

    def one(name):
        kind, what = name.split(':', 1)
        if kind == 'toml':
            at = values
            for step in what.split('.'):
                at = at[step]
            return at
        if name == 'lists:on':
            return sorted(next((n for end, n in BLOCKLISTS.items() if r[0].endswith(end)), 'another list')
                          for r in ask('select address from adlist where enabled'))
        raise BadList(name)
    return {n: one(n) for n in names}


def youtube(srv, app, names):
    ask = database(srv / 'youtube-manager/data/youtube.db')
    counts = {'subscriptions:off': 'not enabled', 'subscriptions:older': 'backfill_existing'}
    if set(names) - set(counts):
        raise BadList
    return {n: ask('select count(*) from subscriptions where ' + counts[n])[0][0] for n in names}


READERS = {'sonarr': arr, 'radarr': arr, 'prowlarr': prowlarr, 'qbittorrent': qbittorrent, 'jackett': jackett, 'bazarr': bazarr,
           'tdarr': tdarr, 'jellyfin': jellyfin, 'seerr': seerr, 'pihole': pihole, 'youtube': youtube}


# --- the list ---

def load(path):
    """{app: (page, {setting: (value, words, in_words)})}; stops at a private or malformed name."""
    out = {}
    for app, part in json.loads(pathlib.Path(path).read_text()).items():
        if app not in READERS:
            raise BadList('the list names an app this script does not read')
        rows = {}
        for r in part['settings']:
            for name in r['read'] if isinstance(r['read'], list) else [r['read']]:
                if not re.fullmatch(r'[a-z]+:[\w .,()/\\&+:-]+', name):
                    raise BadList('the list holds a name in the wrong form')
                if PRIVATE.search(name) and name not in NOT_PRIVATE:
                    raise BadList('the list asks for %s, which is private' % name)
                if name in rows:
                    raise BadList('the list holds %s twice' % name)
                rows[name] = (r['is'], r['page'], r.get('in_words', False))
        out[app] = (part['page'], rows)
    return out


def pages(data):
    """What the list says must stand on the page: the words, and in them the number."""
    bad = 0
    for app, (page, rows) in data.items():
        text = ' '.join((ROOT / page).read_text().split())
        for name, (value, words, in_words) in rows.items():
            number = isinstance(value, (int, float)) and not isinstance(value, bool)
            if words not in text:
                print('DIFFERENT  %s, %s: these words are not on %s: %s' % (APPS[app], name, page, words))
            elif number and not in_words and not re.search(r'(?<![\d.-])%s(?![\d]|\.\d)' % re.escape(str(value)), words):
                print('DIFFERENT  %s, %s: the list says %s, its words on the page do not: %s' % (APPS[app], name, value, words))
            else:
                continue
            bad += 1
    if not bad:
        print('The pages say what the list says: %d values.' % sum(len(r) for _, r in data.values()))
    return 1 if bad else 0


def compare(data, srv, jellyfin_folder):
    known = {x for _, rows in data.values() for v, _, _ in rows.values() for x in (v if isinstance(v, list) else [v]) if isinstance(x, str)}

    def show(v):
        if isinstance(v, bool):
            return 'on' if v else 'off'
        if v is None:
            return 'nothing'
        if isinstance(v, (int, float)):
            return str(v)
        if isinstance(v, list):
            return ', '.join(map(show, v)) if v and all(show(x) != 'something else' for x in v) else 'something else (%d entries)' % len(v)
        return v if v in known else 'something else'

    total = differ = failed = 0
    for app, (page, rows) in data.items():
        try:
            now = READERS[app](jellyfin_folder if app == 'jellyfin' else srv, app, list(rows))
        except BadList:
            raise BadList('the list asks %s for a setting this script cannot read' % APPS[app]) from None
        except Exception as e:                  # its text could hold what was read
            print('%s could not be read (%s).%s' % (APPS[app], type(e).__name__, ' Run this with sudo.' if isinstance(e, PermissionError) else ''))
            failed += 1
            continue
        # True and 1 are the same here: the databases store a switch as a number.
        bad = [n for n, (value, _, _) in rows.items() if now[n] != value]
        for n in bad:
            label = 'scores not on the list' if n == 'scores:others' else n
            value = rows[n][0]
            got = bool(now[n]) if isinstance(value, bool) and now[n] in (0, 1) else now[n]
            print('  DIFFERENT  %s, %s: the page says %s, the app has %s (%s)' % (APPS[app], label, show(value), show(got), page))
        print('%s: %d values, %s' % (APPS[app], len(rows), '%d differ' % len(bad) if bad else 'all as the page says'))
        total, differ = total + len(rows), differ + len(bad)
    print('%d values compared, %d differ%s. Nothing was changed.' % (total, differ, ', %d apps could not be read' % failed if failed else ''))
    return 2 if failed else 1 if differ else 0


def main():
    p = argparse.ArgumentParser(description='Compare the settings of the apps with docs/apps/.')
    p.add_argument('--pages', action='store_true', help='compare the list with the pages instead')
    p.add_argument('--list', default=ROOT / 'host/app-settings.json', help=argparse.SUPPRESS)
    p.add_argument('--srv', type=pathlib.Path, default=ROOT, help=argparse.SUPPRESS)
    p.add_argument('--jellyfin', type=pathlib.Path, default='/mnt/jellyfin-config', help=argparse.SUPPRESS)
    a = p.parse_args()
    try:
        data = load(a.list)
        return pages(data) if a.pages else compare(data, a.srv, a.jellyfin)
    except BadList as e:
        print('The list cannot be used: %s.' % e)
        return 2


if __name__ == '__main__':
    sys.exit(main())
