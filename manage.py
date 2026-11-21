#!/usr/bin/python3
"""Install, test, pair, activate, stop, and remove NightLock explicitly."""
import argparse
import base64
from contextlib import contextmanager
import getpass
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import secrets
import shutil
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


def call(args, check=True):
    result = runtime.run(args)
    if check and result.returncode:
        raise RuntimeError(result.stderr.decode(errors='replace').strip() or 'Command failed: ' + args[0])
    return result


def agent_plist(mode='production'):
    return dict(Label=core.AGENT, ProgramArguments=[str(core.BINARY), '--agent'], RunAtLoad=True,
                KeepAlive={'SuccessfulExit': False} if mode == 'production' else False,
                ThrottleInterval=1, ProcessType='Interactive',
                LimitLoadToSessionType='Aqua', StandardOutPath='/dev/null', StandardErrorPath='/dev/null')


def service_plist():
    return dict(Label=core.SERVICE,
                ProgramArguments=['/usr/bin/python3', '-I', str(core.INSTALL / 'daemon.py'), '--serve'],
                RunAtLoad=True, KeepAlive=True, ThrottleInterval=2, ProcessType='Background',
                WorkingDirectory='/', EnvironmentVariables={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'},
                StandardOutPath='/dev/null', StandardErrorPath='/dev/null')


def write_plist(path, value):
    data = plistlib.dumps(value)
    with path.open('wb') as stream:
        stream.write(data)
    os.chown(path, 0, 0)
    os.chmod(path, 0o644)


def config():
    return json.loads(core.read_secure(core.CONFIG))


def loaded(label):
    return call(['/bin/launchctl', 'print', label], False).returncode == 0


def install(uid):
    require_root()
    if uid < 500:
        raise SystemExit('Choose a regular login account, UID >= 500.')
    pwd.getpwuid(uid)
    app = PROJECT / 'build/NightLock.app'
    if not app.is_dir():
        raise SystemExit('Run bash build.sh first.')
    if any(os.path.lexists(p) for p in (core.INSTALL, core.STATE_DIR, AGENT_PLIST, SERVICE_PLIST)):
        raise SystemExit('An installation already exists. Use status/stop/uninstall; no files changed.')
    created = []
    try:
        core.INSTALL.mkdir(mode=0o755)
        created.append(core.INSTALL)
        core.STATE_DIR.mkdir(mode=0o700)
        created.append(core.STATE_DIR)
        shutil.copytree(app, core.APP, symlinks=True)
        for path in core.APP.rglob('*'):
            if not path.is_symlink():
                os.chown(path, 0, 0)
                os.chmod(path, 0o755 if path.is_dir() or path == core.BINARY else 0o644)
        os.chown(core.APP, 0, 0)
        call(['/usr/bin/codesign', '--verify', '--strict', str(core.APP)])
        for name in ('core.py', 'runtime.py', 'daemon.py', 'manage.py', 'schedule_plan.py'):
            target = core.INSTALL / name
            shutil.copyfile(PROJECT / name, target)
            os.chown(target, 0, 0)
            os.chmod(target, 0o644)
        value = core.default_config(uid)
        core.atomic_json(core.CONFIG, value, 0o644)
        core.atomic_json(core.STATE_DIR / 'state.json', core.default_state())
        runtime.public_state(value, True, 'installed_inactive')
        # Disabled before writing launchd files: installation alone cannot arm a block.
        for label in ['system/' + core.SERVICE, 'user/' + str(uid) + '/' + core.AGENT,
                      'gui/' + str(uid) + '/' + core.AGENT]:
            call(['/bin/launchctl', 'disable', label], False)
        write_plist(AGENT_PLIST, agent_plist())
        created.append(AGENT_PLIST)
        write_plist(SERVICE_PLIST, service_plist())
        created.append(SERVICE_PLIST)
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
        print('macOS пока не разрешает NightLock фильтровать клавиатуру. Тест не запущен.\n'
              'Включите NightLock в «Универсальном доступе», затем повторите проверку.', file=sys.stderr)
    return ready


def update():
    """Replace installed code while keeping private pairing and policy state intact."""
    require_root()
    value = config()
    uid = value['targetUID']
    source_app = PROJECT / 'build/NightLock.app'
    if not source_app.is_dir():
        raise SystemExit('Run bash build.sh first.')
    call(['/usr/bin/codesign', '--verify', '--strict', str(source_app)])
    stage = Path(tempfile.mkdtemp(prefix='.nightlock-update-', dir=core.INSTALL.parent))
    previous = core.INSTALL.parent / ('.nightlock-previous-' + str(uuid.uuid4()))
    swapped = False
    try:
        shutil.copytree(core.INSTALL, stage, dirs_exist_ok=True, symlinks=True,
                        ignore=shutil.ignore_patterns('__pycache__'))
        shutil.rmtree(stage / 'NightLock.app')
        shutil.copytree(source_app, stage / 'NightLock.app', symlinks=True)
        for name in ('core.py', 'runtime.py', 'daemon.py', 'manage.py', 'schedule_plan.py'):
            shutil.copyfile(PROJECT / name, stage / name)
        for path in stage.rglob('*'):
            if not path.is_symlink():
                os.chown(path, 0, 0)
                executable = path == stage / 'NightLock.app/Contents/MacOS/NightLock'
                os.chmod(path, 0o755 if path.is_dir() or executable else 0o644)
        os.chmod(stage, 0o755)
        call(['/usr/bin/codesign', '--verify', '--strict', str(stage / 'NightLock.app')])
        # Stop before swapping code; never restore an armed marker from the staging snapshot.
        stop(uid)
        for name in ('config.json', 'runtime.json'):
            shutil.copyfile(core.INSTALL / name, stage / name)
            os.chmod(stage / name, 0o644)
        core.INSTALL.rename(previous)
        try:
            stage.rename(core.INSTALL)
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
        raise SystemExit('macOS не разрешает NightLock фильтровать клавиатуру. Включите NightLock в «Универсальном доступе»; защита не запущена.')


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
                         ProgramArguments=['/usr/bin/python3', '-I', str(core.INSTALL / 'daemon.py'),
                           '--rollback', str(value['testUntil']), '--generation', value['generation'],
                           '--uid', str(uid)], StandardOutPath='/dev/null', StandardErrorPath='/dev/null')
            write_plist(ROLLBACK_PLIST, guard)
            call(['/bin/launchctl', 'enable', 'system/' + core.ROLLBACK])
            call(['/bin/launchctl', 'bootstrap', 'system', str(ROLLBACK_PLIST)])
            wait_job('system/' + core.ROLLBACK)
        call(['/bin/launchctl', 'enable', 'system/' + core.SERVICE])
        call(['/bin/launchctl', 'bootstrap', 'system', str(SERVICE_PLIST)])
        wait_job('system/' + core.SERVICE)
        for domain in ['user/' + str(uid), 'gui/' + str(uid)]:
            call(['/bin/launchctl', 'enable', domain + '/' + core.AGENT], False)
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
                 timeZone='Etc/GMT-3', scheduleConfigured=True, scheduleRevisions=[])
    value.pop('scheduleBaseIdentity', None)
    value.pop('scheduleCarryover', None)
    value.pop('scheduleOccurrence', None)
    value.pop('testDisplaySchedule', None)
    value.pop('testSleepEnabled', None)
    core.validate_config(value)
    core.atomic_json(core.CONFIG, value, 0o644)
    print('Test schedule applied now in UTC+03:00. Protection remains stopped.')


