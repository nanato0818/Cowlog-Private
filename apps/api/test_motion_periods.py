import unittest
from datetime import timedelta

from app import iso, window_activity
from gps_activity import estimate
from test_gps_checks import NOW


def measurements(period, step=0, jitter=False):
    rows=[]
    t=NOW
    while t >= NOW-timedelta(minutes=140):
        i=len(rows)
        rows.append(dict(measured_at=iso(t),stream_id=1,seq=1000-i,
                         latitude=35+step*i/111320,longitude=139,interval_seconds=period,
                         satellites=8,hdop=2,gps_accuracy_m=10,firmware_build=10,
                         coverage_seconds=0,activity_seconds=0))
        t-=timedelta(seconds=period+(1 if i%4<2 else -1) if jitter else period)
    return rows[::-1]


class TestMotionPeriods(unittest.TestCase):
    def test_sparse_and_frequent_periods(self):
        for period in (15,30,60,119,120,121,150,180,300,600):
            for jitter in (True,False):
                for step in (0, 5 if period<120 else 45):
                    with self.subTest(period=period,jitter=jitter,step=step):
                        rows=estimate(measurements(period,step,jitter))
                        ratio,covered=window_activity(rows,NOW-timedelta(hours=2),NOW)
                        self.assertGreaterEqual(covered,5040)
                        self.assertEqual(ratio, 1 if step else 0)
                        self.assertTrue(rows[-1]['activity_verified'])

    def test_only_last_point_has_accuracy(self):
        for period in (60,300,600):
            rows=measurements(period)
            for r in rows[:-1]:
                r.update(hdop=None,gps_accuracy_m=None)
            self.assertFalse(any(m['coverage_seconds'] for m in estimate(rows)))

    def test_sparse_boundaries(self):
        for period in (120,300,600,1800,3600):
            a,b=measurements(period,60)[-2:]
            self.assertEqual(estimate([a,b])[-1]['activity_seconds'],period)
            self.assertEqual(estimate([a,b])[-1]['activity_verified'],period<=600)
            for bad in [dict(stream_id=2),dict(satellites=2),dict(hdop=7),dict(gps_accuracy_m=None),
                        dict(measured_at=iso(NOW+timedelta(seconds=period)))]:
                self.assertEqual(estimate([a,dict(b,**bad)])[-1]['coverage_seconds'],0)
