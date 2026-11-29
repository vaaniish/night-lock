"""Authenticated local IPC, sleep enforcement, and durable shutdown."""
import base64
from contextlib import contextmanager, nullcontext
import ctypes
from dataclasses import dataclass
import fcntl
import json
import logging
import math
import os
import secrets
import socket
import socketserver
import stat
import struct
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path
from urllib.parse import quote, urlencode

import core


def boot_session_id():
    result = run(['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'])
    if result.returncode:
        raise RuntimeError('Could not identify the current macOS boot session')
    return str(uuid.UUID(result.stdout.decode().strip()))


def resume_after_boot(policy, current_boot):
    """Consume the old boot's handover without reactivating paused/expired tests."""
    previous = policy.state.get('sessionBootID')
    changed = bool(previous and previous != current_boot)
    if previous != current_boot or policy.state.get('powerOff') is not None:
        state = dict(sessionBootID=current_boot, powerOff=None)
        if (changed and not policy.state['paused'] and policy.config['mode'] == 'production'
                and not policy.config.get('serviceAutoStart', True)):
            state.update(paused=True, reason='autostart_disabled')
        policy.commit(state)
    return changed


def run(arguments):
    return subprocess.run(arguments, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, timeout=4,
                          env={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'LANG': 'C'})


def public_state(config, paused, reason=''):
    core.atomic_json(core.RUNTIME, dict(paused=paused, reason=reason,
        generation=config['generation'], mode=config['mode'], testUntil=config['testUntil']), 0o644)


def persist_pause(reason, uid=None, *, guard_pairing=False):
    try:
        config = json.loads(core.read_secure(core.CONFIG))
    except (ValueError, OSError):
        if uid is None:
            raise
        config = core.default_config(uid)
        try:
            marker = json.loads(core.read_secure(core.RUNTIME))
            for key in ('mode', 'testUntil', 'generation'):
                config[key] = marker[key]
        except (ValueError, OSError, KeyError):
            pass
    # The readable root-owned marker is also the GUI's escape path if IPC dies.
    public_state(config, True, reason)
    try:
        with pairing_lock() if guard_pairing else nullcontext():
            state = json.loads(core.read_secure(core.STATE_DIR / 'state.json', private=True))
            state.update(paused=True, reason=reason)
            core.atomic_json(core.STATE_DIR / 'state.json', state)
    except BlockingIOError:
        # Let pairing finish its private writes. The public pause is already effective.
        logging.info('Pairing is writing private state; pause marker retained')
    except (ValueError, OSError):
        # Retain damaged state for repair; the public pause marker is sufficient to stop.
        logging.error('Private state unavailable while stopping; pause marker retained')
    return config


def stop_jobs(uid, execute=run):
    """Call only after publishing pause, so the watchdog cannot relaunch the GUI."""
    for domain, label in [('system', core.SERVICE), ('system', core.ROLLBACK),
                          ('user/' + str(uid), core.AGENT), ('gui/' + str(uid), core.AGENT)]:
        execute(['/bin/launchctl', 'disable', domain + '/' + label])
    for service in ['gui/' + str(uid) + '/' + core.AGENT,
                    'system/' + core.SERVICE, 'system/' + core.ROLLBACK]:
        execute(['/bin/launchctl', 'bootout', service])
    if os.path.lexists(core.SOCKET):
        info = os.lstat(core.SOCKET)
        if stat.S_ISSOCK(info.st_mode) and info.st_uid == 0:
            os.unlink(core.SOCKET)
    remaining = []
    for service in ['gui/' + str(uid) + '/' + core.AGENT,
                    'system/' + core.SERVICE, 'system/' + core.ROLLBACK]:
        for attempt in range(10):
            if execute(['/bin/launchctl', 'print', service]).returncode != 0:
                break
            if attempt == 9:
                remaining.append(service)
            else:
                time.sleep(0.1)
    if remaining:
        raise RuntimeError('Still loaded: ' + ', '.join(remaining))