def stop(uid=None):
    require_root()
    if uid is None:
        try:
            uid = config()['targetUID']
        except (ValueError, OSError, KeyError):
            raise SystemExit('Pass --target-uid if the configuration is missing or damaged.')
    if type(uid) is not int or uid < 500:
        raise SystemExit('Choose a regular login account, UID >= 500.')
    try:
        if core.CONFIG.exists():
            runtime.persist_pause('administrator_stop', uid)
    finally:
        # Even a full disk must not prevent an administrator from unloading every job.
        time.sleep(0.6)
        runtime.stop_jobs(uid)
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


def save_schedule(start, end, zone, uid, *, arm=False):
    require_root()
    schedule_plan.validate_schedule(dict(startMinute=start, endMinute=end, timeZone=zone))
    with pairing_lock(False):
        value, state, protection = schedule_context(uid)
        running = arm and loaded('system/' + core.SERVICE)
        if running and protection != 'production':
            raise SystemExit('Stop the current test or wait for protection to finish stopping.')
        if arm and not running:
            require_protection_permission(uid)
        updated, selection = schedule_plan.edit(
            value, protection != 'production', start, end, zone, time.time(), state['usedNight'])
        core.validate_config(updated)
        if arm and not running:
            start_protection(updated, quiet=True)
            protection = 'production'
        else:
            core.atomic_json(core.CONFIG, updated, 0o644)
    print(json.dumps(dict(selection, ok=True, protection=protection)))


def start_now(uid):
    require_root()
    with pairing_lock(False):
        value, _, protection = schedule_context(uid)
        running = loaded('system/' + core.SERVICE)
        updated = schedule_plan.start_current(value, time.time())
        if running:
            if protection != 'production':
                raise SystemExit('Stop the current test or wait for protection to finish stopping.')
            core.validate_config(updated)
            core.atomic_json(core.CONFIG, updated, 0o644)
        else:
            require_protection_permission(uid)
            # Permission probing can take us across the end of the selected window.
            start_protection(schedule_plan.start_current(value, time.time()), quiet=True)
    print(json.dumps(dict(ok=True, protection='production')))


