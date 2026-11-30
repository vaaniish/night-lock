from contextlib import ExitStack, contextmanager, redirect_stdout
import base64
from datetime import datetime
import hashlib
import io
from pathlib import Path
import json
import os
import plistlib
import socket
import subprocess
import tempfile
import threading
import unittest
from unittest import mock
from zoneinfo import ZoneInfo

import core
import manage
import runtime
import schedule_plan


class PairingTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        folder = Path(self.stack.enter_context(tempfile.TemporaryDirectory()))
        self.secret_file = folder / 'secret.json'
        self.state_file = folder / 'state.json'
        self.marker = folder / 'runtime.json'
        self.pairing_status = folder / 'pairing.json'
        self.state = dict(core.default_state(), usedNight='current-night', failures=[42])
        core.atomic_json(self.state_file, self.state)
        core.atomic_json(self.marker, {'paused': True})
        secure_read = core.read_secure
        self.stack.enter_context(mock.patch.object(core, 'read_secure', side_effect=lambda path, private=False, owner=0:
            secure_read(path, private=private, owner=os.geteuid())))
        self.stack.enter_context(mock.patch.object(core, 'STATE_DIR', folder))
        self.stack.enter_context(mock.patch.object(core, 'RUNTIME', self.marker))
        self.require_root = self.stack.enter_context(mock.patch.object(manage, 'require_root'))
        self.loaded = self.stack.enter_context(mock.patch.object(manage, 'loaded', return_value=False))
        raw = b'test secret for pair'
        self.encoded_secret = base64.b32encode(raw).decode()
        self.counter = 20_000
        self.code = core.totp(raw, self.counter)
        self.stack.enter_context(mock.patch.object(manage.time, 'time', return_value=self.counter * 30 + 10))
        self.stack.enter_context(mock.patch.object(manage.secrets, 'token_bytes', return_value=raw))
        self.child = self.stack.enter_context(mock.patch.object(manage.subprocess, 'run',
            return_value=subprocess.CompletedProcess([], 0, stdout=(self.code + '\n').encode())))

    def test_gui_pair_passes_qr_and_collects_code_using_private_pipes(self):
        output = io.StringIO()
        with redirect_stdout(output), mock.patch.object(manage.getpass, 'getpass') as prompt:
            manage.pair(gui=True, language='fr')
        self.require_root.assert_called_once_with()
        prompt.assert_not_called()
        self.assertEqual(self.child.call_args.args[0], [str(core.BINARY), '--pairing-qr-confirm', 'fr'])
        kwargs = self.child.call_args.kwargs
        self.assertIn(b'otpauth://totp/', kwargs['input'])
        self.assertIn(self.encoded_secret.encode(), kwargs['input'])
        self.assertEqual(kwargs['stdout'], subprocess.PIPE)
        self.assertEqual(kwargs['stderr'], subprocess.DEVNULL)
        self.assertEqual(output.getvalue(), 'pair_success\n')
        self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.encoded_secret})
        self.assertEqual(json.loads(self.pairing_status.read_bytes()), {'paired': True})
        self.assertEqual(self.pairing_status.stat().st_mode & 0o777, 0o644)
        self.assertEqual(json.loads(self.state_file.read_bytes()),
            dict(self.state, lastCounter=self.counter, failures=[]))
        self.assertEqual(self.secret_file.stat().st_mode & 0o777, 0o600)

    def test_cli_pair_keeps_terminal_confirmation(self):
        with redirect_stdout(io.StringIO()), mock.patch.object(manage.getpass, 'getpass', return_value=self.code) as prompt:
            manage.pair()
        self.assertEqual(self.child.call_args.args[0], [str(core.BINARY), '--pairing-qr'])
        prompt.assert_called_once()
        self.assertTrue(self.secret_file.exists())

    def test_cancel_or_bad_code_never_stores_a_key(self):
        bad_code = ('0' if self.code[0] != '0' else '1') + self.code[1:]
        for result, error in ((subprocess.CompletedProcess([], 3, stdout=b''), 'pair_cancelled'),
                              (subprocess.CompletedProcess([], 0, stdout=bad_code.encode()), 'pair_invalid_code'),
                              (subprocess.CompletedProcess([], 1, stdout=b''), 'pair_window_failed')):
            with self.subTest(error=error):
                self.child.return_value = result
                with self.assertRaisesRegex(SystemExit, '^' + error + '$'):
                    manage.pair(gui=True)
                self.assertFalse(self.secret_file.exists())
                self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_existing_key_is_never_displayed_or_replaced(self):
        core.atomic_json(self.secret_file, {'secret': 'existing'})
        with self.assertRaisesRegex(SystemExit, '^pair_already_configured$'):
            manage.pair(gui=True)
        self.child.assert_not_called()
        self.assertEqual(self.secret_file.read_bytes(), b'{"secret": "existing"}')

    def test_activation_before_or_during_pair_prevents_saving(self):
        core.atomic_json(self.marker, {'paused': False})
        with mock.patch.object(manage.time, 'sleep') as sleep:
            with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                manage.pair(gui=True)
        sleep.assert_not_called()
        self.child.assert_not_called()
        core.atomic_json(self.marker, {'paused': True})
        self.loaded.side_effect = [False, True]
        with self.assertRaisesRegex(SystemExit, '^pair_active$'):
            manage.pair(gui=True)
        self.child.assert_called_once()
        self.assertFalse(self.secret_file.exists())

    def test_gui_pair_waits_briefly_for_just_stopped_test(self):
        self.loaded.side_effect = [True, False, False]
        with redirect_stdout(io.StringIO()), mock.patch.object(manage.time, 'sleep') as sleep:
            manage.pair(gui=True)
        sleep.assert_called_once_with(0.1)
        self.assertTrue(self.secret_file.exists())

    def test_second_pairing_cannot_start_while_one_is_pending(self):
        with manage.pairing_lock(gui=True):
            with self.assertRaisesRegex(SystemExit, '^pair_busy$'):
                manage.pair(gui=True)
        self.child.assert_not_called()

    def test_failed_replay_counter_write_cannot_commit_key(self):
        with mock.patch.object(core, 'atomic_json', side_effect=OSError('mock write failure')) as write:
            with self.assertRaises(OSError):
                manage.pair(gui=True)
        self.assertEqual(write.call_args.args[0], self.state_file)
        write.assert_called_once()
        self.assertFalse(self.secret_file.exists())

    def test_status_write_failure_does_not_leave_an_outdated_menu_state(self):
        core.atomic_json(self.pairing_status, {'paired': False}, 0o644)
        write = core.atomic_json

        def fail_status_write(path, *args, **kwargs):
            if path == self.pairing_status:
                raise OSError('simulated status write failure')
            return write(path, *args, **kwargs)

        with mock.patch.object(core, 'atomic_json', side_effect=fail_status_write), \
             self.assertLogs(level='WARNING'), redirect_stdout(io.StringIO()):
            manage.pair(gui=True)
        self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.encoded_secret})
        self.assertFalse(self.pairing_status.exists())

    inline_secret = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'
    inline_code = '287082'

    def inline_request(self):
        directory = self.state_file.parent / 'request'
        directory.mkdir(mode=0o700, exist_ok=True)
        request = directory / 'pair.json'
        core.atomic_json(request, dict(secret=self.inline_secret, code=self.inline_code))
        return request

    def run_inline_pairing(self, request, target_uid=None, value=None):
        config_file = self.state_file.parent / 'config.json'
        if value is None:
            value = core.default_config(os.geteuid() if target_uid is None else target_uid)
        core.atomic_json(config_file, value)
        output = io.StringIO()
        arguments = ['manage.py', 'pair-inline', '--request-file', str(request)]
        with mock.patch.object(core, 'CONFIG', config_file), redirect_stdout(output), \
             mock.patch.object(manage.time, 'time', return_value=60), \
             mock.patch.object(manage.sys, 'argv', arguments):
            manage.main()
        return output.getvalue()

    def removal_request(self, code):
        directory = self.state_file.parent / 'request'
        directory.mkdir(mode=0o700, exist_ok=True)
        request = directory / 'remove.json'
        core.atomic_json(request, dict(code=code))
        return request

    def run_unpair(self, request, value=None):
        config_file = self.state_file.parent / 'config.json'
        core.atomic_json(config_file, core.default_config(os.geteuid()) if value is None else value)
        output = io.StringIO()
        with mock.patch.object(core, 'CONFIG', config_file), redirect_stdout(output), \
             mock.patch.object(manage.time, 'time', return_value=60), \
             mock.patch.object(manage.sys, 'argv', ['manage.py', 'unpair', '--request-file', str(request)]):
            manage.main()
        return output.getvalue()

    @property
    def removal_code(self):
        return core.totp(base64.b32decode(self.encoded_secret), 2)

    @contextmanager
    def armed_pairing(self, mode='production', secret=None):
        value = dict(core.default_config(os.geteuid()), timeZone='UTC', generation='armed-pairing',
                     startMinute=60, endMinute=120, scheduleConfigured=True,
                     mode=mode, testUntil=0 if mode == 'production' else 120)
        self.state.update(paused=False, reason='activated')
        core.atomic_json(self.state_file, self.state)
        config_file = self.state_file.parent / 'config.json'
        core.atomic_json(config_file, value)
        runtime.public_state(value, False)
        if secret is not None:
            core.atomic_json(self.secret_file, {'secret': base64.b32encode(secret).decode('ascii')})
        policy = core.Policy(value.copy(), secret=secret, state=self.state,
                             save=lambda state: core.atomic_json(self.state_file, state))
        controller = runtime.Controller(policy, publish=lambda: None, finish=lambda: None)
        with tempfile.TemporaryDirectory(prefix='nlp-') as socket_dir:
            path = str(Path(socket_dir) / 'socket')
            with mock.patch.object(core, 'SOCKET', path), mock.patch.object(core, 'CONFIG', config_file), \
                 mock.patch.object(runtime.time, 'time', return_value=60), \
                 runtime.Server(path, controller) as server:
                thread = threading.Thread(target=server.serve_forever,
                                          kwargs={'poll_interval': 0.01}, daemon=True)
                thread.start()
                try:
                    yield value
                finally:
                    server.shutdown()
                    thread.join(timeout=2)

    def daemon_request(self, **data):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(2)
            connection.connect(core.SOCKET)
            connection.sendall(json.dumps(data).encode() + b'\n')
            with connection.makefile('rb') as stream:
                return json.loads(stream.readline())

    def test_inline_pair_reaches_the_live_daemon_without_pausing_production(self):
        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0):
            self.assertFalse(self.daemon_request(command='status')['paired'])
            self.assertEqual(self.run_inline_pairing(self.inline_request(), value=value), 'pair_success\n')
            status = self.daemon_request(command='status')
            self.assertTrue(status['paired'])
            self.assertEqual(status['mode'], 'production')
            self.assertFalse(status['paused'])
            self.assertFalse(status['blocked'])
            self.assertEqual(self.daemon_request(command='redeem', code=self.inline_code)['error'],
                             'invalid_or_used_code')
            self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.inline_secret})
            self.assertEqual(self.secret_file.stat().st_mode & 0o777, 0o600)
            self.assertEqual(json.loads(self.state_file.read_bytes())['lastCounter'], 1)
            self.assertFalse(json.loads(self.marker.read_bytes())['paused'])

    def test_inline_pair_refuses_nonroot_socket_peers(self):
        if os.geteuid() == 0:
            self.skipTest('Requires a normal local UID for peer-credential simulation')
        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=os.geteuid()):
            for command in ('pair_inline', 'unpair'):
                result = self.daemon_request(command=command, targetUID=value['targetUID'],
                                             generation=value['generation'], secret=self.inline_secret,
                                             code=self.inline_code, replace=True)
                self.assertEqual(result, {'ok': False, 'error': 'untrusted_client'})
            self.assertFalse(self.secret_file.exists())

    def test_inline_pair_does_not_send_a_secret_to_a_nonroot_service(self):
        def credentials(connection):
            return 0 if connection.getsockname() == core.SOCKET else os.geteuid()

        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', side_effect=credentials):
            with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
                self.run_inline_pairing(self.inline_request(), value=value)
            self.assertFalse(self.secret_file.exists())

    def test_inline_pair_rechecks_schedule_after_admin_auth_and_daemon_reload_delay(self):
        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0):
            self.assertFalse(self.daemon_request(command='status')['blocked'])
            value.update(startMinute=0)
            with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                self.run_inline_pairing(self.inline_request(), value=value)
            self.assertTrue(self.daemon_request(command='status')['blocked'])
            self.assertFalse(self.secret_file.exists())
            self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_inline_pair_refuses_an_unblocked_control_test(self):
        with self.armed_pairing('control') as value, mock.patch.object(runtime, 'peer_uid', return_value=0):
            self.assertFalse(self.daemon_request(command='status')['blocked'])
            with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                self.run_inline_pairing(self.inline_request(), value=value)
            result = self.daemon_request(command='pair_inline', targetUID=value['targetUID'],
                                         generation=value['generation'], secret=self.inline_secret,
                                         code=self.inline_code)
            self.assertEqual(result, {'ok': False, 'error': 'pair_active'})
            self.assertFalse(self.secret_file.exists())

    def test_armed_inline_pair_shares_the_administrative_pairing_lock(self):
        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0):
            request = self.inline_request()
            with manage.pairing_lock(gui=True), self.assertRaisesRegex(SystemExit, '^pair_busy$'):
                self.run_inline_pairing(request, value=value)
            self.assertFalse(self.secret_file.exists())
            self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_administrator_stop_publishes_pause_without_overwriting_concurrent_pairing_state(self):
        with self.armed_pairing() as value, runtime.pairing_lock(), \
             mock.patch.object(runtime, 'stop_jobs'), mock.patch.object(manage.time, 'sleep'), \
             redirect_stdout(io.StringIO()):
            manage.stop(value['targetUID'])
            self.assertTrue(json.loads(self.marker.read_bytes())['paused'])
            self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_armed_inline_pair_preserves_the_existing_key_and_replay_state(self):
        existing_key = {'secret': 'DZXTAQRVAYMGDJLDU5KS6TDNYPJ55AYD'}
        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0):
            core.atomic_json(self.secret_file, existing_key)
            with self.assertRaisesRegex(SystemExit, '^pair_already_configured$'):
                self.run_inline_pairing(self.inline_request(), value=value)
            self.assertEqual(json.loads(self.secret_file.read_bytes()), existing_key)
            self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_armed_inline_pair_cannot_replace_a_key_created_during_commit(self):
        existing_key = {'secret': 'DZXTAQRVAYMGDJLDU5KS6TDNYPJ55AYD'}
        write = core.atomic_json

        def create_before_key_write(path, *args, **kwargs):
            if path == self.secret_file:
                write(path, existing_key)
            return write(path, *args, **kwargs)

        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0), \
             mock.patch.object(core, 'atomic_json', side_effect=create_before_key_write):
            with self.assertRaisesRegex(SystemExit, '^pair_already_configured$'):
                self.run_inline_pairing(self.inline_request(), value=value)
            self.assertEqual(json.loads(self.secret_file.read_bytes()), existing_key)

    def test_armed_inline_pair_leaves_key_unset_after_failed_counter_write(self):
        write = core.atomic_json

        def fail_state_write(path, *args, **kwargs):
            if path == self.state_file:
                raise OSError('simulated disk error before saving the replay counter')
            return write(path, *args, **kwargs)

        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0), \
             mock.patch.object(core, 'atomic_json', side_effect=fail_state_write):
            with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
                self.run_inline_pairing(self.inline_request(), value=value)
            self.assertFalse(self.daemon_request(command='status')['paired'])
            self.assertFalse(self.secret_file.exists())
            self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_armed_inline_pair_adopts_a_visible_key_after_a_directory_sync_error(self):
        write = core.atomic_json

        def fail_key_directory_sync(path, *args, **kwargs):
            write(path, *args, **kwargs)
            if path == self.secret_file:
                raise OSError('simulated disk error after making the key visible')

        with self.armed_pairing() as value, mock.patch.object(runtime, 'peer_uid', return_value=0), \
             mock.patch.object(core, 'atomic_json', side_effect=fail_key_directory_sync):
            self.assertEqual(self.run_inline_pairing(self.inline_request(), value=value), 'pair_success\n')
            self.assertTrue(self.daemon_request(command='status')['paired'])
            self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.inline_secret})
            self.assertEqual(json.loads(self.state_file.read_bytes())['lastCounter'], 1)

    def test_inline_pair_commits_the_qr_secret_and_consumes_the_confirmation_code(self):
        self.assertEqual(self.run_inline_pairing(self.inline_request()), 'pair_success\n')
        self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.inline_secret})
        self.assertEqual(self.secret_file.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(self.state_file.read_bytes()), dict(self.state, lastCounter=1, failures=[]))
        self.child.assert_not_called()

    def test_inline_pair_rejects_malformed_request_and_incorrect_code(self):
        request = self.inline_request()
        for payload, error in (
            (b'{', 'pair_window_failed'),
            (b'{"secret":"MZXW6===","code":"000000"}', 'pair_window_failed'),
            (json.dumps(dict(secret=self.inline_secret, code='000000')).encode(), 'pair_invalid_code'),
        ):
            with self.subTest(error=error, payload=payload):
                request.write_bytes(payload)
                with self.assertRaisesRegex(SystemExit, '^' + error + '$'):
                    self.run_inline_pairing(request)
                self.assertFalse(self.secret_file.exists())
                self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_inline_pair_reads_only_private_files_owned_by_the_target_user(self):
        request = self.inline_request()
        request.chmod(0o644)
        with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
            self.run_inline_pairing(request)
        request.chmod(0o600)
        request.parent.chmod(0o755)
        with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
            self.run_inline_pairing(request)
        request.parent.chmod(0o700)
        symlink = request.with_name('link')
        symlink.symlink_to(request)
        fifo = request.with_name('fifo')
        os.mkfifo(fifo, 0o600)
        for invalid_request in (symlink, fifo):
            with self.subTest(request=invalid_request.name):
                with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
                    self.run_inline_pairing(invalid_request)
        with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
            self.run_inline_pairing(request, target_uid=os.geteuid() + 1)
        self.assertFalse(self.secret_file.exists())
        self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_inline_pair_preserves_the_existing_secret_and_replay_counter(self):
        core.atomic_json(self.secret_file, {'secret': 'existing'})
        with self.assertRaisesRegex(SystemExit, '^pair_already_configured$'):
            self.run_inline_pairing(self.inline_request())
        self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': 'existing'})
        self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)

    def test_removal_rejects_incorrect_code_and_allows_connecting_a_new_key_after_success(self):
        original = {'secret': self.encoded_secret}
        core.atomic_json(self.secret_file, original)
        expired_code = core.totp(base64.b32decode(self.encoded_secret), 0)
        for invalid_code in ('000000', expired_code):
            with self.assertRaisesRegex(SystemExit, '^pair_invalid_code$'):
                self.run_unpair(self.removal_request(invalid_code))
        self.assertEqual(json.loads(self.secret_file.read_bytes()), original)
        self.assertEqual(json.loads(self.state_file.read_bytes())['failures'], [42, 60, 60])
        self.assertEqual(self.run_unpair(self.removal_request(self.removal_code)), 'pair_removed\n')
        self.assertFalse(self.secret_file.exists())
        self.assertEqual(json.loads(self.pairing_status.read_bytes()), {'paired': False})
        self.assertEqual(self.run_inline_pairing(self.inline_request()), 'pair_success\n')
        self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.inline_secret})
        self.assertEqual(json.loads(self.pairing_status.read_bytes()), {'paired': True})

    def test_removal_rejects_previously_used_codes_on_older_and_newer_pairings(self):
        for fields in ({}, {'confirmationCounter': 1}):
            with self.subTest(fields=fields):
                original = {'secret': self.encoded_secret, **fields}
                core.atomic_json(self.secret_file, original)
                state = dict(self.state, lastCounter=2,
                             counterKeyID=hashlib.sha256(base64.b32decode(self.encoded_secret)).hexdigest())
                core.atomic_json(self.state_file, state)
                with self.assertRaisesRegex(SystemExit, '^pair_invalid_code$'):
                    self.run_unpair(self.removal_request(self.removal_code))
                self.assertEqual(json.loads(self.secret_file.read_bytes()), original)
                self.assertEqual(self.run_unpair(self.removal_request(core.totp(base64.b32decode(self.encoded_secret), 3))),
                                 'pair_removed\n')

    def test_removal_updates_live_policy_neither_pausing_nor_replacing_existing_key(self):
        with self.armed_pairing(secret=base64.b32decode(self.encoded_secret)) as value, \
             mock.patch.object(runtime, 'peer_uid', return_value=0):
            replace_request = self.daemon_request(command='pair_inline', targetUID=value['targetUID'],
                generation=value['generation'], secret=self.inline_secret, code=self.inline_code, replace=True)
            self.assertEqual(replace_request, {'ok': False, 'error': 'pair_already_configured'})
            with self.assertRaisesRegex(SystemExit, '^pair_invalid_code$'):
                self.run_unpair(self.removal_request(self.inline_code), value=value)
            self.assertTrue(self.daemon_request(command='status')['paired'])
            self.assertEqual(self.run_unpair(self.removal_request(self.removal_code), value=value), 'pair_removed\n')
            self.assertFalse(self.secret_file.exists())
            self.assertEqual(json.loads(self.pairing_status.read_bytes()), {'paired': False})
            status = self.daemon_request(command='status')
            self.assertFalse(status['paired'])
            self.assertFalse(status['paused'])
            self.assertEqual(json.loads(self.state_file.read_bytes())['usedNight'], self.state['usedNight'])

    def test_removal_shares_attempt_limit_with_unlocking(self):
        core.atomic_json(self.secret_file, {'secret': self.encoded_secret})
        self.state['failures'] = [55, 56, 57, 58]
        core.atomic_json(self.state_file, self.state)
        with self.assertRaisesRegex(SystemExit, '^pair_invalid_code$'):
            self.run_unpair(self.removal_request('000000'))
        with self.assertRaisesRegex(SystemExit, '^pair_rate_limited$'):
            self.run_unpair(self.removal_request(self.removal_code))
        self.assertTrue(self.secret_file.exists())

    def test_management_is_unavailable_during_a_running_period_and_extension(self):
        with self.armed_pairing(secret=base64.b32decode(self.encoded_secret)) as value, \
             mock.patch.object(runtime, 'peer_uid', return_value=0):
            value['startMinute'] = 0
            pairing = self.inline_request()
            removal = self.removal_request(self.removal_code)
            with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                self.run_inline_pairing(pairing, value=value)
            self.assertTrue(self.daemon_request(command='status')['blocked'])
            self.assertTrue(self.daemon_request(command='extend')['ok'])
            self.assertFalse(self.daemon_request(command='status')['blocked'])
            for action in (lambda: self.run_unpair(removal, value=value),
                           lambda: self.run_inline_pairing(pairing, value=value)):
                with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                    action()
            self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.encoded_secret})

    def test_management_can_rotate_pairing_after_a_persisted_authenticator_release(self):
        original = base64.b32decode(self.encoded_secret)
        with self.armed_pairing(secret=original) as value, \
             mock.patch.object(runtime, 'peer_uid', return_value=0):
            value['startMinute'] = 0
            new_removal_code = core.totp(original, 3)
            with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                self.run_unpair(self.removal_request(new_removal_code), value=value)
            released = self.daemon_request(command='redeem', code=self.removal_code)
            self.assertTrue(released['redeemed'])
            self.assertFalse(released['blocked'] or released['paused'])
            restarted = core.Policy(value, original, json.loads(self.state_file.read_bytes()))
            self.assertTrue(restarted.period_released(60))

            with self.assertRaisesRegex(SystemExit, '^pair_invalid_code$'):
                self.run_unpair(self.removal_request(self.removal_code), value=value)
            self.assertEqual(self.run_unpair(self.removal_request(new_removal_code), value=value), 'pair_removed\n')
            self.assertEqual(self.run_inline_pairing(self.inline_request(), value=value), 'pair_success\n')
            self.assertEqual(json.loads(self.secret_file.read_bytes()), {'secret': self.inline_secret})
            status = self.daemon_request(command='status')
            self.assertTrue(status['paired'])
            self.assertFalse(status['blocked'] or status['paused'])

    def test_unpair_requires_private_request_and_available_protection(self):
        original = {'secret': self.encoded_secret}
        core.atomic_json(self.secret_file, original)
        request = self.removal_request(self.removal_code)
        with manage.pairing_lock(gui=True), self.assertRaisesRegex(SystemExit, '^pair_busy$'):
            self.run_unpair(request)
        with mock.patch.object(manage, 'loaded', return_value=True), mock.patch.object(manage.time, 'sleep'):
            with self.assertRaisesRegex(SystemExit, '^pair_active$'):
                self.run_unpair(request)
        request.chmod(0o644)
        with self.assertRaisesRegex(SystemExit, '^pair_window_failed$'):
            self.run_unpair(request)
        self.assertEqual(json.loads(self.secret_file.read_bytes()), original)
        request.chmod(0o600)
        self.assertEqual(self.run_unpair(request), 'pair_removed\n')
        self.require_root.assert_called()
        self.assertFalse(self.secret_file.exists())
        self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)
        with self.assertRaisesRegex(SystemExit, '^pair_not_configured$'):
            self.run_unpair(request)

    def test_inline_pair_rejects_active_protection_and_concurrent_pairing(self):
        request = self.inline_request()
        with manage.pairing_lock(gui=True):
            with self.assertRaisesRegex(SystemExit, '^pair_busy$'):
                self.run_inline_pairing(request)
        core.atomic_json(self.marker, {'paused': False})
        with self.assertRaisesRegex(SystemExit, '^pair_active$'):
            self.run_inline_pairing(request)
        self.assertFalse(self.secret_file.exists())
        self.assertEqual(json.loads(self.state_file.read_bytes()), self.state)


