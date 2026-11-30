#!/usr/bin/python3
"""Install, test, pair, activate, stop, and remove NightLock explicitly."""
import argparse
import base64
from contextlib import contextmanager, nullcontext
import fcntl
import getpass
from itertools import chain
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote, urlencode
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parent))
import core
import runtime
import schedule_plan
from daemon import require_root

PROJECT = Path(__file__).resolve().parent
AGENT_PLIST = Path('/Library/LaunchAgents/' + core.AGENT + '.plist')
SERVICE_PLIST = Path('/Library/LaunchDaemons/' + core.SERVICE + '.plist')
ROLLBACK_PLIST = Path('/Library/LaunchDaemons/' + core.ROLLBACK + '.plist')
PUBLIC_APP = Path('/Applications/NightLock.app')
PACKAGE_IDS = ('local.nightlock.pkg', 'local.nightlock.installer')
APP_IDENTIFIER = 'local.nightlock.app'
SERVICE_FILES = ('core.py', 'runtime.py', 'daemon.py', 'manage.py', 'schedule_plan.py')


@contextmanager
def setup_lock():
    path = core.STATE_DIR.parent / '.night-lock-setup.lock'
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & 0o077 or info.st_nlink != 1):
            raise ValueError('Unsafe NightLock setup lock.')
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def previous_installation():
    return core.INSTALL.parent / '.nightlock-previous'


def call(args, check=True):
    result = runtime.run(args)
    if check and result.returncode:
        raise RuntimeError(result.stderr.decode(errors='replace').strip() or 'Command failed: ' + args[0])
    return result


def agent_plist(mode='production'):
    return dict(Label=core.AGENT, ProgramArguments=[str(core.BINARY), '--agent'], RunAtLoad=mode != 'production',
                KeepAlive=False,
                ThrottleInterval=1, ProcessType='Interactive',
                LimitLoadToSessionType='Aqua', StandardOutPath='/dev/null', StandardErrorPath='/dev/null')


