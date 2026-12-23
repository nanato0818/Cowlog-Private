"""Replay one collar's consecutive v3 day exports. Output contains no coordinates."""
import argparse
from collections import Counter
from datetime import timedelta
import json
from pathlib import Path
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'apps/api'))
from app import parse_time
from motion_shadow import compare, estimate, _legacy_steps


def replay(exports, start=None, until=None):
    if len({day['cow_id'] for day in exports})!=1:
        raise ValueError('Supply exactly one collar per run')
    if any(d.get('activity_version')!='gps-motion-3' for d in exports):
        raise ValueError('Expected GPS v3 operator histories')
    rows=sorted([r for day in exports for r in day['measurements']],key=lambda r:r['measured_at'])
    if len({(r['stream_id'],r['seq']) for r in rows})!=len(rows):
        raise ValueError('Duplicate measurements in supplied exports')
    if not rows:
        raise ValueError('No measurements')
    start=start or parse_time(rows[0]['measured_at'])
    until=until or parse_time(rows[-1]['measured_at'])+timedelta(seconds=1)
    rows=[r for r in rows if start<=parse_time(r['measured_at'])<until]
    if not rows:
        raise ValueError('No measurements inside selected interval')
    result=compare(rows,start,until)
    overlap=Counter()
    for r,m,legacy in zip(rows,estimate(rows),_legacy_steps(rows)):
        seconds=min(m['seconds'],r['coverage_seconds'])
        if seconds:
            overlap['seconds']+=seconds
            overlap['current_moving_s']+=seconds*r['activity_seconds']/r['coverage_seconds']
            overlap['trial_moving_s']+=seconds if m['state']!='staying' else 0
            # These are distance credits by interval end, not ground truth.
            overlap['current_metres']+=legacy
            overlap['trial_metres']+=m['metres']
        elif not m['seconds']:
            overlap['current_metres_at_trial_unknown']+=legacy
    result.update(first=rows[0]['measured_at'],last=rows[-1]['measured_at'],
                  overlap={k:round(v,2) for k,v in overlap.items()})
    return result


if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('days',type=Path,nargs='+')
    ap.add_argument('--start',type=parse_time,help='ISO-8601, inclusive')
    ap.add_argument('--until',type=parse_time,help='ISO-8601, exclusive')
    args=ap.parse_args()
    print(json.dumps(replay([json.loads(p.read_text()) for p in args.days],args.start,args.until),indent=2))
