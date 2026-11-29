"""Daily schedules with continuity for restrictions already in progress."""
import math
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

FIELDS = ('startMinute', 'endMinute', 'timeZone')
AUTO_ZONE = 'auto'
LOCALTIME = Path('/etc/localtime')


def system_zone():
    # macOS replaces this symlink when the time zone changes. Read it again on
    # each evaluation so a running launch daemon follows System Settings.
    try:
        _, separator, key = str(LOCALTIME.readlink()).partition('/zoneinfo/')
        if separator:
            return ZoneInfo(key)
    except (OSError, ValueError, ZoneInfoNotFoundError):
        pass
    try:
        with LOCALTIME.open('rb') as stream:
            return ZoneInfo.from_file(stream, key=AUTO_ZONE)
    except (OSError, ValueError):
        return ZoneInfo('UTC')


def zone_for(value):
    return system_zone() if value == AUTO_ZONE else ZoneInfo(value)


def validate_schedule(value):
    for key in FIELDS[:2]:
        if type(value.get(key)) is not int or not 0 <= value[key] < 1440:
            raise ValueError('Invalid schedule')
    if value['startMinute'] == value['endMinute']:
        raise ValueError('Start and end must differ')
    try:
        if value['timeZone'] != AUTO_ZONE:
            ZoneInfo(value['timeZone'])
    except (KeyError, ValueError, TypeError):
        raise ValueError('Invalid time zone') from None


def valid_period(value):
    return (isinstance(value, list) and len(value) == 3
            and all(type(stamp) in (int, float) and math.isfinite(stamp) for stamp in value[:2])
            and 0 <= value[0] < value[1] and isinstance(value[2], str) and bool(value[2]))


def revisions(config):
    carryover = config.get('scheduleCarryover')
    if carryover is not None and not valid_period(carryover):
        raise ValueError('Invalid retained restriction')
    occurrence = config.get('scheduleOccurrence')
    if occurrence is not None:
        if (not isinstance(occurrence, dict) or type(occurrence.get('savedAt')) not in (int, float)
                or not math.isfinite(occurrence['savedAt']) or occurrence['savedAt'] < 0
                or type(occurrence.get('deferred')) is not bool
                or ('usedNight' in occurrence and (not isinstance(occurrence['usedNight'], str)
                                                    or not occurrence['usedNight']))):
            raise ValueError('Invalid schedule occurrence')
        if 'firstAutomaticDay' in occurrence:
            try:
                date.fromisoformat(occurrence['firstAutomaticDay'])
            except (TypeError, ValueError):
                raise ValueError('Invalid automatic start date') from None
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


def first_automatic_start(occurrence, zone):
    if occurrence and 'firstAutomaticDay' in occurrence:
        return local_time(date.fromisoformat(occurrence['firstAutomaticDay']), 0, zone)
    return None


def occurrences(config, entry, now, *, include_deferred=False, local_zone=None):
    zone = local_zone if local_zone is not None and entry['timeZone'] == AUTO_ZONE else zone_for(entry['timeZone'])
    today = datetime.fromtimestamp(now, zone).date()
    revision = entry['effectiveAt']
    identity = str(revision) if revision else config.get('scheduleBaseIdentity', '')
    occurrence = None if revision else config.get('scheduleOccurrence')
    first_start = first_automatic_start(occurrence, zone)
    for offset in range(-3, 4):
        day = today + timedelta(days=offset)
        start = local_time(day, entry['startMinute'], zone)
        end_day = day + timedelta(days=entry['endMinute'] < entry['startMinute'])
        end = local_time(end_day, entry['endMinute'], zone)
        if end <= start:
            continue
        key = day.isoformat() + ('@' + identity if identity else '')
        deferred = first_start is not None and start < first_start
        if occurrence and (first_start is None or deferred) and start <= occurrence['savedAt'] < end:
            deferred = deferred or occurrence['deferred']
            key = occurrence.get('usedNight', key)
        if deferred and not include_deferred:
            continue
        yield [start, end, key]


