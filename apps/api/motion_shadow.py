"""Read-only comparison of gps-motion-3 and a position/behaviour model.

Input: time-ordered estimates from Store.recorded_activity (including margin).
No access to AWS, raw record mutations, notifications or device settings.
"""
from collections import Counter, defaultdict
from math import cos, hypot, radians
from statistics import median

from app import JST, parse_time
from gps_activity import distance

VERSION = 'gps-motion-4-trial'
STATES = ('staying', 'slow', 'walking')
M_PER_DEGREE = 6371000 * radians(1)


def _break(a, b, dt):
    period = b['interval_seconds']
    if a['stream_id'] != b['stream_id']:
        return 'restart'
    if not 0 < dt <= max(1.25*period, min(150, 1.5*period)):
        return 'gap'
    if distance(a, b) > max(18, dt*2.5):
        return 'speed'
    return None


def _smooth(run, i):
    """Local precision weighting. Preserve endpoints and real changes of direction."""
    p = run[i]
    if i == 0 or i == len(run)-1:
        return p
    left, right = run[i-1], run[i+1]
    incoming, outgoing = distance(left,p), distance(p,right)
    if (min(incoming,outgoing) < .25*max(incoming,outgoing)
            or distance(left,right) < .8*(incoming+outgoing)):
        return p
    # Interpolate to the sample time, not the midpoint of irregular intervals.
    a = (right['t'] - p['t']) / (right['t'] - left['t'])
    u, v, w = [max(5, r['gps_accuracy_m']) for r in (left,p,right)]
    gain = min(.75, v*v / (v*v + (a*u)**2 + ((1-a)*w)**2))
    return {**p, **{k: p[k] + gain*(a*left[k]+(1-a)*right[k]-p[k])
                    for k in ('latitude','longitude')}}


def _classify(run, i):
    a, b = run[i-1], run[i]
    dt = b['t'] - a['t']
    step = distance(a,b)
    # No inference across a change of cadence. Sparse reports cannot establish
    # the path taken during the gap. Their original v3 data remains available.
    if a['interval_seconds'] != b['interval_seconds'] or dt > 150 or b['interval_seconds'] > 150:
        return 'sparse'
    # Up to five minutes, roughly centred on the observed leg. Bound the work
    # also at fast/debug cadence. All points are in the same continuous run.
    lo, hi = i-1, i
    while lo > 0 and i-lo < 20 and b['t']-run[lo-1]['t'] <= 300:
        lo -= 1
    while hi+1 < len(run) and hi-i < 20 and run[hi+1]['t']-a['t'] <= 300:
        hi += 1
    mid = (a['t']+b['t'])/2
    while run[hi]['t']-run[lo]['t'] > 300:
        if mid-run[lo]['t'] >= run[hi]['t']-mid:
            lo += 1
        else:
            hi -= 1
    pts = run[lo:hi+1]
    if len(pts) < 3 or pts[-1]['t']-pts[0]['t'] < 60:
        return 'short'
    lat = median(p['latitude'] for p in pts)
    lon = median(p['longitude'] for p in pts)
    scale = cos(radians(lat))
    xy = [((p['longitude']-lon)*scale*M_PER_DEGREE,
           (p['latitude']-lat)*M_PER_DEGREE) for p in pts]
    radii = [hypot(x,y) for x,y in xy]
    j = i-lo
    precision = max(5, median(p['gps_accuracy_m'] for p in pts))
    noise = max(precision,(a['gps_accuracy_m']+b['gps_accuracy_m'])/2)
    legs = [hypot(x-u,y-v) for (x,y),(u,v) in zip(xy,xy[1:])]
    path = sum(legs)
    net = distance(pts[0],pts[-1])
    # Test for a sustained trend even when each step is below the noise floor.
    trend = net >= max(12,1.6*precision) and net >= .72*path
    close = max(radii[j-1:j+1]) <= 1.6*precision
    compact = sum(r <= 1.6*precision for r in radii) >= .75*len(pts)
    if not trend and close and compact and step <= 2.2*noise:
        return 'staying'
    if step <= 3 and dt >= 40 and not (trend and step >= .5*max(legs)):
        return 'staying' if min(legs[max(0,j-2):j-1]+legs[j:j+1], default=999) <= 5 else 'uncertain'
    # A turn is supported if there is a coherent leg on either side.
    # A solitary relocation followed by a stationary fix is not a walk.
    supported = False
    for k in (j-2,j-1):
        if not 0 <= k < len(legs)-1:
            continue
        first, second = legs[k:k+2]
        span = distance(pts[k],pts[k+2])
        if (min(first,second) >= max(1, .22*max(first,second))
                and span >= max(12,1.6*noise,.84*(first+second))):
            supported = True
    if not trend and path > 6*precision and net < .3*path:
        # A true out-and-back can have low net displacement. Require a
        # sustained outward AND return leg and just one reversal.
        turn = max(range(len(pts)), key=lambda k: distance(pts[0],pts[k]))
        if not (2 <= turn <= len(pts)-3 and supported
                and distance(pts[0],pts[turn]) >= .90*sum(legs[:turn])
                and distance(pts[turn],pts[-1]) >= .90*sum(legs[turn:])):
            return 'loop'
    if not supported and not (trend and step >= .25*max(legs) and sum(d >= .22*step for d in legs) >= 2):
        return 'uncertain'
    if step > 1.6*dt and (not supported or not trend):
        return 'speed'
    return 'walking' if step/dt >= .35 else 'slow'