def detached_finalizer(uid):
    # Separate session: launchd stopping the parent daemon must not kill the finalizer.
    subprocess.Popen([str(core.PYTHON), '-I', str(core.INSTALL / 'daemon.py'),
                      '--finalize-stop', str(uid)], start_new_session=True,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     env={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'})


def peer_uid(connection):
    function = ctypes.CDLL(None, use_errno=True).getpeereid
    function.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint)]
    uid, gid = ctypes.c_uint(), ctypes.c_uint()
    if function(connection.fileno(), ctypes.byref(uid), ctypes.byref(gid)):
        raise PermissionError('Unknown local client')
    return uid.value


def request_pairing_change(command, generation, uid, **payload):
    data = dict(command=command, generation=generation, targetUID=uid, **payload)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(5)
        connection.connect(core.SOCKET)
        if peer_uid(connection) != 0:
            raise PermissionError('Untrusted pairing service')
        connection.sendall(json.dumps(data).encode() + b'\n')
        with connection.makefile('rb') as stream:
            line = stream.readline(513)
    if len(line) > 512 or not line.endswith(b'\n'):
        raise ValueError('Invalid pairing response')
    result = json.loads(line)
    if not isinstance(result, dict):
        raise ValueError('Invalid pairing response')
    return result


def agent_peer(connection):
    try:
        pid = struct.unpack('i', connection.getsockopt(0, 0x002, 4))[0]
        function = ctypes.CDLL('/usr/lib/libproc.dylib').proc_pidpath
        function.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        buffer = ctypes.create_string_buffer(4096)
        return function(pid, buffer, len(buffer)) > 0 and os.fsdecode(buffer.value) == str(core.BINARY)
    except (OSError, ValueError, struct.error):
        return False


def console_uid():
    return os.stat('/dev/console').st_uid


@contextmanager
def pairing_lock():
    """Serialize pairing writes with the standalone administrative setup."""
    path = core.STATE_DIR / 'pairing.lock'
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise ValueError('Unsafe pairing lock')
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def read_pairing_secret(path):
    value = json.loads(core.read_secure(path, private=True, owner=os.geteuid()))
    counter = value.get('confirmationCounter')
    if counter is not None and (type(counter) is not int or counter < 0):
        raise ValueError('Invalid pairing confirmation counter')
    return base64.b32decode(value['secret']), counter


def publish_pairing_status(destination=None):
    if destination is None:
        destination = core.RUNTIME.with_name('pairing.json')
    core.atomic_json(destination, {'paired': os.path.lexists(core.STATE_DIR / 'secret.json')}, 0o644)


@contextmanager
def pairing_status_change():
    # Hide the old answer before changing the private record. If publishing
    # fails, settings will see unknown instead of enabling the wrong action.
    status = core.RUNTIME.with_name('pairing.json')
    status.unlink(missing_ok=True)
    try:
        yield
    finally:
        try:
            publish_pairing_status(status)
        except OSError:
            logging.warning('Could not publish authenticator status')


def write_pairing_secret(path, encoded):
    value = dict(secret=encoded)
    with pairing_status_change():
        try:
            core.atomic_json(path, value, create_only=True)
        except FileExistsError:
            raise
        except OSError:
            # A write may have made the file visible before a directory sync failed.
            if json.loads(core.read_secure(path, private=True, owner=os.geteuid())) != value:
                raise


def remove_pairing_secret(path, policy, code, now):
    if error := policy.removal_error(code, now):
        return dict(ok=False, error=error)
    with pairing_status_change():
        path.unlink(missing_ok=True)
        try:
            core.sync_directory(path.parent)
        except OSError:
            logging.warning('Could not sync the pairing directory after revoking a key')
    policy.secret = None
    policy.confirmation_counter = None
    return dict(ok=True)


PAIRING_LIFETIME = 120
PAIRING_WINDOW = 300
PAIRING_START_LIMIT = 3
PAIRING_ATTEMPT_LIMIT = 5