def service_plist():
    return dict(Label=core.SERVICE,
                ProgramArguments=[str(core.PYTHON), '-I', str(core.INSTALL / 'daemon.py'), '--serve'],
                RunAtLoad=True, KeepAlive=True, ThrottleInterval=2, ProcessType='Background',
                WorkingDirectory='/', EnvironmentVariables={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'},
                StandardOutPath='/dev/null', StandardErrorPath='/dev/null')


def write_plist(path, value):
    data = plistlib.dumps(value)
    fd, temporary = tempfile.mkstemp(prefix='.nightlock-', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as stream:
            stream.write(data)
        os.chown(temporary, 0, 0)
        os.chmod(temporary, 0o644)
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


def copy_owned_tree(source, destination):
    shutil.copytree(source, destination, symlinks=True)
    for path in chain((destination,), destination.rglob('*')):
        mode = path.lstat().st_mode
        if not stat.S_ISLNK(mode):
            os.chown(path, 0, 0)
            os.chmod(path, 0o755 if stat.S_ISDIR(mode) or mode & 0o111 else 0o644)


def install_python(source, destination):
    binary = source / 'bin/python3'
    if not binary.is_file() or not os.access(binary, os.X_OK):
        raise RuntimeError('NightLock’s bundled Python is missing. Run bash build.sh or reinstall NightLock.')
    copy_owned_tree(source, destination)


def verify_app(path):
    call(['/usr/bin/codesign', '--verify', '--strict', '--all-architectures',
          '-R', f'=identifier "{APP_IDENTIFIER}"', str(path)])


def install_code(destination, bundle):
    source_app = bundle if bundle is not None else PROJECT / 'build/NightLock.app'
    source_dir = source_app / 'Contents/Resources/Service' if bundle is not None else PROJECT
    python = source_dir / 'python' if bundle is not None else PROJECT / 'build/python'
    app = destination / 'NightLock.app'
    copy_owned_tree(source_app, app)
    verify_app(app)
    install_python(python, destination / 'python')
    for name in SERVICE_FILES:
        target = destination / name
        shutil.copyfile(source_dir / name, target)
        os.chown(target, 0, 0)
        os.chmod(target, 0o644)


def config():
    return json.loads(core.read_secure(core.CONFIG))


def loaded(label):
    return call(['/bin/launchctl', 'print', label], False).returncode == 0


def disable_setup_jobs(uid):
    call(['/bin/launchctl', 'disable', 'system/' + core.SERVICE])
    for label in [f'user/{uid}/{core.AGENT}', f'gui/{uid}/{core.AGENT}']:
        call(['/bin/launchctl', 'disable', label], False)


def install(uid, *, bundle=None):
    require_root()
    if uid < 500:
        raise SystemExit('Choose a regular login account, UID >= 500.')
    pwd.getpwuid(uid)
    if bundle is None and not (PROJECT / 'build/NightLock.app').is_dir():
        raise SystemExit('Run bash build.sh first.')
    if any(os.path.lexists(p) for p in (core.INSTALL, core.STATE_DIR, AGENT_PLIST, SERVICE_PLIST,
                                       ROLLBACK_PLIST, previous_installation())):
        raise SystemExit('An installation already exists. Use status/stop/uninstall; no files changed.')
    created = []
    try:
        core.INSTALL.mkdir(mode=0o700)
        created.append(core.INSTALL)
        core.STATE_DIR.mkdir(mode=0o700)
        created.append(core.STATE_DIR)
        install_code(core.INSTALL, bundle)
        value = core.default_config(uid)
        core.atomic_json(core.CONFIG, value, 0o644)
        core.atomic_json(core.STATE_DIR / 'state.json', core.default_state())
        runtime.public_state(value, True, 'installed_inactive')
        runtime.publish_pairing_status()
        # Disabled before writing launchd files: installation alone cannot arm a block.
        disable_setup_jobs(uid)
        write_plist(AGENT_PLIST, agent_plist())
        created.append(AGENT_PLIST)
        write_plist(SERVICE_PLIST, service_plist())
        created.append(SERVICE_PLIST)
        core.INSTALL.chmod(0o755)
        print('Installed, inactive. No account roles or power settings were changed.')
    except BaseException:
        try:
            runtime.stop_jobs(uid)
        except Exception:
            pass
        for path in reversed(created):
            if path.is_dir():
                shutil.rmtree(path)
            elif path.exists():
                path.unlink()
        raise


def gui_helper(uid, argument, purpose, allowed_codes=(0,)):
    # TCC must evaluate NightLock as a GUI app, without inheriting Terminal/sudo's
    # responsibility chain. A one-shot launchd job matches the real agent context.
    label = core.AGENT + '.' + purpose + '-' + uuid.uuid4().hex[:8]
    target = 'gui/' + str(uid) + '/' + label
    folder = Path(tempfile.mkdtemp(prefix='nightlock-permission-', dir='/private/tmp'))
    os.chmod(folder, 0o755)
    path = folder / 'probe.plist'
    try:
        definition = dict(Label=label, ProgramArguments=[str(core.BINARY), argument],
            RunAtLoad=True, ProcessType='Interactive', LimitLoadToSessionType='Aqua',
            StandardOutPath='/dev/null', StandardErrorPath='/dev/null')
        with path.open('wb') as stream:
            plistlib.dump(definition, stream)
        os.chmod(path, 0o644)
        call(['/bin/launchctl', 'bootout', target], False)
        call(['/bin/launchctl', 'bootstrap', 'gui/' + str(uid), str(path)])
        for _ in range(80):
            result = call(['/bin/launchctl', 'print', target], False)
            match = re.search(rb'last exit code = (-?\d+)', result.stdout)
            if match and not re.search(rb'\bpid = \d+', result.stdout):
                code = int(match.group(1))
                if code not in allowed_codes:
                    raise RuntimeError('NightLock GUI helper failed: ' + purpose + ' (exit ' + str(code) + ')')
                return code
            time.sleep(0.1)
        raise RuntimeError('NightLock GUI helper timed out: ' + purpose)
    finally:
        call(['/bin/launchctl', 'bootout', target], False)
        shutil.rmtree(folder)


def probe(uid):
    return gui_helper(uid, '--probe-filter', 'permission-probe', (0, 2)) == 0


def request_permissions():
    uid = config()['targetUID']
    if os.geteuid() not in (0, uid):
        require_root()
    gui_helper(uid, '--repair-permissions', 'permission-request')


def check_permissions():
    uid = config()['targetUID']
    if os.geteuid() not in (0, uid):
        require_root()
    ready = probe(uid)
    if ready:
        print('NightLock: разрешение проверено в контексте настоящего GUI-процесса. Фильтр сейчас выключен.')
    else:
        print('macOS пока не разрешает NightLock фильтровать клавиатуру.\n'
              'Включите NightLock в «Универсальном доступе», затем повторите проверку.', file=sys.stderr)
    return ready


def update(*, bundle=None):
    """Replace installed code while keeping private pairing and policy state intact."""
    require_root()
    value = config()
    uid = value['targetUID']
    source_app = bundle if bundle is not None else PROJECT / 'build/NightLock.app'
    if not source_app.is_dir():
        raise SystemExit('Run bash build.sh first.')
    verify_app(source_app)
    previous = previous_installation()
    if os.path.lexists(previous):
        raise ValueError('An interrupted NightLock update needs recovery.')
    stage = Path(tempfile.mkdtemp(prefix='.nightlock-update-', dir=core.INSTALL.parent))
    swapped = False
    try:
        install_code(stage, bundle)
        # GUI setup already requires a paused installation under the shared pairing lock.
        if bundle is None:
            stop(uid)
        else:
            disable_setup_jobs(uid)
        for name in ('config.json', 'runtime.json'):
            shutil.copyfile(core.INSTALL / name, stage / name)
            os.chmod(stage / name, 0o644)
        config_path = stage / 'config.json'
        saved = json.loads(config_path.read_text(encoding='utf-8'))
        saved['timeZone'] = schedule_plan.AUTO_ZONE
        for entry in saved.get('scheduleRevisions', []):
            entry['timeZone'] = schedule_plan.AUTO_ZONE
        core.validate_config(saved)
        core.atomic_json(config_path, saved, 0o644)
        runtime.publish_pairing_status(stage / 'pairing.json')
        os.chmod(stage, 0o755)
        core.INSTALL.rename(previous)
        try:
            stage.rename(core.INSTALL)
            agent_created = False
            try:
                if bundle is not None and not os.path.lexists(AGENT_PLIST):
                    write_plist(AGENT_PLIST, agent_plist())
                    agent_created = True
                write_plist(SERVICE_PLIST, service_plist())
            except BaseException:
                core.INSTALL.rename(stage)
                if agent_created:
                    AGENT_PLIST.unlink()
                raise
        except BaseException:
            previous.rename(core.INSTALL)
            raise
        swapped = True
        print('Updated, inactive. Pairing, code counters and the consumed nightly extension were preserved.')
    finally:
        if stage.exists():
            shutil.rmtree(stage)
        if swapped and previous.exists():
            shutil.rmtree(previous)


def wait_job(label):
    for _ in range(30):
        result = call(['/bin/launchctl', 'print', label], False)
        if result.returncode == 0 and b'pid = ' in result.stdout:
            return
        time.sleep(0.1)
    raise RuntimeError('Service did not start: ' + label)


def activate(mode='production', duration=60, sleep_enabled=True, display=None, quiet=False):
    require_root()
    with pairing_lock(False):
        value = config()
        if loaded('system/' + core.SERVICE):
            raise SystemExit('Already running. Stop the current test before starting another mode.')
        require_protection_permission(value['targetUID'], mode)
        return start_protection(value, mode, duration, sleep_enabled, display, quiet)


def require_protection_permission(uid, mode='production'):
    if mode != 'control' and not probe(uid):
        raise SystemExit('permission_required: macOS не разрешает NightLock фильтровать клавиатуру. '
                         'Защита не запущена. Включите NightLock в «Универсальном доступе».')


def start_protection(value, mode='production', duration=60, sleep_enabled=True, display=None, quiet=False):
    uid = value['targetUID']
    if mode != 'production' and not 30 <= duration <= 3600:
        raise SystemExit('Test duration must be 30–3600 seconds; default is 60.')
    value.update(mode=mode, generation=str(uuid.uuid4()),
                 testUntil=0 if mode == 'production' else time.time() + duration)
    value.pop('testDisplaySchedule', None)
    value.pop('testSleepEnabled', None)
    if mode != 'production':
        value['testSleepEnabled'] = bool(sleep_enabled)
        if display is not None:
            schedule_plan.validate_schedule(display)
            value['testDisplaySchedule'] = display
    core.validate_config(value)
    state = json.loads(core.read_secure(core.STATE_DIR / 'state.json', private=True))
    state.update(paused=False, reason='activated', sessionBootID=runtime.boot_session_id(), powerOff=None)
    state.pop('restart', None)
    if mode != 'production':
        state['testAllowedUntil'] = 0
    # Explicit activation preserves this night's consumed extension and previous code counters.
    core.Policy(value, state=state)
    try:
        core.atomic_json(core.CONFIG, value, 0o644)
        core.atomic_json(core.STATE_DIR / 'state.json', state)
        runtime.public_state(value, False)
        write_plist(AGENT_PLIST, agent_plist(mode))
        if mode != 'production':
            guard = dict(Label=core.ROLLBACK, RunAtLoad=True, KeepAlive={'SuccessfulExit': False},
                         ProgramArguments=[str(core.PYTHON), '-I', str(core.INSTALL / 'daemon.py'),
                           '--rollback', str(value['testUntil']), '--generation', value['generation'],
                           '--uid', str(uid)], StandardOutPath='/dev/null', StandardErrorPath='/dev/null')
            write_plist(ROLLBACK_PLIST, guard)
            call(['/bin/launchctl', 'enable', 'system/' + core.ROLLBACK])
            call(['/bin/launchctl', 'bootstrap', 'system', str(ROLLBACK_PLIST)])
            wait_job('system/' + core.ROLLBACK)
        for domain in ['user/' + str(uid), 'gui/' + str(uid)]:
            call(['/bin/launchctl', 'enable', domain + '/' + core.AGENT], False)
        call(['/bin/launchctl', 'enable', 'system/' + core.SERVICE])
        call(['/bin/launchctl', 'bootstrap', 'system', str(SERVICE_PLIST)])
        wait_job('system/' + core.SERVICE)
        if mode != 'production':
            call(['/bin/launchctl', 'bootstrap', 'gui/' + str(uid), str(AGENT_PLIST)])
            wait_job('gui/' + str(uid) + '/' + core.AGENT)
        if not quiet:
            print('Started:', mode)
            if mode == 'control':
                print('Safe control test: no keyboard filter, full-screen blocking, or system sleep.')
            if mode != 'production':
                print('Independent automatic stop in', duration, 'seconds. The stop button is always visible.')
    except BaseException:
        try:
            runtime.persist_pause('activation_failed')
        finally:
            runtime.stop_jobs(uid)
        raise
    return value


def prepare_test():
    require_root()
    value = config()
    marker = json.loads(core.read_secure(core.RUNTIME))
    if not marker['paused'] or loaded('system/' + core.SERVICE):
        raise ValueError('Stop protection before applying the test schedule.')
    selected = value.get('scheduleRevisions', [])
    selected = selected[-1] if selected else value
    value.update(startMinute=selected['startMinute'], endMinute=selected['endMinute'],
                 timeZone=schedule_plan.AUTO_ZONE, scheduleConfigured=True, scheduleRevisions=[])
    value.pop('scheduleBaseIdentity', None)
    value.pop('scheduleCarryover', None)
    value.pop('scheduleOccurrence', None)
    value.pop('testDisplaySchedule', None)
    value.pop('testSleepEnabled', None)
    core.validate_config(value)
    core.atomic_json(core.CONFIG, value, 0o644)
    print('Test schedule applied using the Mac time zone. Protection remains stopped.')


def target_uid(uid):
    if uid is None:
        try:
            uid = config()['targetUID']
        except (ValueError, OSError, KeyError):
            raise SystemExit('Pass --target-uid if the configuration is missing or damaged.')
    if type(uid) is not int or uid < 500:
        raise SystemExit('Choose a regular login account, UID >= 500.')
    return uid


def deactivate(uid, *, guard_pairing=True):
    try:
        if core.CONFIG.exists():
            runtime.persist_pause('administrator_stop', uid, guard_pairing=guard_pairing)
    finally:
        # Even a full disk must not prevent an administrator from unloading every job.
        time.sleep(0.6)
        runtime.stop_jobs(uid)


def stop(uid=None, *, json_result=False):
    require_root()
    uid = target_uid(uid)
    deactivate(uid)
    if json_result:
        jobs = ('system/' + core.SERVICE, 'system/' + core.ROLLBACK,
                f'user/{uid}/{core.AGENT}', f'gui/{uid}/{core.AGENT}')
        if any(loaded(job) for job in jobs):
            raise RuntimeError('NightLock jobs are still running.')
        print(json.dumps(dict(ok=True)))
    else:
        print('Fully stopped: input released, GUI and service unloaded, autostart disabled.')


def schedule_context(uid):
    value = config()
    if value['targetUID'] != uid:
        raise ValueError('Wrong target account')
    state = json.loads(core.read_secure(core.STATE_DIR / 'state.json', private=True))
    marker = json.loads(core.read_secure(core.RUNTIME))
    protection = 'paused'
    if not (state['paused'] or marker['paused']):
        protection = 'production' if value['mode'] == 'production' else 'test'
    return value, state, protection


def set_service_autostart(enabled):
    require_root()
    with pairing_lock(False):
        value = config()
        value['serviceAutoStart'] = enabled
        core.validate_config(value)
        core.atomic_json(core.CONFIG, value, 0o644)
    print(json.dumps(dict(ok=True)))


def previous_zone_window(value, state, protection):
    if protection == 'production':
        saved = core.retained_auto_period(value, state)
        if saved:
            return core.period_before_zone_change(saved, schedule_plan.system_zone())
    return None


def save_schedule(start, end, uid, *, arm=False):
    require_root()
    schedule_plan.validate_schedule(dict(startMinute=start, endMinute=end, timeZone=schedule_plan.AUTO_ZONE))
    with pairing_lock(False):
        value, state, protection = schedule_context(uid)
        running = arm and loaded('system/' + core.SERVICE)
        if running and protection != 'production':
            raise SystemExit('Stop the current test or wait for protection to finish stopping.')
        if arm:
            require_protection_permission(uid)
        retained = previous_zone_window(value, state, protection)
        updated, selection = schedule_plan.edit(
            value, protection != 'production', start, end, schedule_plan.AUTO_ZONE, time.time(),
            state['usedNight'], retained=retained, start_next_day=arm)
        core.validate_config(updated)
        if arm and not running:
            start_protection(updated, quiet=True)
            protection = 'production'
        else:
            core.atomic_json(core.CONFIG, updated, 0o644)
    print(json.dumps(dict(selection, ok=True, protection=protection)))


def start_now_context(uid):
    value, state, protection = schedule_context(uid)
    running = loaded('system/' + core.SERVICE)
    if running and protection != 'production':
        raise SystemExit('Stop the current test or wait for protection to finish stopping.')
    now = time.time()
    retained = previous_zone_window(value, state, protection)
    updated = schedule_plan.start_current(value, now, retained=retained)
    deadline = core.Policy(dict(updated, mode='production'), state=state).deferred_until(now)
    return updated, running, deadline


def start_now(uid):
    require_root()
    with pairing_lock(False):
        updated, running, deadline = start_now_context(uid)
        if deadline is None:
            require_protection_permission(uid)
            # A pause or the end of the window can arrive while permission is checked.
            updated, running, deadline = start_now_context(uid)
        if deadline is not None:
            result = dict(ok=False, deferredUntil=deadline)
        else:
            if running:
                core.validate_config(updated)
                core.atomic_json(core.CONFIG, updated, 0o644)
            else:
                start_protection(updated, quiet=True)
            result = dict(ok=True, protection='production')
    print(json.dumps(result))


PAIR_ERRORS = {
    'pair_active': 'Stop the test/service before pairing.',
    'pair_already_configured': 'Remove the current authenticator before connecting a new one.',
    'pair_busy': 'Another pairing window is already open.',
    'pair_cancelled': 'Pairing was cancelled. No key was stored.',
    'pair_invalid_code': 'Code did not match. No key was stored; repeat pairing.',
    'pair_not_configured': 'No authenticator is connected.',
    'pair_rate_limited': 'Too many attempts. Wait a few minutes and try again.',
    'pair_window_failed': 'QR window failed; no key was stored.',
}
PAIR_LANGUAGES = ('ru', 'en', 'zh', 'hi', 'es', 'ar', 'fr', 'bn', 'pt', 'id', 'ur')


def pairing_error(token, gui):
    raise SystemExit(token if gui else PAIR_ERRORS[token])


@contextmanager
def pairing_lock(gui):
    try:
        with runtime.pairing_lock():
            yield
    except BlockingIOError:
        pairing_error('pair_busy', gui)


def verify_pairing_available(gui, wait_for_test_stop=False, *, allow_existing=False):
    # A stopped test may publish pause just before its launchd jobs disappear.
    # An active marker always rejects pairing immediately.
    attempts = 21 if wait_for_test_stop else 1
    for attempt in range(attempts):
        if not json.loads(core.read_secure(core.RUNTIME))['paused']:
            pairing_error('pair_active', gui)
        if not loaded('system/' + core.SERVICE):
            break
        if attempt + 1 == attempts:
            pairing_error('pair_active', gui)
        time.sleep(0.1)
    secret_file = core.STATE_DIR / 'secret.json'
    if not allow_existing and os.path.lexists(secret_file):
        pairing_error('pair_already_configured', gui)
    return secret_file


def pairing_code(uri, gui, language):
    arguments = [str(core.BINARY), '--pairing-qr-confirm' if gui else '--pairing-qr']
    if gui:
        arguments.append(language)
    else:
        print('Scan the QR code in your authenticator app.')
    try:
        result = subprocess.run(arguments, input=uri.encode(), stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=600)
    except (OSError, subprocess.SubprocessError):
        pairing_error('pair_window_failed', gui)
    if gui and result.returncode == 3:
        pairing_error('pair_cancelled', gui)
    if result.returncode:
        pairing_error('pair_window_failed', gui)
    if gui:
        value = result.stdout.strip()
        if not re.fullmatch(rb'[0-9]{6}', value):
            pairing_error('pair_invalid_code', gui)
        return value.decode('ascii')
    return getpass.getpass('Enter the current six-digit code from your authenticator: ').strip()


def store_confirmed_pairing(secret_file, secret, raw, code, gui):
    matched = core.matching_totp_counter(raw, code, time.time())
    if matched is None:
        pairing_error('pair_invalid_code', gui)
    verify_pairing_available(gui)
    state_file = core.STATE_DIR / 'state.json'
    state = json.loads(core.read_secure(state_file, private=True))
    state.update(lastCounter=matched, failures=[])
    core.atomic_json(state_file, state)
    try:
        runtime.write_pairing_secret(secret_file, secret)
    except FileExistsError:
        pairing_error('pair_already_configured', gui)


def pair(gui=False, language='ru'):
    require_root()
    with pairing_lock(gui):
        secret_file = verify_pairing_available(gui, wait_for_test_stop=gui)
        raw = secrets.token_bytes(20)
        secret = base64.b32encode(raw).decode()
        uri = 'otpauth://totp/' + quote('NightLock:MacBook', safe='') + '?' + urlencode(
            dict(secret=secret, issuer='NightLock', algorithm='SHA1', digits=6, period=30))
        code = pairing_code(uri, gui, language)
        store_confirmed_pairing(secret_file, secret, raw, code, gui)
    print('pair_success' if gui else 'Paired. Wi-Fi is not required for generating or verifying codes.')


def read_pairing_request(path, uid, fields):
    if not path.is_absolute():
        raise ValueError('Pairing request needs an absolute path')
    limit = 512
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory)
        if info.st_uid != uid or info.st_mode & 0o077:
            raise ValueError('Unsafe pairing request directory')
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, 'rb') as request:
            info = os.fstat(request.fileno())
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != uid or stat.S_IMODE(info.st_mode) != 0o600
                    or info.st_nlink != 1 or info.st_size > limit):
                raise ValueError('Unsafe pairing request file')
            payload = request.read(limit + 1)
    finally:
        os.close(directory)
    if len(payload) > limit:
        raise ValueError('Oversized pairing request')
    value = json.loads(payload.decode('utf-8'))
    if not isinstance(value, dict) or value.keys() != fields:
        raise ValueError('Invalid pairing request')
    return value