def _classify_run(run, result):
    if not run:
        return
    corrected = [_smooth(run,i) for i in range(len(run))]
    for i in range(1,len(run)):
        p = run[i]
        mark = result[p['index']]
        state = _classify(run,i)
        if state not in STATES:
            mark['reason'] = state
            continue
        seconds = min(p['interval_seconds'],p['t']-run[i-1]['t'])
        prev, curr = corrected[i-1], corrected[i]
        mark.update(state=state, seconds=seconds, reason=None)
        if state != 'staying':
            mark['metres'] = distance(prev,curr)
        # A line is only drawn for the actual leg contributing distance.
        mark['position'] = [curr['latitude'],curr['longitude']]
        if mark['metres']:
            mark['from'] = [prev['latitude'],prev['longitude']]


def estimate(rows):
    result, run = [], []
    for i,r in enumerate(rows):
        t = int(parse_time(r['measured_at']).timestamp())
        good = r.get('track_usable') is True
        if not good:
            reason = r.get('track_exclusion') or ('missing' if r.get('latitude') is None else 'quality')
        elif not run:
            reason = 'short'
        else:
            reason = _break(run[-1],r,t-run[-1]['t'])
        mark = dict(state='unknown', reason=reason, seconds=0, metres=0.0)
        result.append(mark)
        if reason:
            _classify_run(run,result)
            run = []
        if good:
            run.append(dict(r,t=t,index=i))
    _classify_run(run,result)
    return result


def _legacy_steps(rows):
    """Exact anchor rule used by the v3 mobile app, starting at the first fix."""
    anchor = previous = None
    for r in rows:
        step = 0.
        if not r.get('track_usable'):
            previous = anchor = None
        else:
            if previous is None or _break(previous,r,(parse_time(r['measured_at'])-
                                                       parse_time(previous['measured_at'])).total_seconds()):
                anchor = r
            length = distance(anchor,r)
            if length > max(10,anchor['gps_accuracy_m']+r['gps_accuracy_m']):
                step, anchor = length, r
            previous = r
        yield step


def _metrics(elapsed, moving, covered, metres):
    coverage = covered / elapsed if elapsed > 0 else 0
    return dict(moving_s=moving, covered_s=covered, metres=round(metres,2),
                coverage=round(coverage,5),
                rate=round(moving/covered,5) if covered else None,
                status='ready' if coverage>=.7 else 'reference' if coverage>=.4 else 'insufficient')


