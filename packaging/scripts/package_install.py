"""Install or update a paused NightLock installation from Installer resources."""

import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import core
import manage

PUBLIC_APP = Path('/Applications/NightLock.app')
SOURCE_APP = manage.PROJECT / 'build/NightLock.app'


def bundle_version(app):
    if app.is_symlink():
        raise ValueError(f'Move the symbolic link at {app} before installing NightLock.')
    with (app / 'Contents/Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    if info.get('CFBundleIdentifier') != 'local.nightlock.app':
        raise ValueError(f'Move the existing application at {app} before installing NightLock.')
    version = info.get('CFBundleVersion', '')
    if not isinstance(version, str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', version):
        raise ValueError(f'Invalid NightLock bundle version at {app}.')
    return tuple(int(part) for part in (version + '.0.0').split('.')[:3])


def verified_code_hash(app):
    manage.call(['/usr/bin/codesign', '--verify', '--strict', str(app)])
    result = manage.call(['/usr/bin/codesign', '--display', '--verbose=4', str(app)])
    match = re.search(rb'^CDHash=([0-9a-f]+)$', result.stderr, re.MULTILINE)
    if not match:
        raise ValueError(f'Unable to verify NightLock code identity at {app}.')
    return match.group(1)


def assert_jobs_absent(uid):
    jobs = (
        'system/' + core.SERVICE, 'system/' + core.ROLLBACK,
        f'user/{uid}/{core.AGENT}', f'gui/{uid}/{core.AGENT}',
    )
    if any(manage.loaded(job) for job in jobs):
        raise ValueError('Stop NightLock protection and any running test before installing.')


def paused_target_uid():
    uid = manage.config()['targetUID']
    if type(uid) is not int or uid < 500:
        raise ValueError('Invalid NightLock target UID.')
    marker = json.loads(core.read_secure(core.RUNTIME))
    state = json.loads(core.read_secure(core.STATE_DIR / 'state.json', private=True))
    if marker.get('paused') is not True or state.get('paused') is not True:
        raise ValueError('Stop NightLock protection and any running test before installing.')
    assert_jobs_absent(uid)
    return uid


def choose_installation():
    paths = (core.INSTALL, core.STATE_DIR, manage.AGENT_PLIST, manage.SERVICE_PLIST,
             manage.ROLLBACK_PLIST)
    if any(os.path.lexists(path) for path in paths):
        if not all(path.is_dir() and not path.is_symlink() for path in (core.INSTALL, core.STATE_DIR, core.APP)):
            raise ValueError('NightLock installation is incomplete. Repair it before updating.')
        if not all(path.is_file() and not path.is_symlink() for path in (manage.AGENT_PLIST, manage.SERVICE_PLIST)):
            raise ValueError('NightLock launch definitions are incomplete. Repair the installation before updating.')
        return 'update', paused_target_uid()

    uid = Path('/dev/console').stat().st_uid
    if uid < 500:
        raise ValueError('Sign in to the macOS account NightLock should protect and rerun this installer.')
    pwd.getpwuid(uid)
    assert_jobs_absent(uid)
    return 'install', uid


def main(phase, target):
    if Path(target).resolve() != Path('/'):
        raise ValueError('NightLock must be installed on the currently running macOS system.')
    mode, uid = choose_installation()
    version = bundle_version(SOURCE_APP)
    source_hash = verified_code_hash(SOURCE_APP)
    if mode == 'update' and bundle_version(core.APP) > version:
        raise ValueError('A newer release of NightLock is already installed.')
    if os.path.lexists(PUBLIC_APP) and bundle_version(PUBLIC_APP) > version:
        raise ValueError('A newer release of NightLock is already in Applications.')
    if phase == 'postinstall':
        if verified_code_hash(PUBLIC_APP) != source_hash:
            raise ValueError('The installed NightLock app does not match the package.')
        if mode == 'update':
            try:
                with manage.runtime.pairing_lock():
                    paused_target_uid()
                    manage.update()
            except BlockingIOError as error:
                raise ValueError('Finish the current NightLock operation and rerun the installer.') from error
        else:
            manage.install(uid)


if __name__ == '__main__':
    try:
        main(*sys.argv[1:])
    except (KeyError, OSError, RuntimeError, ValueError) as error:
        print(f'NightLock Installer: {error}', file=sys.stderr)
        sys.exit(1)
