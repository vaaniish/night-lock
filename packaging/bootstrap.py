"""Set up NightLock from a verified, root-private copy of the running app."""

from contextlib import redirect_stdout
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import shutil
import stat
import subprocess
import sys

SOURCE_DIR = Path(__file__).resolve().parent
SOURCE_APP = SOURCE_DIR.parents[2]
sys.path.insert(0, str(SOURCE_DIR))
import core
import manage


class SetupRefused(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def bundle_version(app, *, owner=None):
    info = manage.app_info(app, owner=owner)
    version = info.get('CFBundleVersion')
    if not isinstance(version, str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', version):
        raise ValueError(f'Invalid NightLock bundle version at {app}.')
    return tuple(int(part) for part in (version + '.0.0').split('.')[:3])


def verified_hash(app):
    manage.verify_app(app)
    result = manage.call(['/usr/bin/codesign', '--display', '--verbose=4', str(app)])
    match = re.search(rb'^CDHash=([0-9a-f]{40})$', result.stderr, re.MULTILINE)
    if not match:
        raise ValueError(f'Unable to verify NightLock code identity at {app}.')
    return match.group(1)


def validate_source(uid):
    app = SOURCE_APP
    stage = app.parent.lstat()
    if not stat.S_ISDIR(stage.st_mode) or stage.st_uid != os.geteuid() or stage.st_mode & 0o077:
        raise ValueError('NightLock needs a private staging directory.')
    version = bundle_version(app, owner=uid)
    for path in app.rglob('*'):
        mode = path.lstat().st_mode
        if stat.S_ISLNK(mode):
            if path.readlink().is_absolute() or not path.resolve(strict=True).is_relative_to(app):
                raise ValueError(f'Unsafe symbolic link in NightLock app at {path}.')
        elif not (stat.S_ISDIR(mode) or stat.S_ISREG(mode)):
            raise ValueError(f'Unexpected file in NightLock app at {path}.')
    public = manage.PUBLIC_APP
    bundle_version(public, owner=uid)
    cdhash = verified_hash(app)
    if verified_hash(public) != cdhash:
        raise ValueError('The NightLock app in Applications changed during setup.')
    return version, cdhash


def read_record(path, *, private=False):
    value = json.loads(core.read_secure(path, private=private))
    if not isinstance(value, dict):
        raise ValueError(f'Invalid NightLock record at {path}.')
    return value


def check_stopped(uid, *records):
    labels = ('system/' + core.SERVICE, 'system/' + core.ROLLBACK,
              f'user/{uid}/{core.AGENT}', f'gui/{uid}/{core.AGENT}')
    if any(record.get('paused') is not True for record in records) or any(manage.loaded(label) for label in labels):
        raise SetupRefused('pause_required', 'Stop NightLock protection and any running test before setup.')


def setup(uid):
    manage.require_root()
    if uid < 500 or uid != manage.runtime.console_uid():
        raise SetupRefused('wrong_target', 'Sign in to the macOS account NightLock should protect.')
    pwd.getpwuid(uid)
    with manage.setup_lock():
        version, source_hash = validate_source(uid)
        previous = manage.previous_installation()
        has_previous = manage.installed_component(previous, stat.S_IFDIR)
        has_support = manage.installed_component(core.INSTALL, stat.S_IFDIR)
        has_state = manage.installed_component(core.STATE_DIR, stat.S_IFDIR)
        has_agent = manage.installed_component(manage.AGENT_PLIST, stat.S_IFREG)
        has_service = manage.installed_component(manage.SERVICE_PLIST, stat.S_IFREG)
        has_rollback = manage.installed_component(manage.ROLLBACK_PLIST, stat.S_IFREG)
        if not any((has_support, has_previous, has_state, has_agent, has_service, has_rollback)):
            check_stopped(uid)
            manage.install(uid, bundle=SOURCE_APP)
            return 'installed'

        if not ((has_support or has_previous) and has_state) or core.STATE_DIR.lstat().st_mode & 0o077:
            raise ValueError('NightLock installation is incomplete. Its existing data was kept.')

        with manage.runtime.pairing_lock():
            directory = core.INSTALL if has_support else previous
            config = read_record(directory / 'config.json')
            core.validate_config(config)
            if config['targetUID'] != uid:
                raise SetupRefused('wrong_target', 'NightLock is set up for a different macOS account.')
            marker = read_record(directory / 'runtime.json')
            state = read_record(core.STATE_DIR / 'state.json', private=True)

            internal_app = directory / 'NightLock.app'
            identical = False
            if manage.installed_component(internal_app, stat.S_IFDIR):
                if bundle_version(internal_app) > version:
                    raise ValueError('A newer NightLock release is already installed.')
                try:
                    identical = verified_hash(internal_app) == source_hash
                except RuntimeError:
                    # A paused helper with a damaged seal can be replaced using the staged release.
                    pass
            complete = has_agent and has_service and all(
                manage.installed_component(directory / name, stat.S_IFREG) for name in manage.SERVICE_FILES)
            python = directory / 'python/bin/python3'
            runtime_ready = (python.is_file() and os.access(python, os.X_OK)
                             and python.resolve().is_relative_to(directory.resolve()))
            published = directory.lstat().st_mode & 0o005 == 0o005
            if identical and complete and runtime_ready and published and not has_previous:
                return 'current'

            check_stopped(uid, marker, state)
            if has_previous:
                if not has_support:
                    previous.rename(core.INSTALL)
                else:
                    # The prior update finished swapping code but may have stopped before updating launchd.
                    manage.write_plist(manage.SERVICE_PLIST, manage.service_plist())
                    shutil.rmtree(previous)
            manage.update(bundle=SOURCE_APP)
            return 'updated'


def main(args):
    try:
        if len(args) != 1 or not re.fullmatch(r'[0-9]{1,10}', args[0]):
            raise SetupRefused('wrong_target', 'NightLock setup needs the signed-in macOS user’s ID.')
        with redirect_stdout(sys.stderr):
            action = setup(int(args[0]))
    except SetupRefused as error:
        print(str(error), file=sys.stderr)
        print(json.dumps(dict(ok=False, error=error.code)))
        return 1
    except BlockingIOError:
        print(json.dumps(dict(ok=False, error='setup_busy')))
        return 1
    except (OSError, ValueError, RuntimeError, KeyError, TypeError, plistlib.InvalidFileException,
            subprocess.SubprocessError, SystemExit) as error:
        print(f'NightLock setup: {error}', file=sys.stderr)
        print(json.dumps(dict(ok=False, error='setup_failed')))
        return 1
    print(json.dumps(dict(ok=True, action=action)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
