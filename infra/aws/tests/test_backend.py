import os,sys,json,unittest
from pathlib import Path
from datetime import datetime,timedelta,timezone
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[3]/'apps/api'))
import boto3
from moto import mock_aws
from aws_backend import Store,handler,Conflict,TooLarge,iso

NOW=datetime(2026,11,9,3,tzinfo=timezone.utc)

class BackendTests(unittest.TestCase):
    def setUp(self):
        self.env=patch.dict(os.environ,{'AWS_DEFAULT_REGION':'ap-northeast-1','AWS_ACCESS_KEY_ID':'testing','AWS_SECRET_ACCESS_KEY':'testing','REGISTRY_TABLE':'registry','MEASUREMENTS_TABLE':'measurements','AREAS_TABLE':'areas','FARM_ID':'daigo','COWLOG_READ_TOKEN':'read-test','COWLOG_MANAGE_TOKEN':'manage-test','COWLOG_INGEST_TOKEN':'ingest-test'})
        self.env.start();self.mock=mock_aws();self.mock.start()
        self.db=boto3.resource('dynamodb')
        for name,pk,sk in [('registry','pk','sk'),('measurements','device_id','record_key'),('areas','farm_id','area_id')]:
            self.db.create_table(TableName=name,KeySchema=[{'AttributeName':pk,'KeyType':'HASH'},{'AttributeName':sk,'KeyType':'RANGE'}],AttributeDefinitions=[{'AttributeName':pk,'AttributeType':'S'},{'AttributeName':sk,'AttributeType':'S'}],BillingMode='PAY_PER_REQUEST')
        self.store=Store(self.db)
    def attach(self):
        with patch('aws_backend.utcnow',return_value=NOW-timedelta(days=30)):
            self.store.start_recording('collar-A','0007')
    def tearDown(self): self.mock.stop();self.env.stop()
    def record(self,seq=1,at=NOW,**updates):
        return dict(device_id='collar-A',stream_id=10,seq=seq,measured_at=iso(at),latitude=33.4992,longitude=132.6740,activity_seconds=60,coverage_seconds=300,interval_seconds=300,**updates)
    def call(self,method,path,role='read',body=None,query=None,**extra):
        event={'rawPath':path,'requestContext':{'http':{'method':method}},'headers':{'Authorization':'Bearer '+role+'-test'},'queryStringParameters':query or {}}
        if body is not None: event['body']=json.dumps(body)
        event.update(extra)
        response=handler(event,None,self.store)
        return response['statusCode'],json.loads(response['body'])
    @patch.dict(os.environ,{'OPERATOR_KEY':'operator-test'})
    def test_registry_lifecycle(self):
        root='/v1/collars'
        path=root+'/collar-A/'
        body=dict(device_id='collar-A',number='0007',name='こむぎ',profile={'birth_date':'2023-10-10','individual_number':'0123456789','breed':'黒毛和種','features':'白い耳'})
        self.assertEqual(self.call('POST',root,'operator',{**body,'profile':{'birth_date':'2099-02-01'}})[0],400)
        self.assertEqual(self.call('POST',root,'operator',body)[0],201)
        edit=dict(number='0008',expected_number='0007',expected_version=1,name='すず')
        self.assertEqual(self.call('PUT',path+'number','operator',edit)[0],200)
        self.assertEqual(self.call('PUT',path+'number','operator',edit)[0],409)
        cow=self.call('GET','/v1/dashboard')[1]['cows'][0]
        self.assertEqual((cow['name'],cow['profile']['herd_number'],cow['profile']['individual_number']),('すず','0008','0123456789'))
        args=dict(number='0008',expected_version=2)
        code,start=self.call('PUT',path+'recording-start','operator',args)
        self.assertEqual(code,200)
        self.assertEqual(self.call('PUT',path+'recording-start','operator',args)[1],start)
        self.assertEqual(self.call('PUT',path+'archive','operator',args)[0],409)
        args['expected_start']=start['recording_started_at']
        self.assertEqual(self.call('PUT',path+'archive','manage',args)[0],403)
        self.assertEqual(self.call('PUT',path+'archive','operator',args)[0],200)
        self.assertEqual(self.call('GET','/v1/dashboard')[1]['cows'],[])
        self.assertEqual(self.call('GET',root)[1],{'collars':[]})
        self.assertEqual(self.call('GET',root,'operator')[1]['archived'][0]['name'],'すず')
        self.assertEqual(self.call('PUT',path+'recording-start','operator',args)[0],409)
        self.store.create_collar('other','0008')
        self.assertEqual(self.store.ingest([self.record()],NOW),{'accepted':0,'duplicates':1,'ignored':1})
        self.assertEqual(self.store.ingest([self.record(),{**self.record(),'device_id':'other'}],NOW),
                         {'accepted':1,'duplicates':1,'ignored':1})
        args['expected_version']=3
        self.assertEqual(self.call('PUT',path+'restore','operator',args)[0],409)
        self.store.set_number('other',dict(number='1234',expected_number='0008'))
        self.assertEqual(self.call('PUT',path+'restore','operator',args)[0],200)
        self.assertEqual(self.store.get('collar-A')['recording_started_at'],args['expected_start'])

    @patch.dict(os.environ,{'PUSH_PLATFORM_ARN':'arn:aws:sns:region:account:app/APNS_SANDBOX/Cowlog'})
    @patch('notices.boto3.client')
    def test_installation_selects_mobile_environment(self,sns):
        import notices,uuid
        sns.return_value.create_platform_endpoint.return_value={'EndpointArn':'test'}
        for env,expected in [('android','GCM'),('production','APNS'),('development','APNS_SANDBOX')]:
            body={'token':'ab'*32,'installation':str(uuid.uuid4()),'check':True,'communication':True,'battery':True}
            if env: body['environment']=env
            if env == 'android':
                with self.assertRaises(ValueError):
                    notices.register(self.store,body)
                body['token'] = 'deviceToken:' + 'z'*140
            notices.register(self.store,body)
            self.assertEqual(sns.return_value.create_platform_endpoint.call_args.kwargs['PlatformApplicationArn'],
                             'arn:aws:sns:region:account:app/'+expected+'/Cowlog')

    @patch.dict(os.environ,{'PUSH_PLATFORM_ARN':'arn:aws:sns:region:account:app/APNS/Cowlog'})
    @patch('notices.boto3.client')
    def test_push_lifecycle(self,client):
        import notices,uuid
        from botocore.exceptions import ClientError
        store=self.store
        store.subject='A'
        store.registry.put_item(Item={'pk':store.pk,'sk':'MEMBER#A','enabled':True})
        sns=client.return_value
        sns.create_platform_endpoint.side_effect=lambda **kw: {'EndpointArn':'ep'+kw['Token'][:2]}
        a=dict(installation=uuid.uuid4().hex,token='ab'*32,environment='production',
               check=True,communication=True,battery=True,revoke_secret='b'*64)
        b={**a,'installation':uuid.uuid4().hex}
        other={**a,'installation':uuid.uuid4().hex,'token':'bc'*32}
        def records():return list(notices.items(store,'PUSH#'))
        def publish():
            sns.publish.reset_mock()
            notices.transition(store,'@gateway','communication',{},'test',iso(NOW),[])
            notices.transition(store,'@gateway','communication',{'lost':'test'},'test',iso(NOW),records())
            notices.dispatch(store,NOW)
            return sorted(call.kwargs['TargetArn'] for call in sns.publish.call_args_list)
        for env in (None,'prod','sandbox',''):
            with self.assertRaises(ValueError):notices.register(store,{**a,'environment':env})
        sns.create_platform_endpoint.assert_not_called()
        for body in (a,other,b): notices.register(store,body)
        self.assertEqual(len(records()),2)
        self.assertEqual(publish(),['epab','epbc'])
        store.registry.put_item(Item={**next(r for r in records() if r['endpoint']=='epab'),'sk':'PUSH#A#legacy'})
        self.assertEqual(publish(),['epab','epbc'])
        notices.register(store,b)
        notices.register(store,dict(installation=b['installation'],communication=False,check=False,battery=False))
        self.assertEqual(publish(),['epbc'])
        notices.register(store,b)
        def revoke(secret):
            return self.call('POST','/v1/push/revoke',headers={'Authorization':'Bearer A:'+b['installation']+':'+secret})[0]
        self.assertEqual(revoke('bogus'),401)
        self.assertEqual(revoke('a'*64),200)
        self.assertEqual(publish(),['epab','epbc'])
        self.assertEqual(revoke('b'*64),200)
        self.assertEqual(revoke('b'*64),200)
        self.assertEqual(publish(),['epbc'])
        sns.publish.side_effect=ClientError({'Error':{'Code':'Throttling'}},'publish')
        publish()
        self.assertEqual(len(list(notices.items(store,'OUTBOX#'))),1)
        sns.publish.side_effect=None
        notices.dispatch(store,NOW)
        self.assertFalse(list(notices.items(store,'OUTBOX#')))
        for code in ('EndpointDisabled','NotFound'):
            sns.publish.side_effect=ClientError({'Error':{'Code':code}},'publish')
            publish()
            self.assertFalse(records())
            notices.register(store,other)
        sns.publish.side_effect=None
        with patch('notices.utcnow',return_value=notices.utcnow()+timedelta(days=31)):
            self.assertEqual(publish(),[])
        self.assertEqual(publish(),['epbc'])
        # A stale failed publish cannot invalidate a just-renewed registration.
        stale=records()[0]
        notices.register(store,other)
        notices.invalidate(store,stale,ClientError({'Error':{'Code':'EndpointDisabled'}},'publish'))
        self.assertEqual(publish(),['epbc'])
        store.push_until=int(notices.utcnow().timestamp())-1
        notices.register(store,other)
        self.assertEqual(publish(),[])
        with self.assertRaises(ValueError): notices.send_test(store,other)

    def test_android_notification(self):
        import notices
        data = dict(aps={'alert':{'title':'こむぎ','body':'要確認'}},event_id='abc',cow_id='0199')
        message = json.loads(notices.fcm_message(data))['fcmV1Message']['message']
        self.assertEqual(message['data'], {'cow_id':'0199','event_id':'abc'})
        self.assertEqual(message['notification'],data['aps']['alert'])

    def test_shared_chart(self):
        self.store.create_collar('collar-A','0007')
        body=dict(expected_version=1,name='こむぎ',number='0008',profile={'individual_number':'0000000123'},
                  photo='/9j/2Q==',records=[{'date':'2026-01-01','values':{'milk':24.5,'weight':550}}])
        self.store.save_chart('collar-A',body)
        chart=self.store.chart('collar-A')
        self.assertEqual(chart['records'],body['records'])
        self.assertEqual(chart['photo'],body['photo'])
        self.assertEqual(chart['version'],2)
        with self.assertRaises(Conflict): self.store.save_chart('collar-A',body)
        with self.assertRaises(ValueError): self.store.save_chart('collar-A',{**body,'expected_version':2,'records':body['records']*2})
        self.store.set_number('collar-A',{'number':'0008','name':'すず','expected_number':'0008','expected_version':2})
        self.assertEqual(self.store.chart('collar-A')['name'],'すず')
        self.assertEqual(self.store.chart('collar-A')['records'],body['records'])

    @patch.dict(os.environ,{'MEMBER_CLIENT':'mobile','LEGACY_ACCESS':'off'})
    @patch('aws_backend.boto3.client')
    def test_isolation_and_deletion(self,svc):
        svc.return_value.get_user.return_value={'UserAttributes':[{'Name':'sub','Value':'A'}]}
        key={'pk':self.store.pk,'sk':'MEMBER#A'}
        self.store.registry.put_item(Item={**key,'enabled':True,'review':True})
        def call(method,path,body=None):
            ctx={'http':{'method':method},'authorizer':{'jwt':{'claims':{'sub':'A','client_id':'mobile','token_use':'access'}}}}
            return self.call(method,'/mobile/v1/'+path,body=body,requestContext=ctx)
        self.assertTrue(call('GET','session')[1]['review'])
        self.assertEqual(call('GET','dashboard')[0],403)
        self.assertEqual(call('POST','collars',{'number':'123'})[0],403)
        self.assertEqual(call('POST','account/delete',{'confirm':'DELETE','sub':'B'})[0],400)
        self.store.registry.put_item(Item={**key,'enabled':True})
        self.store.create_collar('collar-A','0007')
        self.assertEqual(call('GET','cows/collar-A/chart')[0],200)
        for owner in ['A','B']:
            self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'PUSH#'+owner+'#01'})
        self.assertEqual(call('POST','account/delete',{'confirm':'DELETE','sub':'A'})[0],200)
        svc.return_value.delete_user.assert_called_once_with(AccessToken='read-test')
        self.assertEqual(call('GET','dashboard')[0],403)
        self.assertEqual([r['sk'] for r in __import__('notices').items(self.store,'PUSH#')],['PUSH#B#01'])
        self.assertIsNotNone(self.store.get('collar-A'))

    def test_push_test_is_private_and_throttled(self):
        import uuid, notices
        install = str(uuid.uuid4())
        path = '/v1/push/test'
        request = {'installation': install}
        self.assertEqual(self.call('POST',path,'manage',request)[0],401)
        self.assertEqual(self.call('POST',path,'read',request)[0],400)
        endpoint='arn:example:device'
        with patch('notices.boto3.client') as client, patch.dict(os.environ,{'PUSH_PLATFORM_ARN':'arn:aws:sns:region:account:app/APNS_SANDBOX/Cowlog'}):
            sns=client.return_value
            sns.create_platform_endpoint.return_value={'EndpointArn':endpoint}
            settings={**request,'environment':'production','token':'aa'*32,'check':True,'communication':False}
            notices.register(self.store,settings)
            self.assertEqual(self.call('POST',path,'read',request),(200,{'accepted':True}))
            notices.register(self.store,settings)
            self.assertEqual(self.call('POST',path,'read',request)[0],429)
            sns.publish.assert_called_once()
            self.assertEqual(sns.publish.call_args.kwargs['TargetArn'],endpoint)
            self.assertEqual(notices.inbox(self.store),[])

    def test_notice_delivery_and_recovery(self):
        import notices
        self.store.create_collar('collar-A','0007')
        self.attach()
        sk='PUSH#test'
        sub={'pk':self.store.pk,'sk':sk,'check':True,'endpoint':'test'}
        self.store.registry.put_item(Item=sub)
        def change(reasons):
            notices.transition(self.store,'collar-A','check',reasons,'要確認',iso(NOW),[sub])
        change({'activity':'活動が低下。','outside':'牧区の外です。'})
        change({'activity':'活動が低下。','outside':'牧区の外です。'})
        events=notices.inbox(self.store)
        self.assertEqual(len(events),1)
        self.assertEqual(events[0]['comment'],'活動が低下。 牧区の外です。')
        with patch('notices.boto3.client') as client:
            notices.dispatch(self.store,NOW)
            notices.dispatch(self.store,NOW)
            publish=client.return_value.publish
            publish.assert_called_once()
            payload=json.loads(json.loads(publish.call_args.kwargs['Message'])['APNS'])
            self.assertEqual(payload['aps']['alert']['body'],events[0]['comment'])
            self.assertEqual(payload['cow_id'],'collar-A')
        change({})
        change({'outside':'牧区の外です。'})
        self.assertEqual(len(notices.inbox(self.store)),2)
        self.store.registry.delete_item(Key={'pk':self.store.pk,'sk':sk})
        with patch('notices.boto3.client') as client:
            notices.dispatch(self.store,NOW)
            client.return_value.publish.assert_not_called()

    def test_battery_levels_recovery_and_delayed_records(self):
        import notices
        self.store.create_collar('collar-A','0007')
        self.attach()
        for sk,flag in [('old',{}),('off',{'battery':False})]:
            self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'PUSH#'+sk,'endpoint':sk,**flag})
        values=[18,21,20,9,11,None,9,30,8]
        for index,percent in enumerate(values):
            now=NOW+timedelta(minutes=index)
            self.store.ingest([self.record(index+1,now,battery_percent=percent)],now)
            notices.evaluate(self.store,now)
        events=[e for e in notices.inbox(self.store) if e['category']=='battery']
        self.assertEqual([e['title'] for e in events],[
            f'管理番号0007の首輪の電池が残り{p}%です' for p in (8,9,18)])
        self.assertEqual({e['cow_id'] for e in events},{'collar-A'})
        for job in notices.items(self.store,'OUTBOX#'):
            if job['category']=='battery': self.assertEqual(job['recipients'],['PUSH#old'])
        later=now+timedelta(days=1)
        self.store.ingest([self.record(15,now+timedelta(seconds=1),battery_percent=80)],later)
        notices.evaluate(self.store,later)
        self.store.ingest([self.record(16,later,battery_percent=7)],later)
        notices.evaluate(self.store,later)
        self.assertEqual(len([e for e in notices.inbox(self.store) if e['category']=='battery']),3)

    def test_gateway_offline_suppresses_collar_fanout(self):
        import notices
        self.store.create_collar('collar-A','0007')
        self.attach()
        self.store.ingest([self.record(received_at=iso(NOW))],NOW)
        def heartbeat(t):
            self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'GATEWAY_HEARTBEAT','at':iso(t)})
        heartbeat(NOW)
        later=NOW+timedelta(hours=1)
        notices.evaluate(self.store,later)
        notices.evaluate(self.store,later)
        self.assertEqual([r['cow_id'] for r in notices.inbox(self.store)],[None])
        heartbeat(later)
        notices.evaluate(self.store,later)
        self.assertEqual(len(notices.inbox(self.store)),2)
        self.assertIn('collar-A',[r['cow_id'] for r in notices.inbox(self.store)])

    def test_ota_reservation_is_device_and_role_scoped(self):
        import hashlib
        device = 'collar-010203040506'
        path = '/v1/ota/' + device
        self.store.registry.put_item(Item={'pk':self.store.pk, 'sk':'OTA#'+device,
            'token_hash':hashlib.sha256(b'device-test').hexdigest()})
        self.assertEqual(self.call('PUT', path, 'read', {'version':2})[0], 401)
        self.assertEqual(self.call('PUT', path, 'manage', {'version':2})[0], 404)
        self.store.registry.put_item(Item={'pk':self.store.pk, 'sk':'RELEASE#'+device+'#2',
            'sha256':'abc','size':1,'signature':'aa','object_key':'collar/2/test.bin'})
        self.assertEqual(self.call('PUT', path, 'manage', {'version':2})[0], 200)
        self.assertIn(device,self.call('GET','/v1/gateway/intervals','ingest')[1]['ota'])
        self.assertEqual(self.call('GET',path+'/check/1','read')[0],401)
        with patch.dict(os.environ,{'OTA_BUCKET':'test-bucket'}):
            status,result=self.call('GET',path+'/check/1','device')
        self.assertEqual((status,result['version']), (200,2))
        self.assertEqual(self.call('GET',path+'/check/2','device')[1],{'version':0})
        self.assertNotIn(device,self.call('GET','/v1/gateway/intervals','ingest')[1]['ota'])

    def test_radio_diagnostics_roundtrip_and_legacy_poll(self):
        gateway, collar = 'gateway-112233445566', 'collar-AABBCCDDEEFF'
        self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'OTA#'+gateway})
        self.store.create_collar(collar, '0111', 'unknown')
        row = dict(id=collar, at=1704067202, boot=4, seq=17, retries=2, ack=False)
        report = dict(gateway=gateway, wifi_rssi_dbm=-64, pending_uploads=0, collars=[row])
        path = '/v1/gateway/intervals'
        self.assertEqual(self.call('POST',path,'read',report)[0],401)
        self.assertEqual(self.call('POST',path,'ingest',report)[0],200)
        self.assertEqual(self.call('GET',path,'ingest')[0],200)
        row.update(at=1704067201, ack=True)
        self.assertEqual(self.call('POST',path,'ingest',report)[0],200)
        status, snapshot = self.call('GET','/v1/device-monitor')
        self.assertEqual(status,200)
        self.assertEqual(snapshot['devices'][0]['diagnostics']['pending_uploads'],0)
        self.assertEqual(snapshot['devices'][0]['diagnostics']['wifi_rssi_dbm'],-64)
        self.assertIs(snapshot['collars'][0]['link']['ack'],False)
        self.assertEqual(snapshot['collars'][0]['link']['retries'],2)
        row.update(at=1704067203, ack=True, retries=0)
        self.assertEqual(self.call('POST',path,'ingest',report)[0],200)
        self.assertIs(self.call('GET','/v1/device-monitor')[1]['collars'][0]['link']['ack'],True)
        self.assertEqual(self.call('POST',path,'ingest',dict(report,pending_uploads=-1))[0],400)

    def test_debug_lease_preserves_normal_interval_and_expires(self):
        self.store.create_collar('collar-A','0007')
        path='/v1/collars/collar-A/interval'
        gateway='/v1/gateway/intervals'
        self.call('PUT',path,'manage',dict(seconds=37,expected_revision=0))
        start=dict(debug=True,expected_debug_revision=0)
        with patch('aws_backend.utcnow',return_value=NOW):
            self.assertEqual(self.call('PUT',path,'ingest',start)[0],401)
            self.assertEqual(self.call('PUT',path,'manage',dict(start,seconds=5000))[0],400)
            status,r=self.call('PUT',path,'manage',start)
            self.assertEqual(status,200,r)
            self.assertEqual(r['desired'],37)
            expiry=int(NOW.timestamp())+900
            data=self.call('GET',gateway,'ingest')[1]
            self.assertEqual(data['settings'],[['collar-A',1,37]])
            self.assertEqual(data['debug'],[['collar-A',1,expiry]])
            self.assertEqual(self.call('PUT',path,'manage',dict(start,expected_debug_revision=1))[0],409)
        with patch('aws_backend.utcnow',return_value=NOW+timedelta(seconds=900)):
            self.assertEqual(self.call('GET',gateway,'ingest')[1]['debug'],[])
            self.assertEqual(self.call('PUT',path,'manage',dict(start,expected_debug_revision=1))[0],200)
            self.assertEqual(self.call('PUT',path,'manage',dict(debug=False,expected_debug_revision=2))[0],200)
            self.assertEqual(self.call('GET',gateway,'ingest')[1]['debug'],[])
            self.assertEqual(self.store.get('collar-A')['desired_seconds'],37)

    def test_debug_samples_and_low_battery_do_not_touch_history(self):
        device='collar-ABCDEF123456'
        gateway='gateway-ABCDEF123456'
        self.store.create_collar(device,'0007')
        self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'OTA#'+gateway})
        with patch('aws_backend.utcnow',return_value=NOW):
            self.store.set_interval(device,dict(debug=True,expected_debug_revision=0))
            sample=dict(session=1,at=int(NOW.timestamp()),seq=1,rssi=-74,snr100=900,mv=3900,sat=5,active=True,fix=True)
            body={'gateway':gateway,'debug':{device:sample}}
            self.store.record_link_diagnostics(body)
            self.assertEqual(self.store.get(device)['debug_sample']['mv'],3900)
            self.assertEqual(self.store.measurements.scan()['Count'],0)
            sample.update(active=False,seq=2)
            self.store.record_link_diagnostics(body)
            self.assertTrue(self.store.get(device)['debug_sample']['active'])
            sample.update(mv=3500,session=2)
            self.store.record_link_diagnostics(body)
            self.assertFalse(self.store.get(device)['debug_blocked'])
            sample.update(session=1)
            self.store.record_link_diagnostics(body)
            self.assertTrue(self.store.get(device)['debug_blocked'])
            self.assertEqual(self.call('GET','/v1/gateway/intervals','ingest')[1]['debug'],[])

    def test_collar_gps_wait_roundtrip(self):
        self.store.create_collar('collar-A', '0007')
        path = '/v1/collars/collar-A/interval'
        def save(seconds=60, rev=0, **extra):
            return self.call('PUT', path, 'manage', dict(seconds=seconds, expected_revision=rev, **extra))
        def report(seq, build, rev):
            sample = dict(self.record(seq, NOW-timedelta(minutes=5-seq)), interval_seconds=60,
                          coverage_seconds=0, activity_seconds=0, firmware_build=build, interval_revision=rev)
            self.store.ingest([sample], NOW)
            return self.call('GET', '/v1/collars')[1]['collars'][0]['interval']
        self.assertFalse(report(1,11,0)['gps_supported'])
        self.assertEqual(save(gps_wait_seconds=20)[0],409)
        self.assertEqual(report(2,12,0)['reported_gps_wait_seconds'],30)
        for invalid in (None, False, 4, 46, 10.5, '10'):
            self.assertEqual(save(gps_wait_seconds=invalid)[0],400)
        code, first = save(gps_wait_seconds=45)
        self.assertEqual((code,first['reported_gps_wait_seconds'],first['gps_wait_seconds']), (200,30,45))
        rev = first['revision']
        self.assertEqual(rev, 0x40000040 + 45)
        self.assertEqual(save(gps_wait_seconds=45)[1]['revision'],rev)
        self.assertEqual(save(gps_wait_seconds=20)[0],409)
        self.assertEqual(self.call('GET','/v1/gateway/intervals','ingest')[1]['settings'],[['collar-A',rev,60]])
        self.assertEqual(report(3,12,rev)['reported_gps_wait_seconds'],45)
        second = save(rev=rev,gps_wait_seconds=5)[1]
        self.assertGreater(second['revision'],rev)
        self.assertEqual(second['reported_gps_wait_seconds'],45)
        self.assertEqual(report(4,12,second['revision'])['reported_gps_wait_seconds'],5)
        legacy = save(120,second['revision'])[1]
        self.assertEqual(legacy['gps_wait_seconds'],5)
        self.assertGreater(legacy['revision'],second['revision'])

    def test_remote_interval_reservation_and_report(self):
        self.store.create_collar('collar-A', '0007')
        path = '/v1/collars/collar-A/interval'
        body = {'seconds': 37, 'expected_revision': 0}
        self.assertEqual(self.call('PUT', path, 'ingest', body)[0], 401)
        for value in (14, 3601, 37.5, True):
            self.assertEqual(self.call('PUT', path, 'manage', dict(body, seconds=value))[0], 400)
        for _ in range(2):
            status, saved = self.call('PUT', path, 'manage', body)
            self.assertEqual((status, saved['desired'], saved['revision'], saved['reported']), (200, 37, 1, None))
        self.assertEqual(self.call('PUT', path, 'manage', dict(body, seconds=47))[0], 409)
        self.assertEqual(self.call('GET', '/v1/gateway/intervals')[0], 401)
        self.assertEqual(self.call('GET', '/v1/gateway/intervals', 'ingest')[1]['settings'], [['collar-A', 1, 37]])
        report = dict(self.record(), interval_seconds=37, coverage_seconds=0, activity_seconds=0, interval_revision=1)
        self.store.ingest([report], NOW)
        self.store.ingest([self.record(2, NOW-timedelta(minutes=5))], NOW)
        actual = self.call('GET', '/v1/collars')[1]['collars'][0]['interval']
        self.assertEqual((actual['reported'], actual['reported_revision']), (37, 1))
        self.assertEqual(self.call('PUT', path, 'manage', {'seconds':60,'expected_revision':1})[1]['revision'], 2)

    def test_registration_number_style_and_atomic_conflicts(self):
        self.store.create_collar('collar-A','0007','brown')
        self.store.create_collar('collar-B','0008')
        with self.assertRaises(Conflict): self.store.create_collar('collar-C','0007')
        self.assertIsNone(self.store.get('collar-C'))
        with self.assertRaises(Conflict): self.store.set_number('collar-A',{'number':'0008','expected_number':'0007'})
        self.assertEqual(self.store.get('collar-A')['number'],'0007')
        result=self.store.set_number('collar-A',{'number':'0020','expected_number':'0007','cow_style':'holstein','expected_style':'brown'})
        self.assertEqual(result['cow_style'],'holstein')
        self.assertEqual(self.store.set_number('collar-A',{'number':'0020','expected_number':'0007','cow_style':'holstein','expected_style':'brown'}),result)
        self.store.create_collar('collar-C','0007') # old number was released atomically
        with self.assertRaises(Conflict): self.store.set_number('collar-A',{'number':'0020','expected_number':'0020','cow_style':'brown','expected_style':'unknown'})
    def test_replay_after_reboot_keeps_known_time_and_quarantines_undated(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        fresh=self.record(80,NOW,time_source='elapsed')
        unknown=self.record(3,NOW+timedelta(seconds=2),time_source='unknown',battery_percent=3)
        self.store.ingest([fresh,unknown],NOW)
        self.assertEqual(self.store.ingest([dict(fresh,measured_at=iso(NOW+timedelta(seconds=1))),
                                           dict(unknown,measured_at=iso(NOW+timedelta(seconds=3)))],NOW)['duplicates'],2)
        self.assertEqual(self.store.get('collar-A')['fix_data']['seq'],80)
        self.assertEqual(self.store.get('collar-A')['latest_data']['measured_at'],iso(NOW))
        self.assertEqual(len(self.store.history('collar-A','2026-11-09')['measurements']),1)
        saved=[r['data'] for r in self.store.measurements.scan()['Items'] if r['record_key'].startswith('U#')]
        self.assertEqual(len(saved),1)
        self.assertIsNone(saved[0]['measured_at'])
        with self.assertRaises(Conflict):
            self.store.ingest([dict(fresh,latitude=31.25)],NOW)

    def test_old_check_does_not_push_on_reconnect(self):
        import notices
        self.store.create_collar('collar-A','0007')
        self.attach()
        self.store.ingest([self.record(1,NOW-timedelta(hours=1),received_at=iso(NOW))],NOW)
        state={'cows':[dict(id='collar-A',name='test',status='check',reason='test',gps_reasons=[{'summary':'outside'}])]}
        with patch.object(self.store,'dashboard',return_value=state):
            notices.evaluate(self.store,NOW)
            self.assertFalse(notices.inbox(self.store))
            self.store.ingest([self.record(2,NOW)],NOW)
            notices.evaluate(self.store,NOW)
            self.assertEqual(len(notices.inbox(self.store)),1)

    @patch.dict(os.environ,{'MEMBER_CLIENT':'mobile','LEGACY_ACCESS':'off','OPERATOR_KEY':'operator-test'})
    def test_track_filter_across_jst_midnight_and_mobile_pages(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'MEMBER#A','enabled':True})
        midnight=NOW-timedelta(hours=12)
        rows=[dict(self.record(i,midnight+timedelta(minutes=i-1)),latitude=33+metres/111195,
                   coverage_seconds=0,activity_seconds=0,interval_seconds=60,firmware_build=14,
                   satellites=7,hdop=1.5 if i!=3 else None)
              for i,metres in enumerate([0,130,7,12])]
        self.store.ingest(rows[::-1],NOW)
        ctx={'http':{'method':'GET'},'authorizer':{'jwt':{'claims':{
            'sub':'A','client_id':'mobile','token_use':'access'}}}}
        path='/v1/cows/collar-A/history'
        query={'date':'2026-11-09'}
        status,original=self.call('GET',path,'operator',query=query)
        self.assertEqual(status,200)
        self.assertEqual(original['measurements'][0]['track_exclusion'],'spike')
        with patch('aws_backend.boto3.client') as svc, patch('aws_backend.HISTORY_PAGE_SIZE',2):
            svc.return_value.get_user.return_value={'UserAttributes':[{'Name':'sub','Value':'A'}]}
            status,day=self.call('GET','/mobile'+path,query=query,requestContext=ctx)
            self.assertEqual(status,200)
            self.assertEqual([r['latitude'] is None for r in day['measurements']],[True,False,True])
            page={'before':'2026-11-10'}
            all_rows=[]
            for _ in range(3):
                code,data=self.call('GET','/mobile'+path+'-range',query=page,requestContext=ctx)
                self.assertEqual(code,200)
                all_rows.extend(data['measurements'])
                if not data['next_cursor']: break
                page['cursor']=data['next_cursor']
            self.assertEqual(all_rows[1:],day['measurements'])
        self.assertTrue(all(r['latitude'] is not None for r in original['measurements']))
        self.assertEqual(self.store.get('collar-A')['latest_data']['latitude'],rows[-1]['latitude'])

    @patch.dict(os.environ,{'OPERATOR_KEY':'operator-test','MEMBER_CLIENT':'mobile'})
    def test_side_by_side_is_operator_only_and_optional(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        rows=[dict(self.record(i,NOW-timedelta(minutes=15-i)),latitude=33+i*6/111195,
                   firmware_build=14,interval_seconds=60,coverage_seconds=0,activity_seconds=0,
                   satellites=8,hdop=1.6) for i in range(15)]
        self.store.ingest(rows[::-1],NOW)
        path='/v1/cows/collar-A/history'
        q={'date':'2026-11-09','motion':'compare'}
        original=self.call('GET',path,'operator',query={'date':q['date']})[1]
        self.assertNotIn('comparison',original)
        self.assertEqual(self.call('GET',path,'read',query=q)[1],original)
        self.store.registry.put_item(Item={'pk':self.store.pk,'sk':'MEMBER#A','enabled':True})
        ctx={'http':{'method':'GET'},'authorizer':{'jwt':{'claims':{
            'sub':'A','client_id':'mobile','token_use':'access'}}}}
        with patch('aws_backend.boto3.client') as svc:
            svc.return_value.get_user.return_value={'UserAttributes':[{'Name':'sub','Value':'A'}]}
            code,phone=self.call('GET','/mobile'+path,query=q,requestContext=ctx)
            self.assertEqual(code,200)
            self.assertNotIn('comparison',phone)
        code,data=self.call('GET',path,'operator',query=q)
        self.assertEqual(code,200)
        trial=data.pop('comparison')
        self.assertEqual(trial['trial']['metres'],84)
        code,profile=self.call('GET',path,'operator',query=dict(q,motion='profile'))
        self.assertEqual(code,200)
        self.assertEqual(set(profile),{'hours','version','recording_start'})
        self.assertEqual(profile['hours'],trial['hours'])
        self.assertEqual(data,original)
        cached=[r for r in self.store.measurements.scan()['Items'] if 'motion_trial' in r]
        self.assertTrue(cached)
        self.assertIn('summary',cached[0])
        self.assertNotIn('legs',cached[0]['motion_trial'])
        with patch('motion_shadow.compare',side_effect=RuntimeError('trial failure')), self.assertLogs('aws_backend'):
            self.assertEqual(self.call('GET',path,'operator',query=q)[1]['measurements'],original['measurements'])
            self.assertEqual(self.store.ingest([dict(rows[-1],seq=17,latitude=33.001,measured_at=iso(NOW))],NOW)['accepted'],1)
        self.assertEqual(self.store.get('collar-A')['latest_data']['seq'],17)

    def test_recovery_recomputes_activity_and_returns_route_in_time_order(self):
        import gps_activity
        self.store.create_collar('collar-A','0007')
        self.attach()
        rows=[dict(self.record(i,NOW-timedelta(minutes=11-i)),latitude=33+i*6/111320,
                   coverage_seconds=0,activity_seconds=0,satellites=8,interval_seconds=60)
              for i in range(11)]
        self.store.ingest([rows[-1]],NOW)
        self.store.ingest(rows[:5],NOW)
        self.store.ingest(rows[5:],NOW)
        self.store.ingest(rows,NOW)
        history=self.store.history('collar-A','2026-11-09')
        points=history['measurements']
        self.assertEqual([r['seq'] for r in points],list(range(11)))
        self.assertGreater(sum(r['activity_seconds'] for r in points),0)
        self.assertAlmostEqual(sum(gps_activity.distance(a,b) for a,b in zip(points,points[1:])),60,delta=0.1)
        self.assertEqual(self.store.get('collar-A')['latest_data']['seq'],10)

    def test_ingest_dedup_late_arrivals_and_identity_collision(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        self.assertEqual(self.store.ingest([self.record()],NOW),{'accepted':1,'duplicates':0})
        self.assertEqual(self.store.ingest([self.record()],NOW),{'accepted':0,'duplicates':1})
        old=self.record(2,NOW-timedelta(hours=1))
        old['latitude']=33.5
        self.store.ingest([old],NOW)
        self.assertEqual(self.store.get('collar-A')['fix_data']['latitude'],33.4992)
        changed=self.record();changed['latitude']=33.6
        with self.assertRaises(Conflict): self.store.ingest([changed],NOW)
        h=self.store.history('collar-A','2026-11-09')
        self.assertEqual(len(h['measurements']),2)
        self.assertEqual(h['measurements'][0]['seq'],2)
    def test_sparse_fix_retries_and_dashboard(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        def sample(i):
            return dict(self.record(i,NOW-timedelta(minutes=(13-i)*10)),
                        interval_seconds=600,activity_seconds=0,coverage_seconds=0,
                        satellites=8,hdop=2,firmware_build=10,battery_voltage_v=4.1,
                        latitude=33.4992+.0005*i)
        rows=[sample(i) for i in range(14)]
        self.store.ingest(rows[::-1],NOW)
        self.assertEqual(self.store.ingest(rows,NOW)['duplicates'],14)
        cow=self.store.dashboard(NOW)['cows'][0]
        self.assertEqual(cow['covered_seconds_2h'],7200)
        self.assertEqual(cow['activity_ratio'],1.0)
        self.assertEqual(cow['status'],'learning')
        self.assertIsNotNone(cow['battery_percent'])
        self.assertEqual(len(self.store.history('collar-A','2026-11-09')['measurements']),14)

    def test_gps_candidate_is_recorded_without_push_or_raw_mutation(self):
        import notices
        self.store.create_collar('collar-A','0007')
        self.attach()
        rows=[dict(self.record(i,NOW-timedelta(minutes=120-i)),coverage_seconds=0,activity_seconds=0,satellites=8)
              for i in range(121)]
        self.store.ingest(rows[:90],NOW)
        self.store.ingest(rows[90:],NOW)
        with patch('notices.dispatch'):
            notices.evaluate(self.store,NOW)
        cow=self.store.dashboard(NOW)['cows'][0]
        self.assertEqual(cow['activity_ratio'],0)
        self.assertIsNone(cow['activity_candidate'])
        self.assertEqual(cow['status'],'learning')
        self.assertEqual(cow['comparable_days'],0)
        for day in range(1,4):
            self.store.ingest([self.record(1000+day*30+i,NOW-timedelta(days=day,minutes=115-5*i))
                               for i in range(24)],NOW)
        notices.evaluate(self.store,NOW)
        cow=self.store.dashboard(NOW)['cows'][0]
        self.assertEqual(cow['comparable_days'],3)
        self.assertIsNotNone(cow['activity_candidate'])
        self.assertNotEqual(cow['status'],'check')
        self.assertEqual(notices.inbox(self.store),[])
        self.assertEqual(self.store.get('collar-A')['latest_data']['coverage_seconds'],0)
        result=self.store.history('collar-A','2026-11-09')
        self.assertEqual(len(result['activity_candidates']),1)
        self.assertTrue(any(b['staying_seconds']==900 for b in result['quarters']))
        self.assertTrue(any(r.get('activity_state')=='staying' for r in result['measurements']))
        self.assertEqual(self.store.ingest([rows[-1]],NOW)['duplicates'],1)

    def test_first_contact_and_backfill_are_distinct_from_current_location(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        def state(at):
            return self.store.dashboard(at)['cows'][0]
        self.assertEqual(state(NOW)['status'],'no_data')
        sample=dict(self.record(), latitude=None, longitude=None,coverage_seconds=0,activity_seconds=0,received_at=iso(NOW))
        self.store.ingest([sample],NOW)
        self.assertEqual(state(NOW)['status'],'locating')
        past=NOW-timedelta(hours=3)
        self.store.ingest([self.record(2,past,received_at=iso(NOW))],NOW)
        cow=state(NOW)
        self.assertEqual(cow['status'],'learning')
        self.assertEqual(cow['latest_position']['measured_at'],iso(past))
        self.assertIsNone(cow['activity_ratio'])
        self.assertEqual(state(NOW+timedelta(minutes=25))['status'],'disconnected')

    def test_partial_sensor_report_updates_history_without_inventing_a_fix(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        self.store.ingest([self.record()],NOW)
        later=NOW+timedelta(minutes=1)
        missing=self.record(2,later,battery_voltage_v=4.1)
        del missing['latitude'],missing['longitude']
        self.assertEqual(self.store.ingest([missing],later)['accepted'],1)
        self.assertEqual(self.store.get('collar-A')['fix_at'],iso(NOW))
        self.assertEqual(self.store.get('collar-A')['latest_at'],iso(later))
        self.assertEqual(self.store.ingest([missing],later)['duplicates'],1)
        later+=timedelta(minutes=1)
        self.assertEqual(self.store.ingest([self.record(3,later)],later)['accepted'],1)
        self.assertEqual(self.store.get('collar-A')['fix_at'],iso(later))

    def test_retry_repairs_latest_cache_after_a_partial_failure(self):
        self.store.create_collar('collar-A','0007')
        original=self.store._latest
        with patch.object(self.store,'_latest',side_effect=RuntimeError('temporary')):
            with self.assertRaises(RuntimeError): self.store.ingest([self.record()],NOW)
        self.assertNotIn('latest_at',self.store.get('collar-A'))
        self.assertEqual(self.store.ingest([self.record()],NOW)['duplicates'],1)
        self.assertEqual(self.store.get('collar-A')['latest_at'],iso(NOW))
    def test_japanese_date_boundary_and_pagination(self):
        self.store.create_collar('collar-A','0007')
        self.attach()
        before=NOW.replace(hour=15)-timedelta(seconds=1) # 23:59:59 JST Nov 9
        after=before+timedelta(seconds=1)
        self.store.ingest([self.record(1,before),self.record(2,after)],after)
        self.assertEqual([r['seq'] for r in self.store.history('collar-A','2026-11-09')['measurements']],[1])
        self.assertEqual([r['seq'] for r in self.store.history('collar-A','2026-11-10')['measurements']],[2])
        query=self.store.measurements.query
        with patch.object(self.store.measurements,'query',side_effect=lambda **kw:query(**kw,Limit=1)):
            self.assertEqual(len(self.store.rows('collar-A',NOW,NOW+timedelta(days=1))),2)
    def test_completed_history_uses_read_role_and_pages_before_japan_midnight(self):
        self.store.create_collar('collar-A', '0007')
        self.attach()
        midnight = NOW.replace(hour=15)
        self.store.ingest([self.record(1, midnight-timedelta(minutes=5)),
                           self.record(2, midnight-timedelta(seconds=1)),
                           self.record(3, midnight)], midnight)
        path = '/v1/cows/collar-A/history-range'
        self.assertEqual(self.call('GET', path, 'ingest', query={'before':'2026-11-10'})[0], 401)
        with patch('aws_backend.HISTORY_PAGE_SIZE', 1):
            cursor = None
            seq = []
            while True:
                query = {'before': '2026-11-10'}
                if cursor is not None:
                    query['cursor'] = cursor
                status, page = self.call('GET', path, query=query)
                self.assertEqual(status, 200)
                seq.extend(record['seq'] for record in page['measurements'])
                cursor = page['next_cursor']
                if cursor is None:
                    break
        self.assertEqual(seq, [1, 2])

    def test_attachment_excludes_late_test_records_and_is_idempotent(self):
        import notices
        self.store.create_collar('collar-A','0007')
        old=NOW-timedelta(minutes=1)
        self.store.ingest([self.record(1,old),self.record(2,NOW+timedelta(minutes=2))],old)
        path='/v1/collars/collar-A/recording-start'
        self.assertEqual(self.store.dashboard(NOW)['cows'][0]['status'],'pending_attachment')
        self.assertFalse(self.store.history('collar-A','2026-11-09')['measurements'])
        self.assertEqual(self.call('PUT',path,'read',{'number':'0007'})[0],401)
        self.assertEqual(self.call('PUT',path,'manage',{'number':'0008'})[0],409)
        with patch('aws_backend.utcnow',return_value=NOW):
            status,started=self.call('PUT',path,'manage',{'number':'0007'})
        self.assertEqual((status,started['recording_started_at']),(200,iso(NOW)))
        self.assertEqual(self.call('PUT',path,'manage',{'number':'0007'})[1],started)
        later=NOW+timedelta(minutes=3)
        self.store.ingest([self.record(2,NOW+timedelta(minutes=2)),self.record(3,old,received_at=iso(later))],later)
        cow=self.store.dashboard(later)['cows'][0]
        self.assertEqual(cow['status'],'no_data')
        self.assertIsNone(cow['last_received_at'])
        self.assertIsNone(cow['latest_position'])
        self.store.ingest([self.record(4,NOW+timedelta(minutes=1))],later)
        cow=self.store.dashboard(later)['cows'][0]
        self.assertEqual(cow['latest_position']['measured_at'],iso(NOW+timedelta(minutes=1)))
        self.assertEqual(cow['covered_seconds_2h'],0)
        self.assertEqual(cow['comparable_days'],0)
        for history in (self.store.history('collar-A','2026-11-09'),self.store.history_range('collar-A','2026-11-10')):
            self.assertEqual([r['seq'] for r in history['measurements']],[4])
            self.assertEqual(history['measurements'][0]['coverage_seconds'],0)
        self.assertEqual(len(self.store.rows('collar-A',old,later)),4)
        notices.evaluate(self.store,later)
        self.assertFalse(notices.inbox(self.store))

    def test_http_authorization_validation_and_real_app_response_shape(self):
        self.assertEqual(self.call('POST','/v1/collars',body={'device_id':'collar-A','number':'0007'})[0],401)
        self.assertEqual(self.call('POST','/v1/collars','manage',{'device_id':'collar-A','number':'0007','cow_style':'brown'})[0],201)
        self.assertEqual(self.call('POST','/v1/measurements','manage',{'records':[self.record()]})[0],401)
        self.attach()
        with patch('aws_backend.utcnow',return_value=NOW):
            self.assertEqual(self.call('POST','/v1/measurements','ingest',{'records':[self.record()]})[0],200)
            status,body=self.call('GET','/v1/dashboard')
        self.assertEqual(status,200)
        self.assertEqual(body['cows'][0]['number'],'0007')
        self.assertEqual(body['cows'][0]['cow_style'],'brown')
        self.assertEqual(body['cows'][0]['status'],'learning')
        self.assertEqual(body['cows'][0]['latest_position']['latitude'],33.4992)
        self.assertEqual(self.call('GET','/v1/cows/collar-A/history',query={'date':'bad'})[0],400)
        self.assertEqual(self.call('GET','/v1/cows/unknown/history',query={'date':'2026-11-09'})[0],404)
        self.assertEqual(self.call('POST','/v1/measurements','ingest',{'records':[{'bad':True}]})[0],400)
        self.assertEqual(self.call('POST','/v1/collars','manage',body='not-an-object')[0],400)
    def test_unregistered_device_and_invalid_batch_are_not_partly_saved(self):
        with self.assertRaises(LookupError): self.store.ingest([self.record()],NOW)
        self.store.create_collar('collar-A','0007')
        with self.assertRaises(ValueError): self.store.ingest([self.record(),{'invalid':1}],NOW)
        self.assertEqual(self.store.history('collar-A','2026-11-09')['measurements'],[])
    def test_secrets_fail_closed_and_errors_do_not_expose_trace(self):
        with patch.dict(os.environ,{'COWLOG_MANAGE_TOKEN':'read-test'}):
            self.assertEqual(self.call('GET','/v1/collars')[0],503)
        with patch.dict(os.environ,{'COWLOG_READ_TOKEN':''}):
            self.assertEqual(self.call('GET','/v1/collars')[0],401)
        with patch.object(self.store,'list',side_effect=RuntimeError('internal database detail')):
            with self.assertLogs('aws_backend',level='ERROR'):
                status,body=self.call('GET','/v1/collars')
        self.assertEqual(status,503)
        self.assertNotIn('internal database detail',json.dumps(body))
    def test_registration_retry_and_capacity_guard(self):
        self.assertTrue(self.store.create_collar('collar-A','0007')['created'])
        self.assertFalse(self.store.create_collar('collar-A','0007')['created'])
        self.store.registry.update_item(Key={'pk':self.store.pk,'sk':'LIMITS'},UpdateExpression='SET collar_count=:n',ExpressionAttributeValues={':n':100})
        with self.assertRaises(TooLarge): self.store.create_collar('collar-B','0008')
        self.assertIsNone(self.store.get('collar-B'))

    def test_area_document_and_stage_prefix(self):
        geo={'type':'FeatureCollection','features':[]}
        self.db.Table('areas').put_item(Item={'farm_id':'daigo','area_id':'BOUNDARIES','geojson':geo})
        self.assertEqual(self.call('GET','/v1/farm/areas'),(200,geo))
        status,_=self.call('GET','/prod/v1/collars',requestContext={'stage':'prod','http':{'method':'GET'}})
        self.assertEqual(status,200)
if __name__=='__main__': unittest.main()
