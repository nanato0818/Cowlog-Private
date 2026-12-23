"""Local Cowlog console. The development API tokens stay in this process."""
import argparse
import json
import re
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
STATIC = {'/members.js': ('members.js', 'text/javascript'), '/': ('index.html', 'text/html'), '/app.js': ('app.js', 'text/javascript'),
          '/favicon.svg': ('favicon.svg', 'image/svg+xml'),
          '/favicon.ico': ('favicon.ico', 'image/x-icon'),
          '/apple-touch-icon.png': ('apple-touch-icon.png', 'image/png'),
          '/demo.js': ('demo.js', 'text/javascript'),
          '/analysis.js': ('analysis.js', 'text/javascript'),
          '/farm-map.js': ('farm-map.js', 'text/javascript'),
          '/vendor/leaflet/leaflet.js': ('vendor/leaflet/leaflet.js', 'text/javascript'),
          '/vendor/leaflet/leaflet.css': ('vendor/leaflet/leaflet.css', 'text/css'),
          '/styles.css': ('styles.css', 'text/css')}
DEVICE = r'[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}'
READ_ROUTES = re.compile(rf'/v1/(?:ota|device-monitor|dashboard|collars|farm/areas|cows/{DEVICE}/(?:history|latest))')
MANAGE_ROUTES = {
    'POST': re.compile(r'/v1/collars'),
    'PUT': re.compile(rf'/v1/(?:collars/{DEVICE}/(?:number|interval|recording-start|archive|restore)|ota/{DEVICE}|gateways/gateway-[0-9A-F]{{12}}/mizulog)'),
}


def handler(config, port):
    origin = f'http://127.0.0.1:{port}'
    authority = f'127.0.0.1:{port}'
    base = config['COWLOG_API_URL'].rstrip('/')

    class Console(BaseHTTPRequestHandler):
        def reply(self, status, body, kind='application/json'):
            self.send_response(status)
            self.send_header('Content-Type', kind + '; charset=utf-8')
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Cache-Control', 'no-store')
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Content-Security-Policy',
                             "default-src 'self'; img-src 'self' data: https://cyberjapandata.gsi.go.jp; frame-ancestors 'none'; base-uri 'none'")
            self.end_headers()
            self.wfile.write(body)

        def error_json(self, status, message):
            self.reply(status, json.dumps({'error': message}, ensure_ascii=False).encode())

        def dispatch(self):
            if self.headers.get('Host') != authority:
                return self.error_json(403, 'ローカル接続のみ利用できます')
            static_path = urllib.parse.urlsplit(self.path).path
            if self.command == 'GET' and static_path in STATIC:
                filename, kind = STATIC[static_path]
                return self.reply(200, (HERE / filename).read_bytes(), kind)
            target = urllib.parse.urlsplit(self.path.removeprefix('/api'))
            route = urllib.parse.unquote(target.path)
            if not self.path.startswith('/api/'):
                return self.error_json(404, 'ページがありません')
            payload = None
            if self.command == 'GET' and READ_ROUTES.fullmatch(route):
                token = config['COWLOG_READ_TOKEN']
            elif self.command in MANAGE_ROUTES and MANAGE_ROUTES[self.command].fullmatch(route):
                if self.headers.get('Origin') != origin or self.headers.get_content_type() != 'application/json':
                    return self.error_json(403, 'コンソールから操作してください')
                try:
                    size = int(self.headers.get('Content-Length', 0))
                except ValueError:
                    size = 0
                if not 0 < size <= 4096:
                    return self.error_json(400, '送信内容が無効です')
                payload = self.rfile.read(size)
                token = config.get('COWLOG_MANAGE_TOKEN')
                if not token:
                    return self.error_json(403, '管理用の接続設定がありません')
            else:
                return self.error_json(404, '対象のAPIがありません')
            url = base + urllib.parse.quote(route, safe='/')
            if target.query:
                url += '?' + target.query
            request = urllib.request.Request(url, data=payload, method=self.command,
                                             headers={'Authorization': 'Bearer ' + token,
                                                      'Content-Type': 'application/json'})
            try:
                with urllib.request.urlopen(request, timeout=32) as response:
                    self.reply(response.status, response.read())
            except urllib.error.HTTPError as exc:
                self.reply(exc.code, exc.read())
            except (OSError, TimeoutError):
                self.error_json(502, 'AWSに接続できませんでした')

        do_GET = dispatch
        do_POST = dispatch
        do_PUT = dispatch

    return Console


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--config', type=Path, default=HERE.parent.parent / '.private/cowlog-dev.json')
    parser.add_argument('--port', type=int, default=5180)
    args = parser.parse_args()
    config = json.loads(args.config.read_text())
    endpoint = urllib.parse.urlsplit(config['COWLOG_API_URL'])
    if endpoint.scheme != 'https' or not endpoint.hostname or not endpoint.hostname.endswith('.amazonaws.com'):
        parser.error('AWS API GatewayのHTTPS URLを指定してください')
    print(f'Cowlog Console: http://127.0.0.1:{args.port}/', flush=True)
    with ThreadingHTTPServer(('127.0.0.1', args.port), handler(config, args.port)) as server:
        server.serve_forever()


if __name__ == '__main__':
    main()
