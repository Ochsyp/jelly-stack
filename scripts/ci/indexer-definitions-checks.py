#!/usr/bin/env python3
"""The checks of scripts/ci/indexer-definitions-real.sh. They run in a container beside Prowlarr and ask
it as Sonarr and Radarr do, against the made-up sources of indexer-definitions-fake.py.

    add          add both sources, as a host does that has them already
    answer       both sources that are there still answer
    placeholder  put the placeholder address back into the first source and switch it off
    full         what each definition makes of good, empty and broken answers
"""
import http.client
import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

BASE = 'http://prowlarr:9696'
SITE = 'http://madeupx.example.invalid:8080/'
with open('/prowlarr/config.xml') as f:
    KEY = re.search(r'<ApiKey>(.*?)</ApiKey>', f.read())[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
failures = 0


def check(what, good, seen=''):
    global failures
    failures += not good
    print('PASS ' if good else 'FAIL ', what, '' if good else '-- got %s' % str(seen).replace(KEY, '***')[:300])


def api(path, data=None, method=None):
    body = None if data is None else json.dumps(data).encode()
    request = urllib.request.Request(BASE + path, body, {'X-Api-Key': KEY, 'Content-Type': 'application/json'}, method=method)
    try:
        with opener.open(request, timeout=100) as answer:
            text = answer.read().decode()
            return answer.status, json.loads(text) if text[:1] in ('[', '{') else text
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def rows(path):
    """A list of Prowlarr's. Right after its start it can answer /ping already, but a list with an error."""
    until = time.monotonic() + 60
    while True:
        status, body = api(path)
        if status == 200 and isinstance(body, list):
            return body
        if time.monotonic() > until:
            sys.exit('FAIL  %s gave no list in 60 seconds: %s %s' % (path, status, str(body).replace(KEY, '***')[:300]))
        time.sleep(2)


def set_mode(mode):
    opener.open(urllib.request.Request(SITE + 'mode', mode.encode())).read()


def asked():
    return json.loads(opener.open(SITE + 'asked').read())


def ask(source, query, mode='ok'):
    """One request as an app sends it: the status, the entries, and what the source was asked."""
    set_mode(mode)
    status, text = api('/%d/api?extended=1&apikey=%s&%s' % (source, KEY, query))
    if status != 200 or not text.startswith('<?xml'):
        if mode in ('ok', 'ignores-id'):
            sys.exit('FAIL  a search was not answered: %s %s' % (status, str(text).replace(KEY, '***')[:300]))
        return status, text, asked()
    entries = []
    for item in ET.fromstring(text).iter('item'):
        attrs = {x.get('name'): x.get('value') for x in item.iter('{http://torznab.com/schemas/2015/feed}attr')}
        entries.append({'title': item.findtext('title'), 'size': item.findtext('size'), 'link': item.findtext('link'), 'attrs': attrs})
    return status, entries, asked()


def add(definition, name, priority, **settings):
    source = next(x for x in rows('/api/v1/indexer/schema') if x.get('definitionName') == definition)
    source.update(name=name, priority=priority, enable=True, appProfileId=1)
    settings['baseUrl'] = SITE
    for field in source['fields']:
        field['value'] = settings.get(field['name'], field.get('value'))
    set_mode('ok')
    return api('/api/v1/indexer', source)


def fresh():
    """Both sources new, so that no pause of an earlier check counts."""
    for source in rows('/api/v1/indexer'):
        api('/api/v1/indexer/%d' % source['id'], method='DELETE')
    ids = []
    for status, body in (add('json-by-imdb', 'By id', 25), add('json-by-source', 'By site', 11, source='siteone')):
        if status != 201:
            sys.exit('FAIL  a source cannot be added: %s %s' % (status, str(body).replace(KEY, '***')[:300]))
        ids.append(body['id'])
    return ids


def groups(entries):
    return {x['title'].rsplit('-', 1)[-1]: int(x['attrs']['seeders']) for x in entries}


SEASON = 't=tvsearch&cat=5000&imdbid=tt9999990&season=12'
FILM = 't=movie&cat=2000&q=Made+Up+Film+2026'


def answer():
    ids = {x['name']: x['id'] for x in rows('/api/v1/indexer')}
    check('both sources are there', set(ids) == {'By id', 'By site'}, ids)
    for name, query, count in (('By id', SEASON, 230), ('By site', FILM, 2)):
        status, entries, _ = ask(ids[name], query)
        check('%s finds %d entries' % (name, count), status == 200 and len(entries) == count, (status, entries))


def full():
    by_id, by_site = fresh()
    status, entries, seen = ask(by_id, 't=tvsearch&cat=5000')
    check('by id: the feed is one request with 100 entries', len(entries) == 100 and len(seen) == 1 and 'imdb_id' not in seen[0], seen)
    check('by id: no title ends with the name of the site', all(x['title'].endswith('-GRP') for x in entries), entries[:2])
    check('by id: an entry nobody shares keeps 0 seeders', any(x['attrs']['seeders'] == '0' for x in entries))
    check('by id: every entry has a size and a hash', all(int(x['size']) >= 10**9 and x['attrs'].get('infohash') for x in entries))
    status, entries, seen = ask(by_id, SEASON + '&ep=15')
    check('by id: a search reads three pages', len(entries) == 230 and len(seen) == 3 and all('imdb_id=9999990' in x for x in seen), seen)
    check("by id: the source's own id is not passed on", not any(k.startswith('imdb') for x in entries for k in x['attrs']))
    status, entries, seen = ask(by_id, 't=tvsearch&cat=5000&imdbid=tt9999991&season=1')
    check('by id: an empty second page is no error', len(entries) == 100 and len(seen) == 2, (status, len(entries), seen))
    status, entries, seen = ask(by_id, 't=tvsearch&cat=5000&imdbid=tt9999992&season=1')
    check('by id: an unknown show finds nothing', status == 200 and entries == [] and len(seen) == 1, (status, entries, seen))
    status, entries, seen = ask(by_id, 't=tvsearch&cat=5000&q=Unheard+Of+Title&season=1&ep=1')
    check('by id: a name that fits nothing finds nothing', status == 200 and entries == [], (status, entries))
    status, entries, seen = ask(by_id, SEASON, 'ignores-id')
    check('by id: an ignored id brings only other titles', status == 200 and all(x['title'].startswith('Feed Show') for x in entries), status)

    status, entries, seen = ask(by_site, 't=tvsearch&cat=5000,5030,5040')
    check('by site: the feed asks for series of this site only', seen[0].startswith('/v2/browse?') and 't=siteone' in seen[0] and '3000000' not in seen[0], seen)
    check('by site: 0 seeders for a trap, an uncounted entry and one without a magnet link',
          groups(entries) == {'NEW': 41, 'NOBODY': 0, 'TRAP': 0, 'NOTCOUNTED': 0, 'NOMAGNET': 0, 'SUBCAT': 7}, groups(entries))
    status, entries, seen = ask(by_site, 't=tvsearch&cat=5000&q=Made+Up+Show&season=12')
    check('by site: a season search names the season', 'q=Made+Up+Show+S12&' in seen[0] and len(entries) == 6, seen)
    status, entries, seen = ask(by_site, FILM)
    check('by site: a film search asks for films only', '2000000' not in seen[0] and groups(entries) == {'GRP': 12, 'WORST': 0}, (seen, entries))
    link = urllib.parse.urlsplit(next(x['link'] for x in entries if x['title'].endswith('-GRP')))
    connection = http.client.HTTPConnection('prowlarr', 9696, timeout=30)
    connection.request('GET', '%s?%s' % (link.path, link.query))
    got = connection.getresponse()
    check('by site: the download is the magnet link', got.status in (301, 302) and (got.getheader('Location') or '').startswith('magnet:?xt=urn:btih:'), got.status)

    # Whatever goes wrong at a source must pause it, not look like "found nothing".
    for mode in ('500', '429', 'check', 'html', 'lost-list', 'lost-field'):
        for name, source, query in zip(('by id', 'by site'), fresh(), (SEASON, FILM)):
            status, entries, _ = ask(source, query, mode)
            paused = any(x['indexerId'] == source for x in rows('/api/v1/indexerstatus'))
            check('%s: the answer "%s" pauses the source' % (name, mode), status == 429 and paused, (status, entries))
    fresh()
    status, body = add('json-by-source', 'No site', 11)
    check('by site: without a site it finds nothing and is not accepted', status == 400 and 't=no-site-set' in asked()[0], (status, body))


def placeholder():
    source = next(x for x in rows('/api/v1/indexer') if x['name'] == 'By id')
    next(x for x in source['fields'] if x['name'] == 'baseUrl')['value'] = 'https://indexer.example.invalid/'
    source['enable'] = False
    status, body = api('/api/v1/indexer/%d' % source['id'], source, 'PUT')
    check('a source keeps the placeholder address while it is off', status in (200, 202), (status, body))


if sys.argv[1] == 'add':
    fresh()
    print('PASS  both sources can be added')
else:
    {'answer': answer, 'placeholder': placeholder, 'full': full}[sys.argv[1]]()
sys.exit(bool(failures))
