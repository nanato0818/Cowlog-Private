"""Farm notice journal and an SNS mobile-push outbox."""
import hashlib
import logging
import json
import os
import re
import uuid
from datetime import timedelta

import boto3
from boto3.dynamodb.conditions import Key
from botocore.exceptions import ClientError
from app import iso, parse_time, utcnow, JST
from gps_checks import trusted_fix, with_accuracy


def items(store, prefix, limit=None):
    args = dict(KeyConditionExpression=Key('pk').eq(store.pk) & Key('sk').begins_with(prefix),
                ScanIndexForward=False, ConsistentRead=True)
    if limit:
        args['Limit'] = limit
    while True:
        page = store.registry.query(**args)
        yield from page['Items']
        if limit or 'LastEvaluatedKey' not in page:
            return
        args['ExclusiveStartKey'] = page['LastEvaluatedKey']


def inbox(store):
    starts={r['device_id']:r.get('recording_started_at') for r in store.list()}
    return [{k: row[k] for k in ('id','cow_id','category','title','comment','at')}
            for row in items(store,'NOTICE#',100) if not row['cow_id'] or (starts.get(row['cow_id']) and row['at']>=starts[row['cow_id']])]


def active_member(store, sub):
    row = store.registry.get_item(Key={'pk':store.pk,'sk':'MEMBER#'+sub}, ConsistentRead=True).get('Item',{})
    return row.get('enabled') is True and not row.get('review')


def installation(store, install):
    sub = getattr(store,'subject',None)
    return ('PUSH#'+sub+'#' if sub else 'PUSH#')+install


def fcm_message(payload):
    return json.dumps({'fcmV1Message': {'message': {
        'notification': payload['aps']['alert'],
        'data': {k: str(payload.get(k) or '') for k in ('event_id', 'cow_id')},
        'android': {'notification': {'channel_id': 'cowlog_alerts', 'sound': 'default'}}
    }}}, ensure_ascii=False)


def revoke(store, credential):
    # A logout may outlive its JWT. This secret can only remove one installation.
    if not isinstance(credential, str) or not re.fullmatch(
            r'Bearer [A-Za-z0-9_-]{1,128}:[a-f0-9]{32}:[a-f0-9]{64}', credential):
        raise PermissionError
    sub, install, secret = credential[7:].split(':')
    key = {'pk':store.pk, 'sk':'PUSH#'+sub+'#'+str(uuid.UUID(install))}
    try:
        store.registry.delete_item(Key=key, ConditionExpression='revoke_hash=:h',
            ExpressionAttributeValues={':h':hashlib.sha256(secret.encode()).hexdigest()})
    except ClientError as exc:
        if exc.response['Error']['Code'] != 'ConditionalCheckFailedException':
            raise
    return {'accepted':True}


def invalidate(store, row, error):
    code = error.response['Error']['Code']
    logging.warning('CowlogPushFailure code=%s', code)
    if code not in ('EndpointDisabled','NotFound','NotFoundException'):
        return False
    try:
        store.registry.delete_item(Key={'pk':store.pk,'sk':row['sk']},
            ConditionExpression='endpoint=:e AND '+('revision=:v' if 'revision' in row else 'attribute_not_exists(revision)'),
            ExpressionAttributeValues={':e':row['endpoint'], **({':v':row['revision']} if 'revision' in row else {})})
    except ClientError as exc:
        if exc.response['Error']['Code'] != 'ConditionalCheckFailedException':
            raise
    return True


