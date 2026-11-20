"""Versioned daily schedules; existing intervals survive deferred edits."""
import math
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

FIELDS = ('startMinute', 'endMinute', 'timeZone')


def validate_schedule(value):
    for key in FIELDS[:2]:
        if type(value.get(key)) is not int or not 0 <= value[key] < 1440:
            raise ValueError('Invalid schedule')
    if value['startMinute'] == value['endMinute']:
        raise ValueError('Start and end must differ')
    ZoneInfo(value['timeZone'])


def revisions(config):
    values = [dict((key, config[key]) for key in FIELDS)]
    values[0]['effectiveAt'] = 0
    previous = 0
    for entry in config.get('scheduleRevisions', []):
        validate_schedule(entry)
        at = entry.get('effectiveAt')
        if type(at) not in (float, int) or not math.isfinite(at) or at <= previous:
            raise ValueError('Invalid schedule revision')
        values.append(entry)
        previous = at
    return values


def effective(config, now):
    return next(value for value in reversed(revisions(config)) if value['effectiveAt'] <= now)


def local_time(day, minute, zone):
    value = datetime(day.year, day.month, day.day, minute // 60, minute % 60, tzinfo=zone, fold=0)
    # For a spring-forward gap, move forward by the missing offset. Repeated times use fold=0.
    return value.astimezone(timezone.utc).astimezone(zone).timestamp()


def periods(config, now):
    entries = revisions(config)
    windows = []
    for index, entry in enumerate(entries):
        zone = ZoneInfo(entry['timeZone'])
        today = datetime.fromtimestamp(now, zone).date()
        limit = entries[index + 1]['effectiveAt'] if index + 1 < len(entries) else float('inf')
        for offset in range(-3, 4):
            day = today + timedelta(days=offset)
            start = local_time(day, entry['startMinute'], zone)
            end_day = day + timedelta(days=entry['endMinute'] < entry['startMinute'])
            end = local_time(end_day, entry['endMinute'], zone)
            if entry['effectiveAt'] <= start < limit and end > start:
                identity = config.get('scheduleBaseIdentity', '') if index == 0 else str(entry['effectiveAt'])
                key = day.isoformat() + ('@' + identity if identity else '')
                windows.append([start, end, key])
    merged = []
    for window in sorted(windows):
        if merged and window[0] <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], window[1])
        else:
            merged.append(window[:])
    return merged


def current_period(config, now):
    return next((window for window in periods(config, now) if window[0] <= now < window[1]), None)


def edit(config, paused, start, end, zone, now):
    selection = dict(startMinute=start, endMinute=end, timeZone=zone)
    validate_schedule(selection)
    updated = dict(config)
    if not config.get('scheduleConfigured') and paused:
        updated.update(selection, scheduleConfigured=True, scheduleRevisions=[])
        return updated, dict(selection, effectiveAt=now, initial=True)
    active = effective(config, now)
    today = datetime.fromtimestamp(now, ZoneInfo(active['timeZone'])).date()
    at = local_time(today + timedelta(days=1), 0, ZoneInfo(active['timeZone']))
    selected_zone = ZoneInfo(zone)
    selected_today = datetime.fromtimestamp(now, selected_zone).date()
    at = max(at, local_time(selected_today + timedelta(days=1), 0, selected_zone))
    history = [entry for entry in config.get('scheduleRevisions', []) if entry['effectiveAt'] <= now]
    # Keep a compact base and a week of recent history; intervals are at most one local day.
    old = [entry for entry in history if entry['effectiveAt'] < now - 8 * 86400]
    if old:
        updated.update({key: old[-1][key] for key in FIELDS})
        updated['scheduleBaseIdentity'] = str(old[-1]['effectiveAt'])
        history = [entry for entry in history if entry['effectiveAt'] >= now - 8 * 86400]
    pending = dict(selection, effectiveAt=at)
    updated.update(scheduleConfigured=True, scheduleRevisions=history + [pending])
    return updated, dict(pending, initial=False)