def read_enrollment_request(path, uid):
    value = read_pairing_request(path, uid, {'secret', 'code'})
    secret = value['secret']
    if not isinstance(secret, str) or not re.fullmatch(r'[A-Z2-7]{32}', secret):
        raise ValueError('Invalid pairing secret')
    return secret, value['code']


def require_pairing_result(result):
    if result.get('ok') is not True:
        error = result.get('error')
        pairing_error(error if isinstance(error, str) and error in PAIR_ERRORS else 'pair_window_failed', gui=True)


def pair_inline(request_file):
    require_root()
    try:
        marker = json.loads(core.read_secure(core.RUNTIME))
        if marker['paused']:
            with pairing_lock(gui=True):
                secret_file = verify_pairing_available(gui=True, wait_for_test_stop=True)
                secret, code = read_enrollment_request(request_file, config()['targetUID'])
                store_confirmed_pairing(secret_file, secret, base64.b32decode(secret), code, gui=True)
        elif marker.get('mode') == 'production':
            uid = config()['targetUID']
            secret, code = read_enrollment_request(request_file, uid)
            if not isinstance(code, str) or not re.fullmatch(r'[0-9]{6}', code):
                pairing_error('pair_invalid_code', gui=True)
            require_pairing_result(runtime.request_pairing_change(
                'pair_inline', marker['generation'], uid, secret=secret, code=code))
        else:
            pairing_error('pair_active', gui=True)
    except (OSError, ValueError, RuntimeError, KeyError):
        pairing_error('pair_window_failed', gui=True)
    print('pair_success')