def compare(rows, start, end, *, detail=False):
    """Context informs classification only. Never credit time outside the window.

    Rows are interval ends. The distance window matches the app: no first
    leg from the previous day. All times are UTC or offset-aware.
    """
    marks = estimate(rows)
    times = [parse_time(r['measured_at']) for r in rows]
    elapsed = max(0,int((end-start).total_seconds()))
    old = Counter()
    states = Counter()
    reasons = Counter()
    sample_rows = []
    points = []
    metres = 0.
    eligible = 0
    for i,(t,r,m) in enumerate(zip(times,rows,marks)):
        if t < start or t >= end:
            continue
        available = max(0, int((t-max(start,times[i-1] if i else start)).total_seconds()))
        count = min(available, m['seconds'])
        observed = min(available,r['coverage_seconds'])
        old['covered'] += observed
        if observed:
            old['moving'] += observed*r['activity_seconds']/r['coverage_seconds']
        if m['reason']:
            reasons[m['reason']] += 1
        else:
            states[m['state']] += count
        sample_rows.append(r)
        if count and i and times[i-1]>=start:
            metres += m['metres']
            eligible += 1
            if detail and m['metres']:
                points.append([len(sample_rows)-1, *[round(x,7) for x in m['from']+m['position']]])
    covered = sum(states.values())
    result = dict(version=VERSION, elapsed_s=elapsed, samples=len(sample_rows),
                  current=_metrics(elapsed, round(old['moving'],2),old['covered'],sum(_legacy_steps(sample_rows))),
                  trial=_metrics(elapsed,covered-states['staying'],covered,metres),
                  seconds={s:states[s] for s in STATES}, unknown_s=elapsed-covered,
                  reasons=dict(reasons), linked=eligible)
    if detail:
        result['legs'] = points
        result['hours'] = _hours(rows,times,marks,start,end)
    return result


def _hours(rows,times,marks,start,end):
    """Time-of-day profile. Never turn an unobserved period into zero activity."""
    from datetime import timedelta
    hours=defaultdict(Counter)
    drift=defaultdict(list)
    for i,(t,r,m) in enumerate(zip(times,rows,marks)):
        if not start <= t < end:
            continue
        hour=t.astimezone(JST).hour
        hours[hour]['fixes']+=1
        if not r['track_usable']:
            hours[hour]['excluded']+=1
        if not i or not m['seconds']:
            continue
        left=max(start,t-timedelta(seconds=m['seconds']))
        while left<t:
            local=left.astimezone(JST)
            finish=min(t,local.replace(minute=0,second=0,microsecond=0)+timedelta(hours=1))
            seconds=int((finish-left).total_seconds())
            slot=hours[local.hour]
            slot['covered']+=seconds
            if m['state']!='staying':
                slot['moving']+=seconds
                if times[i-1]>=start:
                    slot['metres']+=m['metres']*seconds/m['seconds']
            left=finish
        if m['state']=='staying' and times[i-1]>=start:
            drift[hour].append(distance(rows[i-1],r))
    answer=[]
    midnight=start.astimezone(JST).replace(hour=0,minute=0,second=0,microsecond=0)
    for h,slot in sorted(hours.items()):
        left=midnight+timedelta(hours=h)
        elapsed=int((min(end,left+timedelta(hours=1))-max(start,left)).total_seconds())
        if elapsed<=0:
            continue
        result=_metrics(elapsed,slot['moving'],slot['covered'],slot['metres'])
        result.update(hour=h,elapsed_s=elapsed,excluded=slot['excluded'],
                      speed=round(slot['metres']/slot['moving'],2) if slot['moving'] else None,
                      drift=round(median(drift[h]),1) if len(drift[h])>=3 else None)
        answer.append(result)
    return answer
