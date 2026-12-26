#!/usr/bin/env python3
"""Two made-up torrent sources for scripts/ci/indexer-definitions-real.sh: one JSON interface that finds
a show by its IMDb id, and one search engine over many sites. POST /mode sets a fault, GET /asked lists
the requests since then. It holds no real title, address or hash."""
import json
import sys
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NOW = int(time.time())
asked, mode = [], {'v': 'ok'}


def h(n):
    return '%040x' % (0xabc0000 + n)


def mag(n, name):
    return 'magnet:?xt=urn:btih:%s&dn=%s&tr=udp%%3A%%2F%%2Ftracker.example.invalid%%3A6969' % (h(n), urllib.parse.quote_plus(name))


def show(n, title, imdb, s, e, seeds, age):
    """One entry of the first source, which ends its titles with its own name in two ways."""
    return {'id': n, 'hash': h(n), 'filename': title.replace(' ', '.') + '.mkv', 'magnet_url': mag(n, title),
            'title': title + (' MADEUP' if n % 2 else '[MadeUpx.invalid]'), 'imdb_id': imdb, 'season': str(s), 'episode': str(e), 'small_screenshot': '',
            'large_screenshot': '', 'seeds': seeds, 'peers': 1, 'date_released_unix': NOW - age, 'size_bytes': str(10**9 + n)}


LONG = [show(1000 + i, 'Made Up Show S%02dE%02d 1080p WEB h264-GRP' % (12 - i // 20, 20 - i % 20), '9999990', 12 - i // 20, 20 - i % 20, i % 7, 86400 * (i + 1)) for i in range(230)]
# One wrong id at the source: another show under the id of the first.
LONG[5] = show(1005, 'Quite Another Show S12E15 1080p WEB h264-GRP', '9999990', 12, 15, 90, 86400 * 6)
EVEN = [show(3000 + i, 'Even Show S01E%03d 1080p WEB h264-GRP' % (i + 1), '9999991', 1, i + 1, 5, 86400 * (i + 1)) for i in range(100)]
FEED = [show(i, 'Feed Show %d S01E%02d 720p HDTV x264-GRP' % (i // 10, i % 10 + 1), '1%06d' % (i // 10) if i % 25 else '0', 1, i % 10 + 1, i % 9, 300 * (i + 1)) for i in range(100)]


def kn(n, title, cats, seeders, live, virus, magnet=True, tracker='siteone', age=3600):
    return {'bytes': 2 * 10**9 + n, 'cachedOrigin': 'x', 'category': 'TV / HD', 'categoryId': cats, 'description': None,
            'date': time.strftime('%Y-%m-%dT%H:%M:%S+00:00', time.gmtime(NOW - age)), 'details': 'https://%s.example.invalid/torrent/%d/' % (tracker, n),
            'grabs': 2, 'hash': h(n).upper() if magnet else None, 'id': h(n), 'lastSeen': '2026-12-24T07:48:16+00:00', 'link': None,
            'livePeers': 3, 'liveSeeders': live, 'magnetUrl': mag(n, title) if magnet else None, 'peers': 0, 'score': None,
            'seeders': seeders, 'title': title, 'tracker': tracker, 'trackerId': tracker, 'virusDetection': virus}


HITS = [kn(2001, 'Made Up Show S12E15 1080p WEB h264-NEW', [2001000, 2000000], 0, 41, 0),
        kn(2002, 'Made Up Show S12E15 720p WEB h264-NOBODY', [2000000, 2001000], 0, 0, 0),
        kn(2003, 'Made Up Show S12E15 1080p WEB h264-TRAP', [2001000, 2000000], 900, 900, 0.41),
        kn(2004, 'Made Up Show S12E15 1080p WEB h264-NOTCOUNTED', [2001000, 2000000], 55, None, 0.2),
        kn(2005, 'Made Up Show S12E15 1080p WEB h264-NOMAGNET', [2001000, 2000000], 5, 5, 0.1, magnet=False),
        kn(2006, 'Made Up Film 2026 1080p BluRay x264-GRP', [3000000, 3001000], 0, 12, 5.1e-05),
        kn(2007, 'Made Up Film 2026 1080p BluRay x264-WORST', [3000000, 3001000], 12, 12, 1.0),
        kn(2008, 'Made Up Show S12E15 1080p WEB h264-ELSEWHERE', [2001000, 2000000], 9, 9, 0, tracker='othersite'),
        kn(2009, 'Made Up Show S12E15 1080p WEB h264-SUBCAT', [2009999, 2000000], 0, 7, 0)]


class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *a):
        pass

    def out(self, body, code=200, kind='application/json', **head):
        body = body.encode()
        self.send_response(code)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        for k, v in head.items():
            self.send_header(k.replace('_', '-'), v)
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        mode['v'] = self.rfile.read(int(self.headers['Content-Length'])).decode()
        asked.clear()
        self.out('{}')

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(u.query, keep_blank_values=True))
        if u.path == '/asked':
            return self.out(json.dumps(asked))
        asked.append(self.path)
        m = mode['v']
        if m == '500':
            return self.out('oops', 500, 'text/plain')
        if m == '429':
            return self.out('{}', 429, Retry_After='600')
        if m == 'check':
            return self.out('<html><head><title>Just a moment...</title></head><body>challenge-error-text</body></html>', 403, 'text/html', cf_mitigated='challenge', Server='cloudflare')
        if m == 'html':
            return self.out('<html>We are back soon</html>', 200, 'text/html')
        if m == 'slow':
            time.sleep(130)
        if u.path == '/api/get-torrents':
            page, limit = int(q.get('page', 1)), int(q.get('limit', 30))
            i = q.get('imdb_id', '')
            rows = FEED
            head = {'torrents_count': 1114789, 'limit': limit, 'page': page}
            if i.isdigit() and m != 'ignores-id':
                rows = [r for r in LONG + EVEN if r['imdb_id'] == i]
                head = {'imdb_id': i, 'torrents_count': len(rows), 'limit': limit, 'page': page}
            rows = [dict(r) for r in rows[(page - 1) * limit:page * limit]]
            if m == 'lost-field':
                for r in rows:
                    r['seeders'] = r.pop('seeds')
            if rows:
                head['items' if m == 'lost-list' else 'torrents'] = rows
            return self.out(json.dumps(head, separators=(',', ':')))
        if u.path in ('/v2/search', '/v2/browse'):
            rows = [dict(r) for r in HITS if r['trackerId'] in q.get('t', '').split(',')]
            if 'dead' not in q:
                rows = [r for r in rows if r['seeders']]
            c = {int(x) for x in q.get('c', '').split(',') if x}
            rows = [r for r in rows if not c or c & set(r['categoryId'])]
            words = q.get('q', '').lower().split()
            rows = [r for r in rows if all(any(t.startswith(w) for t in r['title'].lower().replace('-', ' ').split()) for w in words)]
            if m == 'lost-field':
                for r in rows:
                    r['live'] = r.pop('liveSeeders')
            return self.out(json.dumps({('items' if m == 'lost-list' else 'hits'): rows, 'max_score': None, 'total': {'relation': 'eq', 'value': len(rows)}}))
        self.out('{}', 404)


ThreadingHTTPServer(('0.0.0.0', int(sys.argv[1])), H).serve_forever()
