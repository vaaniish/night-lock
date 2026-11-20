"""NightLock policy and durable storage; importing this module has no side effects."""
import hashlib
import hmac
import json
import math
import os
import stat
import struct
import tempfile
import threading
from datetime import datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo
import schedule_plan

INSTALL = Path('/Library/Application Support/NightLock')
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


def atomic_json(path, value, mode=0o600):
    fd, temporary = tempfile.mkstemp(prefix='.nightlock-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as stream:
            os.fchmod(stream.fileno(), mode)
            json.dump(value, stream, ensure_ascii=False)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def default_config(uid):
    return dict(version=2, targetUID=uid, startMinute=1380, endMinute=480,
                timeZone='Europe/Moscow', mode='production', testUntil=0, generation='')


def default_state():
    return dict(version=2, paused=True, usedNight='', usedTest='', allowedUntil=0, testAllowedUntil=0,
                lastCounter=-1, failures=[], reason='not_activated')


def validate_config(config):
    if type(config.get('targetUID')) is not int or config['targetUID'] < 500:
        raise ValueError('Invalid target UID')
    for key in ('startMinute', 'endMinute'):
        if type(config.get(key)) is not int or not 0 <= config[key] < 1440:
            raise ValueError('Invalid schedule')
    if config['startMinute'] == config['endMinute']:
        raise ValueError('All-day restriction is unsupported')
    if config.get('mode') not in ('production', 'control', 'shield'):
        raise ValueError('Invalid mode')
    if not isinstance(config.get('testUntil'), (int, float)) or not math.isfinite(config['testUntil']):
        raise ValueError('Invalid test deadline')
    if config['mode'] != 'production' and config['testUntil'] <= 0:
        raise ValueError('Tests require an expiration time')
    ZoneInfo(config['timeZone'])
    schedule_plan.revisions(config)
    if 'testSleepEnabled' in config and type(config['testSleepEnabled']) is not bool:
        raise ValueError('Invalid test sleep setting')
    if 'testDisplaySchedule' in config:
        schedule_plan.validate_schedule(config['testDisplaySchedule'])


def night_id(config, now):
    if config.get('scheduleRevisions'):
        period = schedule_plan.current_period(config, now)
        return period[2] if period else None
    local = datetime.fromtimestamp(now, ZoneInfo(config['timeZone']))
    minute = local.hour * 60 + local.minute
    start, end = config['startMinute'], config['endMinute']
    if start < end:
        return local.date().isoformat() if start <= minute < end else None
    if minute >= start:
        return local.date().isoformat()
    if minute < end:
        return (local.date() - timedelta(days=1)).isoformat()
    return None


def totp(secret, counter, digits=6):
    digest = hmac.new(secret, struct.pack('>Q', counter), hashlib.sha1).digest()
    offset = digest[-1] & 15
    value = struct.unpack('>I', digest[offset:offset + 4])[0] & 0x7fffffff
    return str(value % (10 ** digits)).zfill(digits)


class Policy:
    def __init__(self, config, secret=None, state=None, save=None):
        validate_config(config)
        self.config, self.secret = config, secret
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
        self.lock = threading.RLock()

    def commit(self, changes):
        updated = {**self.state, **changes}
        # A failed disk write must not grant time or consume an override in memory.
        self.save(updated)
        self.state = updated

    def expired(self, now):
        return self.config['mode'] != 'production' and now >= self.config['testUntil']

    def current_night(self, now):
        if self.config['mode'] != 'production':
            return 'test:' + self.config['generation']
        return night_id(self.config, now)

    def used_key(self):
        return 'usedNight' if self.config['mode'] == 'production' else 'usedTest'

    def allowed_key(self):
        return 'allowedUntil' if self.config['mode'] == 'production' else 'testAllowedUntil'

    def blocked(self, now):
        return (not self.state['paused'] and not self.expired(now)
                and self.config['mode'] != 'control' and self.current_night(now) is not None
                and now >= self.state[self.allowed_key()])

    def status(self, now):
        with self.lock:
            failures = [t for t in self.state['failures'] if t > now - 300]
            retry = max(0, math.ceil(min(failures) + 300 - now)) if len(failures) >= 5 else 0
            night = self.current_night(now)
            current = schedule_plan.effective(self.config, now)
            period = schedule_plan.current_period(self.config, now)
            return dict(ok=True, paused=self.state['paused'] or self.expired(now),
                        blocked=self.blocked(now), mode=self.config['mode'],
                        extensionAvailable=bool(night and self.state[self.used_key()] != night),
                        allowedUntil=self.state[self.allowed_key()], paired=self.secret is not None,
                        retryAfter=retry, testUntil=self.config['testUntil'],
                        timeZone=current['timeZone'], periodEnd=period[1] if period else None)

    def extend(self, now):
        with self.lock:
            night = self.current_night(now)
            if self.state['paused'] or self.expired(now) or night is None:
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

    def redeem(self, code, now):
        with self.lock:
            if self.secret is None:
                return dict(ok=False, error='not_paired')
            failures = [t for t in self.state['failures'] if t > now - 300]
            if len(failures) >= 5:
                return dict(ok=False, error='rate_limited', retryAfter=self.status(now)['retryAfter'])
            match = None
            if isinstance(code, str) and len(code) == 6 and code.isascii() and code.isdecimal():
                counter = int(now // 30)
                for candidate in (counter, counter - 1, counter + 1):
                    if candidate >= 0 and hmac.compare_digest(totp(self.secret, candidate), code):
                        match = candidate
                        break
            if match is None or match <= self.state['lastCounter']:
                self.commit(dict(failures=failures + [now]))
                return dict(ok=False, error='invalid_or_used_code',
                            retryAfter=self.status(now)['retryAfter'])
            self.commit(dict(lastCounter=match, failures=[], paused=True, reason='father_code'))
            return self.status(now)
