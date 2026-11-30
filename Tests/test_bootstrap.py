from contextlib import ExitStack, redirect_stderr, redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock

import core
import manage

bootstrap_spec = importlib.util.spec_from_file_location('bootstrap', Path(__file__).resolve().parents[1] / 'packaging/bootstrap.py')
bootstrap = importlib.util.module_from_spec(bootstrap_spec)
bootstrap_spec.loader.exec_module(bootstrap)


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.folder = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.bundle = self.folder / 'stage/NightLock.app'
        self.public = self.folder / 'Applications/NightLock.app'
        self.support = self.folder / 'support'
        self.internal = self.support / 'NightLock.app'
        self.state = self.folder / 'private'
        self.config = self.support / 'config.json'
        self.marker = self.support / 'runtime.json'
        self.agent = self.folder / 'agent.plist'
        self.service = self.folder / 'service.plist'
        self.rollback = self.folder / 'rollback.plist'
        self.make_app(self.bundle, '2.1.29', 'a')
        self.bundle.parent.chmod(0o700)
        self.make_app(self.public, '2.1.29', 'a')
        service = self.bundle / 'Contents/Resources/Service'
        python = service / 'python/bin/python3'
        python.parent.mkdir(parents=True)
        python.write_text('standalone runtime fixture')
        python.chmod(0o755)
        for name in ('bootstrap.py', 'core.py', 'daemon.py', 'manage.py', 'runtime.py', 'schedule_plan.py'):
            (service / name).write_text('new service code')

        stack.enter_context(mock.patch.multiple(core, INSTALL=self.support, APP=self.internal,
            BINARY=self.internal / 'Contents/MacOS/NightLock', CONFIG=self.config, RUNTIME=self.marker,
            PYTHON=self.support / 'python/bin/python3', STATE_DIR=self.state))
        stack.enter_context(mock.patch.multiple(manage, PUBLIC_APP=self.public, AGENT_PLIST=self.agent,
            SERVICE_PLIST=self.service, ROLLBACK_PLIST=self.rollback))
        read_secure = core.read_secure
        stack.enter_context(mock.patch.object(core, 'read_secure', side_effect=lambda path, private=False:
            read_secure(path, private=private, owner=os.geteuid())))
        stack.enter_context(mock.patch.object(manage, 'require_root'))
        stack.enter_context(mock.patch.object(manage.os, 'chown'))
        stack.enter_context(mock.patch.object(manage.pwd, 'getpwuid'))
        stack.enter_context(mock.patch.object(manage.runtime, 'console_uid', return_value=501))
        stack.enter_context(mock.patch.object(manage.runtime, 'stop_jobs'))
        self.loaded = stack.enter_context(mock.patch.object(manage, 'loaded', return_value=False))
        stack.enter_context(mock.patch.object(manage, 'call', side_effect=self.call))

    def make_app(self, app, version, cdhash, identifier='local.nightlock.app'):
        plist = app / 'Contents/Info.plist'
        plist.parent.mkdir(parents=True)
        plist.write_bytes(plistlib.dumps(dict(CFBundleIdentifier=identifier,
            CFBundleExecutable='NightLock', CFBundleVersion=version)))
        binary = app / 'Contents/MacOS/NightLock'
        binary.parent.mkdir()
        binary.write_text(cdhash * 40)
        binary.chmod(0o755)

    def call(self, args, check=True):
        stderr = b''
        if '--display' in args:
            binary = Path(args[-1]) / 'Contents/MacOS/NightLock'
            stderr = b'CDHash=' + binary.read_bytes() + b'\n'
        return subprocess.CompletedProcess(args, 0, b'', stderr)

    def legacy_installation(self, uid=501):
        self.make_app(self.internal, '2.1.28', 'b')
        self.state.mkdir(mode=0o700)
        self.secret = self.state / 'secret.json'
        core.atomic_json(self.secret, {'secret': 'paired previously'})
        core.atomic_json(self.state / 'state.json', dict(core.default_state(), lastCounter=723, usedNight='night'))
        core.atomic_json(self.config, dict(core.default_config(uid), startMinute=1320, scheduleConfigured=True), 0o644)
        core.atomic_json(self.marker, dict(paused=True, reason='user_stop'), 0o644)
        self.agent.touch()
        self.service.touch()

    def run_setup(self, uid='501'):
        output = io.StringIO()
        with mock.patch.object(bootstrap, 'SOURCE_APP', self.bundle), redirect_stdout(output), \
             redirect_stderr(io.StringIO()):
            status = bootstrap.main([uid])
        return status, json.loads(output.getvalue())

    def test_first_install_stays_paused_with_an_independent_executable_service(self):
        original_umask = os.umask(0o077)
        try:
            self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'installed'}))
        finally:
            os.umask(original_umask)
        self.assertEqual(self.support.stat().st_mode & 0o777, 0o755)
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o700)
        self.assertIs(json.loads(self.marker.read_text())['paused'], True)
        self.assertIs(json.loads((self.state / 'state.json').read_text())['paused'], True)
        self.assertTrue(os.access(core.PYTHON, os.X_OK))
        embedded = self.internal / 'Contents/Resources/Service/python/bin/python3'
        self.assertTrue(os.access(embedded, os.X_OK))
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'current'}))

    def test_updates_paused_legacy_install_without_losing_pairing_or_schedule(self):
        self.legacy_installation()
        private_before = [(self.state / 'state.json').read_bytes(), self.secret.read_bytes()]
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'updated'}))
        self.assertEqual([(self.state / 'state.json').read_bytes(), self.secret.read_bytes()], private_before)
        self.assertEqual(json.loads(self.config.read_text())['startMinute'], 1320)
        self.assertEqual(json.loads(self.marker.read_text()), {'paused': True, 'reason': 'user_stop'})
        self.assertEqual(core.BINARY.read_text(), 'a' * 40)

    def test_loaded_job_refuses_new_release_without_touching_installed_code(self):
        self.legacy_installation()
        self.loaded.side_effect = lambda job: job == 'system/' + core.SERVICE
        self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'pause_required'}))
        self.assertEqual(core.BINARY.read_text(), 'b' * 40)

    def test_private_armed_state_refuses_update_even_when_jobs_are_unloaded(self):
        self.legacy_installation()
        core.atomic_json(self.state / 'state.json', dict(core.default_state(), paused=False))
        self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'pause_required'}))

    def test_wrong_account_preserves_existing_installation(self):
        self.legacy_installation(uid=502)
        self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'wrong_target'}))
        self.assertEqual(core.BINARY.read_text(), 'b' * 40)

    def test_staged_copy_must_match_public_app(self):
        (self.public / 'Contents/MacOS/NightLock').write_text('b' * 40)
        self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'setup_failed'}))
        self.assertFalse(self.support.exists())

    def test_refuses_foreign_bundle_identifier(self):
        path = self.bundle / 'Contents/Info.plist'
        info = plistlib.loads(path.read_bytes())
        path.write_bytes(plistlib.dumps(dict(info, CFBundleIdentifier='com.example.unrelated')))
        self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'setup_failed'}))
        self.assertFalse(self.support.exists())

    def test_setup_lock_rejects_another_setup_operation(self):
        with bootstrap.manage.setup_lock():
            self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'setup_busy'}))
        self.assertFalse(self.support.exists())

    def test_update_recovers_previous_install_after_an_interrupted_swap(self):
        self.legacy_installation()
        self.support.rename(self.folder / '.nightlock-previous')
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'updated'}))
        self.assertEqual(json.loads(self.config.read_text())['startMinute'], 1320)

    def test_setup_repairs_an_interrupted_install_with_missing_launch_definitions(self):
        self.legacy_installation()
        self.agent.unlink()
        self.service.unlink()
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'updated'}))
        self.assertEqual(plistlib.loads(self.agent.read_bytes())['ProgramArguments'][0], str(core.BINARY))
        self.assertEqual(plistlib.loads(self.service.read_bytes())['ProgramArguments'][0], str(core.PYTHON))

    def test_setup_does_not_report_current_when_the_paused_record_is_missing(self):
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'installed'}))
        (self.state / 'state.json').unlink()
        self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'setup_failed'}))

    def test_setup_publishes_files_after_an_interrupted_first_install(self):
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'installed'}))
        self.support.chmod(0o700)
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'updated'}))
        self.assertEqual(self.support.stat().st_mode & 0o777, 0o755)

    def test_failed_first_install_cleans_its_partial_state_for_retry(self):
        original = manage.write_plist

        def fail_service(path, value):
            if path == self.service:
                raise OSError('simulated launch definition write failure')
            original(path, value)

        with mock.patch.object(manage, 'write_plist', side_effect=fail_service):
            self.assertEqual(self.run_setup(), (1, {'ok': False, 'error': 'setup_failed'}))
        self.assertFalse(any(path.exists() for path in (self.agent, self.service, self.support, self.state)))
        self.assertEqual(self.run_setup(), (0, {'ok': True, 'action': 'installed'}))


if __name__ == '__main__':
    unittest.main()
