import copy
import json
import os
import subprocess
import unittest
from unittest import mock

import core
import daemon
import runtime
from test_daemon import KEY, NOW, policy


class BootRecoveryTests(unittest.TestCase):
    def test_upgrade_clears_an_old_shutdown_request_in_the_same_boot(self):
        value = policy('shield')
        value.commit(dict(sessionBootID='boot-A', powerOff={'bootID': 'boot-A'}))
        self.assertFalse(runtime.resume_after_boot(value, 'boot-A'))
        self.assertIsNone(value.state['powerOff'])
        self.assertTrue(value.blocked(NOW))

    def test_new_boot_restores_same_test_deadline_and_starts_gui_only_once(self):
        value = policy('shield')
        value.config.update(testUntil=NOW + 600, testSleepEnabled=False)
        value.commit(dict(sessionBootID='boot-A'))
        original = dict(value.config)
        restored = core.Policy(original, KEY, json.loads(json.dumps(value.state)))
        self.assertTrue(runtime.resume_after_boot(restored, 'boot-B'))
        self.assertIsNone(restored.state.get('powerOff'))
        self.assertEqual(restored.state['sessionBootID'], 'boot-B')
        self.assertEqual(restored.config, original)
        calls, events = [], []
        def execute(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 1 if 'print' in args else 0, b'', b'')
        resumed = runtime.Controller(restored, publish=lambda: events.append('pause'),
            finish=lambda: events.append('finish'), execute=execute, boot_resume=True)
        resumed.tick(NOW + 30, 10, 0)  # Login screen may take arbitrary time; no interception.
        self.assertFalse(calls)
        resumed.tick(NOW + 330, 310, os.getuid())
        resumed.recover(310, NOW + 330)
        self.assertEqual(sum('kickstart' in a for a in calls), 1)
        self.assertFalse(any('-k' in a for a in calls))
        resumed.recover(312, NOW + 332)
        self.assertEqual(sum('kickstart' in a for a in calls), 1)
        resumed.report(dict(unlocked=True, ready=True), 313)
        resumed.tick(NOW + 333, 313, os.getuid())
        self.assertTrue(resumed.policy.blocked(NOW + 333))
        self.assertFalse(events)
        # An actual subsequent GUI failure still ends this test instead of looping.
        resumed.tick(NOW + 335, 315, os.getuid())
        self.assertEqual(events, ['pause', 'finish'])

    def test_reboot_never_resets_extension_or_expiration(self):
        value = policy('shield')
        value.config.update(testUntil=NOW + 600, testSleepEnabled=False)
        value.commit(dict(sessionBootID='boot-A'))
        value.extend(NOW)
        previous = copy.deepcopy(value.state)
        restored = core.Policy(dict(value.config), KEY, previous)
        self.assertTrue(runtime.resume_after_boot(restored, 'boot-B'))
        self.assertFalse(restored.blocked(NOW + 30))
        self.assertEqual(restored.state['testAllowedUntil'], NOW + 900)
        self.assertFalse(restored.extend(NOW + 30)['ok'])
        self.assertTrue(restored.expired(NOW + 600))

    def test_expired_test_stays_expired_on_boot(self):
        value = policy('shield')
        value.config.update(testUntil=NOW + 600, testSleepEnabled=False)
        value.commit(dict(sessionBootID='boot-A'))
        restored = core.Policy(dict(value.config), KEY, copy.deepcopy(value.state))
        runtime.resume_after_boot(restored, 'boot-B')
        events = []
        resumed = runtime.Controller(restored, publish=lambda: events.append('pause'),
            finish=lambda: events.append('finish'), execute=lambda _: self.fail('No power command after expiration'), boot_resume=True)
        resumed.tick(NOW + 601, 1, os.getuid())
        resumed.recover(2, NOW + 602)
        self.assertEqual(events, ['pause', 'finish'])
        self.assertFalse(restored.blocked(NOW + 601))

    def test_boot_identity_change_preserves_manual_pause(self):
        value = policy('shield')
        value.commit(dict(sessionBootID='boot-A', paused=True))
        runtime.resume_after_boot(value, 'boot-B')
        self.assertTrue(value.state['paused'])

    def test_disabled_production_autostart_keeps_current_boot_and_pauses_next_boot(self):
        value = policy()
        value.config['serviceAutoStart'] = False
        value.commit(dict(sessionBootID='boot-A'))
        value.extend(NOW)
        self.assertFalse(runtime.resume_after_boot(value, 'boot-A'))
        self.assertFalse(value.state['paused'])
        restored = core.Policy(dict(value.config), KEY, copy.deepcopy(value.state))
        self.assertTrue(runtime.resume_after_boot(restored, 'boot-B'))
        self.assertEqual(restored.state['reason'], 'autostart_disabled')
        self.assertTrue(restored.state['paused'])
        self.assertEqual(restored.state['allowedUntil'], NOW + 900)
        self.assertEqual(restored.state['usedNight'], value.state['usedNight'])

    def test_older_production_configuration_still_autostarts(self):
        value = policy()
        del value.config['serviceAutoStart']
        value.commit(dict(sessionBootID='boot-A'))
        self.assertTrue(runtime.resume_after_boot(value, 'boot-B'))
        self.assertTrue(value.blocked(NOW))

    def test_production_automatic_sleep_is_limited_to_one_attempt_across_boots(self):
        previous = policy()
        previous.commit(dict(sessionBootID='boot-A'))
        events = []
        sleep = mock.Mock(return_value=subprocess.CompletedProcess([], 0))
        before = runtime.Controller(previous, publish=lambda: events.append('unexpected pause'),
                                    finish=lambda: events.append('unexpected finish'), execute=sleep)
        for second in range(3):
            before.report(dict(unlocked=True, ready=False), 100 + second)
            before.tick(NOW + second, 100 + second, os.getuid())
        restored = policy(state=json.loads(json.dumps(previous.state)))
        self.assertTrue(runtime.resume_after_boot(restored, 'boot-B'))
        after = runtime.Controller(restored, publish=lambda: events.append('pause'),
                                   finish=lambda: events.append('finish'), execute=sleep, boot_resume=True)
        for second in range(3):
            after.report(dict(unlocked=True, ready=False), 110 + second)
            after.tick(NOW + 10 + second, 110 + second, os.getuid())
        sleep.assert_called_once_with(['/usr/bin/pmset', 'sleepnow'])
        self.assertEqual(restored.state['reason'], 'filter_unavailable')
        self.assertEqual(events, ['pause', 'finish'])

    def test_detached_finalizer_uses_installed_python(self):
        with mock.patch.object(runtime.subprocess, 'Popen') as popen:
            runtime.detached_finalizer(os.getuid())
        self.assertEqual(popen.call_args.args[0], [str(core.INSTALL / 'python/bin/python3'),
                         '-I', str(core.INSTALL / 'daemon.py'), '--finalize-stop', str(os.getuid())])

    def test_disabled_autostart_stops_daemon_before_it_creates_a_socket(self):
        value = policy()
        value.config['serviceAutoStart'] = False
        value.commit(dict(sessionBootID='boot-A'))
        with mock.patch.object(daemon, 'require_root'), \
             mock.patch.object(core, 'read_secure', side_effect=[json.dumps(value.config),
                 json.dumps(dict(paused=False)), json.dumps(value.state)]), \
             mock.patch.object(core, 'atomic_json') as write, \
             mock.patch.object(runtime, 'read_pairing_secret', side_effect=FileNotFoundError), \
             mock.patch.object(runtime, 'boot_session_id', return_value='boot-B'), \
             mock.patch.object(runtime, 'persist_pause') as pause, \
             mock.patch.object(runtime, 'detached_finalizer') as finish, \
             mock.patch.object(runtime, 'Server') as socket_server:
            daemon.serve()
        self.assertTrue(write.call_args.args[1]['paused'])
        pause.assert_called_once_with('autostart_disabled')
        finish.assert_called_once_with(value.config['targetUID'])
        socket_server.assert_not_called()

    def test_service_autostart_switch_does_not_change_test_resume(self):
        value = policy('shield')
        value.config['serviceAutoStart'] = False
        value.commit(dict(sessionBootID='boot-A'))
        self.assertTrue(runtime.resume_after_boot(value, 'boot-B'))
        self.assertTrue(value.blocked(NOW))

    def test_boot_uuid_is_read_only_and_validated(self):
        identifier = '007D359A-05F5-4E07-ABC8-5267FBDC7A9A'
        with mock.patch.object(runtime, 'run', return_value=subprocess.CompletedProcess([], 0, identifier.encode(), b'')) as read:
            self.assertEqual(runtime.boot_session_id(), identifier.lower())
            read.assert_called_once_with(['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'])
