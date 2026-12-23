"""GPS observations used for Cowlog's daily report. Distances are in metres."""
import math
from bisect import bisect_left
from datetime import datetime, timedelta, timezone
from statistics import median

MINUTE = timedelta(minutes=1)
JST = timezone(timedelta(hours=9))


def xy(lon, lat, origin):
    return ((lon - origin[0]) * 111320 * math.cos(math.radians(origin[1])),
            (lat - origin[1]) * 111320)


def area_at(fix, polygons):
    """Return the confident containing area, '' outside all, or None at an edge."""
    lon, lat, accuracy = fix
    uncertain = False
    for name, ring in polygons:
        inside = False
        edge = math.inf
        x, y = xy(*ring[-1], (lon, lat))
        for point in ring:
            u, v = xy(*point, (lon, lat))
            dx, dy = u - x, v - y
            if dx or dy:
                t = max(0, min(1, -(x * dx + y * dy) / (dx * dx + dy * dy)))
                edge = min(edge, math.hypot(x + t * dx, y + t * dy))
            if (v > 0) != (y > 0) and x - y * dx / dy > 0:
                inside = not inside
            x, y = u, v
        if edge <= accuracy + 15:
            uncertain = True
        elif inside:
            return name
    return None if uncertain or not polygons else ''


def estimated_accuracy(hdop):
    # Provisional 5 m range error scaled by dilution. Never a measured radius.
    if hdop is None or not 0 < hdop < 99:
        return None
    return max(5.0, round(hdop * 5.0, 2))


def with_accuracy(row):
    if not row or row.get('gps_accuracy_m') is not None:
        return row
    lon, lat = row.get('longitude'), row.get('latitude')
    if None in (lon, lat) or (lon == 0 and lat == 0) or (row.get('satellites') or 0) < 4:
        return row
    estimate = estimated_accuracy(row.get('hdop'))
    if estimate is None:
        return row
    return dict(row, gps_accuracy_m=estimate, gps_accuracy_source='hdop-estimate-v1')


def trusted_fix(row):
    if not row:
        return False
    lon, lat, accuracy = (row.get(k) for k in ('longitude','latitude','gps_accuracy_m'))
    return (None not in (lon,lat,accuracy) and (lon != 0 or lat != 0)
            and 0 < accuracy <= 30 and -180 <= lon <= 180 and -90 <= lat <= 90
            and (row.get('satellites') is None or row['satellites'] >= 4)
            and (row.get('hdop') is None or 0 < row['hdop'] <= 5))


def observations(rows, now):
    samples = {}
    for row in rows:
        at = datetime.fromisoformat(row['measured_at'].replace('Z', '+00:00'))
        if at > now:
            continue
        row = with_accuracy(row)
        fix = (row['longitude'], row['latitude'], row['gps_accuracy_m']) if row.get("track_usable", True) and trusted_fix(row) else None
        samples[at] = fix if at not in samples or samples[at] == fix else None
    return sorted(samples.items())


def spread(samples, end):
    points = [(t, f) for t, f in samples if end - 120 * MINUTE <= t <= end]
    if len(points) < 7 or points[-1][0] - points[0][0] < 105 * MINUTE:
        return None
    if any(f is None for _, f in points) or any(b[0]-a[0] > 20*MINUTE for a,b in zip(points, points[1:])):
        return None
    origin = points[0][1][:2]
    coords = [xy(*f[:2], origin) for _, f in points]
    xs, ys = zip(*coords)
    return math.hypot(max(xs)-min(xs), max(ys)-min(ys))


def evaluate_gps(cows, records, now, areas):
    polygons = [(f['properties']['id'], f['geometry']['coordinates'][0])
                for f in areas.get('features', []) if f['properties'].get('use') == '放牧地']
    tracks = {k: observations(rows, now) for k, rows in records.items()}
    recent = {k: [(t, f, area_at(f, polygons) if f else None)
                  for t, f in track if t >= now - 120 * MINUTE] for k, track in tracks.items()}
    times = {k: [p[0] for p in track] for k, track in recent.items()}
    for cow in cows:
        key = cow['id']
        track = recent[key]
        if (cow['status'] in ('no_data', 'disconnected') or not track or
                not track[-1][1] or now - track[-1][0] > 15 * MINUTE):
            continue
        reasons = []
        outside = []
        for point in reversed(track):
            if point[2] != '' or (outside and outside[-1][0]-point[0] > 15*MINUTE):
                break
            outside.append(point)
        if len(outside) >= 3 and outside[0][0]-outside[-1][0] >= 10*MINUTE:
            start = outside[-1][0].astimezone(JST).strftime('%H:%M')
            reasons.append({'summary': '牧区の外で位置が続けて記録されています。',
                            'detail': f'{start}から{len(outside)}回続けて、登録された放牧区の境界の外で測位されました。'})

        # Compare with the same observed peers throughout. An outside cow can
        # still be compared with the herd in its last confirmed paddock.
        area = next((p[2] for p in reversed(track) if p[2]), None)
        shared = None
        shared_peers = set()
        first = last = track[-1][0]
        for at, fix, current_area in reversed(track):
            if not area or current_area not in (area, '') or not fix or last-at > 15*MINUTE:
                break
            far = set()
            nearby = False
            for peer, other in recent.items():
                if peer == key or not other:
                    continue
                pos = bisect_left(times[peer], at)
                pt, pf, pa = min(other[max(0,pos-1):pos+1], key=lambda p: abs(p[0]-at))
                if abs(pt-at) > 5*MINUTE or not pf or pa not in (area, '', None):
                    continue
                separation = math.hypot(*xy(*pf[:2], fix)) - pf[2] - fix[2]
                if separation < 100:
                    nearby = True
                    break
                if pa == area:
                    far.add(peer)
            shared = far if shared is None else shared & far
            if nearby or len(shared) < 2:
                break
            shared_peers = shared
            first = last = at
        minutes = int((track[-1][0]-first).total_seconds() // 60)
        if minutes >= 40:
            reasons.append({'summary': '群れから離れた状態が続いています。',
                            'detail': f'直近の測位までの{minutes}分間、測位できた同じ放牧区の牛{len(shared_peers)}頭と、各回で100m以上離れていました。'})

        track_pairs = tracks[key]
        width = spread(track_pairs, now)
        if width is not None and width <= 40:
            previous = [w for day in range(1, 8)
                        if (w := spread(track_pairs, now-timedelta(days=day))) is not None]
            if len(previous) >= 3 and median(previous) >= 150:
                reasons.append({'summary': '普段は移動する時間帯に、同じ場所にとどまっています。',
                                'detail': f'直近2時間の測位点の広がりは約{round(width)}mです。過去7日の同じ時間帯は、測定できた{len(previous)}日間の中央値で約{round(median(previous))}mでした。'})
        if reasons:
            cow['activity_check'] = cow['status'] == 'check'
            cow['gps_reasons'] = reasons
            cow['status'] = 'check'
            cow['reason'] = reasons[0]['summary']
