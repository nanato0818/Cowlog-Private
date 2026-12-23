"""Regression cases for the comparison algorithm. All coordinates are synthetic."""
import unittest
from copy import deepcopy
from datetime import datetime, timedelta, timezone
from random import Random

from app import iso
from gps_activity import estimate as production
from motion_shadow import compare, estimate, _metrics

START = datetime(2026,12,21,tzinfo=timezone.utc)


def track(offsets,period=60,accuracy=8):
    return production([dict(measured_at=iso(START+timedelta(seconds=period*i)),seq=i,
        stream_id=1,latitude=33+x/111195,longitude=132,interval_seconds=period,
        satellites=9,hdop=1.6,firmware_build=14,gps_accuracy_m=accuracy,
        coverage_seconds=0,activity_seconds=0) for i,x in enumerate(offsets)])


class TrialTests(unittest.TestCase):
    def test_low_speed_and_walk(self):
        for step,kind in [(5,'slow'),(30,'walking')]:
            rows=track([step*i for i in range(15)])
            result=compare(rows,START,START+timedelta(minutes=14,seconds=1),detail=True)
            self.assertEqual(result['seconds'][kind],840)
            self.assertAlmostEqual(result['trial']['metres'],step*14,delta=.02)
            self.assertEqual(len(result['legs']),14)

    def test_stationary_does_not_accumulate_error(self):
        fixes=track([0,5,-4,7,-5,2,0]*6)
        marks=estimate(fixes)
        self.assertEqual(sum(r['metres'] for r in marks),0)
        self.assertTrue(all(r['state']=='staying' for r in marks[1:]))

    def test_walk_then_stop(self):
        marks=estimate(track([0,30,60,60,60,60]))
        self.assertEqual([r['state'] for r in marks[-3:]],['staying']*3)
        self.assertAlmostEqual(sum(r['metres'] for r in marks),60,delta=.01)

    def test_real_turn_and_multi_fix_excursion(self):
        marks=estimate(track([0,30,60,90,60,30,0]))
        self.assertAlmostEqual(sum(r['metres'] for r in marks),180,delta=.01)
        for points in [[0,0,50,50,0,0],[0,130,4],[0,0,60,60,60,60]]:
            self.assertEqual(sum(r['metres'] for r in estimate(track(points))),0)

    def test_breaks_duplicates_and_singletons(self):
        self.assertEqual(estimate([]),[])
        for change in [dict(stream_id=2),dict(hdop=7),dict(satellites=3),
                       dict(hdop=None,gps_accuracy_m=None),dict(latitude=None,longitude=None),
                       dict(measured_at=iso(START+timedelta(seconds=60)))]:
            rows=track([0,20,40,60,80])
            for r in rows:r.update(coverage_seconds=0,activity_seconds=0)
            rows[2].update(change)
            self.assertEqual(sum(r['metres'] for r in estimate(production(rows))),0)
        self.assertEqual(sum(r['metres'] for r in estimate(track([0,20,40,60],300))),0)

    def test_confidence_boundaries(self):
        for covered,status in [(0,'insufficient'),(39,'insufficient'),(40,'reference'),
                               (69,'reference'),(70,'ready')]:
            m=_metrics(100,0,covered,0.)
            self.assertEqual(m['status'],status)
            self.assertEqual(m['rate'],0 if covered else None)

    def test_context_cannot_add_previous_days_distance(self):
        rows=track(range(0,120,10))
        result=compare(rows,START+timedelta(minutes=3),START+timedelta(minutes=7),detail=True)
        self.assertEqual(result['samples'],4)
        self.assertEqual(result['trial']['covered_s'],180)
        self.assertEqual(result['trial']['metres'],30)
        self.assertEqual([p[0] for p in result['legs']],[1,2,3])

    def test_no_mutation_or_double_counting_with_random_gaps(self):
        random=Random(41)
        for period in [15,30,60,119,120,300,600]:
            rows=track([random.randint(-100,100) for _ in range(145)],period)
            for r in rows[::17]:r['track_usable']=False
            snapshot=deepcopy(rows)
            result=compare(rows,START,START+timedelta(seconds=period*144+1))
            self.assertEqual(rows,snapshot)
            self.assertEqual(result['trial']['covered_s']+result['unknown_s'],result['elapsed_s'])
            self.assertTrue(0<=result['trial']['coverage']<=1)
            for mark in estimate(rows):
                if mark['state'] in ('unknown','staying'):
                    self.assertEqual(mark['metres'],0)
                if mark['state']=='unknown':
                    self.assertEqual(mark['seconds'],0)

    def test_hourly_split_and_midnight_window(self):
        start=START+timedelta(minutes=57,seconds=30)
        rows=track(range(0,120,20))
        for i,r in enumerate(rows):
            r['measured_at']=iso(start+timedelta(minutes=i))
        report=compare(rows,start,start+timedelta(seconds=301),detail=True)
        self.assertEqual([h['hour'] for h in report['hours']],[9,10])
        self.assertEqual([h['covered_s'] for h in report['hours']],[150,150])
        self.assertEqual([h['metres'] for h in report['hours']],[50,50])
        self.assertAlmostEqual(sum(h['metres'] for h in report['hours']),report['trial']['metres'])

    def test_fast_reports_and_right_angle_path(self):
        fast=track(range(25),period=15)
        self.assertEqual(sum(r['seconds'] for r in estimate(fast)),360)
        rows=track([0,30,60,90,90,90,90])
        for i in range(4,7):
            rows[i]['longitude']+=(i-3)*30/93256
        marks=estimate(rows)
        self.assertAlmostEqual(sum(r['metres'] for r in marks),180,delta=1)
