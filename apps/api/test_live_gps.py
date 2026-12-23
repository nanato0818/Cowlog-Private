"""Production-format fixes, activity and push dispatch (no AWS calls)."""
import unittest
from datetime import timedelta
from unittest.mock import Mock
import aws_backend as api
import notices
from gps_checks import trusted_fix, with_accuracy
from test_gps_checks import row, check, NOW


def gga(minutes, lon, **fields):
    return {**row(minutes,lon,None),'satellites':8,'hdop':1.2,**fields}


class LiveGpsTests(unittest.TestCase):
    def test_quality(self):
        fix=gga(0,139.02)
        self.assertEqual(with_accuracy(fix)['gps_accuracy_m'],6)
        self.assertEqual(with_accuracy(dict(fix,gps_accuracy_m=12))['gps_accuracy_m'],12)
        self.assertIsNone(fix['gps_accuracy_m'])
        for bad in [dict(hdop=None),dict(satellites=3),dict(hdop=0),dict(hdop=5.1),
                    dict(hdop=99.99),dict(longitude=0,latitude=0)]:
            self.assertFalse(trusted_fix(with_accuracy(dict(fix,**bad))))
            self.assertEqual(check([gga(t,139.02,**bad) for t in (10,5,0)])['status'],'normal')

    def test_position_alerts(self):
        outside = check([gga(t,139.02) for t in range(11)])
        self.assertIn('牧区の外',str(notices.check_comments(outside)))
        herd={k:[gga(t,x) for t in range(41)]
              for k,x in [('b',139.006),('c',139.007)]}
        separated=check([gga(t,139.002) for t in range(41)],herd)
        self.assertIn('群れから',str(notices.check_comments(separated)))
        today=[gga(i,139.004) for i in range(121)]
        prior=[gga(d*1440+i,139.004+i*.00002) for d in (1,2,3) for i in range(121)]
        self.assertIn('同じ場所',str(notices.check_comments(check(today+prior))))
        self.assertFalse(notices.check_comments(check(today)))

    def setUp(self):
        self.s=s=api.Store.__new__(api.Store)
        s.pk='FARM#test'
        self.cow=c=dict(device_id='collar-test',number='0001',version=1,cow_style='unknown',
                        recording_started_at=api.iso(NOW-timedelta(days=8)))
        s.raw_collar=Mock(return_value=c)
        s.list=Mock(return_value=[c])
        s.registry=Mock()
        s.registry.query.return_value={'Items':[dict(sk='PUSH#test',endpoint='mock',check=True)]}
        s.measurements=Mock()
        s.materialize_activity=Mock()
        s._latest=Mock()
        s.farm_areas=Mock(return_value={})
        self.states={}
        s.registry.get_item.side_effect=lambda Key,**kw: {'Item':self.states[Key['sk']]} if Key['sk'] in self.states else {}
        self.jobs=[]
        def write(ops):
            for op in ops:
                row=op['Put']['Item']
                self.states[row['sk']]=row
                if row['sk'].startswith('OUTBOX#'):
                    self.jobs.append(row)
        s._tx=write

    def test_gateway_ingest(self):
        s=self.s
        s._tx=Mock()
        s.ingest([dict(device_id='collar-test',stream_id=31,seq=1,
                       measured_at=api.iso(NOW),interval_seconds=60,
                       activity_seconds=0,coverage_seconds=0,battery_voltage_v=4.2,
                       latitude=35,longitude=139,hdop=4.8,satellites=4,firmware_build=10)],NOW)
        saved=s._tx.call_args.args[0][1]['Put']['Item']['data']
        self.assertEqual((saved['gps_accuracy_m'],saved['hdop'],saved['battery_percent']),(24,4.8,100))
        self.assertEqual(saved['gps_accuracy_source'],'hdop-estimate-v1')

    def test_activity_drop_with_real_gps_estimator(self):
        def sample(days,minute):
            t=api.iso(NOW-timedelta(days=days,minutes=minute))
            return dict(stream_id=days+1,seq=120-minute,measured_at=t,ingested_at=t,
                        latitude=35, longitude=139+(.00009*minute if days else 0),
                        hdop=1.2,gps_accuracy_m=None,satellites=7,firmware_build=10,
                        activity_seconds=0,coverage_seconds=0,interval_seconds=60)
        latest=sample(0,0)
        self.cow.update(recorded_latest_data=latest,recorded_fix_data=latest)
        past=2
        def read(device,start,end):
            d=(NOW-end+api.gps_activity.MARGIN).days
            return [latest if not (m or d) else sample(d,m) for m in range(121)] if d<=past else []
        self.s.rows=read
        notices.evaluate(self.s,NOW)
        self.assertEqual(self.jobs,[])
        past=3
        cow=self.s.dashboard(NOW)['cows'][0]
        self.assertEqual(cow['status'],'check')
        self.assertTrue(cow['activity_check'])
        notices.evaluate(self.s,NOW)
        notices.evaluate(self.s,NOW)
        self.assertEqual(len(self.jobs),1)
        self.assertEqual(self.jobs[0]['category'],'check')
        self.assertTrue(self.jobs[0]['comment'])
        latest['hdop']=None
        self.assertNotEqual(self.s.dashboard(NOW)['cows'][0]['status'],'check')
        notices.evaluate(self.s,NOW)
        latest['hdop']=1.2
        notices.evaluate(self.s,NOW)
        self.assertEqual(len(self.jobs),1)
