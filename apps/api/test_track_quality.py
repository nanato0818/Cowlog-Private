"""Use synthetic tracks only. No production data or external calls."""
from datetime import timedelta
import unittest

from app import iso
from aws_backend import history_response
from gps_activity import estimate, quarters
from gps_checks import observations
from test_gps_checks import NOW


def track(offsets, seconds=None):
    return [dict(measured_at=iso(NOW-timedelta(seconds=600-(seconds[i] if seconds else 60*i))),
                 stream_id=1, seq=i, latitude=33+x/111195, longitude=132,
                 interval_seconds=60, satellites=8, hdop=1.5, gps_accuracy_m=7.5,
                 firmware_build=14, coverage_seconds=0, activity_seconds=0)
            for i, x in enumerate(offsets)]


class TrackQualityTests(unittest.TestCase):
    def test_gap_does_not_turn_into_a_walk_or_rest(self):
        for change in [dict(hdop=None, gps_accuracy_m=None),dict(hdop=5.5),dict(satellites=3),
                       dict(gps_accuracy_m=26),dict(latitude=None,longitude=None)]:
            rows=track([0,20,40,60,80])
            rows[2].update(change)
            result=estimate(rows)
            self.assertFalse(result[2]['track_usable'])
            self.assertEqual(sum(r['coverage_seconds'] for r in result),0)
        gap=estimate(track([0,20,40,60],[0,60,180,240]))
        self.assertFalse(any(r['coverage_seconds'] for r in gap))

    def test_missing_accuracy_cannot_leak_into_old_mobile_routes(self):
        rows=track([0,129.8,8.2,12,13])
        rows[-1].update(hdop=None,gps_accuracy_m=None)
        result=estimate(rows)
        history={'measurements':result,'next_cursor':'page-2'}
        mobile=history_response(history,True)
        self.assertEqual(mobile['next_cursor'],'page-2')
        self.assertEqual([r['seq'] for r in mobile['measurements']],list(range(5)))
        self.assertEqual([r['latitude'] is None for r in mobile['measurements']],
                         [False,True,False,False,True])
        for i in [1,4]:
            self.assertIsNone(mobile['measurements'][i]['longitude'])
            self.assertIsNone(observations(result,NOW)[i][1])
            self.assertEqual(history_response(history,False)['measurements'][i]['latitude'],rows[i]['latitude'])
        self.assertNotIn('track_usable',rows[1])

    def test_overlapping_spikes_and_stopping_after_walk(self):
        result=estimate(track([0,35,-7,25,26.5,28.8],[0,59,136,179,247,301]))
        self.assertEqual([r['seq'] for r in result if 'track_exclusion' in r],[1,2])
        self.assertEqual([r['activity_state'] for r in result[-2:]],['unknown','staying'])
        self.assertEqual(sum(r['activity_seconds'] for r in result),0)
        stop=estimate(track([0,10,20,21.5,23.8],[0,60,120,188,242]))
        self.assertEqual([r['activity_state'] for r in stop[-3:]],['moving','unknown','staying'])
        bins=quarters(stop,NOW-timedelta(seconds=600),NOW)
        self.assertEqual(bins[0]['moving_seconds'],60)
        self.assertEqual(bins[0]['staying_seconds'],54)

    def test_real_travel_duplicates_and_slow_returns(self):
        for rows in [track([0,35,70]),track([0,35,0],[0,80,160])]:
            self.assertTrue(all(r['track_usable'] for r in estimate(rows)))
        rows=track([0,35,0])
        rows[-1]['stream_id']=2
        self.assertTrue(all(r['track_usable'] for r in estimate(rows)))
        dupe=estimate(track([0,35,0],[0,60,60]))
        self.assertEqual([r['track_usable'] for r in dupe],[True,False,False])

    def test_sensor_report_retained_despite_bad_track(self):
        rows=track([0,130,0])
        rows[1].update(activity_seconds=15,coverage_seconds=60)
        self.assertEqual(estimate(rows)[1]['activity_seconds'],15)