class ManagementTests(unittest.TestCase):
    def test_permission_check_runs_as_a_one_shot_gui_job_and_always_cleans_up(self):
        for code in (0, 2):
            with self.subTest(exit_code=code):
                calls, files = [], []
                def call(arguments, check=True):
                    calls.append(arguments)
                    if 'bootstrap' in arguments:
                        path = Path(arguments[-1])
                        files.append(path)
                        definition = plistlib.loads(path.read_bytes())
                        self.assertEqual(definition['ProgramArguments'], [str(core.BINARY), '--probe-filter'])
                        self.assertNotIn('KeepAlive', definition)
                    output = ('state = exited\nlast exit code = %d\n' % code).encode()
                    return subprocess.CompletedProcess(arguments, 0, output, b'')
                with mock.patch.object(manage, 'call', side_effect=call):
                    self.assertEqual(manage.probe(501), code == 0)
                self.assertEqual(sum('bootout' in args for args in calls), 2)
                self.assertFalse(files[0].parent.exists())
                self.assertTrue(all(args[:1] == ['/bin/launchctl'] for args in calls))

    def test_permission_probe_bootstrap_failure_still_removes_job_and_definition(self):
        calls, files = [], []
        def call(arguments, check=True):
            calls.append(arguments)
            if 'bootstrap' in arguments:
                files.append(Path(arguments[-1]))
                raise RuntimeError('bootstrap rejected')
            return subprocess.CompletedProcess(arguments, 0, b'', b'')
        with mock.patch.object(manage, 'call', side_effect=call):
            with self.assertRaises(RuntimeError):
                manage.probe(501)
        self.assertEqual(sum('bootout' in args for args in calls), 2)
        self.assertFalse(files[0].parent.exists())

    def test_crashed_helper_is_not_misreported_as_denied_access(self):
        def call(arguments, check=True):
            return subprocess.CompletedProcess(arguments, 0, b'state = exited\nlast exit code = -9\n', b'')
        with mock.patch.object(manage, 'call', side_effect=call):
            with self.assertRaisesRegex(RuntimeError, 'helper failed'):
                manage.probe(501)

    def test_timed_out_helper_is_not_misreported_as_denied_access(self):
        def call(arguments, check=True):
            return subprocess.CompletedProcess(arguments, 0, b'pid = 123\n', b'')
        with mock.patch.object(manage, 'call', side_effect=call), mock.patch.object(manage.time, 'sleep'):
            with self.assertRaisesRegex(RuntimeError, 'timed out'):
                manage.probe(501)

    def test_repair_launches_independent_gui_without_admin_or_input_capture(self):
        definitions = []
        def call(arguments, check=True):
            if 'bootstrap' in arguments:
                definitions.append(plistlib.loads(Path(arguments[-1]).read_bytes()))
            return subprocess.CompletedProcess(arguments, 0, b'state = exited\nlast exit code = 0\n', b'')
        with mock.patch.object(manage, 'config', return_value=core.default_config(os.getuid())), \
             mock.patch.object(manage, 'require_root') as require, \
             mock.patch.object(manage, 'call', side_effect=call):
            manage.request_permissions()
        require.assert_not_called()
        self.assertEqual(definitions[0]['ProgramArguments'], [str(core.BINARY), '--repair-permissions'])
        self.assertNotIn('KeepAlive', definitions[0])

    def update_fixture(self, folder):
        root = Path(folder)
        project, installed = root / 'project', root / 'installed'
        (project / 'build/NightLock.app').mkdir(parents=True)
        (project / 'build/NightLock.app/binary').write_text('new application')
        python = project / 'build/python/bin'
        python.mkdir(parents=True)
        (python / 'python3.13').write_text('bundled executable')
        (python / 'python3.13').chmod(0o700)
        (python / 'python3').symlink_to('python3.13')
        (python / 'LICENSE.txt').write_text('bundled license')
        (installed / 'NightLock.app').mkdir(parents=True)
        (installed / 'NightLock.app/binary').write_text('old application')
        legacy = dict(core.default_config(501), scheduleConfigured=True, timeZone='Europe/Moscow',
                      startMinute=1300, endMinute=460)
        (installed / 'config.json').write_text(json.dumps(legacy))
        (installed / 'runtime.json').write_text(json.dumps(dict(paused=False)))
        for name in ('core.py', 'runtime.py', 'daemon.py', 'manage.py', 'schedule_plan.py'):
            (project / name).write_text('new code')
            (installed / name).write_text('old code')
        private = root / 'private-state.json'
        private.write_text(json.dumps(dict(secret='preserved', lastCounter=123, usedNight='2026-11-18')))
        return project, installed, private

    def exercise_update(self, project, installed):
        def stopped(uid):
            self.assertEqual(uid, 501)
            (installed / 'runtime.json').write_text(json.dumps(dict(paused=True)))
        with mock.patch.object(manage, 'require_root'), \
             mock.patch.object(manage, 'PROJECT', project), \
             mock.patch.object(core, 'INSTALL', installed), \
             mock.patch.object(core, 'PYTHON', installed / 'python/bin/python3'), \
             mock.patch.object(core, 'STATE_DIR', installed.parent / 'state'), \
             mock.patch.object(manage, 'SERVICE_PLIST', installed.parent / 'service.plist'), \
             mock.patch.object(manage, 'config', return_value=core.default_config(501)), \
             mock.patch.object(manage, 'call'), \
             mock.patch.object(manage.os, 'chown'), \
             mock.patch.object(manage, 'stop', side_effect=stopped):
            manage.update()

    def test_update_preserves_pairing_and_counters_and_cannot_restore_an_active_snapshot(self):
        with tempfile.TemporaryDirectory() as folder:
            project, installed, private = self.update_fixture(folder)
            before = private.read_bytes()
            self.exercise_update(project, installed)
            self.assertEqual(private.read_bytes(), before)
            self.assertEqual((installed / 'NightLock.app/binary').read_text(), 'new application')
            self.assertTrue(json.loads((installed / 'runtime.json').read_text())['paused'])
            executable = installed / 'python/bin/python3.13'
            self.assertEqual(executable.stat().st_mode & 0o777, 0o755)
            self.assertTrue(executable.with_name('python3').is_symlink())
            self.assertEqual(executable.with_name('LICENSE.txt').stat().st_mode & 0o777, 0o644)
            definition = plistlib.loads((installed.parent / 'service.plist').read_bytes())
            self.assertEqual(definition['ProgramArguments'][0], str(executable.with_name('python3')))
            self.assertFalse(list(Path(folder).glob('.nightlock-*')))

    def test_update_initializes_public_pairing_status_from_existing_secret(self):
        with tempfile.TemporaryDirectory() as folder:
            project, installed, _ = self.update_fixture(folder)
            secret = Path(folder) / 'state' / 'secret.json'
            secret.parent.mkdir()
            core.atomic_json(secret, {'secret': 'private'})
            core.atomic_json(installed / 'pairing.json', {'paired': False}, 0o644)
            self.exercise_update(project, installed)
            status = installed / 'pairing.json'
            self.assertEqual(json.loads(status.read_bytes()), {'paired': True})
            self.assertEqual(status.stat().st_mode & 0o777, 0o644)
            self.assertEqual(json.loads(secret.read_bytes()), {'secret': 'private'})

    def test_update_moves_existing_settings_to_system_zone(self):
        with tempfile.TemporaryDirectory() as folder:
            project, installed, _ = self.update_fixture(folder)
            self.exercise_update(project, installed)
            saved = json.loads((installed / 'config.json').read_text())
            self.assertEqual(saved['timeZone'], 'auto')
            self.assertEqual((saved['startMinute'], saved['endMinute']), (1300, 460))
            self.assertTrue(saved['scheduleConfigured'])

    def test_failed_update_swap_restores_the_previous_stopped_installation(self):
        with tempfile.TemporaryDirectory() as folder:
            project, installed, private = self.update_fixture(folder)
            original = Path.rename
            def rename(path, destination):
                if path.name.startswith('.nightlock-update-'):
                    raise OSError('simulated swap failure')
                return original(path, destination)
            with mock.patch.object(Path, 'rename', autospec=True, side_effect=rename):
                with self.assertRaises(OSError):
                    self.exercise_update(project, installed)
            self.assertEqual((installed / 'NightLock.app/binary').read_text(), 'old application')
            self.assertTrue(json.loads((installed / 'runtime.json').read_text())['paused'])
            self.assertFalse(list(Path(folder).glob('.nightlock-*')))

    def test_failed_service_migration_restores_the_previous_stopped_installation(self):
        with tempfile.TemporaryDirectory() as folder:
            project, installed, _ = self.update_fixture(folder)
            definition = installed.parent / 'service.plist'
            definition.write_bytes(b'old service definition')
            with mock.patch.object(manage, 'write_plist', side_effect=OSError('could not migrate service')):
                with self.assertRaisesRegex(OSError, 'could not migrate service'):
                    self.exercise_update(project, installed)
            self.assertEqual(definition.read_bytes(), b'old service definition')
            self.assertEqual((installed / 'NightLock.app/binary').read_text(), 'old application')
            self.assertTrue(json.loads((installed / 'runtime.json').read_text())['paused'])
            self.assertFalse((installed / 'python').exists())

    def test_launchd_definitions_use_the_signed_app_and_isolated_python(self):
        agent, service = manage.agent_plist(), manage.service_plist()
        self.assertEqual(agent['ProgramArguments'], [str(core.BINARY), '--agent'])
        self.assertFalse(agent['RunAtLoad'])
        self.assertFalse(agent['KeepAlive'])
        self.assertFalse(manage.agent_plist('shield')['KeepAlive'])
        self.assertFalse(manage.agent_plist('control')['KeepAlive'])
        self.assertEqual(service['ProgramArguments'][:2], [str(core.PYTHON), '-I'])
        for value in (agent, service):
            self.assertEqual(plistlib.loads(plistlib.dumps(value)), value)

    def test_all_autostarts_are_disabled_before_bootout_and_verified(self):
        calls = []
        def execute(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 1 if 'print' in args else 0, b'', b'')
        with tempfile.TemporaryDirectory() as folder, \
             mock.patch.object(core, 'SOCKET', str(Path(folder) / 'absent')):
            runtime.stop_jobs(501, execute)
        disabled = [i for i, args in enumerate(calls) if 'disable' in args]
        stopped = [i for i, args in enumerate(calls) if 'bootout' in args]
        self.assertLess(max(disabled), min(stopped))
        self.assertEqual(len(stopped), 3)
        self.assertEqual(sum('print' in args for args in calls), 3)

    def test_rejected_permission_probe_cannot_write_active_state(self):
        with mock.patch.object(manage, 'require_root'), \
             mock.patch.object(manage, 'pairing_lock'), \
             mock.patch.object(manage, 'config', return_value=core.default_config(501)), \
             mock.patch.object(manage, 'loaded', return_value=False), \
             mock.patch.object(manage, 'probe', return_value=False), \
             mock.patch.object(core, 'atomic_json') as write:
            with self.assertRaises(SystemExit): manage.activate('shield', 60)
            write.assert_not_called()

    def test_control_test_does_not_require_pairing_or_keyboard_permissions(self):
        # The permission probe must be skipped; subsequent missing state is a deliberate fixture boundary.
        with mock.patch.object(manage, 'require_root'), \
             mock.patch.object(manage, 'pairing_lock'), \
             mock.patch.object(manage, 'config', return_value=core.default_config(501)), \
             mock.patch.object(manage, 'loaded', return_value=False), \
             mock.patch.object(manage, 'probe') as probe, \
             mock.patch.object(core, 'read_secure', side_effect=OSError('fixture boundary')):
            with self.assertRaisesRegex(OSError, 'fixture boundary'): manage.activate('control', 60)
            probe.assert_not_called()

    def test_persistent_pause_is_published_even_with_damaged_private_state(self):
        events = []
        config = core.default_config(501)
        def read(path, private=False):
            import json
            if path == core.CONFIG: return json.dumps(config)
            raise ValueError('damaged state')
        with mock.patch.object(core, 'read_secure', side_effect=read), \
             mock.patch.object(runtime, 'public_state', side_effect=lambda *args: events.append(args)):
            runtime.persist_pause('test')
        self.assertEqual(events, [(config, True, 'test')])

    def test_explicit_uid_stops_even_with_corrupt_configuration(self):
        events = []
        with mock.patch.object(core, 'read_secure', side_effect=ValueError('corrupt')), \
             mock.patch.object(runtime, 'public_state', side_effect=lambda *args: events.append(args)):
            value = runtime.persist_pause('repair', uid=501)
        self.assertEqual(value['targetUID'], 501)
        self.assertEqual(events[0][1:], (True, 'repair'))

    def test_manual_stop_unloads_jobs_even_when_pause_cannot_be_saved(self):
        with mock.patch.object(manage, 'require_root'), \
             mock.patch.object(core.CONFIG.__class__, 'exists', return_value=True), \
             mock.patch.object(runtime, 'persist_pause', side_effect=OSError('disk full')), \
             mock.patch.object(runtime, 'stop_jobs') as stop, \
             mock.patch.object(manage.time, 'sleep'):
            with self.assertRaises(OSError):
                manage.stop(501)
            stop.assert_called_once_with(501)

    def test_failed_bootstrap_unloads_jobs_even_if_pause_save_also_fails(self):
        def call(arguments, check=True):
            if 'bootstrap' in arguments:
                raise RuntimeError('bootstrap failed')
            return subprocess.CompletedProcess(arguments, 0, b'', b'')
        with mock.patch.object(manage, 'require_root'), \
             mock.patch.object(manage, 'pairing_lock'), \
             mock.patch.object(manage, 'config', return_value=core.default_config(501)), \
             mock.patch.object(manage, 'loaded', return_value=False), \
             mock.patch.object(core, 'read_secure', return_value=json.dumps(core.default_state())), \
             mock.patch.object(core, 'atomic_json'), \
             mock.patch.object(runtime, 'public_state'), \
             mock.patch.object(manage, 'write_plist'), \
             mock.patch.object(manage, 'call', side_effect=call), \
             mock.patch.object(runtime, 'persist_pause', side_effect=OSError('disk full')), \
             mock.patch.object(runtime, 'stop_jobs') as stop:
            with self.assertRaises(OSError):
                manage.activate('control', 60)
            stop.assert_called_once_with(501)



class UninstallTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        folder = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.support = folder / 'support'
        self.state = folder / 'state'
        self.internal = self.support / 'NightLock.app'
        self.public = folder / 'NightLock.app'
        self.plists = [folder / name for name in ('agent.plist', 'service.plist', 'rollback.plist')]
        for app in (self.internal, self.public):
            (app / 'Contents').mkdir(parents=True)
            (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': 'local.nightlock.app', 'CFBundleExecutable': 'NightLock',
            }))
        self.config = self.support / 'config.json'
        self.config.write_text('test schedule')
        self.state.mkdir(mode=0o700)
        (self.state / 'secret.json').write_text('test secret')
        for path in self.plists:
            path.touch()
        self.other_file = folder / 'unrelated'
        self.other_file.touch()
        stack.enter_context(mock.patch.multiple(core, INSTALL=self.support, APP=self.internal,
                                                STATE_DIR=self.state, CONFIG=self.config))
        agent, service, rollback = self.plists
        stack.enter_context(mock.patch.multiple(manage, PUBLIC_APP=self.public, AGENT_PLIST=agent,
                                                SERVICE_PLIST=service, ROLLBACK_PLIST=rollback))
        stack.enter_context(mock.patch.object(manage, 'require_root'))
        stack.enter_context(mock.patch.object(manage, 'config', return_value=core.default_config(501)))
        self.deactivate = stack.enter_context(mock.patch.object(manage, 'deactivate'))
        self.loaded = stack.enter_context(mock.patch.object(manage, 'loaded', return_value=False))
        self.call = stack.enter_context(mock.patch.object(manage, 'call'))
        receipts = b'local.nightlock.installer\ncom.example.other\nlocal.nightlock.pkg\n'
        self.call.return_value = subprocess.CompletedProcess([], 0, receipts, b'')

    def uninstall(self, uid=501):
        with mock.patch.object(manage.sys, 'argv', ['manage.py', 'uninstall', '--target-uid', str(uid), '--json']), \
             redirect_stdout(io.StringIO()) as output:
            manage.main()
        return json.loads(output.getvalue())

    def test_removes_both_app_copies_jobs_pairing_policy_and_receipts(self):
        self.assertEqual(self.uninstall(), {'ok': True})
        self.deactivate.assert_called_once_with(501, guard_pairing=False)
        self.assertEqual(self.call.call_args_list, [
            mock.call(['/usr/sbin/pkgutil', '--pkgs']),
            mock.call(['/usr/sbin/pkgutil', '--forget', 'local.nightlock.pkg']),
            mock.call(['/usr/sbin/pkgutil', '--forget', 'local.nightlock.installer']),
        ])
        self.assertTrue(self.other_file.is_file())
        self.assertFalse(any(path.exists() for path in (self.support, self.public, self.state, *self.plists)))

    def test_wrong_uid_preserves_installation(self):
        with self.assertRaisesRegex(ValueError, 'Wrong target account'):
            self.uninstall(uid=502)
        self.deactivate.assert_not_called()
        self.assertTrue(self.public.exists())

    def test_foreign_bundle_preserves_installation(self):
        (self.public / 'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': 'com.example.unrelated', 'CFBundleExecutable': 'Other',
        }))
        with self.assertRaisesRegex(ValueError, 'Unexpected application'):
            self.uninstall()
        self.deactivate.assert_not_called()
        self.assertTrue(self.public.exists())

    def test_public_bundle_can_belong_to_the_target_user(self):
        owner = self.public.stat().st_uid
        with mock.patch.object(manage.os, 'geteuid', return_value=owner + 1):
            self.assertTrue(manage.recognized_app(self.public, owner=owner))
            with self.assertRaisesRegex(ValueError, 'Unexpected NightLock installation component'):
                manage.recognized_app(self.public, owner=owner + 2)

    def test_symlinked_public_app_contents_preserves_installation(self):
        contents = self.public / 'Contents'
        original = self.public / 'original'
        contents.rename(original)
        contents.symlink_to(original, target_is_directory=True)
        with self.assertRaises(OSError):
            self.uninstall()
        self.deactivate.assert_not_called()
        self.assertTrue(self.public.exists())

    def test_symlinked_launchd_definition_preserves_installation(self):
        self.plists[0].unlink()
        self.plists[0].symlink_to(self.other_file)
        with self.assertRaisesRegex(ValueError, 'Unexpected NightLock installation component'):
            self.uninstall()
        self.deactivate.assert_not_called()
        self.assertTrue(self.other_file.exists())

    def test_failed_job_unload_preserves_files_and_receipts(self):
        self.deactivate.side_effect = RuntimeError('could not unload')
        with self.assertRaisesRegex(RuntimeError, 'could not unload'):
            self.uninstall()
        self.call.assert_not_called()
        self.assertTrue(self.public.exists())