def saved_period(config, entry, now, *, local_zone=None):
    return next((window for window in occurrences(config, entry, now, include_deferred=True, local_zone=local_zone)
                 if window[0] <= now < window[1]), None)


def periods(config, now, *, include_future=True, retained=None, local_zone=None):
    entries = revisions(config)
    carryover = config.get('scheduleCarryover')
    windows = [carryover] if carryover is not None else []
    if retained and retained[0] <= now < retained[1]:
        windows.append(retained)
    for index, entry in enumerate(entries):
        limit = entries[index + 1]['effectiveAt'] if index + 1 < len(entries) else float('inf')
        earliest = entry['effectiveAt']
        if retained and entry['timeZone'] == AUTO_ZONE:
            # An overlapping window in the new time zone must not prolong or
            # immediately restart the lock that was open when the zone changed.
            earliest = max(earliest, retained[1])
        windows.extend(window for window in occurrences(config, entry, now, local_zone=local_zone)
                       if earliest <= window[0] < limit and (include_future or window[0] <= now))
    merged = []
    for window in sorted(windows):
        if merged and window[0] <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], window[1])
            if window is carryover or window is retained:
                merged[-1][2] = window[2]
        else:
            merged.append(window[:])
    return merged


def current_period(config, now, *, include_future=True, retained=None, local_zone=None):
    return next((window for window in periods(config, now, include_future=include_future,
                                              retained=retained, local_zone=local_zone)
                 if window[0] <= now < window[1]), None)


def edit(config, paused, start, end, zone, now, used_night='', *, retained=None, start_next_day=False):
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
    prior = current_period(config, now, include_future=False, retained=retained)
    if prior and not paused:
        updated['scheduleCarryover'] = prior
    local_zone = system_zone() if zone == AUTO_ZONE else None
    selected_period = saved_period(updated, dict(selection, effectiveAt=0), now, local_zone=local_zone)
    if start_next_day or selected_period or zone == AUTO_ZONE:
        # Keep the Apply timestamp even if a later timezone change changes
        # which windows were already open at that instant.
        occurrence = dict(savedAt=now, deferred=True)
        if start_next_day:
            save_day = datetime.fromtimestamp(now, local_zone or zone_for(zone)).date()
            occurrence['firstAutomaticDay'] = (save_day + timedelta(days=1)).isoformat()
        previous = saved_period(config, active, now, local_zone=local_zone)
        if selected_period and any(window and window[2] == used_night for window in (prior, previous)):
            occurrence['usedNight'] = used_night
        updated['scheduleOccurrence'] = occurrence

    return updated, dict(selection, effectiveAt=now)


def start_current(config, now, *, retained=None):
    if config.get('scheduleConfigured') is not True:
        raise ValueError('Apply the schedule before starting protection now.')
    entry = effective(config, now)
    zone = zone_for(entry['timeZone'])
    selected = saved_period(config, entry, now, local_zone=zone)
    if not selected:
        raise ValueError('The saved schedule does not include the current time.')
    updated = dict(config)
    occurrence = None if entry['effectiveAt'] else updated.get('scheduleOccurrence')
    first_start = first_automatic_start(occurrence, zone)
    if first_start is None and occurrence and selected[0] <= occurrence['savedAt'] < selected[1]:
        if 'usedNight' in occurrence:
            updated['scheduleOccurrence'] = dict(occurrence, deferred=False)
        else:
            updated.pop('scheduleOccurrence')
    if (first_start is not None and selected[0] < first_start) or retained or selected[0] < entry['effectiveAt']:
        # Activate just the selected window while keeping the automatic start date.
        prior = current_period(config, now, include_future=False, retained=retained, local_zone=zone)
        if prior:
            selected = [min(prior[0], selected[0]), max(prior[1], selected[1]), prior[2]]
        else:
            # Once an overlapping restriction ends, reuse its allowance
            # identity without reopening any of its earlier hours.
            previous = next((window for window in (config.get('scheduleCarryover'), retained)
                             if window and selected[0] <= window[1] <= now), None)
            if previous:
                selected[2] = previous[2]
        updated['scheduleCarryover'] = selected
    return updated
