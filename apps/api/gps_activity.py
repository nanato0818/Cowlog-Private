"""Cowlog walking-time estimator. Raw positions and device reports stay immutable."""
from collections import Counter
from datetime import timedelta
from math import asin, cos, radians, sin, sqrt
from app import parse_time, iso
from gps_checks import trusted_fix

VERSION = 'gps-motion-3'
WINDOW = 240
MAX_GAP = 150
# Two context windows cover spike rejection and a partial boundary interval.
MARGIN = timedelta(minutes=10)


def distance(a, b):
    # Match mobile and console, including points close to the cutoffs.
    x = sin(radians(b['latitude'] - a['latitude']) / 2)
    y = sin(radians(b['longitude'] - a['longitude']) / 2)
    h = x*x + cos(radians(a['latitude'])) * cos(radians(b['latitude'])) * y*y
    return 12742000 * asin(sqrt(min(1, h)))


def usable(row):
    return (row.get('latitude') is not None and row.get('longitude') is not None
            and (row['latitude']!=0 or row['longitude']!=0)
            and (row.get('gps_accuracy_m') is None or 0 < row['gps_accuracy_m'] <= 25)
            # Earlier collars without accuracy keep their display-only estimates.
            and (not row.get('firmware_build') or trusted_fix(row))
            and (row.get('satellites') is None or row['satellites'] >= 4)
            and (row.get('hdop') is None or 0 < row['hdop'] <= 5))


def estimate(rows):
    output = [dict(r) for r in sorted(rows,key=lambda r:r['measured_at'])]
    times = [int(parse_time(r['measured_at']).timestamp()) for r in output]
    counts = Counter(times)
    valid = [usable(r) and counts[t] == 1 for r,t in zip(output,times)]
    # Evaluate every triple against the original validity mask. Two adjacent
    # reflections must not hide each other. Keep the rejected rows as breaks.
    spikes=set()
    for i in range(1,len(output)-1):
        a,p,b = output[i-1:i+2]
        if (valid[i-1] and valid[i] and valid[i+1]
                and times[i+1]-times[i-1] <= 150
                and a['stream_id']==p['stream_id']==b['stream_id']
                and distance(a,b)<=12 and min(distance(a,p),distance(p,b))>=30):
            spikes.add(i)
    for i,r in enumerate(output):
        valid[i] = valid[i] and i not in spikes
        # Keep legacy display-only activity, never use it for a track or alert.
        r['track_usable'] = valid[i] and trusted_fix(r)
        if i in spikes:
            r['track_exclusion'] = 'spike'

    run_start=0
    for i,r in enumerate(output):
        gap = times[i]-times[i-1] if i else 0
        period = r['interval_seconds']
        sparse = period >= 120 and gap >= period * .75
        # Don't infer five minutes of motion from five missed one-minute fixes.
        max_gap = max(1.25 * period, min(MAX_GAP, period * 1.5))
        linked = (i and valid[i] and valid[i-1] and r['stream_id']==output[i-1]['stream_id']
                  and 0<gap<=max_gap and distance(output[i-1],r)<=max(18,gap*2.5))
        if not linked:
            run_start=i
        # Historical sensor reports retain their original active/covered seconds.
        if r['coverage_seconds']>0:
            continue
        r.update(activity_method=VERSION, activity_state='unknown')
        if not linked:
            continue
        if sparse:
            # With infrequent fixes only the net displacement is observable.
            # A comparison never crosses a reboot, failed fix or skipped report.
            prev = output[i-1]
            if prev['interval_seconds'] != period:
                continue
            delta = distance(prev, r)
            noise = max(10, (prev.get('gps_accuracy_m') or 8) + (r.get('gps_accuracy_m') or 8))
            if noise < delta < max(15, noise * 1.5):
                continue
            moving = delta > noise
            seconds = min(period, gap)
            r.update(activity_seconds=seconds if moving else 0, coverage_seconds=seconds,
                     activity_state='moving' if moving else 'staying',
                     activity_verified=period <= 600 and trusted_fix(prev) and trusted_fix(r))
            continue
        # Keep four legs for slow travel even just below the sparse cutover.
        # Retain the four-minute window for the default one-minute cadence.
        window = WINDOW if period <= 60 else 4*min(period,120)+12
        while times[i]-times[run_start]>window:
            run_start+=1
        points=output[run_start:i+1]
        if len(points)<3 or times[i]-times[run_start]<90:
            continue
        # Compare coherent legs, including the leg after a turn. Do not treat
        # the sum of short back-and-forth GPS errors as distance walked.
        spread=max(distance(p,r) for p in points)
        threshold=max(15, 1.5*max(p.get('gps_accuracy_m') or 0 for p in points))
        moving=False
        path=0
        for j in range(i-1,run_start-1,-1):
            path+=distance(output[j],output[j+1])
            displacement=distance(output[j],r)
            if i-j>=2 and displacement>=threshold and displacement>=0.72*path:
                moving=True
                break
        # A walk earlier in the window cannot prove motion in the current
        # minute. Use elapsed time (including cadence jitter) for fast fixes.
        recent=i-1
        while recent>run_start and times[i]-times[recent]<min(45,period*.75):
            recent-=1
        prior=recent-1
        while prior>run_start and times[recent]-times[prior]<min(45,period*.75):
            prior-=1
        if distance(output[recent],r)<3:
            moving=False
        locally_still=(prior>=run_start and times[i]-times[prior]>=90
                       and max(distance(p,r) for p in output[prior:i])<=5)
        if locally_still:
            moving=False
        if moving or locally_still or spread<=max(9,threshold*0.6):
            seconds=min(gap,r['interval_seconds'])
            r.update(activity_seconds=seconds if moving else 0, coverage_seconds=seconds,
                     activity_state='moving' if moving else 'staying',
                     activity_verified=all(trusted_fix(p) for p in points))
    return output


def quarters(rows,start,end):
    bins={}
    t=start
    while t<end:
        bins[t]={'start':iso(t),'moving_seconds':0,'staying_seconds':0,
                 'unknown_seconds':int(min(t+timedelta(minutes=15),end).timestamp()-t.timestamp())}
        t+=timedelta(minutes=15)
    previous=None
    for r in rows:
        t=parse_time(r['measured_at'])
        covered=r['coverage_seconds']
        if covered:
            left=max(start,t-timedelta(seconds=covered),previous or start)
            right=min(t,end)
            while left<right:
                key=start+timedelta(seconds=int((left-start).total_seconds())//900*900)
                stop=min(right,key+timedelta(minutes=15))
                seconds=int((stop-left).total_seconds())
                moving=round(seconds*r['activity_seconds']/covered)
                b=bins[key]
                b['moving_seconds']+=moving
                b['staying_seconds']+=seconds-moving
                b['unknown_seconds']-=seconds
                left=stop
        previous=t
    return list(bins.values())