def unpair(request_file):
    require_root()
    try:
        marker = json.loads(core.read_secure(core.RUNTIME))
        value = config()
        uid = value['targetUID']
        if marker['paused']:
            with pairing_lock(gui=True):
                secret_file = verify_pairing_available(gui=True, wait_for_test_stop=True, allow_existing=True)
                code = read_pairing_request(request_file, uid, {'code'})['code']
                try:
                    secret, confirmation = runtime.read_pairing_secret(secret_file)
                except FileNotFoundError:
                    pairing_error('pair_not_configured', gui=True)
                state_file = core.STATE_DIR / 'state.json'
                state = json.loads(core.read_secure(state_file, private=True))
                policy = core.Policy(value, secret, state, lambda updated: core.atomic_json(state_file, updated),
                                     confirmation_counter=confirmation)
                require_pairing_result(runtime.remove_pairing_secret(secret_file, policy, code, time.time()))
        elif marker.get('mode') == 'production':
            code = read_pairing_request(request_file, uid, {'code'})['code']
            require_pairing_result(runtime.request_pairing_change(
                'unpair', marker['generation'], uid, code=code))
        else:
            pairing_error('pair_active', gui=True)
    except (OSError, ValueError, RuntimeError, KeyError):
        pairing_error('pair_window_failed', gui=True)
    print('pair_removed')


