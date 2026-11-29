"""NightLock policy and durable storage; importing this module has no side effects."""
import hashlib
import hmac
import json
import logging
import math
import os
import stat
import struct
import tempfile
import threading
from pathlib import Path
import schedule_plan

INSTALL = Path('/Library/Application Support/NightLock')
PYTHON = INSTALL / 'python/bin/python3'
STATE_DIR = Path('/var/db/night-lock')
SOCKET = '/var/run/night-lock.sock'
AGENT = 'local.nightlock.agent'
SERVICE = 'local.nightlock.daemon'
ROLLBACK = 'local.nightlock.rollback'
APP = INSTALL / 'NightLock.app'
BINARY = APP / 'Contents/MacOS/NightLock'
CONFIG = INSTALL / 'config.json'
RUNTIME = INSTALL / 'runtime.json'


def read_secure(path, private=False, owner=0):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        forbidden = 0o077 if private else 0o022
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != owner
                or info.st_mode & forbidden or info.st_size > 32768):
            raise ValueError('Unsafe file: ' + str(path))
        with os.fdopen(fd, 'r', encoding='utf-8') as stream:
            fd = -1
            return stream.read()
    finally:
        if fd != -1:
            os.close(fd)


def atomic_json(path, value, mode=0o600, *, create_only=False):
    fd, temporary = tempfile.mkstemp(prefix='.nightlock-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            os.fchmod(stream.fileno(), mode)
            json.dump(value, stream, ensure_ascii=False)
            stream.flush()
            os.fsync(stream.fileno())
        if create_only:
            os.link(temporary, path)
            os.unlink(temporary)
        else:
            os.replace(temporary, path)
        sync_directory(path.parent)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def sync_directory(path):
    directory = os.open(path, os.O_RDONLY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def default_config(uid):
    return dict(version=2, targetUID=uid, startMinute=1380, endMinute=480,
                timeZone=schedule_plan.AUTO_ZONE, mode='production', testUntil=0, generation='',
                serviceAutoStart=True)


def default_state():
    return dict(version=2, paused=True, usedNight='', usedTest='', allowedUntil=0, testAllowedUntil=0,
                lastCounter=-1, failures=[], reason='not_activated')


def validate_config(config):
    if type(config.get('targetUID')) is not int or config['targetUID'] < 500:
        raise ValueError('Invalid target UID')
    schedule_plan.validate_schedule(config)
    if config.get('mode') not in ('production', 'control', 'shield'):
        raise ValueError('Invalid mode')
    if not isinstance(config.get('testUntil'), (int, float)) or not math.isfinite(config['testUntil']):
        raise ValueError('Invalid test deadline')
    if config['mode'] != 'production' and config['testUntil'] <= 0:
        raise ValueError('Tests require an expiration time')
    schedule_plan.revisions(config)
    if 'testSleepEnabled' in config and type(config['testSleepEnabled']) is not bool:
        raise ValueError('Invalid test sleep setting')
    if 'serviceAutoStart' in config and type(config['serviceAutoStart']) is not bool:
        raise ValueError('Invalid service autostart setting')
    if 'testDisplaySchedule' in config:
        schedule_plan.validate_schedule(config['testDisplaySchedule'])


def night_id(config, now):
    period = schedule_plan.current_period(config, now)
    return period[2] if period else None


def retained_auto_period(config, state):
    saved = state.get('autoPeriod')
    if saved and saved['generation'] == config['generation']:
        return saved
    return None


def period_before_zone_change(saved, zone):
    if saved and saved['timeZone'] != zone.key:
        return saved['window']
    return None


def totp(secret, counter, digits=6):
    digest = hmac.new(secret, struct.pack('>Q', counter), hashlib.sha1).digest()
    offset = digest[-1] & 15
    value = struct.unpack('>I', digest[offset:offset + 4])[0] & 0x7fffffff
    return str(value % (10 ** digits)).zfill(digits)


def matching_totp_counter(secret, code, now):
    if isinstance(code, str) and len(code) == 6 and code.isascii() and code.isdecimal():
        counter = int(now // 30)
        return next((candidate for candidate in (counter, counter - 1, counter + 1)
                     if candidate >= 0 and hmac.compare_digest(totp(secret, candidate), code)), None)
    return None


class Policy:
    def __init__(self, config, secret=None, state=None, save=None, *, confirmation_counter=None):
        validate_config(config)
        self.config, self.secret = config, secret
        self.confirmation_counter = confirmation_counter
        self.state = dict(default_state() if state is None else state)
        expected = default_state()
        if any(key not in self.state for key in expected):
            raise ValueError('Incomplete state; repair before activation')
        if (type(self.state['paused']) is not bool or type(self.state['lastCounter']) is not int
                or not isinstance(self.state['usedNight'], str) or not isinstance(self.state['usedTest'], str)
                or not isinstance(self.state['allowedUntil'], (int, float))
                or not math.isfinite(self.state['allowedUntil'])
                or not isinstance(self.state['testAllowedUntil'], (int, float))
                or not math.isfinite(self.state['testAllowedUntil'])
                or not isinstance(self.state['failures'], list)
                or not all(isinstance(t, (int, float)) and math.isfinite(t) for t in self.state['failures'])):
            raise ValueError('Corrupted state; repair before activation')
        self.save = save or (lambda state: None)
        if 'sessionBootID' in self.state and (not isinstance(self.state['sessionBootID'], str) or not 1 <= len(self.state['sessionBootID']) <= 64):
            raise ValueError('Invalid boot session')
        saved_period = self.state.get('autoPeriod')
        if saved_period is not None and (not isinstance(saved_period, dict)
                or not isinstance(saved_period.get('generation'), str)
                or not isinstance(saved_period.get('timeZone'), str)
                or not schedule_plan.valid_period(saved_period.get('window'))):
            raise ValueError('Invalid automatic schedule period')
        released = self.state.get('releasedPeriod')
        if released is not None and not schedule_plan.valid_period(released):
            raise ValueError('Invalid released schedule period')
        attempted = self.state.get('automaticSleepPeriod')
        if attempted is not None and not schedule_plan.valid_period(attempted):
            raise ValueError('Invalid automatic sleep period')
        self.lock = threading.RLock()

    def commit(self, changes):
        updated = {**self.state, **changes}
        # A failed disk write must not grant time or consume an override in memory.
        self.save(updated)
        self.state = updated

    def expired(self, now):
        return self.config['mode'] != 'production' and now >= self.config['testUntil']

    def current_period(self, now):
        with self.lock:
            entry = schedule_plan.effective(self.config, now)
            if (self.config['mode'] != 'production' or self.state['paused']
                    or entry['timeZone'] != schedule_plan.AUTO_ZONE):
                return schedule_plan.current_period(self.config, now)
            zone = schedule_plan.system_zone()
            saved = retained_auto_period(self.config, self.state)
            retained = period_before_zone_change(saved, zone)
            window = schedule_plan.current_period(self.config, now, include_future=False,
                                                  retained=retained, local_zone=zone)
            # Keep an open window and its extension identity when macOS changes
            # time zones, including across a launchd restart.
            if window and (not saved or window != saved['window']):
                snapshot = dict(generation=self.config['generation'], timeZone=zone.key, window=window)
                try:
                    self.commit(dict(autoPeriod=snapshot))
                except OSError:
                    logging.exception('Could not save the open schedule window')
                    self.state['autoPeriod'] = snapshot
            return window

    def current_night(self, now):
        if self.config['mode'] != 'production':
            return 'test:' + self.config['generation']
        period = self.current_period(now)
        return period[2] if period else None

    def used_key(self):
        return 'usedNight' if self.config['mode'] == 'production' else 'usedTest'

    def allowed_key(self):
        return 'allowedUntil' if self.config['mode'] == 'production' else 'testAllowedUntil'

    def period_released(self, now):
        released = self.state.get('releasedPeriod')
        return self.config['mode'] == 'production' and released is not None and released[0] <= now < released[1]

    def deferred_until(self, now):
        """Return the active production grant's exclusive end, even when paused."""
        with self.lock:
            if self.config['mode'] != 'production':
                return None
            until = self.state['allowedUntil']
            if self.period_released(now):
                until = max(until, self.state['releasedPeriod'][1])
            return until if now < until else None

    def claim_automatic_sleep(self, now):
        with self.lock:
            if self.config['mode'] != 'production' or not self.blocking_enabled(now):
                return False
            period = self.current_period(now)
            if period is None:
                return False
            attempted = self.state.get('automaticSleepPeriod')
            # Schedule edits can change the identity or endpoints of the open restriction.
            if attempted and attempted[0] < period[1] and period[0] < attempted[1]:
                return False
            self.commit(dict(automaticSleepPeriod=period))
            return True

    def blocking_enabled(self, now):
        return (not self.state['paused'] and not self.expired(now)
                and not self.period_released(now)
                and self.config['mode'] != 'control' and now >= self.state[self.allowed_key()])

    def blocked(self, now):
        return self.blocking_enabled(now) and self.current_night(now) is not None

    def status(self, now):
        with self.lock:
            failures = [t for t in self.state['failures'] if t > now - 300]
            retry = max(0, math.ceil(min(failures) + 300 - now)) if len(failures) >= 5 else 0
            period = self.current_period(now)
            night = (period[2] if period else None) if self.config['mode'] == 'production' else self.current_night(now)
            current = schedule_plan.effective(self.config, now)
            return dict(ok=True, paused=self.state['paused'] or self.expired(now),
                        blocked=self.blocking_enabled(now) and night is not None, mode=self.config['mode'],
                        extensionAvailable=bool(night and self.state[self.used_key()] != night
                                                and not self.period_released(now)),
                        allowedUntil=self.state[self.allowed_key()], paired=self.secret is not None,
                        deferredUntil=self.deferred_until(now),
                        retryAfter=retry, testUntil=self.config['testUntil'],
                        timeZone=schedule_plan.zone_for(current['timeZone']).key,
                        periodEnd=period[1] if period else None)

    def extend(self, now):
        with self.lock:
            night = self.current_night(now)
            if self.state['paused'] or self.expired(now) or night is None or self.period_released(now):
                return dict(ok=False, error='not_blocked')
            if self.state[self.used_key()] == night:
                return dict(ok=False, error='extension_used')
            self.commit({self.used_key(): night, self.allowed_key(): now + 900})
            return self.status(now)

    def pause(self, reason):
        with self.lock:
            self.commit(dict(paused=True, reason=reason))

    def test_stop(self, now):
        with self.lock:
            if self.config['mode'] == 'production':
                return dict(ok=False, error='test_only')
            self.pause('test_button')
            return self.status(now)

    def _check_authenticator_code(self, code, now):
        if self.secret is None:
            return None, 'not_paired'
        failures = [t for t in self.state['failures'] if t > now - 300]
        if len(failures) >= 5:
            return None, 'rate_limited'
        replay_floor = self.state['lastCounter']
        key_id = None
        if self.confirmation_counter is not None:
            key_id = hashlib.sha256(self.secret).hexdigest()
            replay_floor = self.confirmation_counter
            # Reuse the durable redemption counter only for the same key.
            if self.state.get('counterKeyID') == key_id:
                replay_floor = max(replay_floor, self.state['lastCounter'])
        match = matching_totp_counter(self.secret, code, now)
        if match is None or match <= replay_floor:
            self.commit(dict(failures=failures + [now]))
            return None, 'invalid_or_used_code'
        changes = dict(lastCounter=match, failures=[])
        if key_id is not None:
            changes['counterKeyID'] = key_id
        return changes, None

    def removal_error(self, code, now):
        with self.lock:
            # Removal invalidates the key itself. It leaves the schedule and
            # pause state untouched and shares replay checks with unlocking.
            _, error = self._check_authenticator_code(code, now)
            return None if error is None else {
                'not_paired': 'pair_not_configured', 'rate_limited': 'pair_rate_limited',
                'invalid_or_used_code': 'pair_invalid_code',
            }[error]

    def redeem(self, code, now):
        with self.lock:
            if self.state['paused'] or self.expired(now):
                return dict(ok=False, error='not_blocked')
            changes, error = self._check_authenticator_code(code, now)
            if error == 'not_paired':
                return dict(ok=False, error='not_paired')
            if error:
                return dict(ok=False, error=error, retryAfter=self.status(now)['retryAfter'])
            if self.config['mode'] == 'production':
                period = self.current_period(now)
                if period is None or not self.blocking_enabled(now):
                    return dict(ok=False, error='not_blocked')
                self.commit(dict(changes, releasedPeriod=period))
            else:
                self.commit(dict(changes, paused=True, reason='father_code'))
            return self.status(now)