def register(store, body):
    try:
        install = str(uuid.UUID(str(body.get('installation', ''))))
    except ValueError as error:
        raise ValueError('invalid installation id') from error
    flags = {k: body.get(k) for k in ('check','communication')}
    legacy = 'battery' not in body
    flags['battery'] = body.get('battery', False)
    if any(type(v) is not bool for v in flags.values()):
        raise ValueError('invalid preferences')
    key = {'pk':store.pk,'sk':installation(store, install)}
    if not any(flags.values()):
        store.registry.delete_item(Key=key)
        return {'saved':True}
    token = body.get('token','')
    env = body.get('environment')
    if env not in ('android','production','development'):
        raise ValueError('invalid push environment')
    secret = body.get('revoke_secret')
    if secret is not None and (not isinstance(secret,str) or not re.fullmatch('[a-f0-9]{64}',secret)):
        raise ValueError('invalid push secret')
    android = env == 'android'
    pattern = r'[A-Za-z0-9_-]{8,128}:[A-Za-z0-9_-]{32,2048}' if android else r'[a-fA-F0-9]{64,256}'
    if not isinstance(token,str) or not re.fullmatch(pattern,token):
        raise ValueError('invalid push registration')
    arn = os.environ.get('PUSH_PLATFORM_ARN')
    if not arn or not re.fullmatch(r'arn:[^:]+:sns:[^:]+:[^:]+:app/APNS(?:_SANDBOX)?/Cowlog',arn):
        raise ValueError('Cowlogの通知配信先が未設定です')
    platform = {'android':'GCM','production':'APNS','development':'APNS_SANDBOX'}[env]
    arn = arn.split(':app/')[0]+':app/'+platform+'/Cowlog'
    sns = boto3.client('sns')
    endpoint = sns.create_platform_endpoint(PlatformApplicationArn=arn,Token=token)['EndpointArn']
    sns.set_endpoint_attributes(EndpointArn=endpoint,Attributes={'Enabled':'true','Token':token})
    # Serialize competing installations without storing tokens in an index.
    guard = {'pk':store.pk,'sk':'PUSH_SERIAL'}
    for attempt in range(3):
        version = store.registry.get_item(Key=guard,ConsistentRead=True).get('Item',{}).get('serial','')
        expires = int(utcnow().timestamp())+30*86400
        values = {':e':endpoint, ':v':uuid.uuid4().hex, ':x':min(expires,getattr(store,'push_until',expires)),
                  ':c':flags['check'], ':m':flags['communication'], ':b':True if legacy else flags['battery']}
        update = 'SET endpoint=:e, #rev=:v, expires_at=:x, #c=:c, communication=:m, battery='
        update += 'if_not_exists(battery,:b)' if legacy else ':b'
        if secret:
            update += ', revoke_hash=:h'
            values[':h'] = hashlib.sha256(secret.encode()).hexdigest()
        ops = [
            {'Update':{'TableName':store.registry.name,'Key':guard,
                       'UpdateExpression':'SET #s=:next','ExpressionAttributeNames':{'#s':'serial'},
                       'ConditionExpression':'attribute_not_exists(#s) OR #s=:prev',
                       'ExpressionAttributeValues':{':prev':version,':next':uuid.uuid4().hex}}},
            {'Update':{'TableName':store.registry.name,'Key':key,'UpdateExpression':update,
                       'ExpressionAttributeNames':{'#c':'check','#rev':'revision'}, 'ExpressionAttributeValues':values}}]
        for prev in items(store,'PUSH#'):
            if prev.get('endpoint') == endpoint and prev['sk'] != key['sk']:
                ops.append({'Delete':{'TableName':store.registry.name,
                    'Key':{'pk':store.pk,'sk':prev['sk']},'ConditionExpression':'endpoint=:e',
                    'ExpressionAttributeValues':{':e':endpoint}}})
        try:
            store._tx(ops)
            break
        except ClientError as exc:
            if attempt == 2 or exc.response['Error']['Code'] != 'TransactionCanceledException':
                raise
    return {'saved':True}


class TestCooldown(Exception):
    pass


def send_test(store, body):
    install = str(uuid.UUID(str(body.get('installation', ''))))
    key = {'pk': store.pk, 'sk': installation(store, install)}
    now = int(utcnow().timestamp())
    try:
        result = store.registry.update_item(
            Key=key, ReturnValues='ALL_NEW',
            UpdateExpression='SET last_test=:now',
            ConditionExpression='attribute_exists(endpoint) AND (attribute_not_exists(expires_at) OR expires_at>:now) AND (#c=:on OR communication=:on OR battery=:on) AND (attribute_not_exists(last_test) OR last_test<=:cutoff)',
            ExpressionAttributeNames={'#c':'check'},
            ExpressionAttributeValues={':now':now, ':cutoff':now-30, ':on':True})
    except ClientError as exc:
        if exc.response['Error']['Code'] != 'ConditionalCheckFailedException':
            raise
        row = store.registry.get_item(Key=key, ConsistentRead=True).get('Item',{})
        if not row or row.get('expires_at',float('inf')) <= now:
            raise ValueError('先に通知を有効にしてください。') from exc
        raise TestCooldown from exc
    title = 'Cowlogのテスト通知'
    comment = 'この端末で牧場からの通知を受け取れます。'
    payload = json.dumps({'aps':{'alert':{'title':title, 'body':comment}, 'sound':'default'},
                          'event_id':uuid.uuid4().hex}, ensure_ascii=False)
    try:
        boto3.client('sns').publish(
            TargetArn=result['Attributes']['endpoint'], MessageStructure='json',
            Message=json.dumps({'default':comment, 'APNS':payload, 'APNS_SANDBOX':payload, 'GCM':fcm_message(json.loads(payload))}),
            MessageAttributes={'AWS.SNS.MOBILE.APNS.PUSH_TYPE':{'DataType':'String', 'StringValue':'alert'}})
    except ClientError as exc:
        if invalidate(store,result['Attributes'],exc):
            raise ValueError('通知先を再登録してください。') from exc
        raise
    return {'accepted':True}


