from contextlib import ExitStack, redirect_stdout
import base64
from datetime import datetime
import io
from pathlib import Path
import json
import os
import plistlib
import subprocess
import tempfile
import unittest
from unittest import mock

import core
import manage
import runtime


class PairingTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        folder = Path(self.stack.enter_context(tempfile.TemporaryDirectory()))
        self.secret_file = folder / 'secret.json'
        self.state_file = folder / 'state.json'
        self.marker = folder / 'runtime.json'
        self.state = dict(core.default_state(), usedNight='current-night', failures=[42])
        core.atomic_json(self.state_file, self.state)
        core.atomic_json(self.marker, {'paused': True})
        secure_read = core.read_secure
        self.stack.enter_context(mock.patch.object(core, 'read_secure', side_effect=lambda path, private=False:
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
        (installed / 'NightLock.app').mkdir(parents=True)
        (installed / 'NightLock.app/binary').write_text('old application')
        (installed / 'config.json').write_text(json.dumps(core.default_config(501)))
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
            self.assertFalse(list(Path(folder).glob('.nightlock-*')))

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

    def test_launchd_definitions_use_the_signed_app_and_isolated_python(self):
        agent, service = manage.agent_plist(), manage.service_plist()
        self.assertEqual(agent['ProgramArguments'], [str(core.BINARY), '--agent'])
        self.assertEqual(agent['KeepAlive'], {'SuccessfulExit': False})
        self.assertFalse(manage.agent_plist('shield')['KeepAlive'])
        self.assertFalse(manage.agent_plist('control')['KeepAlive'])
        self.assertEqual(service['ProgramArguments'][:2], ['/usr/bin/python3', '-I'])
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



class ImmediateTestManagementTests(unittest.TestCase):
    def test_prepare_applies_current_pending_in_utc3_without_starting_any_job(self):
        value = core.default_config(501)
        value['scheduleRevisions'] = [dict(startMinute=1320,endMinute=420,timeZone='Europe/Kirov',effectiveAt=9999999999)]
        with mock.patch.object(manage,'require_root'), \
             mock.patch.object(manage,'config',return_value=value), \
             mock.patch.object(core,'read_secure',return_value=json.dumps({'paused': True})), \
             mock.patch.object(manage,'loaded',return_value=False), \
             mock.patch.object(core,'atomic_json') as write:
            manage.prepare_test()
        saved=write.call_args.args[1]
        self.assertEqual((saved['startMinute'],saved['endMinute'],saved['timeZone']), (1320,420,'Etc/GMT-3'))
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
             mock.patch.object(manage,'call'), \
             mock.patch.object(manage,'wait_job'), \
             mock.patch.object(Path,'exists',return_value=True):
            result = manage.activate(mode,duration,sleep_enabled=False,display=display,quiet=True)
            self.activation_writes = writes.call_args_list
            self.activation_plists = plists.call_args_list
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


class ScheduleActivationTests(unittest.TestCase):
    def setUp(self):
        self.stack = ExitStack()
        self.addCleanup(self.stack.close)
        folder = Path(self.stack.enter_context(tempfile.TemporaryDirectory()))
        self.config_file = folder / 'config.json'
        self.state_file = folder / 'state.json'
        self.marker = folder / 'runtime.json'
        self.initial = core.default_config(501)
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

    def run_schedule(self, arm=True, start=780, end=1140, zone='Europe/Moscow'):
        arguments = ['schedule', '--start-minute', str(start), '--end-minute', str(end),
                     '--time-zone', zone, '--target-uid', '501']
        return self.run_command(*arguments, *(['--arm'] if arm else []))

    def start_now(self):
        return self.run_command('start-now', '--target-uid', '501')

    def policy(self):
        config, state = map(lambda path: json.loads(path.read_text()), (self.config_file, self.state_file))
        return core.Policy(config, state=state)

    def test_schedule_save_updates_config_without_starting_protection(self):
        result = self.run_schedule(arm=False)
        self.assertEqual(result, dict(ok=True, startMinute=780, endMinute=1140, timeZone='Europe/Moscow',
            effectiveAt=self.now, protection='paused'))
        config = json.loads(self.config_file.read_text())
        self.assertEqual(config['startMinute'], 780)
        self.assertEqual(config['generation'], self.initial['generation'])
        self.assertTrue(json.loads(self.marker.read_text())['paused'])
        self.probe.assert_not_called()
        self.launchd.assert_not_called()

    def test_schedule_arms_unpaired_for_future_occurrences_and_defers_current_one(self):
        self.assertFalse((self.state_file.parent / 'secret.json').exists())
        result = self.run_schedule()
        self.assertEqual(result, dict(ok=True, startMinute=780, endMinute=1140, timeZone='Europe/Moscow',
            effectiveAt=self.now, protection='production'))
        policy = self.policy()
        self.assertNotEqual(policy.config['generation'], self.initial['generation'])
        self.assertFalse(policy.blocked(self.now))
        self.assertTrue(policy.blocked(self.now + 86400))
        self.probe.assert_called_once_with(501)

    def test_now_uses_the_saved_overnight_iana_timetable(self):
        self.clock.return_value = datetime.fromisoformat('2026-11-19T05:00:00+09:00').timestamp()
        self.run_schedule(arm=False, start=1320, end=420, zone='Asia/Tokyo')
        self.assertTrue(self.start_now()['ok'])
        self.assertTrue(self.policy().blocked(self.clock.return_value))
        self.assertEqual(self.policy().config['timeZone'], 'Asia/Tokyo')

    def test_start_now_requires_an_explicitly_saved_timetable(self):
        self.clock.return_value = datetime.fromisoformat('2026-11-19T02:00:00+03:00').timestamp()
        with self.assertRaises(ValueError):
            self.start_now()
        self.assertTrue(self.policy().state['paused'])
        self.probe.assert_not_called()
        self.launchd.assert_not_called()

    def test_schedule_arms_outside_the_selected_interval(self):
        self.clock.return_value = self.now - 600
        self.assertTrue(self.run_schedule()['ok'])
        with self.assertRaises(ValueError):
            self.start_now()
        self.assertFalse(self.policy().blocked(self.clock.return_value))
        self.assertTrue(self.policy().blocked(self.now))
        self.probe.assert_called_once_with(501)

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
        self.probe.assert_not_called()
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
        with self.assertRaisesRegex(SystemExit, 'macOS'):
            self.run_schedule()
        self.assertEqual(json.loads(self.config_file.read_text()), self.initial)
        self.assertTrue(json.loads(self.marker.read_text())['paused'])
        self.launchd.assert_not_called()


if __name__ == '__main__': unittest.main()
