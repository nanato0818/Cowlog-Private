import unittest,os,json
from unittest.mock import Mock,patch
import aws_backend as api

class WaterControlTests(unittest.TestCase):
    def setUp(self):
        self.device='gateway-000000AAAAAA'
        self.store=Mock(pk='FARM#test')
        self.store.list.return_value=[]
        self.store.registry.query.return_value={'Items':[{'sk':'OTA#'+self.device}]}
        self.store.registry.get_item.return_value={}
        env=patch.dict(os.environ,OPERATOR_KEY='operator',COWLOG_INGEST_TOKEN='radio',LEGACY_ACCESS='off')
        env.start()
        self.addCleanup(env.stop)
    def req(self,token,body,method='PUT',path=None):
        result=api.handler({'rawPath':path or '/v1/gateways/'+self.device+'/mizulog',
           'headers':{'authorization':'Bearer '+token},'body':json.dumps(body),
           'requestContext':{'http':{'method':method}}},None,self.store)
        return result['statusCode'],json.loads(result['body'])
    def test_control(self):
        for enabled in (True,False):
            body={'enabled':enabled,'revision':0}
            self.assertEqual(self.req('radio',body)[0],401)
            self.assertEqual(self.req('operator',body),(200,dict(gateway=self.device,enabled=enabled,revision=1)))
            kw=self.store.registry.update_item.call_args.kwargs
            self.assertIn('water_revision=:rev',kw['ConditionExpression'])
            self.assertEqual('water_key_ready' in kw['ConditionExpression'],enabled)
            if enabled:
                self.assertIn('#diag.water_key_ready=:on',kw['ConditionExpression'])
                self.assertEqual(kw['ExpressionAttributeNames'],{'#diag':'diagnostics'})
            else:
                self.assertNotIn('ExpressionAttributeNames',kw)
        for value in (1,'false',None):
            self.assertEqual(self.req('operator',{'enabled':value,'revision':0})[0],400)
        self.store.registry.update_item.side_effect=api.ClientError({'Error':{'Code':'ConditionalCheckFailedException'}},'UpdateItem')
        self.assertEqual(self.req('operator',body)[0],409)
    def test_scoped(self):
        body=dict(gateway=self.device,water_key_ready=True)
        def poll():
            return self.req('radio',body,'POST','/v1/gateway/intervals')[1]
        self.assertFalse(poll()['water']['enabled'])
        self.store.registry.query.return_value['Items'][0].update(water_enabled=True,water_revision=3)
        self.assertEqual(poll()['water'],dict(gateway=self.device,enabled=True,revision=3))
        body['gateway']='gateway-111111BBBBBB'
        self.assertNotIn('water',poll())
        self.assertNotIn('water',self.req('radio',{},'GET','/v1/gateway/intervals')[1])
