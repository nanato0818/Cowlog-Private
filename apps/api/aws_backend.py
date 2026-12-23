"""DynamoDB-backed implementation of the Cowlog API. No cloud calls at import."""
from __future__ import annotations
import base64
import hashlib
import hmac
import json
import logging
import os
import re
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from urllib.parse import unquote

import gps_activity
import notices
import ota
import boto3
from boto3.dynamodb.conditions import Key
from boto3.dynamodb.types import TypeSerializer
from botocore.exceptions import ClientError
from gps_checks import evaluate_gps, estimated_accuracy, with_accuracy, trusted_fix
from app import (normalized_record, assess_activity, parse_time, iso, utcnow, JST, MAX_BODY,
                 HISTORY_PAGE_SIZE, history_before)

LOG = logging.getLogger(__name__)
STYLES = ('unknown', 'holstein', 'brown', 'black')
FIELDS = ('device_id','stream_id','seq','measured_at','received_at','ingested_at',
          'latitude','longitude','gps_accuracy_m','activity_seconds','coverage_seconds',
          'interval_seconds','battery_percent','hdop','satellites','lora_rssi_dbm','lora_snr_db','battery_voltage_v')

def motion_comparison(rows, start, end, *, detail=False):
    # The trial must never block an upload or affect an existing response.
    try:
        from motion_shadow import compare
        trial=compare(rows,start,end,detail=detail)
        # Validate before allowing the result into either serializer.
        json.dumps(trial,allow_nan=False)
        return trial if detail else decimalize(trial)
    except Exception:
        LOG.exception('CowlogMotionTrialFailed')
        return None


class Conflict(ValueError): pass
class TooLarge(ValueError): pass

def device_id(value):
    if not isinstance(value,str) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}',value):
        raise ValueError('invalid device_id')
    return value

def number_value(value):
    if not isinstance(value,str) or not re.fullmatch(r'[0-9]{1,12}',value):
        raise ValueError('number must contain 1 to 12 ASCII digits')
    return value

def cow_details(body, current=None):
    current = current or {}
    profile = current.get('profile', {}).copy()
    changes = body.get('profile', {})
    fields = {'breed': 40, 'individual_number': 10, 'birth_date': 10, 'features': 500}
    if not isinstance(changes, dict) or changes.keys() - fields.keys():
        raise ValueError('個体情報の項目を確認してください')
    def clean(value, limit):
        if not isinstance(value, str) or len(value.strip()) > limit:
            raise ValueError('個体情報の文字数を確認してください')
        return value.strip()
    for field, value in changes.items():
        profile[field] = clean(value, fields[field])
    if profile.get('individual_number') and not re.fullmatch('[0-9]{10}', profile['individual_number']):
        raise ValueError('個体識別番号は10桁で入力してください')
    birth = profile.get('birth_date')
    if birth:
        try:
            valid = re.fullmatch('[0-9]{4}-[0-9]{2}-[0-9]{2}',birth) and datetime.strptime(birth,'%Y-%m-%d').date() <= (utcnow()+timedelta(hours=9)).date()
        except ValueError:
            valid = False
        if not valid: raise ValueError('生年月日を確認してください')
    return {'name':clean(body.get('name',current.get('name','')),40),'profile':profile}

def decimalize(value):
    return json.loads(json.dumps(value,allow_nan=False),parse_float=Decimal)

def plain(value):
    if isinstance(value,Decimal): return int(value) if value == value.to_integral_value() else float(value)
    if isinstance(value,dict): return {k:plain(v) for k,v in value.items()}
    if isinstance(value,list): return [plain(v) for v in value]
    return value

def conditional(exc):
    code=exc.response['Error']['Code']
    return code=='ConditionalCheckFailedException' or (code=='TransactionCanceledException' and any(r.get('Code')=='ConditionalCheckFailed' for r in exc.response.get('CancellationReasons',[])))

# Provisional 1S LiPo display curve in mV (not a fuel gauge).
# Rounded no-load landmarks: Millswood 15S Battery Balancer manual v2 §11.1.
# Only the top segment changes with the per-collar full reference.
BATTERY_CURVE = ((3270, 0), (3700, 10), (3740, 20), (3760, 30),
                 (3780, 40), (3810, 50), (3840, 60), (3910, 70), (4010, 80))