def subscribed(row, category):
    return bool(row.get('endpoint') and row.get('expires_at',float('inf')) > int(utcnow().timestamp()) and row.get(category, category == 'battery'))


def transition(store, subject, category, reasons, title, at, subs, battery_percent=None):
    key={'pk':store.pk,'sk':'NOTICE_STATE#'+category+'#'+subject}
    if subject!='@gateway':
        stamp=(store.get(subject) or {}).get('recording_started_at')
        if not stamp or at<stamp: return
        key['sk'] += '#'+stamp
    old=store.registry.get_item(Key=key,ConsistentRead=True).get('Item',{})
    previous=set(old.get('reasons',[]))
    if battery_percent is not None:
        # Keep the deepest threshold latched until a fresh recovery measurement.
        if battery_percent >= 30:
            reasons = {}
        elif battery_percent <= 10 and 'critical' not in previous:
            reasons = {'critical':'測定を続けるため、早めに電池を交換してください。'}
        elif battery_percent <= 20 and not previous:
            reasons = {'low':'次の見回りで交換できるよう、予備の電池を用意してください。'}
        else:
            return
    current=sorted(reasons)
    if set(current)==previous:
        return
    added=[reasons[k] for k in current if k not in previous]
    state={**key,'reasons':current,'version':int(old.get('version',0))+1}
    put={'TableName':store.registry.name,'Item':state,'ConditionExpression':'attribute_not_exists(pk)'}
    if old:
        put.update(ConditionExpression='version=:v',ExpressionAttributeValues={':v':int(old['version'])})
    ops=[{'Put':put}]
    if added:
        uid=uuid.uuid4().hex
        event={'id':uid,'cow_id':subject if subject!='@gateway' else None,'category':category,
               'at':at,'title':title,'comment':' '.join(dict.fromkeys(added))}
        def add(sk, fields):
            ops.append({'Put':{'TableName':store.registry.name,'Item':{'pk':store.pk,'sk':sk,**fields}}})
        add('NOTICE#'+at+'#'+uid,event)
        recipients=[r['sk'] for r in subs if subscribed(r, category)]
        if recipients:
            add('OUTBOX#'+at+'#'+uid,{**event,'recipients':recipients})
    store._tx(ops)


def dispatch(store,now):
    sns=boto3.client('sns')
    for job in items(store,'OUTBOX#'):
        key={'pk':store.pk,'sk':job['sk']}
        pending=list(job['recipients'])
        start=(store.get(job['cow_id']) or {}).get('recording_started_at') if job['cow_id'] else None
        if parse_time(job['at'])<now-timedelta(days=1) or (job['cow_id'] and (not start or job['at']<start)):
            store.registry.delete_item(Key=key)
            continue
        payload={'aps':{'alert':{'title':job['title'],'body':job['comment']},'sound':'default'},
                 'event_id':job['id'],'cow_id':job['cow_id'] or ''}
        attempted = set()
        for recipient in list(pending):
            sub=store.registry.get_item(Key={'pk':store.pk,'sk':recipient},ConsistentRead=True).get('Item',{})
            owner = recipient.split('#')
            authorized = active_member(store,owner[1]) if len(owner)==3 else os.getenv('ALLOW_UNOWNED_PUSH','on')=='on'
            if authorized and subscribed(sub, job['category']) and sub['endpoint'] not in attempted:
                attempted.add(sub['endpoint'])
                try:
                    sns.publish(TargetArn=sub['endpoint'],MessageStructure='json',Message=json.dumps({
                        'default':job['comment'],'APNS':json.dumps(payload),'APNS_SANDBOX':json.dumps(payload),'GCM':fcm_message(payload)}),
                        MessageAttributes={'AWS.SNS.MOBILE.APNS.PUSH_TYPE':{'DataType':'String','StringValue':'alert'},
                                           'AWS.SNS.MOBILE.APNS.COLLAPSE_ID':{'DataType':'String','StringValue':job['id']}})
                except ClientError as error:
                    if not invalidate(store,sub,error):
                        continue
            pending.remove(recipient)
            if pending:
                store.registry.update_item(Key=key,UpdateExpression='SET recipients=:r',ExpressionAttributeValues={':r':pending})
            else:
                store.registry.delete_item(Key=key)