@dataclass
class ShieldEnrollment:
    secret: bytes
    expires: float
    attempts: int = 0
    next_attempt: float = 0


class Controller:
    def __init__(self, policy, publish=None, finish=None, execute=run, boot_resume=False):
        self.policy = policy
        self.publish = publish or (lambda: public_state(policy.config, True, policy.state['reason']))
        self.finish = finish or (lambda: detached_finalizer(policy.config['targetUID']))
        self.execute = execute
        self.lock = threading.RLock()
        self.stopping = False
        self.health = {'at': 0, 'unlocked': False, 'ready': False}
        self.deadline = None
        self.sleep_pending = False
        self.manual_sleep = False
        self.boot_resume = boot_resume
        self.boot_recovery_attempted = False
        self.startup_grace = 15 if boot_resume else 4
        self.sleep_error = False
        self.retry_until = 0
        self.last_wall = None
        self.last_mono = None
        self.session_started = None
        self.observed_target_login = False
        self.last_login_check = -math.inf
        self.last_recovery = 0
        self.readiness_since = None
        self.was_ready = False
        self.config_checked = 0
        self.enrollment = None
        self.pairing_starts = []
        self.pairing_grace_night = None
        self.pairing_grace_until = 0

    def reload_config(self, mono):
        if mono - self.config_checked < 1:
            return
        self.config_checked = mono
        with self.lock:
            value = json.loads(core.read_secure(core.CONFIG))
            core.validate_config(value)
            if value['generation'] == self.policy.config['generation']:
                self.policy.config = value

    def shutdown(self, reason):
        with self.lock:
            if self.stopping:
                return
            try:
                self.policy.pause(reason)
            except OSError:
                self.policy.state.update(paused=True, reason=reason)
                logging.error('Pause could not be saved; forcing immediate stop')
            try:
                self.publish()
            except OSError:
                logging.error('Pause marker could not be saved; forcing immediate stop')
            self.stopping = True
            self.enrollment = None
            self.sleep_pending = False
            self.manual_sleep = False
            self.finish()

    def request_sleep(self, now, mono):
        """A deliberate button press may sleep even in a test without automatic sleep."""
        with self.lock:
            if self.stopping or not self.policy.blocked(now):
                return dict(ok=False, error='not_blocked')
            if not (mono - self.health['at'] < 1.5 and self.health['unlocked'] and self.health['ready']):
                return dict(ok=False, error='input_unavailable')
            self.enrollment = None
            self.manual_sleep = True
            self.sleep_error = False
            self.sleep_pending = True
            # Reply first, so the GUI can release its event tap before pmset.
            self.deadline = mono + 0.4
            return self.status(now, mono)

    def redeem(self, code, now, mono):
        with self.lock:
            if self.stopping:
                return dict(ok=False, error='not_blocked')
            result = self.policy.redeem(code, now)
            if not result['ok']:
                return result
            if self.policy.config['mode'] != 'production':
                self.shutdown('father_code')
            else:
                self.enrollment = None
                self.deadline = None
                self.sleep_pending = False
                self.manual_sleep = False
                self.sleep_error = False
            return dict(self.status(now, mono), redeemed=True)

    def perform_sleep(self, mono):
        try:
            result = self.execute(['/usr/bin/pmset', 'sleepnow'])
            self.sleep_error = self.manual_sleep and result.returncode != 0
            if result.returncode:
                logging.error('System sleep request failed')
            else:
                logging.info('System sleep requested')
            return result.returncode == 0
        except (OSError, subprocess.SubprocessError):
            self.sleep_error = self.manual_sleep
            logging.exception('System sleep request failed')
            return False
        finally:
            self.manual_sleep = False
            self.sleep_pending = False
            self.deadline = mono + 20
            self.retry_until = mono + 2

    def handle_production_input(self, now, mono, healthy):
        if healthy:
            self.readiness_since = None
            self.deadline = None
            self.sleep_pending = False
            return
        if self.readiness_since is None:
            self.readiness_since = mono
        self.deadline = self.readiness_since + 2
        self.sleep_pending = mono >= self.deadline - 0.4
        if mono < self.deadline:
            return
        try:
            claimed = self.policy.claim_automatic_sleep(now)
        except OSError:
            logging.exception('Could not save the automatic sleep attempt')
            claimed = False
        if not claimed or not self.perform_sleep(mono):
            self.shutdown('filter_unavailable')

    def report(self, data, now_mono):
        with self.lock:
            self.health = dict(at=now_mono, unlocked=data.get('unlocked') is True,
                               ready=data.get('ready') is True)
            if not (self.health['unlocked'] and self.health['ready']) or data.get('woke') is True:
                self.enrollment = None
            if data.get('woke') is True:
                self.deadline = None
                self.sleep_pending = False
                self.manual_sleep = False
                self.sleep_error = False
                self.readiness_since = None
                self.was_ready = False
                self.session_started = now_mono

    def status(self, now, mono):
        with self.lock:
            response = self.policy.status(now)
            mode = self.policy.config['mode']
            ready = mono - self.health['at'] < 1.5 and self.health['ready']
            if mode == 'production':
                automatic_sleep = response['blocked'] and self.health['unlocked'] and not ready
            else:
                automatic_sleep = mode == 'shield' and self.policy.config.get('testSleepEnabled', True)
            response.update(sleepIn=max(0, self.deadline - mono) if self.deadline else 20,
                            sleepPending=self.sleep_pending, sleepError=self.sleep_error,
                            inputReady=ready, automaticSleep=automatic_sleep,
                            testSleepEnabled=self.policy.config.get('testSleepEnabled', True))
            return response

    def pairing_available(self, now, mono):
        return (not self.stopping and self.policy.secret is None and self.policy.blocked(now)
                and not self.sleep_pending and mono - self.health['at'] < 1.5
                and self.health['unlocked'] and self.health['ready'])

    def update_pairing(self, data):
        # Handler authorizes the peer and holds the controller lock.
        if self.stopping or self.policy.state['paused'] or self.policy.config['mode'] != 'production':
            return dict(ok=False, error='pair_active')
        secret_file = core.STATE_DIR / 'secret.json'
        remove = data.get('command') == 'unpair'
        try:
            with pairing_lock():
                marker = json.loads(core.read_secure(core.RUNTIME))
                config = json.loads(core.read_secure(core.CONFIG))
                core.validate_config(config)
                generation = self.policy.config['generation']
                uid = self.policy.config['targetUID']
                if (marker.get('paused') is not False or marker.get('mode') != 'production'
                        or config['mode'] != 'production' or marker.get('generation') != generation
                        or config['generation'] != generation or data.get('generation') != generation
                        or config['targetUID'] != uid or data.get('targetUID') != uid):
                    return dict(ok=False, error='pair_active')
                self.policy.config = config
                now = time.time()
                if self.policy.current_period(now) is not None and not self.policy.period_released(now):
                    return dict(ok=False, error='pair_active')
                if remove:
                    result = remove_pairing_secret(secret_file, self.policy, data.get('code'), now)
                    if result['ok']:
                        self.enrollment = None
                    return result
                if self.policy.secret is not None or os.path.lexists(secret_file):
                    return dict(ok=False, error='pair_already_configured')
                encoded = data.get('secret')
                if not isinstance(encoded, str) or len(encoded) != 32:
                    return dict(ok=False, error='pair_window_failed')
                secret = base64.b32decode(encoded)
                if len(secret) != 20:
                    return dict(ok=False, error='pair_window_failed')
                counter = core.matching_totp_counter(secret, data.get('code'), now)
                if counter is None:
                    return dict(ok=False, error='pair_invalid_code')
                self.commit_pairing(secret_file, secret, counter)
        except FileExistsError:
            return dict(ok=False, error='pair_already_configured')
        except BlockingIOError:
            return dict(ok=False, error='pair_busy')
        except (OSError, ValueError, KeyError):
            return dict(ok=False, error='pair_window_failed')
        return dict(ok=True)

    def shield_pair(self, command, code, now, mono):
        # Handler authorizes the peer and holds the controller lock for this operation.
        if not self.pairing_available(now, mono) or console_uid() != self.policy.config['targetUID']:
            self.enrollment = None
            return dict(ok=False, error='pairing_unavailable')
        if self.enrollment is not None and mono >= self.enrollment.expires:
            self.enrollment = None
        if command == 'shield_pair_cancel':
            self.enrollment = None
            return dict(ok=True)
        secret_file = core.STATE_DIR / 'secret.json'
        try:
            with pairing_lock():
                if os.path.lexists(secret_file):
                    self.enrollment = None
                    return dict(ok=False, error='pairing_unavailable')
                if command == 'shield_pair_begin':
                    return self.begin_enrollment(now, mono)
                return self.confirm_enrollment(code, now, mono, secret_file)
        except BlockingIOError:
            return dict(ok=False, error='pairing_busy')
        except (OSError, ValueError):
            return dict(ok=False, error='pairing_failed')

    def begin_enrollment(self, now, mono):
        if self.enrollment is None:
            self.pairing_starts = [started for started in self.pairing_starts if started > mono - PAIRING_WINDOW]
            if len(self.pairing_starts) >= PAIRING_START_LIMIT:
                retry_after = math.ceil(self.pairing_starts[0] + PAIRING_WINDOW - mono)
                return dict(ok=False, error='pairing_rate_limited', retryAfter=retry_after)
            self.pairing_starts.append(mono)
            self.enrollment = ShieldEnrollment(secrets.token_bytes(20), mono + PAIRING_LIFETIME)
            if self.policy.config['mode'] == 'shield':
                night = self.policy.current_night(now)
                if self.pairing_grace_night != night:
                    self.pairing_grace_night = night
                    self.pairing_grace_until = self.enrollment.expires
        encoded = base64.b32encode(self.enrollment.secret).decode('ascii')
        uri = 'otpauth://totp/' + quote('NightLock:Mac', safe='') + '?' + urlencode(
            dict(secret=encoded, issuer='NightLock', algorithm='SHA1', digits=6, period=30))
        return dict(ok=True, pairingUri=uri, pairingExpiresIn=self.enrollment.expires - mono)

    def confirm_enrollment(self, code, now, mono, secret_file):
        enrollment = self.enrollment
        if enrollment is None:
            return dict(ok=False, error='pairing_expired')
        if mono < enrollment.next_attempt:
            return dict(ok=False, error='pairing_rate_limited', retryAfter=1)
        enrollment.attempts += 1
        enrollment.next_attempt = mono + 1
        matched = core.matching_totp_counter(enrollment.secret, code, now)
        if matched is None:
            if enrollment.attempts >= PAIRING_ATTEMPT_LIMIT:
                self.enrollment = None
                return dict(ok=False, error='pairing_attempts_exhausted')
            return dict(ok=False, error='pairing_invalid_code')
        self.commit_pairing(secret_file, enrollment.secret, matched)
        return self.status(now, mono)

    def commit_pairing(self, secret_file, secret, counter):
        self.policy.commit(dict(lastCounter=counter, failures=[]))
        write_pairing_secret(secret_file, base64.b32encode(secret).decode('ascii'))
        self.policy.secret = secret
        self.policy.confirmation_counter = None
        self.enrollment = None

    def tick(self, now, mono, console_uid):
        with self.lock:
            if self.enrollment is not None and (mono >= self.enrollment.expires
                    or not self.pairing_available(now, mono)
                    or console_uid != self.policy.config['targetUID']):
                self.enrollment = None
            if self.policy.expired(now):
                self.shutdown('test_timeout')
                return
            if self.stopping or self.policy.state['paused']:
                return
            if self.autostart_session_ended(mono, console_uid):
                self.shutdown('autostart_disabled')
                return
            if self.last_wall is not None and (now - self.last_wall) - (mono - self.last_mono) > 1:
                self.enrollment = None
                self.deadline = None
                self.sleep_pending = False
                self.manual_sleep = False
                # Pre-sleep UI health cannot describe the password screen after wake.
                self.health = {'at': 0, 'unlocked': False, 'ready': False}
                self.session_started = None
                self.readiness_since = None
                self.was_ready = False
            self.last_wall, self.last_mono = now, mono
            if not self.policy.blocked(now) or console_uid != self.policy.config['targetUID']:
                self.session_started = None
                self.deadline = None
                self.sleep_pending = False
                self.manual_sleep = False
                self.readiness_since = None
                self.was_ready = False
                return
            if self.session_started is None:
                self.session_started = mono
            fresh = mono - self.health['at'] < 1.5
            if self.policy.config['mode'] == 'shield' and not fresh:
                if self.health['at'] > 0 or mono - self.session_started >= self.startup_grace:
                    self.shutdown('test_ui_unresponsive')
                    return
            # Never intercept or repeatedly sleep the macOS password/login screen.
            if not self.health['unlocked']:
                self.deadline = None
                self.sleep_pending = False
                self.manual_sleep = False
                self.readiness_since = None
                self.was_ready = False
                return
            if self.manual_sleep:
                if mono >= self.deadline:
                    self.perform_sleep(mono)
                return
            if mono < self.retry_until:
                return
            healthy = fresh and self.health['ready']
            if self.policy.config['mode'] == 'production':
                self.handle_production_input(now, mono, healthy)
                return
            if self.readiness_since is None:
                self.readiness_since = mono
            if healthy:
                self.was_ready = True
            if self.policy.config['mode'] == 'shield' and self.policy.config.get('testSleepEnabled') is False:
                if not healthy and (self.was_ready or mono-self.readiness_since >= 2):
                    self.shutdown('test_input_unavailable')
                self.deadline = None
                self.sleep_pending = False
                return
            if self.deadline is None:
                self.deadline = mono + 20
            if healthy and self.enrollment is not None and mono < self.pairing_grace_until:
                # Keep the normal pre-sleep notification while limiting deferral to the first QR's deadline.
                self.deadline = max(self.deadline, min(mono + 0.5, self.pairing_grace_until))
            # AppKit activation is asynchronous. Let the new shield become foreground
            # before treating its very first heartbeat as a broken filter.
            if not healthy and not self.sleep_pending and (self.was_ready or mono - self.readiness_since >= 2):
                self.shutdown('test_input_unavailable')
                return
            self.sleep_pending = mono >= self.deadline - 0.4
            if mono < self.deadline:
                return
            # Hold the controller lock across the request: an accepted pause can never race a later sleep.
            self.perform_sleep(mono)

    def autostart_session_ended(self, mono, active_uid):
        """Detect logout without treating fast user switching as a logout."""
        if self.policy.config['mode'] != 'production':
            return False
        target_uid = self.policy.config['targetUID']
        if active_uid == target_uid:
            self.observed_target_login = True
            return False
        if (not self.observed_target_login or self.policy.config.get('serviceAutoStart', True)
                or mono - self.last_login_check < 2):
            return False
        self.last_login_check = mono
        result = self.execute(['/bin/launchctl', 'print', f'gui/{target_uid}'])
        return result.returncode != 0 and b'Could not find domain' in result.stderr

    def recover(self, mono, now):
        with self.lock:
            if self.stopping or self.policy.state['paused'] or mono - self.last_recovery < 2:
                return
            production = self.policy.config['mode'] == 'production'
            if production and not self.policy.blocked(now):
                return
            self.last_recovery = mono
            uid = self.policy.config['targetUID']
            target = 'gui/' + str(uid) + '/' + core.AGENT
            result = self.execute(['/bin/launchctl', 'print', target])
            if result.returncode or b'pid = ' not in result.stdout:
                if not production:
                    if self.boot_resume and not self.boot_recovery_attempted:
                        if result.returncode:
                            self.execute(['/bin/launchctl', 'enable', target])
                            loaded = self.execute(['/bin/launchctl', 'bootstrap', 'gui/' + str(uid),
                                                   '/Library/LaunchAgents/' + core.AGENT + '.plist'])
                            if loaded.returncode:
                                return
                        started = self.execute(['/bin/launchctl', 'kickstart', target])
                        self.boot_recovery_attempted = started.returncode == 0
                        return
                    if self.session_started is not None and mono - self.session_started >= self.startup_grace:
                        self.shutdown('test_ui_exited')
                    return
                if result.returncode:
                    self.execute(['/bin/launchctl', 'enable', target])
                    loaded = self.execute(['/bin/launchctl', 'bootstrap', 'gui/' + str(uid),
                                           '/Library/LaunchAgents/' + core.AGENT + '.plist'])
                    if loaded.returncode:
                        return
                self.execute(['/bin/launchctl', 'kickstart', target])
            else:
                self.boot_recovery_attempted = True


