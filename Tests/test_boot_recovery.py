import copy
import json
import os
import subprocess
import unittest
from unittest import mock

import core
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
        resumed.recover(310)
        self.assertEqual(sum('kickstart' in a for a in calls), 1)
        self.assertFalse(any('-k' in a for a in calls))
        resumed.recover(312)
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
        resumed.recover(2)
        self.assertEqual(events, ['pause', 'finish'])
        self.assertFalse(restored.blocked(NOW + 601))

    def test_boot_identity_change_preserves_manual_pause(self):
        value = policy('shield')
        value.commit(dict(sessionBootID='boot-A', paused=True))
        runtime.resume_after_boot(value, 'boot-B')
        self.assertTrue(value.state['paused'])

    def test_boot_uuid_is_read_only_and_validated(self):
        identifier = '007D359A-05F5-4E07-ABC8-5267FBDC7A9A'
        with mock.patch.object(runtime, 'run', return_value=subprocess.CompletedProcess([], 0, identifier.encode(), b'')) as read:
            self.assertEqual(runtime.boot_session_id(), identifier.lower())
            read.assert_called_once_with(['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'])