PAIR_ERRORS = {
    'pair_active': 'Stop the test/service before pairing.',
    'pair_already_configured': 'Already paired. The existing key was not changed.',
    'pair_busy': 'Another pairing window is already open.',
    'pair_cancelled': 'Pairing was cancelled. No key was stored.',
    'pair_invalid_code': 'Code did not match. No key was stored; repeat pairing.',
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


def verify_pairing_available(gui, wait_for_test_stop=False):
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
    if os.path.lexists(secret_file):
        pairing_error('pair_already_configured', gui)
    return secret_file


def pairing_code(uri, gui, language):
    arguments = [str(core.BINARY), '--pairing-qr-confirm' if gui else '--pairing-qr']
    if gui:
        arguments.append(language)
    else:
        print('Scan the QR in Google Authenticator.')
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
    return getpass.getpass('Enter the current Google Authenticator code: ').strip()


def pair(gui=False, language='ru'):
    require_root()
    with pairing_lock(gui):
        secret_file = verify_pairing_available(gui, wait_for_test_stop=gui)
        raw = secrets.token_bytes(20)
        secret = base64.b32encode(raw).decode()
        uri = 'otpauth://totp/' + quote('NightLock:MacBook', safe='') + '?' + urlencode(
            dict(secret=secret, issuer='NightLock', algorithm='SHA1', digits=6, period=30))
        code = pairing_code(uri, gui, language)
        if not re.fullmatch(r'[0-9]{6}', code):
            pairing_error('pair_invalid_code', gui)
        counter = int(time.time() // 30)
        matched = next((c for c in (counter, counter - 1, counter + 1)
                        if core.hmac.compare_digest(core.totp(raw, c), code)), None)
        if matched is None:
            pairing_error('pair_invalid_code', gui)
        verify_pairing_available(gui)
        state_file = core.STATE_DIR / 'state.json'
        state = json.loads(core.read_secure(state_file, private=True))
        state.update(lastCounter=matched, failures=[])
        # Record the consumed confirmation code before making the secret active.
        core.atomic_json(state_file, state)
        core.atomic_json(secret_file, dict(secret=secret))
    print('pair_success' if gui else 'Paired. Wi-Fi is not required for generating or verifying codes.')


def uninstall(uid=None):
    require_root()
    stop(uid)
    for path in (AGENT_PLIST, SERVICE_PLIST, ROLLBACK_PLIST):
        if path.exists():
            path.unlink()
    for path in (core.INSTALL, core.STATE_DIR):
        if path.exists():
            shutil.rmtree(path)
    print('Removed NightLock and pairing data. Account roles and documents were not changed.')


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
    schedule.add_argument('--time-zone', required=True)
    schedule.add_argument('--target-uid', type=int, required=True)
    schedule.add_argument('--arm', action='store_true')
    start = commands.add_parser('start-now')
    start.add_argument('--target-uid', type=int, required=True)
    pairing = commands.add_parser('pair')
    pairing.add_argument('--gui', action='store_true')
    pairing.add_argument('--language', choices=PAIR_LANGUAGES, default='ru')
    for name in ('activate', 'status', 'plan', 'update', 'check-permissions', 'request-permissions', 'update-for-test'):
        commands.add_parser(name)
    for name in ('stop', 'uninstall'):
        command = commands.add_parser(name)
        command.add_argument('--target-uid', type=int)
    options = parser.parse_args()
    if options.command == 'install': install(options.target_uid)
    elif options.command == 'test': activate(options.mode, options.duration)
    elif options.command == 'activate': activate()
    elif options.command == 'pair': pair(gui=options.gui, language=options.language)
    elif options.command == 'update': update()
    elif options.command == 'update-for-test': update(); prepare_test()
    elif options.command == 'launch-test':
        selected = dict(startMinute=options.start_minute, endMinute=options.end_minute, timeZone=options.time_zone)
        value = activate('shield', options.duration, sleep_enabled=False, display=selected, quiet=True)
        print(json.dumps(dict(ok=True, testUntil=value['testUntil'])))
    elif options.command == 'schedule':
        save_schedule(options.start_minute, options.end_minute, options.time_zone, options.target_uid,
                      arm=options.arm)
    elif options.command == 'start-now': start_now(options.target_uid)
    elif options.command == 'check-permissions': sys.exit(0 if check_permissions() else 2)
    elif options.command == 'request-permissions': request_permissions()
    elif options.command == 'stop': stop(options.target_uid)
    elif options.command == 'uninstall': uninstall(options.target_uid)
    elif options.command == 'status': status()
    else:
        print('Plan only: preserve admin rights; 23:00–08:00 Moscow; one free 15-minute extension per night.')
        print('An Authenticator code fully stops protection until explicit activation. Control test needs no pairing.')
        print('No services, power changes, or keyboard filters started.')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print('NightLock:', str(error), file=sys.stderr)
        sys.exit(1)