def installed_component(path, kind, *, owner=None):
    try:
        metadata = path.lstat()
    except FileNotFoundError:
        return False
    if (stat.S_IFMT(metadata.st_mode) != kind or metadata.st_uid not in (os.geteuid(), owner)
            or metadata.st_mode & 0o022):
        raise ValueError(f'Unexpected NightLock installation component at {path}.')
    return True


def app_info(path, *, owner=None):
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(path, flags)
    try:
        info = os.fstat(fd)
        if info.st_uid not in (os.geteuid(), owner) or info.st_mode & 0o022:
            raise ValueError(f'Unexpected application at {path}.')
        contents = os.open('Contents', flags, dir_fd=fd)
        try:
            info = os.fstat(contents)
            if info.st_uid not in (os.geteuid(), owner) or info.st_mode & 0o022:
                raise ValueError(f'Unexpected application at {path}.')
            plist = os.open('Info.plist', os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=contents)
            with os.fdopen(plist, 'rb') as stream:
                info = os.fstat(stream.fileno())
                if (not stat.S_ISREG(info.st_mode) or info.st_uid not in (os.geteuid(), owner)
                        or info.st_mode & 0o022 or info.st_size > 32768):
                    raise ValueError(f'Unexpected application at {path}.')
                value = plistlib.loads(stream.read(32769))
        finally:
            os.close(contents)
    finally:
        os.close(fd)
    if (not isinstance(value, dict) or value.get('CFBundleIdentifier') != APP_IDENTIFIER
            or value.get('CFBundleExecutable') != 'NightLock'):
        raise ValueError(f'Unexpected application at {path}.')
    return value


