"""Battery readings from the production gateway through dashboard and notice queue."""
from datetime import timedelta
import unittest
from unittest.mock import Mock

import aws_backend as api
import notices


class BatteryTests(unittest.TestCase):
    def test_voltage_curve(self):
        estimate=api.estimate_battery_percent
        for full in (4111,4119,4200):
            values=[estimate(mv/1000,full) for mv in range(2500,4351)]
            self.assertEqual(values,sorted(values))
            self.assertEqual((min(values),max(values)),(0,100))
            self.assertEqual(estimate(full/1000,full),100)
        for v in (0,2.49,4.36,None,'4.1',False,float('nan')):
            self.assertIsNone(estimate(v))
        self.assertEqual([estimate(v) for v in (3.27,3.70,3.74,3.76,3.81,4.2)],
                         [0,10,20,30,50,100])
        self.assertEqual(estimate(4.05,2000),estimate(4.05))
        self.assertGreater(estimate(4.06,4111),estimate(4.06,4119))

    def setUp(self):
        self.now=api.utcnow().replace(microsecond=0)
        self.raw=dict(device_id='collar-test',stream_id=21,seq=1,
                      measured_at=api.iso(self.now),interval_seconds=60,
                      activity_seconds=0,coverage_seconds=0,battery_voltage_v=4.111)
        self.collar=dict(device_id='collar-test',battery_full_mv=4111,number='0001',
                         version=1,cow_style='unknown')
        s=self.store=api.Store.__new__(api.Store)
        s.pk='FARM#test'
        s.raw_collar=Mock(return_value=self.collar)
        s.list=Mock(return_value=[self.collar])
        s.registry=Mock()
        s.registry.query.return_value={'Items':[]}
        s.registry.get_item.return_value={}
        s.measurements=Mock()
        s.materialize_activity=Mock()
        s.farm_areas=Mock(return_value={})
        s._latest=Mock()
        s._tx=Mock()

    def save(self,**fields):
        self.store.ingest([{**self.raw,**fields}],self.now)
        ops=self.store._tx.call_args.args[0]
        return ops[0]['Put']['Item']['digest'],ops[1]['Put']['Item']['data']

    def test_ingest_and_retries(self):
        digest,row=self.save()
        self.assertEqual(row['battery_percent'],100)
        self.assertEqual(row['battery_voltage_v'],4.111)
        self.collar['battery_full_mv']=4200
        new_digest,next_row=self.save()
        self.assertEqual(digest,new_digest)
        self.assertLess(next_row['battery_percent'],100)
        self.assertEqual(self.save(battery_percent=61)[1]['battery_percent'],61)
        self.assertIsNone(self.save(battery_voltage_v=None)[1]['battery_percent'])
        self.assertEqual(self.save(battery_percent=0)[1]['battery_percent'],0)
        self.store._tx.side_effect=api.ClientError({'Error':{'Code':'ConditionalCheckFailedException'}},'Put')
        self.store.measurements.get_item.side_effect=[
            {'Item':{'digest':digest,'original_key':'T#test'}},{'Item':{'data':row}}]
        self.assertEqual(self.store.ingest([self.raw],self.now)['duplicates'],1)
        self.assertEqual(self.store._latest.call_args.args[-1]['battery_percent'],100)

    def test_pending_only_reports_hardware_charge(self):
        self.collar['latest_data']=self.save(battery_voltage_v=3.7,latitude=34,longitude=133)[1]
        self.store._tx.reset_mock()
        cow=self.store.dashboard(self.now)['cows'][0]
        self.assertEqual(cow['battery_percent'],10)
        self.assertEqual(cow['status'],'pending_attachment')
        self.assertIsNone(cow['latest_position'])
        self.assertIsNone(cow['latest_measured_at'])
        notices.evaluate(self.store,self.now)
        self.store._tx.assert_not_called()
        self.collar['recording_started_at']=api.iso(self.now)
        self.assertIsNone(self.store.dashboard(self.now)['cows'][0]['battery_percent'])

    def test_notification_thresholds_and_recovery(self):
        s=self.store
        self.collar['recording_started_at']=api.iso(self.now-timedelta(hours=2))
        s.recorded_activity=Mock(return_value=[])
        states={}
        s.registry.get_item.side_effect=lambda Key,**kw: {'Item':states[Key['sk']]} if Key['sk'] in states else {}
        s.registry.query.return_value={'Items':[dict(sk='PUSH#test',endpoint='mock',battery=True)]}
        queued=[]
        def write(ops):
            for op in ops:
                row=op['Put']['Item']
                states[row['sk']]=row
                if row['sk'].startswith('OUTBOX#'):
                    queued.append(row['title'])
        for v in [3.74,3.74,3.70,3.70,3.74,3.76,3.74]:
            self.collar['recorded_latest_data']=self.save(battery_voltage_v=v)[1]
            s._tx.side_effect=write
            notices.evaluate(s,self.now)
            s._tx.side_effect=None
        self.assertEqual(len(queued),3)
        for title,expected in zip(queued,['20%','10%','20%']):
            self.assertIn(expected,title)
