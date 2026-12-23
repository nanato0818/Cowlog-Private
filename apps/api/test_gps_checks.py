import unittest
from datetime import datetime, timedelta, timezone

from gps_checks import evaluate_gps

NOW = datetime(2026, 12, 8, 2, tzinfo=timezone.utc)
AREAS = {'features': [{'properties': {'id': 'north', 'use': '放牧地'},
                       'geometry': {'coordinates': [[(139, 35), (139.01, 35),
                          (139.01, 35.01), (139, 35.01), (139, 35)]]}}]}


def row(minutes, lon, accuracy=6):
    return dict(measured_at=(NOW - timedelta(minutes=minutes)).isoformat(),
                latitude=35.005, longitude=lon, gps_accuracy_m=accuracy)


def check(track, others=None, status='normal'):
    cow = {'id': 'a', 'status': status}
    evaluate_gps([cow], {'a': track, **(others or {})}, NOW, AREAS)
    return cow


class GpsChecks(unittest.TestCase):
    def test_outside_and_activity_can_coexist(self):
        result = check([row(t, 139.02) for t in (10, 5, 0)], status='check')
        self.assertTrue(result['activity_check'])
        self.assertIn('3回', result['gps_reasons'][0]['detail'])

    def test_outside_requires_repeated_unambiguous_fresh_fixes(self):
        for track in ([row(0, 139.02)], [row(t, 139.01001) for t in (10, 5, 0)],
                      [row(t, 139.02) for t in (50, 45, 40)],
                      [row(10, 139.02), row(5, 139.02, 80), row(0, 139.02)]):
            self.assertEqual(check(track)['status'], 'normal')

    def test_herd_distance_needs_matching_peers_and_duration(self):
        cow = [row(t, 139.002) for t in range(0, 50, 10)]
        others = {name: [row(t, lon) for t in range(0, 50, 10)]
                  for name, lon in [('b', 139.006), ('c', 139.007)]}
        self.assertIn('40分', check(cow, others)['gps_reasons'][0]['detail'])
        others['d'] = [row(0, 139.002)]
        self.assertEqual(check(cow, others)['status'], 'normal')

    def test_staying_put_needs_personal_history(self):
        today = [row(i, 139.004) for i in range(0, 121, 15)]
        self.assertEqual(check(today)['status'], 'normal')
        prior = [row(d*1440+i, 139.004+i*.00002)
                 for d in (1, 2, 3) for i in range(0, 121, 15)]
        self.assertIn('3日間', check(today+prior)['gps_reasons'][0]['detail'])
