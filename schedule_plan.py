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
    occurrence = config.get('scheduleOccurrence')
    if occurrence is not None:
        if (not isinstance(occurrence, dict) or type(occurrence.get('savedAt')) not in (int, float)
                or not math.isfinite(occurrence['savedAt']) or occurrence['savedAt'] < 0
                or type(occurrence.get('deferred')) is not bool
                or ('usedNight' in occurrence and (not isinstance(occurrence['usedNight'], str)
                                                    or not occurrence['usedNight']))):
            raise ValueError('Invalid schedule occurrence')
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


def occurrences(config, entry, now, *, include_deferred=False):
    zone = ZoneInfo(entry['timeZone'])
    today = datetime.fromtimestamp(now, zone).date()
    revision = entry['effectiveAt']
    identity = str(revision) if revision else config.get('scheduleBaseIdentity', '')
    occurrence = None if revision else config.get('scheduleOccurrence')
    for offset in range(-3, 4):
        day = today + timedelta(days=offset)
        start = local_time(day, entry['startMinute'], zone)
        end_day = day + timedelta(days=entry['endMinute'] < entry['startMinute'])
        end = local_time(end_day, entry['endMinute'], zone)
        if end <= start:
            continue
        key = day.isoformat() + ('@' + identity if identity else '')
        if occurrence and start <= occurrence['savedAt'] < end:
            if occurrence['deferred'] and not include_deferred:
                continue
            key = occurrence.get('usedNight', key)
        yield [start, end, key]


def saved_period(config, entry, now):
    return next((window for window in occurrences(config, entry, now, include_deferred=True)
                 if window[0] <= now < window[1]), None)


def periods(config, now, *, include_future=True):
    entries = revisions(config)
    carryover = config.get('scheduleCarryover')
    windows = [carryover] if carryover is not None else []
    for index, entry in enumerate(entries):
        limit = entries[index + 1]['effectiveAt'] if index + 1 < len(entries) else float('inf')
        windows.extend(window for window in occurrences(config, entry, now)
                       if entry['effectiveAt'] <= window[0] < limit and (include_future or window[0] <= now))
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
    updated.pop('scheduleOccurrence', None)
    identity = str(now)
    if all(active[key] == selection[key] for key in FIELDS):
        identity = str(active['effectiveAt']) if active['effectiveAt'] else config.get('scheduleBaseIdentity', '')
    updated['scheduleBaseIdentity'] = identity

    # Only old intervals that have started survive an edit. This excludes future
    # deferred revisions, even if they would have extended a current restriction.
    prior = current_period(config, now, include_future=False)
    if prior and not paused:
        updated['scheduleCarryover'] = prior
    selected_period = saved_period(updated, dict(selection, effectiveAt=0), now)
    if selected_period:
        # Anchor the deferral to every occurrence already open, including DST overlaps.
        occurrence = dict(savedAt=now, deferred=True)
        previous = saved_period(config, active, now)
        if any(window and window[2] == used_night for window in (prior, previous)):
            occurrence['usedNight'] = used_night
        updated['scheduleOccurrence'] = occurrence

    return updated, dict(selection, effectiveAt=now)


def start_current(config, now):
    if config.get('scheduleConfigured') is not True:
        raise ValueError('Apply the schedule before starting protection now.')
    entry = effective(config, now)
    selected = saved_period(config, entry, now)
    if not selected:
        raise ValueError('The saved schedule does not include the current time.')
    updated = dict(config)
    occurrence = updated.get('scheduleOccurrence')
    if not entry['effectiveAt'] and occurrence and selected[0] <= occurrence['savedAt'] < selected[1]:
        if 'usedNight' in occurrence:
            updated['scheduleOccurrence'] = dict(occurrence, deferred=False)
        else:
            updated.pop('scheduleOccurrence')
    if selected[0] < entry['effectiveAt']:
        # An active legacy revision can begin partway through its first daily window.
        prior = current_period(config, now, include_future=False)
        if prior:
            selected = [min(prior[0], selected[0]), max(prior[1], selected[1]), prior[2]]
        updated['scheduleCarryover'] = selected
    return updated
