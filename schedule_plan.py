"""Daily schedules with continuity for restrictions already in progress."""
import math
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

FIELDS = ('startMinute', 'endMinute', 'timeZone')


def validate_schedule(value):
    for key in FIELDS[:2]:
        if type(value.get(key)) is not int or not 0 <= value[key] < 1440:
            raise ValueError('Invalid schedule')
    if value['startMinute'] == value['endMinute']:
        raise ValueError('Start and end must differ')
    try:
        ZoneInfo(value['timeZone'])
    except (ZoneInfoNotFoundError, TypeError):
        raise ValueError('Invalid time zone') from None


def revisions(config):
    carryover = config.get('scheduleCarryover')
    if carryover is not None:
        if (not isinstance(carryover, list) or len(carryover) != 3
                or not all(type(value) in (int, float) and math.isfinite(value) for value in carryover[:2])
                or not 0 <= carryover[0] < carryover[1]
                or not isinstance(carryover[2], str) or not carryover[2]):
            raise ValueError('Invalid retained restriction')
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


def periods(config, now, *, include_future=True):
    entries = revisions(config)
    carryover = config.get('scheduleCarryover')
    windows = [carryover] if carryover is not None else []
    for index, entry in enumerate(entries):
        zone = ZoneInfo(entry['timeZone'])
        today = datetime.fromtimestamp(now, zone).date()
        limit = entries[index + 1]['effectiveAt'] if index + 1 < len(entries) else float('inf')
        for offset in range(-3, 4):
            day = today + timedelta(days=offset)
            start = local_time(day, entry['startMinute'], zone)
            end_day = day + timedelta(days=entry['endMinute'] < entry['startMinute'])
            end = local_time(end_day, entry['endMinute'], zone)
            if entry['effectiveAt'] <= start < limit and end > start and (include_future or start <= now):
                identity = config.get('scheduleBaseIdentity', '') if index == 0 else str(entry['effectiveAt'])
                key = day.isoformat() + ('@' + identity if identity else '')
                windows.append([start, end, key])
    merged = []
    for window in sorted(windows):
        if merged and window[0] <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], window[1])
            if window is carryover:
                merged[-1][2] = carryover[2]
        else:
            merged.append(window[:])
    return merged


def current_period(config, now, *, include_future=True):
    return next((window for window in periods(config, now, include_future=include_future)
                 if window[0] <= now < window[1]), None)


def edit(config, paused, start, end, zone, now, used_night=''):
    selection = dict(startMinute=start, endMinute=end, timeZone=zone)
    validate_schedule(selection)
    active = effective(config, now)
    updated = dict(config, **selection, scheduleConfigured=True, scheduleRevisions=[])
    updated.pop('scheduleCarryover', None)
    identity = str(now)
    if all(active[key] == selection[key] for key in FIELDS):
        identity = str(active['effectiveAt']) if active['effectiveAt'] else config.get('scheduleBaseIdentity', '')
    updated['scheduleBaseIdentity'] = identity

    # Only old intervals that have started survive an edit. This excludes future
    # deferred revisions, even if they would have extended a current restriction.
    prior = current_period(config, now, include_future=False)
    if prior and not paused:
        updated['scheduleCarryover'] = prior
    elif prior and prior[2] == used_night:
        selected_period = current_period(updated, now)
        if selected_period:
            updated['scheduleCarryover'] = [
                max(prior[0], selected_period[0]), min(prior[1], selected_period[1]), used_night
            ]

    return updated, dict(selection, effectiveAt=now)