class ImmediateTestManagementTests(unittest.TestCase):
    def test_prepare_applies_current_pending_in_system_zone_without_starting_any_job(self):
        value = core.default_config(501)
        value['scheduleRevisions'] = [dict(startMinute=1320,endMinute=420,timeZone='Europe/Kirov',effectiveAt=9999999999)]
        with mock.patch.object(manage,'require_root'), \
             mock.patch.object(manage,'config',return_value=value), \
             mock.patch.object(core,'read_secure',return_value=json.dumps({'paused': True})), \
             mock.patch.object(manage,'loaded',return_value=False), \
             mock.patch.object(core,'atomic_json') as write:
            manage.prepare_test()
        saved=write.call_args.args[1]
        self.assertEqual((saved['startMinute'],saved['endMinute'],saved['timeZone']), (1320,420,'auto'))
        self.assertEqual(saved['scheduleRevisions'],[])
        self.assertEqual(saved['generation'],value['generation'])

    def test_prepare_cannot_replace_a_running_protection(self):
        with mock.patch.object(manage,'require_root'), \
             mock.patch.object(manage,'config',return_value=core.default_config(501)), \
             mock.patch.object(core,'read_secure',return_value=json.dumps({'paused': False})), \
             mock.patch.object(core,'atomic_json') as write:
            with self.assertRaises(ValueError): manage.prepare_test()
            write.assert_not_called()

    def activate_fixture(self, mode, initial, display=None, duration=60):
        with mock.patch.object(manage,'require_root'), \
             mock.patch.object(manage,'pairing_lock'), \
             mock.patch.object(manage,'config',return_value=initial), \
             mock.patch.object(manage,'loaded',return_value=False), \
             mock.patch.object(manage,'probe',return_value=True), \
             mock.patch.object(core,'read_secure',return_value=json.dumps(core.default_state())), \
             mock.patch.object(core,'atomic_json') as writes, \
             mock.patch.object(runtime,'boot_session_id',return_value='boot-A'), \
             mock.patch.object(runtime,'public_state'), \
             mock.patch.object(manage,'write_plist') as plists, \
             mock.patch.object(manage,'call') as launchd, \
             mock.patch.object(manage,'wait_job'), \
             mock.patch.object(Path,'exists',return_value=True):
            result = manage.activate(mode,duration,sleep_enabled=False,display=display,quiet=True)
            self.activation_writes = writes.call_args_list
            self.activation_plists = plists.call_args_list
            self.activation_launchd = [call.args[0] for call in launchd.call_args_list]
            return result

    def test_reboot_test_arms_original_absolute_deadline_and_boot_identity(self):
        with mock.patch.object(manage.time,'time',return_value=100000):
            result = self.activate_fixture('shield',core.default_config(501),duration=600)
        self.assertEqual(result['testUntil'],100600)
        state = self.activation_writes[1].args[1]
        self.assertEqual(state['sessionBootID'],'boot-A')
        self.assertIsNone(state['powerOff'])
        self.assertFalse(state['paused'])
        agent = self.activation_plists[0].args[1]
        rollback = self.activation_plists[1].args[1]
        self.assertTrue(agent['RunAtLoad'])
        self.assertEqual(rollback['ProgramArguments'][4],'100600')

    def test_no_sleep_test_ignores_pending_and_keeps_production_schedule(self):
        value=core.default_config(501)
        value['scheduleRevisions']=[dict(startMinute=1200,endMinute=360,timeZone='UTC',effectiveAt=9999999999)]
        display=dict(startMinute=100,endMinute=200,timeZone='Etc/GMT-3')
        result=self.activate_fixture('shield',value,display)
        self.assertFalse(result['testSleepEnabled'])
        self.assertEqual(result['testDisplaySchedule'],display)
        self.assertEqual(result['startMinute'],1380)
        self.assertEqual(result['scheduleRevisions'][0]['effectiveAt'],9999999999)

    def test_production_activation_discards_test_only_options(self):
        value=dict(core.default_config(501),testSleepEnabled=False,testDisplaySchedule=dict(startMinute=1,endMinute=2,timeZone='UTC'))
        result=self.activate_fixture('production',value)
        self.assertNotIn('testSleepEnabled',result)
        self.assertNotIn('testDisplaySchedule',result)

    def test_production_arms_service_without_bootstrapping_gui_agent(self):
        result = self.activate_fixture('production', core.default_config(501))
        self.assertEqual(result['mode'], 'production')
        self.assertFalse(self.activation_plists[0].args[1]['RunAtLoad'])
        self.assertFalse(self.activation_plists[0].args[1]['KeepAlive'])
        self.assertEqual([args for args in self.activation_launchd if 'bootstrap' in args],
                         [['/bin/launchctl', 'bootstrap', 'system', str(manage.SERVICE_PLIST)]])


class ScheduleActivationTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        folder = Path(self.stack.enter_context(tempfile.TemporaryDirectory()))
        self.config_file = folder / 'config.json'
        self.state_file = folder / 'state.json'
        self.marker = folder / 'runtime.json'
        self.initial = core.default_config(501)
        self.system_zone = self.stack.enter_context(
            mock.patch.object(schedule_plan, 'system_zone', return_value=ZoneInfo('Europe/Moscow')))
        self.now = datetime.fromisoformat('2026-11-18T13:01:00+03:00').timestamp()
        core.atomic_json(self.config_file, self.initial, 0o644)
        core.atomic_json(self.state_file, core.default_state())
        self.stack.enter_context(mock.patch.object(core, 'CONFIG', self.config_file))
        self.stack.enter_context(mock.patch.object(core, 'STATE_DIR', folder))
        self.stack.enter_context(mock.patch.object(core, 'RUNTIME', self.marker))
        runtime.public_state(self.initial, True)
        secure_read = core.read_secure
        self.stack.enter_context(mock.patch.object(core, 'read_secure', side_effect=lambda path, private=False:
            secure_read(path, private=private, owner=os.geteuid())))
        self.stack.enter_context(mock.patch.object(manage, 'require_root'))
        self.clock = self.stack.enter_context(mock.patch.object(manage.time, 'time', return_value=self.now))
        self.stack.enter_context(mock.patch.object(runtime, 'boot_session_id', return_value='boot-A'))
        self.loaded = self.stack.enter_context(mock.patch.object(manage, 'loaded', return_value=False))
        self.probe = self.stack.enter_context(mock.patch.object(manage, 'probe', return_value=True))
        self.launchd = self.stack.enter_context(mock.patch.object(manage, 'call'))
        self.stack.enter_context(mock.patch.object(manage, 'write_plist'))
        self.stack.enter_context(mock.patch.object(manage, 'wait_job'))

    def run_command(self, *arguments):
        with mock.patch.object(manage.sys, 'argv', ['manage.py', *arguments]), redirect_stdout(io.StringIO()) as output:
            manage.main()
        return json.loads(output.getvalue())

    def run_schedule(self, arm=True, start=780, end=1140):
        arguments = ['schedule', '--start-minute', str(start), '--end-minute', str(end),
                     '--target-uid', '501']
        return self.run_command(*arguments, *(['--arm'] if arm else []))

    def start_now(self):
        return self.run_command('start-now', '--target-uid', '501')

    def policy(self):
        config, state = map(lambda path: json.loads(path.read_text()), (self.config_file, self.state_file))
        return core.Policy(config, state=state)

    def test_schedule_save_updates_config_without_starting_protection(self):
        result = self.run_schedule(arm=False)
        self.assertEqual(result, dict(ok=True, startMinute=780, endMinute=1140, timeZone='auto',
            effectiveAt=self.now, protection='paused'))
        config = json.loads(self.config_file.read_text())
        self.assertEqual(config['startMinute'], 780)
        self.assertEqual(config['generation'], self.initial['generation'])
        self.assertTrue(json.loads(self.marker.read_text())['paused'])
        self.probe.assert_not_called()
        self.launchd.assert_not_called()

    def test_autostart_persists_and_reloads_without_arming_or_stopping_protection(self):
        before_state, before_marker = self.state_file.read_bytes(), self.marker.read_bytes()
        self.assertEqual(self.run_command('service-autostart', '--disable'), {'ok': True})
        self.assertIs(self.policy().config['serviceAutoStart'], False)
        self.assertEqual(self.state_file.read_bytes(), before_state)
        self.assertEqual(self.marker.read_bytes(), before_marker)
        self.launchd.assert_not_called()
        self.probe.assert_not_called()

        self.run_schedule()
        service = runtime.Controller(self.policy())
        self.launchd.reset_mock()
        self.probe.reset_mock()
        before_state, before_marker = self.state_file.read_bytes(), self.marker.read_bytes()
        self.assertEqual(self.run_command('service-autostart', '--enable'), {'ok': True})
        service.reload_config(10)
        self.assertIs(service.policy.config['serviceAutoStart'], True)
        self.assertFalse(service.policy.state['paused'])
        self.assertEqual(self.state_file.read_bytes(), before_state)
        self.assertEqual(self.marker.read_bytes(), before_marker)
        self.launchd.assert_not_called()
        self.probe.assert_not_called()

    def test_schedule_arms_unpaired_for_future_occurrences_and_defers_current_one(self):
        self.assertFalse((self.state_file.parent / 'secret.json').exists())
        result = self.run_schedule()
        self.assertEqual(result, dict(ok=True, startMinute=780, endMinute=1140, timeZone='auto',
            effectiveAt=self.now, protection='production'))
        policy = self.policy()
        self.assertNotEqual(policy.config['generation'], self.initial['generation'])
        self.assertFalse(policy.blocked(self.now))
        self.assertTrue(policy.blocked(self.now + 86400))
        self.probe.assert_called_once_with(501)

    def test_start_now_evaluates_saved_hours_in_the_current_system_zone(self):
        self.clock.return_value = datetime.fromisoformat('2026-11-19T05:00:00+09:00').timestamp()
        self.run_schedule(arm=False, start=1320, end=420)
        self.system_zone.return_value = ZoneInfo('Asia/Tokyo')
        self.assertTrue(self.start_now()['ok'])
        self.assertTrue(self.policy().blocked(self.clock.return_value))
        self.assertEqual(self.policy().status(self.clock.return_value)['periodEnd'],
                         datetime.fromisoformat('2026-11-19T07:00:00+09:00').timestamp())

    def test_start_now_requires_an_explicitly_saved_timetable(self):
        self.clock.return_value = datetime.fromisoformat('2026-11-19T02:00:00+03:00').timestamp()
        with self.assertRaises(ValueError):
            self.start_now()
        self.assertTrue(self.policy().state['paused'])
        self.probe.assert_not_called()
        self.launchd.assert_not_called()

    def test_schedule_arms_before_todays_interval_for_tomorrows_start(self):
        self.clock.return_value = self.now - 600
        self.assertTrue(self.run_schedule()['ok'])
        with self.assertRaises(ValueError):
            self.start_now()
        self.assertFalse(self.policy().blocked(self.clock.return_value))
        self.assertFalse(self.policy().blocked(self.now))
        tomorrow_start = datetime.fromisoformat('2026-11-19T13:00:00+03:00').timestamp()
        self.assertFalse(self.policy().blocked(tomorrow_start - 1))
        self.assertTrue(self.policy().blocked(tomorrow_start))
        self.probe.assert_called_once_with(501)

    def test_overnight_schedule_waits_for_tomorrows_start_even_after_midnight(self):
        self.clock.return_value = datetime.fromisoformat('2026-11-18T20:00:00+03:00').timestamp()
        self.run_schedule(start=1320, end=420)
        for time in ('2026-11-18T22:00:00+03:00', '2026-11-19T02:00:00+03:00'):
            with self.subTest(time=time):
                self.assertFalse(self.policy().blocked(datetime.fromisoformat(time).timestamp()))
        tomorrow_start = datetime.fromisoformat('2026-11-19T22:00:00+03:00').timestamp()
        self.assertTrue(self.policy().blocked(tomorrow_start))

    def test_start_now_early_morning_arms_only_the_current_overnight_interval(self):
        self.clock.return_value = datetime.fromisoformat('2026-11-19T02:00:00+03:00').timestamp()
        self.run_schedule(start=1320, end=420)
        self.loaded.return_value = True
        self.assertFalse(self.policy().blocked(self.clock.return_value))
        self.assertTrue(self.start_now()['ok'])
        end = datetime.fromisoformat('2026-11-19T07:00:00+03:00').timestamp()
        self.assertTrue(self.policy().blocked(self.clock.return_value))
        self.assertEqual(self.policy().status(self.clock.return_value)['periodEnd'], end)
        for time in ('2026-11-19T07:00:00+03:00', '2026-11-19T22:00:00+03:00', '2026-11-20T02:00:00+03:00'):
            with self.subTest(time=time):
                self.assertFalse(self.policy().blocked(datetime.fromisoformat(time).timestamp()))
        next_start = datetime.fromisoformat('2026-11-20T22:00:00+03:00').timestamp()
        self.assertTrue(self.policy().blocked(next_start))

    def test_applying_during_an_extension_keeps_the_old_end_and_consumed_allowance(self):
        now = datetime.fromisoformat('2026-11-19T02:00:00+03:00').timestamp()
        self.clock.return_value = now
        self.loaded.return_value = True
        armed = dict(self.initial, generation='existing')
        core.atomic_json(self.config_file, armed, 0o644)
        core.atomic_json(self.state_file, dict(core.default_state(), paused=False, usedNight='2026-11-18',
                                               allowedUntil=now + 900))
        runtime.public_state(armed, False)
        self.run_schedule(start=60, end=540)
        retained_end = datetime.fromisoformat('2026-11-19T08:00:00+03:00').timestamp()
        self.assertEqual(self.policy().status(now)['periodEnd'], retained_end)
        self.assertFalse(self.policy().blocked(now))
        self.assertTrue(self.policy().blocked(now + 900))
        self.assertFalse(self.policy().status(now + 900)['extensionAvailable'])
        self.assertFalse(self.policy().blocked(retained_end))

    def test_permission_check_finishing_inside_the_window_defers_that_window(self):
        self.clock.return_value = self.now - 600

        def allow(_):
            self.clock.return_value = self.now
            return True

        self.probe.side_effect = allow
        self.run_schedule()
        self.assertFalse(self.policy().blocked(self.now))

    def test_start_now_rechecks_saved_window_after_permission_check(self):
        self.run_schedule(arm=False)

        def allow(_):
            self.clock.return_value = self.now + 7 * 3600
            return True

        self.probe.side_effect = allow
        with self.assertRaises(ValueError):
            self.start_now()
        self.assertTrue(self.policy().state['paused'])
        self.launchd.assert_not_called()

    def test_already_running_production_applies_schedule_without_reactivation(self):
        self.loaded.return_value = True
        armed = dict(self.initial, generation='existing')
        core.atomic_json(self.config_file, armed, 0o644)
        core.atomic_json(self.state_file, dict(core.default_state(), paused=False, lastCounter=43))
        runtime.public_state(armed, False)
        controller = runtime.Controller(self.policy())
        result = self.run_schedule()
        self.assertEqual(result['protection'], 'production')
        controller.reload_config(1)
        self.assertFalse(controller.policy.blocked(self.now))
        self.assertTrue(self.start_now()['ok'])
        controller.reload_config(2)
        self.assertTrue(controller.policy.blocked(self.now))
        self.assertEqual(self.policy().config['generation'], 'existing')
        self.assertEqual(self.policy().state['lastCounter'], 43)
        self.assertEqual(self.probe.call_args_list, [mock.call(501), mock.call(501)])
        self.launchd.assert_not_called()

    def test_revoked_access_leaves_running_schedule_intact(self):
        self.loaded.return_value = True
        armed = dict(self.initial, generation='existing', startMinute=780, endMinute=1140, scheduleConfigured=True)
        core.atomic_json(self.config_file, armed, 0o644)
        core.atomic_json(self.state_file, dict(core.default_state(), paused=False))
        runtime.public_state(armed, False)
        self.probe.return_value = False
        for command in (self.run_schedule, self.start_now):
            with self.assertRaisesRegex(SystemExit, r'^permission_required: macOS'):
                command()
        self.assertEqual(json.loads(self.config_file.read_text()), armed)
        self.assertFalse(json.loads(self.marker.read_text())['paused'])
        self.launchd.assert_not_called()

    def test_start_now_rejects_the_retained_interval_outside_saved_timetable(self):
        self.loaded.return_value = True
        self.clock.return_value = datetime.fromisoformat('2026-11-19T02:00:00+03:00').timestamp()
        armed = dict(self.initial, generation='existing')
        core.atomic_json(self.config_file, armed, 0o644)
        core.atomic_json(self.state_file, dict(core.default_state(), paused=False))
        runtime.public_state(armed, False)
        self.run_schedule()
        before = self.config_file.read_bytes()
        with self.assertRaises(ValueError):
            self.start_now()
        self.assertEqual(self.config_file.read_bytes(), before)
        self.assertTrue(self.policy().blocked(self.clock.return_value))

    def test_running_test_rejects_activation_without_editing(self):
        self.loaded.return_value = True
        testing = dict(self.initial, mode='shield', generation='test', testUntil=self.now + 60)
        core.atomic_json(self.config_file, testing, 0o644)
        core.atomic_json(self.state_file, dict(core.default_state(), paused=False))
        runtime.public_state(testing, False)
        with self.assertRaises(SystemExit):
            self.run_schedule()
        self.assertEqual(json.loads(self.config_file.read_text()), testing)
        self.launchd.assert_not_called()

    def test_permission_preflight_failure_keeps_previous_configuration_paused(self):
        self.probe.return_value = False
        with self.assertRaisesRegex(SystemExit, r'^permission_required: macOS'):
            self.run_schedule()
        self.assertEqual(json.loads(self.config_file.read_text()), self.initial)
        self.assertTrue(json.loads(self.marker.read_text())['paused'])
        self.launchd.assert_not_called()


if __name__ == '__main__': unittest.main()