def estimate_battery_percent(voltage, full_mv=None):
    # Reject implausible ADC values rather than sending a false low-battery alert.
    if type(voltage) not in (int, float) or not 2.5 <= voltage <= 4.35:
        return None
    if type(full_mv) is not int or not 4050 <= full_mv <= 4300:
        full_mv = 4200
    mv = round(voltage * 1000)
    if mv >= full_mv:
        return 100
    lo, low = BATTERY_CURVE[0]
    if mv <= lo:
        return low
    for hi, high in (*BATTERY_CURVE[1:], (full_mv, 100)):
        if mv <= hi:
            return low + ((mv - lo) * (high - low) + (hi - lo) // 2) // (hi - lo)
        lo, low = hi, high


# The deployed gateway passes the signed uint32 revision through to the
# collar and echoes it in telemetry. Keep a strictly increasing counter above
# the low six bits once a GPS window has been selected (see gps_window.h).
GPS_REVISION = 1 << 30
GPS_DEFAULT = 30


def gps_seconds(revision):
    seconds = revision & 63
    return seconds if revision >> 30 == 1 and 5 <= seconds <= 45 else GPS_DEFAULT


def next_interval_revision(current, gps):
    if gps is None and current < GPS_REVISION - 1:
        return current + 1
    if current >= 2 * GPS_REVISION - 64:
        raise Conflict('設定の変更回数が上限に達しました')
    base = max(GPS_REVISION, current & ~63)
    return base + 64 + (gps if gps is not None else gps_seconds(current))


def interval_status(collar):
    latest = collar.get('latest_data') or {}
    now=int(utcnow().timestamp())
    debug={'revision':collar.get('debug_revision',0),'until':collar.get('debug_until',0),
           'server_time':now,'sample':collar.get('debug_sample'),'blocked':collar.get('debug_blocked',False)}
    supported = (latest.get('firmware_build') or 0) >= 12
    revision = collar.get('interval_revision', 0)
    reported = latest.get('interval_revision')
    return {'gps_supported': supported,
            'gps_wait_seconds': gps_seconds(revision) if supported else None,
            'reported_gps_wait_seconds': gps_seconds(reported) if supported and reported is not None else None,
            'debug':debug,'desired': collar.get('desired_seconds'), 'revision': revision,
            'requested_at': collar.get('interval_requested_at'), 'reported': latest.get('interval_seconds'),
            'reported_revision': latest.get('interval_revision'), 'reported_at': latest.get('measured_at')}


class Store:
    def __init__(self, resource=None):
        self.db = resource or boto3.resource('dynamodb')
        self.registry = self.db.Table(os.environ['REGISTRY_TABLE'])
        self.measurements = self.db.Table(os.environ['MEASUREMENTS_TABLE'])
        self.areas = self.db.Table(os.environ['AREAS_TABLE'])
        self.farm = os.environ['FARM_ID']
        self.pk = 'FARM#'+self.farm
        # A separate low-level client avoids resource-level input serialization hooks.
        self.client = boto3.client('dynamodb',region_name=self.db.meta.client.meta.region_name)

    def _key(self,device): return {'pk':self.pk,'sk':'COLLAR#'+device}
    def _number_key(self,number): return {'pk':self.pk,'sk':'NUMBER#'+number}
    def _stream(self,device): return self.pk+'#DEVICE#'+device
    def raw_collar(self,device):
        return plain(self.registry.get_item(Key=self._key(device),ConsistentRead=True).get('Item'))
    def get(self,device):
        row=self.raw_collar(device)
        return row if row and not row.get('archived_at') else None
    def list(self,archived=False):
        args={'KeyConditionExpression':Key('pk').eq(self.pk)&Key('sk').begins_with('COLLAR#'),'ConsistentRead':True}
        items=[]
        while True:
            page=self.registry.query(**args);items.extend(row for row in page.get('Items',[]) if bool(row.get('archived_at')) == archived)
            if not archived and len(items)>100: raise TooLarge('dashboard supports up to 100 registered collars in this prototype')
            if 'LastEvaluatedKey' not in page: break
            args['ExclusiveStartKey']=page['LastEvaluatedKey']
        return plain(items)
    def record_link_diagnostics(self, body):
        now = utcnow()
        gateway = body.get('gateway')
        if not isinstance(gateway, str) or not re.fullmatch(r'gateway-[0-9A-F]{12}', gateway):
            raise ValueError('invalid gateway')
        def integer(value, low, high):
            if type(value) is not int or not low <= value <= high:
                raise ValueError('invalid diagnostic number')
            return value

        status = {'at': iso(now)}
        for name, low, high in [('wifi_rssi_dbm', -127, -1), ('pending_uploads', 0, 65535)]:
            if name in body:
                status[name] = integer(body[name], low, high)
        if 'water_key_ready' in body:
            if type(body['water_key_ready']) is not bool or type(body.get('water_enabled')) is not bool:
                raise ValueError('invalid water status')
            status.update(water_key_ready=body['water_key_ready'],water_enabled=body['water_enabled'],
                          water_revision=integer(body.get('water_revision'),0,0xffffffff))
        reports = body.get('collars', [])
        if not isinstance(reports, list) or len(reports) > 8:
            raise ValueError('invalid diagnostic batch')
        checked = []
        for row in reports:
            if not isinstance(row, dict) or not isinstance(row.get('id'), str) or not re.fullmatch(r'collar-[0-9A-F]{12}', row['id']):
                raise ValueError('invalid diagnostic collar')
            if type(row.get('ack')) is not bool:
                raise ValueError('invalid ACK')
            stamp = integer(row.get('at'), 1704067200, int(now.timestamp()) + 300)
            link = {k: integer(row.get(k), 0, 0xffffffff) for k in ('boot', 'seq', 'retries')}
            link.update(ack=row['ack'], at=iso(datetime.fromtimestamp(stamp, timezone.utc)))
            checked.append((row['id'], link))
        try:
            self.registry.update_item(Key={'pk': self.pk, 'sk': 'OTA#' + gateway},
                UpdateExpression='SET #diag=:d', ExpressionAttributeNames={'#diag':'diagnostics'}, ConditionExpression='attribute_exists(pk)',
                ExpressionAttributeValues={':d': status})
        except ClientError as exc:
            if conditional(exc): raise LookupError('gateway not registered')
            raise
        # Probes never enter measurements, activity, maps, or alert evaluation.
        probes=body.get('debug',{})
        if not isinstance(probes,dict) or len(probes)>8:
            raise ValueError('invalid debug batch')
        for device,row in probes.items():
            if not re.fullmatch(r'collar-[0-9A-F]{12}',device) or not isinstance(row,dict):
                raise ValueError('invalid debug target')
            stamp=int(now.timestamp())
            limits={'session':(1,0xffffffff),'at':(1704067200,stamp+5),'seq':(0,0xffffffff),
                    'rssi':(-200,0),'snr100':(-5000,5000),'mv':(0,65535),'sat':(0,255)}
            probe={key:integer(row.get(key),*bounds) for key,bounds in limits.items()}
            for key in ('fix','active'):
                if type(row.get(key)) is not bool: raise ValueError('invalid debug flag')
                probe[key]=row[key]
            h=row.get('hdop100')
            if probe['fix'] and probe['sat']>=4 and type(h) is int and 0<h<9900:
                probe['hdop']=Decimal(h)/100
                probe['gps_accuracy_m']=Decimal(str(estimated_accuracy(h/100)))
            blocked=not 3550<probe['mv']<=4500
            # A scheduled reading is not evidence of a stopped diagnostic.
            if not probe['active'] and not blocked:
                continue
            values={':sample':probe,':id':probe['session'],':now':stamp,':at':probe['at'],':blocked':blocked}
            try:
                self.registry.update_item(Key=self._key(device),
                    UpdateExpression='SET debug_sample=:sample, debug_blocked=:blocked'+(', debug_until=:now' if blocked else ''),
                    ConditionExpression='debug_revision=:id AND debug_until>:now AND attribute_not_exists(archived_at) AND (attribute_not_exists(debug_sample) OR debug_sample.#at<=:at)',
                    ExpressionAttributeNames={'#at':'at'},ExpressionAttributeValues=values)
            except ClientError as exc:
                if not conditional(exc): raise
        for device, link in checked:
            try:
                self.registry.update_item(Key=self._key(device), UpdateExpression='SET link_report=:r',
                    ConditionExpression='attribute_exists(pk) AND (attribute_not_exists(link_report) OR link_report.#at <= :t)',
                    ExpressionAttributeNames={'#at': 'at'}, ExpressionAttributeValues={':r': link, ':t': link['at']})
            except ClientError as exc:
                if not conditional(exc): raise

    def _tx(self,ops):
        serializer=TypeSerializer()
        prepared=[]
        for operation in ops:
            op={k:dict(v) for k,v in operation.items()}
            body=next(iter(op.values()))
            for field in ('Item','Key','ExpressionAttributeValues'):
                if field in body: body[field]={k:serializer.serialize(v) for k,v in decimalize(body[field]).items()}
            prepared.append(op)
        self.client.transact_write_items(TransactItems=prepared)

    def create_collar(self,device,number,style='unknown',details=None):
        device=device_id(device);number=number_value(number)
        if style not in STYLES: raise ValueError('invalid cow style')
        item={**self._key(device),**(details or {}),'device_id':device,'number':number,'cow_style':style,'version':1,'created_at':iso(utcnow())}
        try:
            self._tx([
                {'Put':{'TableName':self.registry.name,'Item':item,'ConditionExpression':'attribute_not_exists(pk)'}},
                {'Put':{'TableName':self.registry.name,'Item':{**self._number_key(number),'device_id':device},'ConditionExpression':'attribute_not_exists(pk)'}},
                {'Update':{'TableName':self.registry.name,'Key':{'pk':self.pk,'sk':'LIMITS'},'UpdateExpression':'ADD collar_count :one','ConditionExpression':'attribute_not_exists(collar_count) OR collar_count < :limit','ExpressionAttributeValues':{':one':1,':limit':100}}},
            ])
        except ClientError as exc:
            if conditional(exc):
                current=self.raw_collar(device)
                if current and current.get('archived_at'): raise Conflict('削除済みの首輪です。削除済み一覧から復元してください')
                if current and current['number']==number and current['cow_style']==style and all(current.get(k)==v for k,v in (details or {}).items()):
                    return {'device_id':device,'number':number,'cow_style':style,'saved_to':'server','created':False}
                limit=self.registry.get_item(Key={'pk':self.pk,'sk':'LIMITS'},ConsistentRead=True).get('Item',{})
                if limit.get('collar_count',0)>=100: raise TooLarge('prototype registration limit is 100 collars') from exc
                raise Conflict('首輪IDまたは管理番号が登録済みです') from exc
            raise
        return {'device_id':device,'number':number,'cow_style':style,'saved_to':'server','created':True}

    def archive(self,device,body,restore=False):
        device=device_id(device)
        number=number_value(body.get('number'))
        version=body.get('expected_version')
        if type(version) is not int: raise ValueError('expected_version is required')
        table=self.registry.name
        values={':n':number,':v':version,':one':1}
        condition='#n=:n AND version=:v'
        if restore:
            condition+=' AND attribute_exists(archived_at)'
            update='SET version=version+:one REMOVE archived_at'
            mapping={'Put':{'TableName':table,'Item':{**self._number_key(number),'device_id':device},'ConditionExpression':'attribute_not_exists(pk)'}}
        else:
            condition+=' AND attribute_not_exists(archived_at)'
            if body.get('expected_start'):
                condition+=' AND recording_started_at=:start'
                values[':start']=body['expected_start']
            else:
                condition+=' AND attribute_not_exists(recording_started_at)'
            update='SET version=version+:one, archived_at=:now REMOVE debug_until, debug_sample, debug_blocked'
            values[':now']=iso(utcnow())
            mapping={'Delete':{'TableName':table,'Key':self._number_key(number),'ConditionExpression':'device_id=:d','ExpressionAttributeValues':{':d':device}}}
        try:
            self._tx([
                {'Update':{'TableName':table,'Key':self._key(device),'UpdateExpression':update,
                           'ConditionExpression':condition,'ExpressionAttributeNames':{'#n':'number'},'ExpressionAttributeValues':values}},
                mapping,
                {'Update':{'TableName':table,'Key':{'pk':self.pk,'sk':'LIMITS'},'UpdateExpression':'ADD collar_count :delta',
                           'ConditionExpression':'collar_count < :limit' if restore else 'collar_count > :limit',
                           'ExpressionAttributeValues':{':delta':1 if restore else -1,':limit':100 if restore else 0}}},
            ])
        except ClientError as exc:
            if conditional(exc): raise Conflict('登録状態が変わったか、管理番号の重複または登録上限により操作できません。再読み込みしてください') from exc
            raise
        return {'device_id':device,'archived':not restore}

    def start_recording(self,device,number,expected=None):
        device=device_id(device)
        # Device timestamps have one-second resolution. Exclude the partial second.
        now=utcnow()
        at=iso(now+timedelta(seconds=1) if now.microsecond else now)
        try:
            row=self.registry.update_item(Key=self._key(device),
                UpdateExpression='SET recording_started_at=if_not_exists(recording_started_at,:at)',
                ConditionExpression='attribute_exists(pk) AND attribute_not_exists(archived_at) AND #n=:n'+(' AND version=:v' if expected is not None else ''),
                ExpressionAttributeNames={'#n':'number'},
                ExpressionAttributeValues={':at':at,':n':number_value(number),**({':v':expected} if expected is not None else {})},
                ReturnValues='ALL_NEW')['Attributes']
        except ClientError as exc:
            if conditional(exc): raise Conflict('首輪の登録番号を再確認してください')
            raise
        return {'device_id':device,'recording_started_at':row['recording_started_at']}

    @staticmethod
    def recorded_sample(collar,field):
        start=collar.get('recording_started_at')
        row=collar.get("recorded_"+field)
        if not start or not row or row['measured_at'] < start:
            return None
        if (parse_time(row['measured_at'])-parse_time(start)).total_seconds() < row['interval_seconds']:
            return {**row,'coverage_seconds':0,'activity_seconds':0}
        return row

    def recorded_activity(self, device, start, end, boundary, context=gps_activity.MARGIN):
        if not boundary or end <= boundary:
            return []
        left=max(start-context,boundary)
        right=end+context
        rows=self.rows(device,left,right)
        # Extra context only for sparse tracks, including an empty quarter
        # spanned by a pair of hourly fixes. End bounds are exclusive.
        if rows and rows[0]['interval_seconds'] >= 600:
            margin=timedelta(seconds=rows[0]['interval_seconds']*1.25)
            earlier=max(start-margin,boundary)
            if earlier < left:
                rows=self.rows(device,earlier,left)+rows
        if rows and rows[-1]['interval_seconds']*1.25 > context.total_seconds():
            margin=timedelta(seconds=rows[-1]['interval_seconds']*1.25)
            rows+=self.rows(device,right,end+margin)
        return self.estimate_recorded(rows,boundary)

    @staticmethod
    def estimate_recorded(rows,boundary):
        result=gps_activity.estimate([with_accuracy(r) for r in rows if r["ingested_at"] >= iso(boundary)])
        for row in result:
            elapsed=int((parse_time(row['measured_at'])-boundary).total_seconds())
            if elapsed < row['interval_seconds']:
                # A device aggregate spanning attachment cannot be attributed to this cow.
                row.update(coverage_seconds=0,activity_seconds=0,activity_state='unknown')
        return result

    def chart(self,device):
        device=device_id(device)
        key={'pk':self.pk,'sk':'CHART#'+device}
        data=self.registry.get_item(Key=key,ConsistentRead=True).get('Item',{})
        current=self.get(device)
        if not current: raise LookupError('collar not found')
        if data.get('revision',0)!=current.get('chart_revision',0):
            raise Conflict('個体情報を再読み込みしてください')
        return {'version':current['version'],'records':json.loads(data.get('records_json','[]')),
                'photo':data.get('portrait'),'name':current.get('name',''),'number':current['number'],
                'cow_style':current['cow_style'],'profile':current.get('profile',{})}

    def save_chart(self,device,body):
        device=device_id(device)
        current=self.get(device)
        if not current: raise LookupError('collar not found')
        if type(body.get('expected_version')) is not int or body['expected_version']!=current['version']:
            raise Conflict('別の端末で変更されました。更新してから編集し直してください')
        records=body.get('records')
        if not isinstance(records,list) or len(records)>3000: raise ValueError('記録件数を確認してください')
        seen=set()
        for record in records:
            if not isinstance(record,dict) or set(record)!={'date','values'}: raise ValueError('invalid measurement')
            day=record['date']
            if not isinstance(day,str) or day in seen or not re.fullmatch('[0-9]{4}-[0-9]{2}-[0-9]{2}',day) or datetime.strptime(day,'%Y-%m-%d').date()>utcnow().astimezone(JST).date():
                raise ValueError('記録日を確認してください')
            seen.add(day)
            values=record['values']
            if not isinstance(values,dict) or not values or values.keys()-{'milk','weight','height','chest'} or any(type(n) not in (int,float) or not 0<=n<100000 for n in values.values()):
                raise ValueError('計測値を確認してください')
        photo=body['photo'] if 'photo' in body else False
        if photo is not None:
            if not isinstance(photo,str) or len(photo)>160000 or not base64.b64decode(photo,validate=True).startswith(b'\xff\xd8\xff'):
                raise ValueError('写真を選び直してください')
        item={'pk':self.pk,'sk':'CHART#'+device,'revision':current['version']+1,
              'records_json':json.dumps(records,separators=(',',':')),'portrait':photo}
        if len(item['records_json'])+len(photo or '')>395000: raise TooLarge('記録の保存上限に達しました')
        args={**body,'expected_number':current['number'],'expected_style':current['cow_style']}
        self.set_number(device,args,chart=item)
        return {'version':item['revision']}

    def set_number(self,device,body,chart=None):
        device=device_id(device);number=number_value(body.get('number'))
        if 'expected_number' not in body: raise ValueError('expected_number is required')
        current=self.get(device)
        if current is None: raise LookupError('collar not found')
        style=body.get('cow_style',current['cow_style'])
        if style not in STYLES: raise ValueError('invalid cow style')
        result={'device_id':device,'number':number,'cow_style':style,'saved_to':'server'}
        details=cow_details(body,current)
        if chart or 'profile' in body or 'name' in body:
            if body.get('expected_version')!=current['version']: raise Conflict('登録情報が変更されました。更新してください')
        if not chart and current['number']==number and current['cow_style']==style and details==cow_details({},current): return result
        if current['number']!=body['expected_number'] or ('cow_style' in body and current['cow_style']!=body.get('expected_style')):
            raise Conflict('collar changed; reload before saving')
        ops=[{'Update':{'TableName':self.registry.name,'Key':self._key(device),
            'UpdateExpression':'SET #n=:n, cow_style=:s, #name=:name, #profile=:profile, version=version+:one',
            'ConditionExpression':'version=:v AND attribute_not_exists(archived_at)','ExpressionAttributeNames':{'#n':'number','#name':'name','#profile':'profile'},
            'ExpressionAttributeValues':{':n':number,':s':style,':name':details['name'],':profile':details['profile'],':v':current['version'],':one':1}}}]
        if chart:
            ops[0]['Update']['UpdateExpression']+=', chart_revision=:rev'
            ops[0]['Update']['ExpressionAttributeValues'][':rev']=chart['revision']
            ops.append({'Put':{'TableName':self.registry.name,'Item':chart}})
        if current['number']!=number:
            ops.extend([
                {'Put':{'TableName':self.registry.name,'Item':{**self._number_key(number),'device_id':device},'ConditionExpression':'attribute_not_exists(pk)'}},
                {'Delete':{'TableName':self.registry.name,'Key':self._number_key(current['number']),
                           'ConditionExpression':'device_id=:d','ExpressionAttributeValues':{':d':device}}},
            ])
        try: self._tx(ops)
        except ClientError as exc:
            if conditional(exc): raise Conflict('number in use or collar changed') from exc
            raise
        return result

    def set_debug(self, device, body):
        enabled=body.get('debug')
        expected=body.get('expected_debug_revision')
        if type(enabled) is not bool or type(expected) is not int or not 0<=expected<0xffffffff:
            raise ValueError('invalid debug request')
        if set(body)!={'debug','expected_debug_revision'}:
            raise ValueError('invalid debug fields')
        now=int(utcnow().timestamp())
        condition='attribute_exists(pk) AND attribute_not_exists(archived_at) AND '
        condition+=('attribute_not_exists(debug_revision)' if expected==0 else 'debug_revision=:version')
        values={':next':expected+1,':until':now+900 if enabled else 0}
        if expected: values[':version']=expected
        if enabled:
            condition+=' AND (attribute_not_exists(debug_until) OR debug_until<=:now)'
            values[':now']=now
        try:
            updated=self.registry.update_item(Key=self._key(device),
                UpdateExpression='SET debug_revision=:next, debug_until=:until REMOVE debug_sample, debug_blocked',
                ConditionExpression=condition,ExpressionAttributeValues=values,ReturnValues='ALL_NEW')
        except ClientError as exc:
            if conditional(exc): raise Conflict('設定が変わりました。最新の状態を確認してください')
            raise
        return interval_status(plain(updated['Attributes']))

    def set_interval(self, device, body):
        if 'debug' in body:
            return self.set_debug(device_id(device),body)
        device = device_id(device)
        seconds = body.get('seconds')
        expected = body.get('expected_revision')
        if type(seconds) is not int or not 15 <= seconds <= 3600:
            raise ValueError('15〜3600秒の整数を指定してください')
        if type(expected) is not int or not 0 <= expected < 0xffffffff:
            raise ValueError('invalid expected_revision')
        current = self.get(device)
        if current is None:
            raise LookupError('collar not found')
        status = interval_status(current)
        gps = body.get('gps_wait_seconds')
        if 'gps_wait_seconds' in body:
            if type(gps) is not int or not 5 <= gps <= 45:
                raise ValueError('GPSの待ち時間は5〜45秒の整数を指定してください')
            if not status['gps_supported']:
                raise Conflict('GPSの待ち時間は首輪のビルド12以降で変更できます')
        if current.get('desired_seconds') == seconds and (gps is None or gps == status['gps_wait_seconds']):
            return status
        if status['revision'] != expected:
            raise Conflict('別の変更が先に保存されました。設定を確認してください')
        revision = next_interval_revision(expected, gps)
        try:
            updated = self.registry.update_item(
                Key=self._key(device),
                UpdateExpression='SET desired_seconds=:s, interval_revision=:next, interval_requested_at=:t',
                ConditionExpression='attribute_exists(pk) AND attribute_not_exists(archived_at) AND ' + ('attribute_not_exists(interval_revision)' if expected == 0 else 'interval_revision=:v'),
                ExpressionAttributeValues={':s': seconds, ':next': revision, ':t': iso(utcnow()),
                                           **({':v': expected} if expected else {})},
                ReturnValues='ALL_NEW')
        except ClientError as exc:
            if conditional(exc):
                raise Conflict('別の変更が先に保存されました。設定を確認してください') from exc
            raise
        return interval_status(plain(updated['Attributes']))

    def ingest(self,raw_records,now=None):
        now=now or utcnow()
        if not isinstance(raw_records,list) or not 1<=len(raw_records)<=100: raise ValueError('records must contain 1 to 100 items')
        records=[dict(zip(FIELDS,normalized_record(r,now))) for r in raw_records]
        inactive=set()
        full_mv_by_device = {}
        for raw, record in zip(raw_records, records):
            if 'time_source' in raw:
                if raw['time_source'] not in ('elapsed','unknown'):
                    raise ValueError('invalid time_source')
                record['time_source']=raw['time_source']
            if 'firmware_build' in raw:
                build = raw['firmware_build']
                if type(build) is not int or not 0 < build <= 2147483647:
                    raise ValueError('invalid firmware build')
                record['firmware_build'] = build
            if 'interval_revision' in raw:
                revision = raw['interval_revision']
                if type(revision) is not int or not 0 <= revision <= 0xffffffff:
                    raise ValueError('invalid interval_revision')
                record['interval_revision'] = revision
            device_id(record['device_id'])
            collar=self.raw_collar(record['device_id'])
            if not collar: raise LookupError('register collar before ingesting')
            full_mv_by_device[record['device_id']] = collar.get('battery_full_mv')
            if collar.get('archived_at'): inactive.add(record['device_id'])
        records=[r for r in records if r['device_id'] not in inactive]
        accepted=0
        for record in records:
            device=record['device_id'];identity=f"{record['stream_id']:010d}#{record['seq']:010d}"
            payload={k:v for k,v in record.items() if k not in ('ingested_at','received_at','lora_rssi_dbm','lora_snr_db')}
            if payload.get("battery_voltage_v") is None: payload.pop("battery_voltage_v",None)
            # Retransmissions may cross a reboot or a second boundary.
            # Preserve the first accepted timestamp for an estimated reading.
            if record.get('time_source'):
                payload.pop('time_source')
                payload.pop('measured_at')
            digest=hashlib.sha256(json.dumps(plain(decimalize(payload)),sort_keys=True,separators=(',',':')).encode()).hexdigest()
            # Derived values are not part of the radio measurement's identity.
            if record['gps_accuracy_m'] is None and record['hdop'] is not None:
                record.update(with_accuracy(record))
            if record['battery_percent'] is None:
                record['battery_percent'] = estimate_battery_percent(
                    record['battery_voltage_v'], full_mv_by_device[device])
            pk=self._stream(device)
            unknown=record.get('time_source')=='unknown'
            row_key='U#'+identity if unknown else 'T#'+record['measured_at']+'#'+identity
            if unknown:
                record['measured_at']=None
            duplicate_key={'device_id':pk,'record_key':'D#'+identity}
            try:
                self._tx([
                    {'Put':{'TableName':self.measurements.name,'Item':{**duplicate_key,'digest':digest,'original_key':row_key},'ConditionExpression':'attribute_not_exists(device_id)'}},
                    {'Put':{'TableName':self.measurements.name,'Item':{'device_id':pk,'record_key':row_key,'data':record},'ConditionExpression':'attribute_not_exists(device_id)'}},
                ])
                accepted+=1
            except ClientError as exc:
                if not conditional(exc): raise
                previous=self.measurements.get_item(Key=duplicate_key,ConsistentRead=True).get('Item')
                if not previous: raise
                if previous['digest']!=digest: raise Conflict('measurement identity reused with different content')
                original=self.measurements.get_item(Key={'device_id':pk,'record_key':previous.get('original_key',row_key)},ConsistentRead=True)['Item']['data']
                # Preserve the first reading if the reference changed before retry.
                if original.get('battery_percent') is not None:
                    record['battery_percent'] = plain(original['battery_percent'])
                record['ingested_at']=original['ingested_at']
                record['measured_at']=original['measured_at']
            # Keep undated measurements in the device archive only.
            if not record['measured_at']:
                continue
            if record.get('received_at'):
                try:
                    self.registry.update_item(Key=self._key(device),UpdateExpression='SET radio_received_at=:t',
                        ConditionExpression='attribute_exists(pk) AND (attribute_not_exists(radio_received_at) OR radio_received_at<:t)',
                        ExpressionAttributeValues={':t':record['received_at']})
                except ClientError as exc:
                    if not conditional(exc): raise
                try:
                    self.registry.update_item(Key=self._key(device),UpdateExpression='SET recorded_radio_at=:t',
                        ConditionExpression='recording_started_at<=:measured AND (attribute_not_exists(recorded_radio_at) OR recorded_radio_at<:t)',
                        ExpressionAttributeValues={':t':record['received_at'],':measured':min(record['measured_at'],record['ingested_at'])})
                except ClientError as exc:
                    if not conditional(exc): raise
            # Also repair caches when a retry follows a successful history write.
            self._latest(device,'latest_at','latest_data',record)
            self._latest(device,'recorded_latest_at','recorded_latest_data',record)
            if record['latitude'] is not None and (record['gps_accuracy_m'] is None or record['gps_accuracy_m']<=100):
                self._latest(device,'fix_at','fix_data',record)
                self._latest(device,'recorded_fix_at','recorded_fix_data',record)
        affected = set()
        for record in records:
            if record['measured_at'] and not record['coverage_seconds']:
                when = parse_time(record['measured_at'])
                offsets = [-gps_activity.MARGIN, timedelta(0), gps_activity.MARGIN]
                if record['interval_seconds'] >= 600:
                    span = int(1.25 * record['interval_seconds'])
                    offsets.extend(timedelta(seconds=n) for n in range(-span, span+1, 900))
                    offsets.append(timedelta(seconds=span))
                for offset in offsets:
                    stamp = when + offset
                    affected.add((record['device_id'], stamp.replace(minute=stamp.minute//15*15, second=0)))
        for device, start in sorted(affected):
            self.materialize_activity(device, start)
        # Existing parent firmware retires a batch only when accepted + duplicates
        # equals the sent count. Archived readings are terminal skips, never retries.
        result={'accepted':accepted,'duplicates':len(raw_records)-accepted}
        if inactive: result['ignored']=len(raw_records)-len(records)
        return result

    def materialize_activity(self, device, start):
        # Compare-and-swap before reading raw data: concurrent arrivals cannot
        # overwrite a newer result with an older snapshot. Retried uploads repair it.
        end = start + timedelta(minutes=15)
        collar=self.get(device) or {}
        stamp=collar.get('recording_started_at')
        if not stamp or iso(end)<=stamp:
            return
        key = {'device_id':self._stream(device), 'record_key':'A#'+gps_activity.VERSION+'#'+stamp+'#'+iso(start)}
        for attempt in range(3):
            previous = self.measurements.get_item(Key=key,ConsistentRead=True).get('Item', {})
            period=(collar.get('latest_data') or {}).get('interval_seconds',60)
            rows = self.recorded_activity(device,start,end,parse_time(stamp),
                                          max(gps_activity.MARGIN,timedelta(seconds=1.25*period)))
            bucket = gps_activity.quarters(rows,start,end)[0]
            if previous.get('summary') == bucket or not previous and bucket['unknown_seconds']==900:
                return
            revision = int(previous.get('revision',0))
            args = {'ConditionExpression':'attribute_not_exists(record_key)'}
            if revision:
                args = {'ConditionExpression':'revision=:old','ExpressionAttributeValues':{':old':revision}}
            try:
                # Piggyback on an existing v3 write only. No extra database
                # request, device traffic or dependency on the trial for alerts.
                item={**key,'revision':revision+1,'summary':bucket}
                trial=motion_comparison(rows,max(start,parse_time(stamp)),end)
                if trial is not None:
                    item['motion_trial']=trial
                self.measurements.put_item(Item=item,**args)
                return
            except ClientError as exc:
                if not conditional(exc): raise
        raise RuntimeError('activity summary write contention')

    def _latest(self,device,time_field,data_field,record):
        condition='attribute_exists(pk) AND (attribute_not_exists(#o) OR #o<:o)'
        values={':t':record['measured_at'],':d':record,':o':record['measured_at']+f"#{record['stream_id']:010d}#{record['seq']:010d}"}
        if time_field.startswith('recorded_'):
            condition+=' AND recording_started_at<=:cutoff'
            values[':cutoff']=min(record['measured_at'],record['ingested_at'])
        try:
            self.registry.update_item(Key=self._key(device),UpdateExpression='SET #t=:t, #d=:d, #o=:o',
                ConditionExpression=condition,
                ExpressionAttributeNames={'#t':time_field,'#d':data_field,'#o':time_field+'_order'},
                ExpressionAttributeValues=decimalize(values))
        except ClientError as exc:
            if not conditional(exc): raise

    def rows(self,device,start,end):
        args={'KeyConditionExpression':Key('device_id').eq(self._stream(device))&Key('record_key').between('T#'+iso(start),'T#'+iso(end)),'ConsistentRead':True}
        output=[]
        while True:
            page=self.measurements.query(**args);output.extend(i['data'] for i in page.get('Items',[]))
            if len(output)>10000: raise TooLarge('too many records; use a coarser measurement interval')
            if 'LastEvaluatedKey' not in page: break
            args['ExclusiveStartKey']=page['LastEvaluatedKey']
        return plain(output)

    def dashboard(self,now=None):
        now=now or utcnow();out=[];records={}
        for collar in self.list():
            device=collar['device_id'];rows=[]
            stamp=collar.get('recording_started_at')
            boundary=parse_time(stamp) if stamp else None
            for days in range(8):
                end=now-timedelta(days=days)
                start=end-timedelta(hours=2)
                window=self.recorded_activity(device,start,end,boundary)
                rows.extend(r for r in window if iso(start)<=r['measured_at']<=iso(end))
            latest=with_accuracy(self.recorded_sample(collar,'latest_data'))
            # Before attachment, expose only the hardware charge, never its test track.
            battery_sample = latest if stamp else collar.get('latest_data')
            if latest and not any(r['measured_at']==latest['measured_at'] for r in rows): rows.append({**latest,'activity_seconds':0,'coverage_seconds':0})
            rows=list({(r['stream_id'],r['seq']):r for r in rows}.values())
            records[device]=rows
            fix=with_accuracy(self.recorded_sample(collar,'fix_data'))
            state=assess_activity(rows,now,latest,fix,collar.get('recorded_radio_at') or (latest or {}).get('received_at'))
            if not stamp:
                state.update(status='pending_attachment',reason='首輪の装着と記録開始を待っています。')
            status=state['status']
            candidate = None
            if status=='check' and any(r.get('activity_method') and r['coverage_seconds'] and
                                       r['measured_at']>iso(now-timedelta(hours=2)) for r in rows):
                candidate = {'at':iso(now),'reason':state['reason'],'ratio':state['activity_ratio'],'version':gps_activity.VERSION}
                # Retain history, but alert only on fresh, reliable measurements.
                age = now - parse_time(latest['measured_at']) if latest else None
                limit = timedelta(seconds=max(300, 2*(latest or {}).get('interval_seconds', 60)))
                verified = [dict(r,coverage_seconds=0,activity_seconds=0)
                            if r.get('activity_method') and not r.get('activity_verified') else r
                            for r in rows]
                checked = assess_activity(verified,now,latest,fix,state.get('last_received_at'))
                if not trusted_fix(latest) or not timedelta(0) <= age <= limit:
                    state.update(status='learning',reason='新しい測位を待っています。')
                elif checked['status'] != 'check':
                    state.update(status='learning',reason='比較に使える測位を集めています。')
                else:
                    state.update(checked,activity_check=True)
            out.append({'id':device,'device_id':device,'name':collar.get('name') or collar['number'],'number':collar['number'],
                'profile_version':collar['version'],'has_chart':bool(collar.get('chart_revision')),
                'profile':{'breed':'','birth_date':'',**collar.get('profile',{}),'herd_number':collar['number']},
                'cow_style':collar['cow_style'],**state,'registered_at':collar.get('created_at'),
                'recording_started_at':stamp,'activity_candidate':candidate,
                'latest_measured_at':latest['measured_at'] if latest else None,
                'battery_percent':(battery_sample or {}).get('battery_percent'),
                'latest_position':({'latitude':fix['latitude'],'longitude':fix['longitude'],'measured_at':fix['measured_at'],
                    'accuracy_m':fix['gps_accuracy_m'],'hdop':fix['hdop'],'satellites':fix['satellites']} if fix else None)})
        try:
            areas = self.farm_areas()
        except LookupError:
            areas = {}
        evaluate_gps(out, records, now, areas)
        priority={'pending_attachment':6,'check':0,'disconnected':1,'insufficient':2,'no_data':3,'locating':4,'learning':4,'normal':5}
        out.sort(key=lambda c:(priority[c['status']],c['number']))
        return {'generated_at':iso(now),'cows':out}

    def history(self,device,day,*,compare=False):
        device=device_id(device)
        collar=self.get(device)
        if collar is None: raise LookupError('collar not found')
        stamp=collar.get('recording_started_at')
        try: start=datetime.strptime(day,'%Y-%m-%d').replace(tzinfo=JST)
        except (ValueError,TypeError) as exc: raise ValueError('date must be YYYY-MM-DD') from exc
        end=start+timedelta(days=1)
        rows=self.recorded_activity(device,start,end,parse_time(stamp) if stamp else None)
        cutoff=min(end,utcnow().replace(microsecond=0))
        candidates=self.registry.query(KeyConditionExpression=Key('pk').eq(self.pk) &
            Key('sk').begins_with('ACTIVITY_CANDIDATE#'+device+'#'+day+'#')).get('Items',[])
        result = {'cow_id':device,'date':day,'activity_version':gps_activity.VERSION,
                'quarters':gps_activity.quarters(rows,start,cutoff) if stamp and iso(cutoff)>stamp else [],
                'activity_candidates':[entry['data'] for entry in candidates if stamp and entry['data']['at']>=stamp],
                'measurements':[r for r in rows if iso(start)<=r['measured_at']<iso(end)]}

        if compare and stamp and cutoff>parse_time(stamp):
            result['comparison']=motion_comparison(rows,max(start,parse_time(stamp)),cutoff,detail=True)
            if result['comparison'] is not None:
                result['comparison']['recording_start']=stamp
        return result

    def history_range(self, device, before, cursor=''):
        device = device_id(device)
        collar=self.get(device)
        if collar is None:
            raise LookupError('collar not found')
        end = 'T#' + iso(history_before(before))
        stamp=collar.get('recording_started_at')
        if not stamp or 'T#'+stamp>=end:
            return {'cow_id':device,'measurements':[],'next_cursor':None}
        boundary=parse_time(stamp)
        stream = self._stream(device)
        args = {
            'KeyConditionExpression': Key('device_id').eq(stream) & Key('record_key').between('T#'+stamp, end),
            'ConsistentRead': True,
            'Limit': HISTORY_PAGE_SIZE,
        }
        if cursor:
            if len(cursor) > 128 or not cursor.startswith('T#') or cursor < 'T#'+stamp or cursor >= end:
                raise ValueError('invalid history cursor')
            args['ExclusiveStartKey'] = {'device_id': stream, 'record_key': cursor}
        page = self.measurements.query(**args)
        records=[plain(item['data']) for item in page.get('Items', []) if item['data']['ingested_at']>=stamp]
        if records:
            first=parse_time(records[0]['measured_at'])
            last=parse_time(records[-1]['measured_at'])
            margin=gps_activity.MARGIN
            lookback=max(margin,timedelta(seconds=records[0]['interval_seconds']*1.25))
            before_rows=self.rows(device,max(boundary,first-lookback),first+timedelta(seconds=1))
            after_rows=self.rows(device,last,last+margin)
            combined={(r['stream_id'],r['seq']):r for r in before_rows+records+after_rows}
            derived={(r['stream_id'],r['seq']):r for r in self.estimate_recorded(combined.values(),boundary)}
            records=[derived[r['stream_id'],r['seq']] for r in records]
        return {
            'cow_id': device,
            'measurements': records,
            'next_cursor': page.get('LastEvaluatedKey', {}).get('record_key'),
        }

    def farm_areas(self):
        item=self.areas.get_item(Key={'farm_id':self.farm,'area_id':'BOUNDARIES'},ConsistentRead=True).get('Item')
        if item is None: raise LookupError('farm areas have not been imported')
        return plain(item['geojson'])


def history_response(history, mobile):
    # Installed mobile builds predate track_usable. A null coordinate is a
    # break, whereas dropping the row would connect the two surrounding fixes.
    # Operators still need the original coordinates for GPS diagnostics.
    if not mobile:
        return history
    return {**history, 'measurements': [
        row if row['track_usable'] else dict(row, latitude=None, longitude=None)
        for row in history['measurements']
    ]}


def mobile_allowed(method,path):
    allowed = {
        'GET': r'/v1/(?:session|dashboard|collars|farm/areas|cows/[^/]+/(?:latest|history|history-range|chart))',
        'PUT': r'/v1/(?:cows/[^/]+/chart|push/installation|collars/[^/]+/(?:recording-start|number))',
        'POST': r'/v1/(?:account/delete|push/test|collars)',
    }
    return method in allowed and bool(re.fullmatch(allowed[method],path))


def water_state(row):
    return {'gateway':row['sk'][4:], 'enabled':row.get('water_enabled') is True,
            'revision':int(row.get('water_revision',0))}


def set_water(store, device, body):
    if not re.fullmatch(r'gateway-[0-9A-F]{12}',device):
        raise ValueError('親機を指定してください')
    rev=body.get('revision')
    enabled=body.get('enabled')
    if type(enabled) is not bool or type(rev) is not int or not 0<=rev<0xffffffff:
        raise ValueError('設定値が無効です')
    key=ota.device_key(store,device)
    cond='attribute_exists(pk) AND (water_revision=:rev'
    if rev==0: cond+=' OR attribute_not_exists(water_revision)'
    cond+=')'
    values={':rev':rev,':next':rev+1,':on':enabled}
    if enabled:
        cond+=' AND #diag.water_key_ready=:on'
    try:
        store.registry.update_item(Key=key,UpdateExpression='SET water_enabled=:on, water_revision=:next',
             ConditionExpression=cond,ExpressionAttributeValues=values,
             **({'ExpressionAttributeNames':{'#diag':'diagnostics'}} if enabled else {}))
    except ClientError as exc:
        if conditional(exc):raise Conflict('親機の登録と最新の反映状態を確認してください') from exc
        raise
    return {'gateway':device,'enabled':enabled,'revision':rev+1}


def handler(event,context,store=None):
    """HTTP API v2 Lambda proxy. Prototype's three separate bearer credentials."""
    def reply(status,payload):
        return {'statusCode':status,'headers':{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'},
                'body':json.dumps(plain(payload),ensure_ascii=False,allow_nan=False)}
    request_id=getattr(context,'aws_request_id','local')
    try:
        method=event.get('requestContext',{}).get('http',{}).get('method','')
        path=event.get('rawPath','')
        stage=event.get('requestContext',{}).get('stage','$default')
        if stage!='$default' and path.startswith('/'+stage+'/'): path=path[len(stage)+1:]
        parts=path.strip('/').split('/')
        role = 'READ' if method=='GET' else 'INGEST' if (method,path)==('POST','/v1/measurements') else 'MANAGE'
        if method in ('GET','POST') and path == '/v1/gateway/intervals':
            role = 'INGEST'
        if (method,path) in (('PUT','/v1/push/installation'), ('POST','/v1/push/test')): role='READ'
        headers={k.lower():v for k,v in (event.get('headers') or {}).items()}
        if method == 'GET' and len(parts) == 5 and parts[:2] == ['v1', 'ota'] and parts[3] == 'check':
            auth = headers.get('authorization', '')
            if not auth.startswith('Bearer '):
                return reply(401, {'error': 'unauthorized'})
            try:
                return reply(200, ota.check(store or Store(), parts[2], auth[7:], parts[4]))
            except PermissionError:
                return reply(401, {'error': 'unauthorized'})
        supplied = headers.get('authorization', '')
        if (method,path)==('POST','/v1/push/revoke'):
            try:
                return reply(200, notices.revoke(store or Store(),supplied))
            except PermissionError:
                return reply(401, {'error':'unauthorized'})
        def matches(secret):
            return bool(secret and isinstance(supplied,str) and
                        hmac.compare_digest(supplied.encode(), ('Bearer '+secret).encode()))
        if path.startswith('/mobile/'):
            path = path[len('/mobile'):]
            parts = path.strip('/').split('/')
            claims = event['requestContext'].get('authorizer',{}).get('jwt',{}).get('claims',{})
            sub = claims.get('sub')
            if not (sub and claims.get('token_use') == 'access' and
                    claims.get('client_id') == os.environ['MEMBER_CLIENT'] and supplied.startswith('Bearer ')):
                return reply(401, {'error':'unauthorized'})
            if not mobile_allowed(method,path):
                return reply(403, {'error':'forbidden'})
            store = store or Store()
            member_key={'pk':store.pk,'sk':'MEMBER#'+sub}
            membership=store.registry.get_item(Key=member_key,ConsistentRead=True).get('Item',{})
            deleting=method=='POST' and path=='/v1/account/delete'
            if membership.get('enabled') is not True and not (deleting and membership):
                return reply(403, {'error':'membership required'})
            # JWT validation alone does not detect revoked Cognito sessions.
            try:
                user = boto3.client('cognito-idp').get_user(AccessToken=supplied[7:])
            except ClientError as exc:
                if exc.response['Error']['Code'] in ('NotAuthorizedException','UserNotFoundException'):
                    return reply(401, {'error':'session expired'})
                raise
            if dict((a['Name'],a['Value']) for a in user['UserAttributes']).get('sub') != sub:
                return reply(403, {'error':'identity mismatch'})
            store.subject = sub
            # RefreshTokenValidity on the mobile client is 30 days, not a sliding lease.
            if claims.get('auth_time'):
                store.push_until = int(claims['auth_time']) + 30*86400
            review=membership.get('review') is True or any(a['Name']=='email' and a['Value'].lower().endswith('@review.cowlog.invalid') for a in user['UserAttributes'])
            if path == '/v1/session':
                return reply(200, {'sub':sub,'farm':'demo' if review else store.farm,'review':review})
            if review and not deleting: return reply(403,{'error':'demo only'})
        elif role == 'INGEST':
            if not matches(os.environ.get('COWLOG_INGEST_TOKEN')):
                return reply(401, {'error':'unauthorized'})
        elif not matches(os.environ.get('OPERATOR_KEY')):
            if os.environ.get('LEGACY_ACCESS','on') != 'on' or not matches(os.environ.get('COWLOG_'+role+'_TOKEN')):
                return reply(401, {'error':'unauthorized'})
        if os.environ.get('LEGACY_ACCESS','on') == 'on':
            tokens=[os.environ.get('COWLOG_'+r+'_TOKEN','') for r in ('READ','INGEST','MANAGE')]
            if any(not t for t in tokens) or len(set(tokens))!=3:
                return reply(503,{'error':'credentials are not configured separately'})
        body={}
        if method in ('POST','PUT'):
            raw=event.get('body') or ''
            raw=base64.b64decode(raw,validate=True) if event.get('isBase64Encoded') else raw.encode()
            if not 0<len(raw)<=(500000 if path.endswith('/chart') else MAX_BODY): raise ValueError('invalid body size')
            body=json.loads(raw)
            if not isinstance(body,dict): raise ValueError('body must be an object')
        store=store or Store()
        if event['rawPath'].startswith('/mobile/'):
            if deleting:
                if body.get('confirm')!='DELETE' or body.get('sub')!=sub: raise ValueError('確認が必要です')
                # Only the signed-in user's token can close this account.
                for row in notices.items(store,'PUSH#'+sub+'#'):
                    store.registry.delete_item(Key={'pk':store.pk,'sk':row['sk']})
                boto3.client('cognito-idp').delete_user(AccessToken=supplied[7:])
                store.registry.delete_item(Key=member_key)
                return reply(200,{'deleted':True})
            if len(parts)==4 and parts[:2]==['v1','cows'] and parts[3]=='chart':
                device=unquote(parts[2])
                return reply(200,store.chart(device) if method=='GET' else store.save_chart(device,body))
        if method=='PUT' and len(parts)==4 and parts[:2]==['v1','gateways'] and parts[3]=='mizulog':
            if not matches(os.environ.get('OPERATOR_KEY')): return reply(403,{'error':'forbidden'})
            return reply(200,set_water(store,parts[2],body))
        if method == 'GET' and path == '/v1/device-monitor':
            heartbeat = store.registry.get_item(Key={'pk': store.pk, 'sk': 'GATEWAY_HEARTBEAT'},
                                                ConsistentRead=True).get('Item', {})
            return reply(200, {
                'gateway_poll_at': heartbeat.get('at'),
                'devices': [{'id': row['sk'][4:], 'desired': row.get('desired'), 'reported': row.get('reported'), 'diagnostics': row.get('diagnostics'), 'water': water_state(row)}
                            for row in ota.devices(store) if row['sk'].startswith('OTA#gateway-')],
                'collars': [{'id': row['device_id'], 'radio_received_at': row.get('radio_received_at'),
                             'measurement': with_accuracy(row.get('latest_data')), 'interval': interval_status(row), 'link': row.get('link_report')}
                            for row in store.list()]
            })
        if method == 'GET' and path == '/v1/ota':
            return reply(200, {'devices': [{'id': r['sk'][4:], 'desired': r.get('desired', 0),
                'reported': r.get('reported')} for r in ota.current_devices(store)]})
        if method == 'PUT' and len(parts) == 3 and parts[:2] == ['v1', 'ota']:
            return reply(200, ota.reserve(store, parts[2], body.get('version')))
        if method in ('GET','POST') and path == '/v1/gateway/intervals':
            if method == 'POST': store.record_link_diagnostics(body)
            store.registry.put_item(Item={'pk':store.pk,'sk':'GATEWAY_HEARTBEAT','at':iso(utcnow())})
            collars=store.list()
            stamp=int(utcnow().timestamp())
            debug=[[c['device_id'],c['debug_revision'],c['debug_until']] for c in collars if c.get('debug_until',0)>stamp]
            devices=ota.current_devices(store)
            control={}
            if method=='POST' and 'water_key_ready' in body:
                target=next((r for r in devices if r['sk']=='OTA#'+body['gateway']),None)
                if target: control['water']=water_state(target)
            return reply(200, {**control,'debug':debug,'ota': [r['sk'][4:] for r in devices if r.get('desired',0) > r.get('reported',0)], 'settings': [[c['device_id'], c['interval_revision'], c['desired_seconds']]
                                            for c in collars if 'desired_seconds' in c]})
        if method == 'PUT' and len(parts) == 4 and parts[:2] == ['v1', 'collars'] and parts[3] == 'interval':
            return reply(200, store.set_interval(unquote(parts[2]), body))
        if (method,path)==('PUT','/v1/push/installation'): return reply(200,notices.register(store,body))
        if (method,path)==('POST','/v1/push/test'): return reply(200,notices.send_test(store,body))
        if (method,path)==('GET','/v1/dashboard'):
            return reply(200,{**store.dashboard(),'notices':notices.inbox(store)})
        if (method,path)==('GET','/v1/collars'):
            def public(c):
                return {**{k:c.get(k) for k in ('device_id','number','cow_style','name','profile','version','created_at','recording_started_at','archived_at')},
                        'last_seen_at':c.get('latest_at'),'interval':interval_status(c)}
            payload={'collars':[public(c) for c in store.list()]}
            if matches(os.environ.get('OPERATOR_KEY')):
                payload['archived']=[public(c) for c in store.list(archived=True)]
            return reply(200,payload)
        if method=='PUT' and len(parts)==4 and parts[:2]==['v1','collars'] and parts[3] in ('archive','restore'):
            if not matches(os.environ.get('OPERATOR_KEY')): return reply(403,{'error':'forbidden'})
            return reply(200,store.archive(unquote(parts[2]),body,parts[3]=='restore'))
        if (method,path)==('POST','/v1/collars'):
            result=store.create_collar(body.get('device_id'),body.get('number'),body.get('cow_style','unknown'),cow_details(body) if 'profile' in body or 'name' in body else None)
            return reply(201 if result['created'] else 200,result)
        if (method,path)==('POST','/v1/measurements'): return reply(200,store.ingest(body.get('records')))
        if (method,path)==('GET','/v1/farm/areas'): return reply(200,store.farm_areas())
        if len(parts)==4 and parts[:2]==['v1','collars'] and parts[3]=='recording-start' and method=='PUT':
            return reply(200,store.start_recording(unquote(parts[2]),body.get('number'),body.get('expected_version')))
        if len(parts)==4 and parts[:2]==['v1','collars'] and parts[3]=='number' and method=='PUT':
            return reply(200,store.set_number(unquote(parts[2]),body))
        if len(parts)==4 and parts[:2]==['v1','cows'] and parts[3]=='latest' and method=='GET':
            collar=store.get(device_id(unquote(parts[2])))
            if collar is None: raise LookupError('collar not found')
            return reply(200,{'number':collar['number'],'measurement':with_accuracy(store.recorded_sample(collar,'latest_data'))})
        if len(parts)==4 and parts[:2]==['v1','cows'] and parts[3]=='history' and method=='GET':
            query=event.get('queryStringParameters') or {}
            mobile=event['rawPath'].startswith('/mobile/')
            mode=query.get('motion') if not mobile and matches(os.environ.get('OPERATOR_KEY')) else None
            history=store.history(unquote(parts[2]),query.get('date',''),compare=mode in ('compare','profile'))
            if mode=='profile':
                trial=history.get('comparison') or {}
                return reply(200,{k:trial.get(k) for k in ('recording_start','version','hours')})
            return reply(200,history_response(history,mobile))
        if len(parts) == 4 and parts[:2] == ['v1', 'cows'] and parts[3] == 'history-range' and method == 'GET':
            query = event.get('queryStringParameters') or {}
            history=store.history_range(unquote(parts[2]), query.get('before', ''), query.get('cursor', ''))
            return reply(200,history_response(history,event['rawPath'].startswith('/mobile/')))
        return reply(404,{'error':'not found'})
    except notices.TestCooldown: return reply(429,{'error':'30秒ほど待ってから再度お試しください。'})
    except Conflict as exc: return reply(409,{'error':str(exc)})
    except TooLarge as exc: return reply(413,{'error':str(exc)})
    except KeyError:
        LOG.error('Cowlog missing configuration or stored field request_id=%s',request_id)
        return reply(503,{'error':'temporarily unavailable','request_id':request_id})
    except LookupError as exc: return reply(404,{'error':str(exc)})
    except (ValueError,TypeError,UnicodeError) as exc: return reply(400,{'error':str(exc)})
    except Exception:
        # Never log event/body/headers; these can contain device data and tokens.
        LOG.exception('Cowlog backend failed request_id=%s',request_id)
        return reply(503,{'error':'temporarily unavailable','request_id':request_id})
