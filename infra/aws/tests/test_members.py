import os
import sys
import unittest
from pathlib import Path
from unittest.mock import patch,Mock
sys.path.insert(0,str(Path(__file__).resolve().parents[3]/'apps/api'))
import aws_backend
import notices

class Membership(unittest.TestCase):
    def test_mobile_is_not_console_or_gateway(self):
        for method,path in [('GET','/v1/ota'),('GET','/v1/device-monitor'),
                            ('POST','/v1/measurements'),('PUT','/v1/collars/a/interval'),
                            ('POST','/v1/gateway/intervals')]:
            self.assertFalse(aws_backend.mobile_allowed(method,path))
        for method,path in [('POST','/v1/collars'),('PUT','/v1/collars/a/recording-start'),
                            ('PUT','/v1/collars/a/number'),('GET','/v1/cows/a/history-range')]:
            self.assertTrue(aws_backend.mobile_allowed(method,path))

    @patch.dict(os.environ,{'MEMBER_CLIENT':'mobile','LEGACY_ACCESS':'off','COWLOG_READ_TOKEN':'old'})
    @patch('aws_backend.boto3.client')
    def test_membership(self,service):
        store=Mock(pk='FARM#one',farm='one')
        store.registry.get_item.return_value={'Item':{'enabled':True}}
        service.return_value.get_user.return_value={'UserAttributes':[{'Name':'sub','Value':'A'}]}
        claims={'sub':'A','client_id':'mobile','token_use':'access'}
        event={'rawPath':'/mobile/v1/session','headers':{'authorization':'Bearer old'},
               'requestContext':{'http':{'method':'GET'},'authorizer':{'jwt':{'claims':claims}}}}
        def status(): return aws_backend.handler(event,None,store)['statusCode']
        self.assertEqual(status(),200)
        store.registry.get_item.assert_called_with(Key={'pk':'FARM#one','sk':'MEMBER#A'},ConsistentRead=True)
        store.registry.get_item.return_value={'Item':{'enabled':False}}
        self.assertEqual(status(),403)
        claims['token_use']='id'
        self.assertEqual(status(),401)
        event['rawPath']='/v1/dashboard'
        self.assertEqual(status(),401)

    def test_push_isolation(self):
        self.assertNotEqual(notices.installation(Mock(subject='A'),'1'),notices.installation(Mock(subject='B'),'1'))