def recognized_app(path, *, owner=None):
    if not installed_component(path, stat.S_IFDIR, owner=owner):
        return False
    app_info(path, owner=owner)
    return True


def uninstall(uid=None, *, json_result=False):
    require_root()
    uid = target_uid(uid)
    with setup_lock():
        support = installed_component(core.INSTALL, stat.S_IFDIR)
        private_state = installed_component(core.STATE_DIR, stat.S_IFDIR)
        if os.path.lexists(previous_installation()):
            raise ValueError('Recover the interrupted NightLock update before uninstalling.')
        if support and os.path.lexists(core.CONFIG) and config()['targetUID'] != uid:
            raise ValueError('Wrong target account')
        if support:
            recognized_app(core.APP)
        public_app = recognized_app(PUBLIC_APP, owner=uid)
        public_info = PUBLIC_APP.lstat() if public_app else None
        if public_info is not None and public_info.st_uid != os.geteuid():
            verify_app(PUBLIC_APP)
        plists = [path for path in (AGENT_PLIST, SERVICE_PLIST, ROLLBACK_PLIST)
                  if installed_component(path, stat.S_IFREG)]

        # Keep pairing and scheduling operations out while removing their state.
        with runtime.pairing_lock() if private_state else nullcontext():
            deactivate(uid, guard_pairing=False)
            user_agent = f'user/{uid}/{core.AGENT}'
            if loaded(user_agent):
                call(['/bin/launchctl', 'bootout', user_agent])
            if loaded(user_agent):
                raise RuntimeError('NightLock user agent is still running.')
            if public_info is not None:
                if (not recognized_app(PUBLIC_APP, owner=uid)
                        or not os.path.samestat(public_info, PUBLIC_APP.lstat())):
                    raise ValueError('The public NightLock app changed during removal.')
                shutil.rmtree(PUBLIC_APP)
            installed_packages = call(['/usr/sbin/pkgutil', '--pkgs']).stdout.splitlines()
            for identifier in PACKAGE_IDS:
                if identifier.encode() in installed_packages:
                    call(['/usr/sbin/pkgutil', '--forget', identifier])
            for path in plists:
                path.unlink()
            if private_state:
                shutil.rmtree(core.STATE_DIR)
            if support:
                shutil.rmtree(core.INSTALL)
    if json_result:
        print(json.dumps(dict(ok=True)))
    else:
        print('Removed NightLock and pairing data.')