class Handler(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            self.connection.settimeout(1)
            uid = peer_uid(self.connection)
            if uid not in (0, self.server.controller.policy.config['targetUID']):
                return
            line = self.rfile.readline(513)
            if len(line) > 512 or not line.endswith(b'\n'):
                return
            data = json.loads(line)
            if not isinstance(data, dict):
                return
            controller = self.server.controller
            # Serialize the entire decision with sleep and pause transitions.
            with controller.lock:
                now, mono = time.time(), time.monotonic()
                command = data.get('command')
                if command == 'status':
                    if data.get('agent') is True and agent_peer(self.connection):
                        controller.report(data, mono)
                    result = controller.status(now, mono)
                elif command == 'extend':
                    result = controller.policy.extend(now)
                    if result.get('ok'):
                        controller.enrollment = None
                elif command in ('shield_pair_begin', 'shield_pair_confirm', 'shield_pair_cancel'):
                    if uid == controller.policy.config['targetUID'] and agent_peer(self.connection):
                        result = controller.shield_pair(command, data.get('code'), now, mono)
                    else:
                        result = dict(ok=False, error='untrusted_client')
                elif command in ('pair_inline', 'unpair'):
                    result = controller.update_pairing(data) if uid == 0 else dict(ok=False, error='untrusted_client')
                elif command == 'sleep_now':
                    result = controller.request_sleep(now, mono) if agent_peer(self.connection) else dict(ok=False, error='untrusted_client')
                elif command == 'redeem':
                    result = controller.redeem(data.get('code'), now, mono)
                elif command == 'test_stop':
                    if controller.policy.config['mode'] == 'production':
                        result = dict(ok=False, error='test_only')
                    else:
                        controller.shutdown('test_button')
                        result = dict(ok=True, paused=True)
                else:
                    result = dict(ok=False, error='unknown_command')
            self.wfile.write(json.dumps(result).encode() + b'\n')
        except (OSError, ValueError):
            return


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    daemon_threads = True
    block_on_close = False

    def __init__(self, path, controller):
        self.controller = controller
        self.slots = threading.BoundedSemaphore(8)
        super().__init__(path, Handler)

    def process_request(self, connection, address):
        if not self.slots.acquire(False):
            connection.close()
            return
        try:
            super().process_request(connection, address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, connection, address):
        try:
            super().process_request_thread(connection, address)
        finally:
            self.slots.release()


def watchdog(controller):
    while True:
        try:
            uid = console_uid()
            now, mono = time.time(), time.monotonic()
            controller.reload_config(mono)
            controller.tick(now, mono, uid)
            if uid == controller.policy.config['targetUID']:
                controller.recover(mono, now)
        except (OSError, ValueError, subprocess.SubprocessError):
            logging.exception('Enforcement or recovery request failed')
        time.sleep(0.25)
