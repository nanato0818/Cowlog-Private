"""Authenticated AWS HTTP API entry point for the Cowlog console."""
import base64
import binascii
import identity
import json
import os
from urllib import error, parse, request

from server import HERE, MANAGE_ROUTES, READ_ROUTES, STATIC


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


upstream = request.build_opener(NoRedirect)


def reply(status, body, kind='application/json', extra=None):
    headers = {
        'content-type': kind + '; charset=utf-8',
        'cache-control': 'private, no-store',
        'x-content-type-options': 'nosniff',
        'referrer-policy': 'no-referrer',
        'content-security-policy': "default-src 'self'; style-src 'self' 'unsafe-inline'; "
                                   "img-src 'self' data: https://cyberjapandata.gsi.go.jp; "
                                   "frame-ancestors 'none'; base-uri 'none'; object-src 'none'",
    }
    headers.update(extra or {})
    return {'statusCode': status, 'headers': headers, 'body': body}


def failure(status, message):
    return reply(status, json.dumps({'error': message}, ensure_ascii=False))


def handler(event, context):
    headers = event.get('headers') or {}
    public_pages = {'/privacy.html': 'privacy.html', '/support.html': 'support.html'}
    page = public_pages.get(event.get('rawPath'))
    if page and event['requestContext']['http']['method'] == 'GET':
        return reply(200,(HERE/page).read_text(encoding='utf-8'),'text/html')
    denied = identity.authenticate(event, failure)
    if denied is not None:
        return denied
    if event['rawPath'] == '/users':
        return identity.members(event, reply, failure)
    method = event['requestContext']['http']['method']
    path = event['rawPath']
    if method == 'GET' and path in STATIC:
        filename, kind = STATIC[path]
        if kind in ('image/png', 'image/x-icon'):
            body = base64.b64encode((HERE / filename).read_bytes()).decode('ascii')
            response = reply(200, body, kind)
            response['isBase64Encoded'] = True
            response['headers']['content-type'] = kind
            return response
        return reply(200, (HERE / filename).read_text(encoding='utf-8'), kind)
    if not path.startswith('/api/'):
        return failure(404, 'ページがありません')
    route = parse.unquote(path[4:])
    data = None
    if method == 'GET' and READ_ROUTES.fullmatch(route):
        token = os.environ['OPERATOR_KEY']
    elif method in MANAGE_ROUTES and MANAGE_ROUTES[method].fullmatch(route):
        origin = 'https://' + event['requestContext']['domainName']
        if headers.get('origin') != origin or headers.get('content-type', '').split(';')[0].strip() != 'application/json':
            return failure(403, 'コンソールから操作してください')
        body = event.get('body') or ''
        if len(body) > 5500:
            return failure(413, '送信内容が大きすぎます')
        try:
            data = base64.b64decode(body, validate=True) if event.get('isBase64Encoded') else body.encode()
        except (ValueError, binascii.Error):
            return failure(400, '送信内容が無効です')
        if not 0 < len(data) <= 4096:
            return failure(400, '送信内容が無効です')
        token = os.environ['OPERATOR_KEY']
    else:
        return failure(404, '対象のAPIがありません')

    url = os.environ['API_URL'].rstrip('/') + parse.quote(route, safe='/')
    query = event.get('rawQueryString')
    if query:
        url += '?' + query
    req = request.Request(url, method=method, data=data, headers={
        'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'})
    try:
        with upstream.open(req, timeout=25) as response:
            return reply(response.status, response.read().decode())
    except error.HTTPError as exc:
        if 400 <= exc.code < 500:
            return reply(exc.code, exc.read().decode())
    except (OSError, ValueError):
        pass
    return failure(502, 'AWSからデータを取得できませんでした')