def status():
    if not core.CONFIG.exists():
        print('Not installed; no NightLock block is active.')
        return

    value = config()
    marker = json.loads(core.read_secure(core.RUNTIME))
    jobs = {label: loaded(label) for label in ['system/' + core.SERVICE,
            'system/' + core.ROLLBACK, 'gui/' + str(value['targetUID']) + '/' + core.AGENT]}
    try:
        paired = (core.STATE_DIR / 'secret.json').exists()
    except PermissionError:
        try:
            pairing_status = json.loads(core.read_secure(core.RUNTIME.with_name('pairing.json')))
            paired = pairing_status.get('paired') if isinstance(pairing_status, dict) else None
            if type(paired) is not bool:
                paired = None
        except (OSError, ValueError, KeyError):
            paired = None
    print(json.dumps(dict(runtime=marker, jobs=jobs, paired=paired),
                     ensure_ascii=False, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    setup = commands.add_parser('install')
    setup.add_argument('--target-uid', type=int, required=True)
    test = commands.add_parser('test')
    test.add_argument('--mode', choices=['control', 'shield'], default='shield')
    test.add_argument('--duration', type=int, default=60)
    immediate = commands.add_parser('launch-test')
    immediate.add_argument('--start-minute', type=int, required=True)
    immediate.add_argument('--end-minute', type=int, required=True)
    immediate.add_argument('--time-zone', required=True)
    immediate.add_argument('--duration', type=int, choices=(60, 600), default=60)
    schedule = commands.add_parser('schedule')
    schedule.add_argument('--start-minute', type=int, required=True)
    schedule.add_argument('--end-minute', type=int, required=True)
    schedule.add_argument('--target-uid', type=int, required=True)
    schedule.add_argument('--arm', action='store_true')
    start = commands.add_parser('start-now')
    start.add_argument('--target-uid', type=int, required=True)
    autostart = commands.add_parser('service-autostart')
    autostart_modes = autostart.add_mutually_exclusive_group(required=True)
    autostart_modes.add_argument('--enable', dest='enabled', action='store_true')
    autostart_modes.add_argument('--disable', dest='enabled', action='store_false')
    pairing = commands.add_parser('pair')
    pairing.add_argument('--gui', action='store_true')
    pairing.add_argument('--language', choices=PAIR_LANGUAGES, default='ru')
    inline_pairing = commands.add_parser('pair-inline')
    inline_pairing.add_argument('--request-file', type=Path, required=True)
    unpairing = commands.add_parser('unpair')
    unpairing.add_argument('--request-file', type=Path, required=True)
    for name in ('activate', 'status', 'plan', 'update', 'check-permissions', 'request-permissions', 'update-for-test'):
        commands.add_parser(name)
    for name in ('stop', 'uninstall'):
        command = commands.add_parser(name)
        command.add_argument('--target-uid', type=int)
        command.add_argument('--json', action='store_true')
    options = parser.parse_args()
    if options.command == 'install':
        with setup_lock():
            install(options.target_uid)
    elif options.command == 'test': activate(options.mode, options.duration)
    elif options.command == 'activate': activate()
    elif options.command == 'pair': pair(gui=options.gui, language=options.language)
    elif options.command == 'pair-inline': pair_inline(options.request_file)
    elif options.command == 'unpair': unpair(options.request_file)
    elif options.command in ('update', 'update-for-test'):
        with setup_lock():
            update()
            if options.command == 'update-for-test':
                prepare_test()
    elif options.command == 'launch-test':
        selected = dict(startMinute=options.start_minute, endMinute=options.end_minute, timeZone=options.time_zone)
        value = activate('shield', options.duration, sleep_enabled=False, display=selected, quiet=True)
        print(json.dumps(dict(ok=True, testUntil=value['testUntil'])))
    elif options.command == 'schedule':
        save_schedule(options.start_minute, options.end_minute, options.target_uid, arm=options.arm)
    elif options.command == 'start-now': start_now(options.target_uid)
    elif options.command == 'service-autostart': set_service_autostart(options.enabled)
    elif options.command == 'check-permissions': sys.exit(0 if check_permissions() else 2)
    elif options.command == 'request-permissions': request_permissions()
    elif options.command == 'stop': stop(options.target_uid, json_result=options.json)
    elif options.command == 'uninstall': uninstall(options.target_uid, json_result=options.json)
    elif options.command == 'status': status()
    else:
        print('Plan only: preserve admin rights; 23:00–08:00 in the Mac time zone; one free 15-minute extension per night.')
        print('An Authenticator code releases the current interval. Control test needs no pairing.')
        print('No services, power changes, or keyboard filters started.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print('NightLock:', str(error), file=sys.stderr)
        sys.exit(1)
