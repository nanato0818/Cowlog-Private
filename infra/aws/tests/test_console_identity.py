import base64
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[3]/'apps/console'))
import hosted

@patch.dict(os.environ,{'BROWSER_CLIENT':'console','LOGIN_DOMAIN':'https://login.example',
                        'MEMBER_POOL':'app','REGISTRY_TABLE':'registry','FARM_ID':'one'})
class ConsoleIdentity(unittest.TestCase):
    def event(self,path,method='GET',client=None):
        result={'rawPath':path,'requestContext':{'http':{'method':method},'domainName':'example.org'},'headers':{}}
        if client:
            claims=json.dumps({'client_id':client,'token_use':'access'}).encode()
            result['cookies']=['__Host-session=x.'+base64.urlsafe_b64encode(claims).decode().rstrip('=')+'.x']
        return result

    @patch('identity.boto3.client')
    def test_no_session_or_wrong_pool(self,cognito):
        self.assertEqual(hosted.handler(self.event('/'),None)['statusCode'],303)
        self.assertEqual(hosted.handler(self.event('/api/v1/dashboard',client='app'),None)['statusCode'],401)
        self.assertEqual(hosted.handler(self.event('/auth/callback'),None)['statusCode'],400)
        cognito.return_value.get_user.assert_not_called()

    @patch('identity.boto3.resource')
    @patch('identity.boto3.client')
    def test_member_management(self,cognito,db):
        client=cognito.return_value
        client.admin_create_user.return_value={'User':{'Attributes':[{'Name':'sub','Value':'A'}]}}
        client.admin_get_user.return_value={'UserAttributes':[{'Name':'sub','Value':'A'}]}
        event=self.event('/users','POST','console')
        self.assertEqual(hosted.handler(event,None)['statusCode'],403)
        event['headers']={'origin':'https://example.org','content-type':'application/json'}
        for op in ['invite','disable','enable']:
            event['body']=json.dumps({'email':'member@example.org','action':op})
            self.assertEqual(hosted.handler(event,None)['statusCode'],200)
            item=db.return_value.Table.return_value.put_item.call_args.kwargs['Item']
            self.assertEqual((item['pk'],item['sk'],item['enabled']),('FARM#one','MEMBER#A',op!='disable'))
        client.admin_disable_user.assert_called_once()
        client.admin_enable_user.assert_called_once()
