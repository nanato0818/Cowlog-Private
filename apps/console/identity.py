"""Cognito authorization code + PKCE. No credentials in JavaScript or URLs."""
import base64
import hashlib
import html
import json
import os
import secrets
import time
from http.cookies import SimpleCookie
from urllib.parse import urlencode
from urllib.request import urlopen
import boto3
from botocore.exceptions import ClientError


def cookie(key, value, age):
    return f'__Host-{key}={value}; Max-Age={age}; Path=/; Secure; HttpOnly; SameSite=Lax'


def redirect(url, *cookies):
    return {'statusCode':303, 'headers':{'location':url,'cache-control':'no-store',
            'referrer-policy':'no-referrer'},'cookies':list(cookies),'body':''}


def authenticate(event, failure):
    path = event['rawPath']
    method = event['requestContext']['http']['method']
    domain = os.environ['LOGIN_DOMAIN']
    origin = 'https://'+event['requestContext']['domainName']
    client = os.environ['BROWSER_CLIENT']
    callback = origin+'/auth/callback'
    cookies = SimpleCookie()
    for entry in event.get('cookies') or []:
        cookies.load(entry)
    def read(key):
        c = cookies.get('__Host-'+key)
        return c.value if c else ''
    cognito = boto3.client('cognito-idp')
    token = read('session')
    if path == '/auth/logout' and method == 'POST':
        if event['headers'].get('origin') != origin:
            return failure(403,'操作を確認できません')
        if token:
            try:
                cognito.global_sign_out(AccessToken=token)
            except ClientError:
                pass
        return redirect(domain+'/logout?'+urlencode({'client_id':client,'logout_uri':origin+'/'}),
                        cookie('session','',0))
    if path == '/auth/callback':
        query = event.get('queryStringParameters') or {}
        verifier = read('verifier')
        if not verifier or not read('state') or not secrets.compare_digest(
                query.get('state','').encode(),read('state').encode()) or not query.get('code'):
            return failure(400,'ログインをやり直してください')
        data = urlencode(dict(client_id=client,grant_type='authorization_code',
                              redirect_uri=callback,code=query['code'],code_verifier=verifier))
        try:
            with urlopen(domain+'/oauth2/token', data.encode(),timeout=8) as response:
                result = json.load(response)
            return redirect('/',cookie('session',result['access_token'],result['expires_in']),
                            cookie('state','',0),cookie('verifier','',0))
        except (OSError,ValueError,KeyError):
            return failure(401,'再ログインしてください')
    if token:
        try:
            # GetUser verifies signature, expiry and revocation. Pin the developer client too.
            claims = json.loads(base64.urlsafe_b64decode(token.split('.')[1]+'==='))
            if claims.get('client_id') == client and claims.get('token_use') == 'access':
                cognito.get_user(AccessToken=token)
                return None
        except (IndexError,ValueError,AttributeError,ClientError):
            pass
    if method != 'GET' or path not in ('/','/users'):
        return failure(401,'再ログインしてください')
    verifier = secrets.token_urlsafe(48)
    state = secrets.token_urlsafe(32)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip('=')
    return redirect(domain+'/oauth2/authorize?'+urlencode(dict(client_id=client,response_type='code',
        scope='openid email aws.cognito.signin.user.admin',redirect_uri=callback,state=state,
        code_challenge_method='S256',code_challenge=challenge)),
        cookie('state',state,600),cookie('verifier',verifier,600))


def members(event, reply, failure):
    pool = os.environ['MEMBER_POOL']
    client = boto3.client('cognito-idp')
    table = boto3.resource('dynamodb').Table(os.environ['REGISTRY_TABLE'])
    pk = 'FARM#'+os.environ['FARM_ID']
    method = event['requestContext']['http']['method']
    if method == 'POST':
        h = event['headers']
        if h.get('origin') != 'https://'+event['requestContext']['domainName'] or h.get('content-type') != 'application/json':
            return failure(403,'操作を確認できません')
        try:
            data = json.loads(event['body'])
            action = data['action']
            email = data['email'].strip().lower()
            if action not in ('invite','enable','disable','resend') or not email or len(email)>254:
                raise ValueError
            if email.endswith('@review.cowlog.invalid'): return failure(403,'審査専用アカウントです')
            args = dict(UserPoolId=pool,Username=email)
            if action in ('invite','resend'):
                result = client.admin_create_user(**args,DesiredDeliveryMediums=['EMAIL'],
                    UserAttributes=[{'Name':'email','Value':email},{'Name':'email_verified','Value':'true'}],
                    **({'MessageAction':'RESEND'} if action=='resend' else {}))
                attrs = result['User']['Attributes']
            else:
                attrs = client.admin_get_user(**args)['UserAttributes']
            sub = next(a['Value'] for a in attrs if a['Name']=='sub')
            key = {'pk':pk,'sk':'MEMBER#'+sub}
            if action=='enable':
                client.admin_enable_user(**args)
            table.put_item(Item={**key,'enabled':action!='disable','changed':int(time.time())})
            if action=='disable':
                client.admin_disable_user(**args)
            return reply(200,'{"saved":true}')
        except ClientError as exc:
            code = exc.response['Error']['Code']
            return failure(409,'登録済みです' if code=='UsernameExistsException' else '操作に失敗しました。状態を再確認してください。')
        except (KeyError,ValueError,TypeError,AttributeError):
            return failure(400,'入力内容を確認してください')
    if method != 'GET':
        return failure(405,'無効な操作です')
    rows = []
    for page in client.get_paginator('list_users').paginate(UserPoolId=pool):
        for user in page['Users']:
            attrs = {a['Name']:a['Value'] for a in user['Attributes']}
            member = table.get_item(Key={'pk':pk,'sk':'MEMBER#'+attrs['sub']},ConsistentRead=True).get('Item',{})
            if member.get('review') or attrs.get('email','').endswith('@review.cowlog.invalid'):
                rows.append(f'<tr><td>{html.escape(attrs["email"])}</td><td>審査用</td><td>デモのみ</td></tr>')
                continue
            active = user['Enabled'] and member.get('enabled')
            invited = user['UserStatus']=='FORCE_CHANGE_PASSWORD'
            label = '招待中' if invited else '利用中'
            button = '<button data-action="disable">停止</button>' if active else '<button data-action="enable">有効化</button>'
            if invited and active:
                button += ' <button data-action="resend">再招待</button>'
            rows.append(f'<tr><td>{html.escape(attrs["email"])}</td><td>{label if active else "停止中"}</td><td>{button}</td></tr>')
    return reply(200,'''<!DOCTYPE html><html lang="ja"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>ユーザー管理 | Cowlog</title><link rel="stylesheet" href="/styles.css">
<style>body{overflow:auto}article{max-width:900px;margin:5vh auto;padding:20px}td,th{padding:16px 8px;text-align:left;border-bottom:1px solid #34414a}input,button{background:#15222b;padding:10px;color:inherit;border:1px solid #435761}button,a{color:#65e1d5;cursor:pointer}table{width:100%}</style>
<article><a href="/">← 全体状況</a><h1>ユーザー管理</h1>
<form><input type=email required placeholder="メールアドレス" autocomplete=off> <button>招待メールを送信</button></form>
<p role=status></p><table><thead><tr><th>メールアドレス</th><th>状態</th><th>操作</th></tr></thead><tbody>'''+''.join(rows)+
        '</tbody></table></article><script src="/members.js"></script></html>','text/html')
