import sys
import unittest
from datetime import datetime,timedelta,timezone
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[3]/'apps/api'))
from app import iso
from gps_activity import estimate,quarters

START=datetime(2026,12,1,tzinfo=timezone.utc)

def track(metres,step=60):
    return [dict(stream_id=1,seq=i,measured_at=iso(START+timedelta(seconds=i*step)),
                 latitude=33+x/111320,longitude=132,interval_seconds=step,satellites=7,
                 coverage_seconds=0,activity_seconds=0) for i,x in enumerate(metres)]

class MotionTests(unittest.TestCase):
    def test_static_without_accuracy_and_isolated_jump(self):
        raw=track([0,1,0,2,-1,80,0,1,0,2])
        records=estimate(raw)
        self.assertFalse(any(r['activity_seconds'] for r in records))
        self.assertEqual(records[5]['activity_state'],'unknown')
        self.assertEqual(records[-1]['activity_state'],'staying')
        self.assertNotIn('activity_method',raw[0])

    def test_slow_walk_and_return(self):
        result=estimate(track([0,5,10,15,20,25,20,15,10,5,0]))
        for i in (4,5,9,10):
            self.assertEqual(result[i]['activity_state'],'moving')

    def test_gap_and_invalid_quality(self):
        raw=track([0,5,10,15,20,25])
        raw[-1]['measured_at']=iso(START+timedelta(minutes=17))
        raw[3]['satellites']=2
        result=estimate(raw)
        self.assertEqual(result[3]['activity_state'],'unknown')
        self.assertEqual(result[-1]['activity_state'],'unknown')
        bins=quarters(result,START,START+timedelta(minutes=25))
        self.assertEqual([b['unknown_seconds'] for b in bins],[900,600])

    def test_split_at_quarter_and_replay(self):
        raw=track(range(0,200,5))
        a=estimate(raw); b=estimate(raw[::-1])
        self.assertEqual(a,b)
        bins=quarters(a,START,START+timedelta(minutes=30))
        self.assertEqual(bins[1]['moving_seconds'],900)
        for item in bins:
            self.assertEqual(sum(item[k] for k in ('moving_seconds','staying_seconds','unknown_seconds')),900)
