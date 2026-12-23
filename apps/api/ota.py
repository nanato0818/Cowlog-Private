"""Device-scoped OTA credentials and immutable, role-specific signed releases."""
import hashlib
import hmac
import os
import re

import boto3
from boto3.dynamodb.conditions import Key
from botocore.config import Config


def devices(store):
    args = dict(KeyConditionExpression=Key('pk').eq(store.pk) & Key('sk').begins_with('OTA#'),
                ConsistentRead=True)
    rows = []
    while True:
        page = store.registry.query(**args)
        rows.extend(page['Items'])
        if 'LastEvaluatedKey' not in page:
            return rows
        args['ExclusiveStartKey'] = page['LastEvaluatedKey']


def current_devices(store):
    rows = devices(store)
    by_id = {c['device_id']: c for c in store.list()} if rows else {}
    for row in rows:
        latest = by_id.get(row['sk'][4:], {}).get('latest_data', {})
        if 'firmware_build' in latest:
            row['reported'] = latest['firmware_build']
    return rows


def device_key(store, device):
    if not re.fullmatch(r'(?:gateway|collar)-[0-9A-F]{12}', device):
        raise ValueError('invalid OTA device')
    return dict(pk=store.pk, sk='OTA#' + device)


def release(store, device, version):
    item = store.registry.get_item(Key=dict(pk=store.pk, sk=f'RELEASE#{device}#{version}'),
                                   ConsistentRead=True).get('Item')
    if not item:
        raise LookupError('対象機種の配信版が登録されていません')
    return item


def reserve(store, device, version):
    if type(version) is not int or not 0 <= version <= 2147483647:
        raise ValueError('invalid firmware version')
    key = device_key(store, device)
    if version:
        release(store, device, version)
    store.registry.update_item(Key=key, UpdateExpression='SET desired=:v',
        ConditionExpression='attribute_exists(token_hash)',
        ExpressionAttributeValues={':v': version})
    return {'desired': version}


def check(store, device, token, version):
    key = device_key(store, device)
    item = store.registry.get_item(Key=key, ConsistentRead=True).get('Item', {})
    digest = hashlib.sha256(token.encode()).hexdigest()
    if not token or not hmac.compare_digest(item.get('token_hash', ''), digest):
        raise PermissionError()
    if not re.fullmatch(r'[1-9][0-9]{0,9}', version):
        raise ValueError('invalid running version')
    store.registry.update_item(Key=key, UpdateExpression='SET reported=:v',
        ConditionExpression='token_hash=:t', ExpressionAttributeValues={':v': int(version), ':t': digest})
    target = int(item.get('desired', 0))
    if target <= int(version):
        return {'version': 0}
    info = release(store, device, target)
    key = info['object_key']
    # A new Tokyo bucket can reject signed requests at the global S3 endpoint.
    region = store.db.meta.client.meta.region_name
    s3 = boto3.client('s3', region_name=region, endpoint_url=f'https://s3.{region}.amazonaws.com',
                      config=Config(signature_version='s3v4', s3={'addressing_style':'virtual'}))
    url = s3.generate_presigned_url('get_object', Params={'Bucket': os.environ['OTA_BUCKET'], 'Key': key},
                                    ExpiresIn=900)
    return {'version': target, 'size': int(info['size']), 'sha256': info['sha256'],
            'signature': info['signature'], 'url': url}