def check_comments(cow):
    """Use the same activity wording as the iPhone report, with stable reason keys."""
    gps = cow.get('gps_reasons', [])
    reasons = {reason['summary']: reason['summary'] for reason in gps}
    if cow['status'] != 'check' or (gps and not cow.get('activity_check')):
        return reasons
    recent = cow.get('activity_ratio')
    usual = (cow.get('activity_comparison') or {}).get('ratio')
    low = recent is not None and recent <= 0.01
    decline = (recent is not None and usual is not None
               and usual - recent >= 0.10 and recent < usual * 0.5)
    if low:
        reasons['activity_low'] = '直近2時間、体の動きがほとんどありません。'
    if decline:
        reasons['activity_decline'] = 'いつもより体を動かす時間が短くなっています。'
    if low and decline:
        for key in ('activity_low', 'activity_decline'):
            reasons[key] = '普段よく動く時間帯に、ほとんど動いていません。'
    if not reasons:
        reasons[cow['reason']] = cow['reason'].rstrip('。') + '。'
    return reasons


def evaluate(store,now):
    subs=list(items(store,'PUSH#'))
    at=iso(now)
    hb=store.registry.get_item(Key={'pk':store.pk,'sk':'GATEWAY_HEARTBEAT'},ConsistentRead=True).get('Item')
    online=hb and now-parse_time(hb['at']) < timedelta(minutes=3)
    if hb:
        transition(store,'@gateway','communication',{} if online else {'offline':'親機からの通信が3分以上途絶えています。'},
                   '親機からの通信が届いていません',at,subs)
    collars={r['device_id']:r for r in store.list()}
    for cow in store.dashboard(now)['cows']:
        candidate=cow.get('activity_candidate')
        if candidate:
            slot=now.astimezone(JST)
            key='ACTIVITY_CANDIDATE#'+cow['id']+'#'+slot.strftime('%Y-%m-%d')+'#'+slot.replace(minute=slot.minute//15*15).strftime('%H%M')
            store.registry.put_item(Item={'pk':store.pk,'sk':key,'data':{**candidate,'ratio':str(candidate['ratio'])}})
        collar=collars.get(cow['id'],{})
        data=store.recorded_sample(collar,'latest_data') or {}
        if not data:
            continue
        name=cow['name'] if not cow['name'].isdigit() else '管理番号'+cow['name']
        percent = data.get('battery_percent')
        if percent is not None and data.get('measured_at'):
            age = now - parse_time(data['measured_at'])
            interval = data.get('interval_seconds') or 60
            if timedelta(0) <= age <= timedelta(seconds=max(300, 2 * interval)):
                transition(store,cow['id'],'battery',{},f'{name}の首輪の電池が残り{percent}%です',
                           at,subs,battery_percent=percent)
        reasons=check_comments(cow)
        # A backfill may revise the dashboard without being a new incident.
        def fresh(sample):
            if not sample or not sample.get('measured_at'):
                return False
            elapsed=now-parse_time(sample['measured_at'])
            return timedelta(0)<=elapsed<=timedelta(seconds=max(300,2*(sample.get('interval_seconds') or 60)))
        current=fresh(data) and (not cow.get('gps_reasons') or fresh(store.recorded_sample(collar,'fix_data')))
        # Missing quality or incomplete baseline is not evidence of recovery.
        reliable = trusted_fix(with_accuracy(data)) or not data.get('firmware_build')
        if current and (reliable or reasons) and cow['status'] in ('normal','check'):
            transition(store,cow['id'],'check',reasons,name+'が要確認です',at,subs)
        received=cow.get('last_received_at')
        if online and received:
            stamp=parse_time(received)
            late=cow['status']=='disconnected'
            comment=stamp.astimezone(JST).strftime('%m/%d %H:%M')+'を最後に、新しい通信が届いていません。'
            transition(store,cow['id'],'communication',{'offline':comment} if late else {},
                       name+'の首輪から通信が届いていません',at,subs)


def worker(event,context):
    from aws_backend import Store
    store=Store()
    now=utcnow()
    key = {'pk':store.pk, 'sk':'NOTICE_WORKER_LEASE'}
    owner = str(uuid.uuid4())
    stamp = int(now.timestamp())
    try:
        store.registry.put_item(Item={**key, 'lease_owner':owner, 'lease_end':stamp+150},
            ConditionExpression='attribute_not_exists(pk) OR lease_end < :now',
            ExpressionAttributeValues={':now':stamp})
    except ClientError as exc:
        if exc.response['Error']['Code'] == 'ConditionalCheckFailedException':
            return
        raise
    try:
        try:
            evaluate(store,now)
        finally:
            dispatch(store,now)
    finally:
        store.registry.delete_item(Key=key, ConditionExpression='lease_owner=:owner',
            ExpressionAttributeValues={':owner':owner})
