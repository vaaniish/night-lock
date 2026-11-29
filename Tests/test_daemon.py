import concurrent.futures
import copy
from datetime import datetime
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import unittest
from unittest import mock

import core
import daemon
import runtime

NOW = datetime.fromisoformat('2026-11-18T20:05:00+00:00').timestamp()
KEY = b'12345678901234567890'


def policy(mode='production', save=None, secret=KEY, state=None):
    config = dict(core.default_config(os.getuid()), timeZone='Europe/Moscow')
    config.update(mode=mode, generation='test-generation', testUntil=0 if mode == 'production' else NOW + 60)
    state = {**core.default_state(), 'paused': False} if state is None else state
    return core.Policy(config, secret, state, save)


class PolicyTests(unittest.TestCase):
    def test_rfc_6238_vectors(self):
        for timestamp, expected in [(59, '94287082'), (1111111109, '07081804'),
                                    (1111111111, '14050471'), (1234567890, '89005924'),
                                    (2000000000, '69279037'), (20000000000, '65353130')]:
            self.assertEqual(core.totp(KEY, timestamp // 30, 8), expected)

    def test_schedule_boundaries_and_night_identity_across_midnight(self):
        config = dict(core.default_config(os.getuid()), timeZone='Europe/Moscow')
        cases = [('2026-11-18T19:59:59+00:00', None),
                 ('2026-11-18T20:00:00+00:00', '2026-11-18'),
                 ('2026-11-19T04:59:59+00:00', '2026-11-18'),
                 ('2026-11-19T05:00:00+00:00', None)]
        for stamp, expected in cases:
            self.assertEqual(core.night_id(config, datetime.fromisoformat(stamp).timestamp()), expected)

    def test_atomic_double_click_grants_only_one_extension(self):
        value = policy()
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            replies = list(pool.map(lambda _: value.extend(NOW), range(16)))
        self.assertEqual(sum(reply['ok'] for reply in replies), 1)
        self.assertEqual(value.state['allowedUntil'], NOW + 900)
        self.assertFalse(value.blocked(NOW + 899.99))
        self.assertTrue(value.blocked(NOW + 900))

    def test_restart_and_midnight_do_not_restore_extension(self):
        value = policy()
        value.extend(NOW)
        restarted = policy(state=copy.deepcopy(value.state))
        midnight = datetime.fromisoformat('2026-11-18T21:01:00+00:00').timestamp()
        self.assertFalse(restarted.extend(midnight)['ok'])
        tomorrow = datetime.fromisoformat('2026-11-19T20:00:00+00:00').timestamp()
        self.assertTrue(restarted.extend(tomorrow)['ok'])

    def test_test_extension_does_not_reset_the_real_night(self):
        value = policy()
        value.extend(NOW)
        testing = policy('shield', state=copy.deepcopy(value.state))
        testing.extend(NOW + 1)
        resumed = policy(state=copy.deepcopy(testing.state))
        self.assertFalse(resumed.extend(NOW + 2)['ok'])

    def test_debug_extension_never_grants_production_time(self):
        testing = policy('shield')
        testing.extend(NOW)
        production = policy(state=copy.deepcopy(testing.state))
        self.assertTrue(production.blocked(NOW + 1))
        self.assertTrue(production.status(NOW + 1)['extensionAvailable'])

    def test_deferred_until_reports_an_active_production_extension(self):
        value = policy()
        self.assertIsNone(value.deferred_until(NOW))
        value.extend(NOW + 0.5)
        value.pause('manual')
        restored = policy(state=json.loads(json.dumps(value.state)))
        self.assertEqual(restored.deferred_until(NOW + 900), NOW + 900.5)
        self.assertEqual(restored.status(NOW + 900)['deferredUntil'], NOW + 900.5)
        self.assertIsNone(restored.deferred_until(NOW + 900.5))
        testing = policy('shield', state={**restored.state, 'paused': False})
        testing.extend(NOW + 1)
        self.assertIsNone(testing.status(NOW + 1)['deferredUntil'])

    def test_new_production_window_can_claim_its_own_automatic_sleep(self):
        value = policy()
        self.assertTrue(value.claim_automatic_sleep(NOW))
        value.config['endMinute'] += 5
        self.assertFalse(value.claim_automatic_sleep(NOW + 60))
        self.assertTrue(value.claim_automatic_sleep(NOW + 86400))

    def test_father_code_releases_the_current_period_until_next_schedule(self):
        value = policy()
        code = core.totp(KEY, int(NOW // 30))
        result = value.redeem(code, NOW)
        self.assertTrue(result['ok'])
        self.assertFalse(result['paused'])
        self.assertFalse(result['blocked'])
        self.assertFalse(result['extensionAvailable'])
        restarted = policy(state=json.loads(json.dumps(value.state)))
        end = datetime.fromisoformat('2026-11-19T05:00:00+00:00').timestamp()
        self.assertEqual(restarted.deferred_until(end - 1), end)
        self.assertIsNone(restarted.deferred_until(end))
        self.assertFalse(restarted.blocked(end - 1))
        self.assertFalse(restarted.blocked(end))
        self.assertTrue(restarted.blocked(NOW + 86400))
        self.assertFalse(restarted.redeem(code, NOW + 1)['ok'])
        self.assertEqual(restarted.removal_error(code, NOW + 1), 'pair_invalid_code')
        self.assertFalse(restarted.extend(NOW + 1)['ok'])
        self.assertTrue(restarted.status(NOW + 86400)['extensionAvailable'])

    def test_production_redemption_outside_a_block_keeps_code_available(self):
        value = policy()
        before = datetime.fromisoformat('2026-11-18T19:59:59+00:00').timestamp()
        code = core.totp(KEY, int(before // 30))
        self.assertEqual(value.redeem(code, before)['error'], 'not_blocked')
        self.assertTrue(value.redeem(code, before + 1)['ok'])

    def test_a_failed_redemption_save_keeps_the_block_and_does_not_consume_the_code(self):
        def fail(_): raise OSError('simulated disk failure')
        value = policy(save=fail)
        code = core.totp(KEY, int(NOW // 30))
        with self.assertRaises(OSError): value.redeem(code, NOW)
        self.assertTrue(value.blocked(NOW))
        self.assertEqual(value.state['lastCounter'], -1)

    def test_rate_limit_persists_across_restart(self):
        value = policy()
        for offset in range(5):
            self.assertFalse(value.redeem('invalid', NOW + offset)['ok'])
        value = policy(state=copy.deepcopy(value.state))
        self.assertEqual(value.redeem(core.totp(KEY, int(NOW // 30)), NOW + 5)['error'], 'rate_limited')
        later = NOW + 305
        self.assertTrue(value.redeem(core.totp(KEY, int(later // 30)), later)['ok'])

    def test_test_stop_is_idempotent_and_rejected_in_production(self):
        self.assertEqual(policy().test_stop(NOW)['error'], 'test_only')
        value = policy('control')
        self.assertTrue(value.test_stop(NOW)['paused'])
        self.assertTrue(value.test_stop(NOW)['paused'])

    def test_control_never_blocks_and_test_expiration_is_safe(self):
        self.assertFalse(policy('control').blocked(NOW))
        value = policy('shield')
        self.assertTrue(value.blocked(NOW))
        self.assertFalse(value.blocked(NOW + 60))
        self.assertTrue(value.status(NOW + 60)['paused'])

    def test_failed_disk_write_does_not_grant_extension(self):
        def fail(_): raise OSError('simulated disk failure')
        value = policy(save=fail)
        with self.assertRaises(OSError): value.extend(NOW)
        self.assertTrue(value.blocked(NOW))
        self.assertTrue(value.status(NOW)['extensionAvailable'])

    def test_invalid_persisted_state_is_rejected(self):
        with self.assertRaises(ValueError): policy(state={})
        bad = {**core.default_state(), 'allowedUntil': float('nan')}
        with self.assertRaises(ValueError): policy(state=bad)

    def test_atomic_file_modes_and_symlink_protection(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'state.json'
            core.atomic_json(path, core.default_state())
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertTrue(json.loads(core.read_secure(path, private=True, owner=os.getuid()))['paused'])
            link = Path(folder) / 'link'
            link.symlink_to(path)
            with self.assertRaises(OSError): core.read_secure(link, owner=os.getuid())
            if os.getuid() != 0:
                with self.assertRaises(ValueError): core.read_secure(path, private=True)


class ControllerTests(unittest.TestCase):
    def setup_controller(self, mode='shield'):
        calls, events = [], []
        def execute(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, b'pid = 123\n', b'')
        control = runtime.Controller(policy(mode), publish=lambda: events.append('pause_saved'),
                                     finish=lambda: events.append('finalize'), execute=execute)
        return control, calls, events

    def test_valid_code_in_production_cancels_pending_sleep_and_keeps_service(self):
        control, calls, events = self.setup_controller('production')
        control.report(dict(unlocked=True, ready=True), 100)
        self.assertTrue(control.request_sleep(NOW, 100)['sleepPending'])
        code = core.totp(KEY, int(NOW // 30))
        response = control.redeem(code, NOW, 100.1)
        self.assertTrue(response['redeemed'])
        self.assertFalse(response['blocked'])
        self.assertFalse(response['paused'])
        self.assertFalse(response['sleepPending'])
        self.assertFalse(control.stopping)
        control.tick(NOW + 1, 101, os.getuid())
        self.assertFalse(calls)
        self.assertFalse(events)

    def test_valid_code_in_a_test_finalizes_the_test(self):
        control, _, events = self.setup_controller()
        code = core.totp(KEY, int(NOW // 30))
        response = control.redeem(code, NOW, 100)
        self.assertTrue(response['redeemed'])
        self.assertTrue(response['paused'])
        self.assertFalse(response['blocked'])
        self.assertTrue(control.stopping)
        self.assertEqual(events, ['pause_saved', 'finalize'])
        resumed = policy(state={**control.policy.state, 'paused': False})
        self.assertTrue(resumed.blocked(NOW + 1))

    def test_control_mode_never_requests_sleep(self):
        control, calls, _ = self.setup_controller('control')
        for second in range(30):
            control.tick(NOW + second, 100 + second, os.getuid())
        self.assertFalse(calls)

    def test_no_sleep_test_keeps_enforcement_but_never_calls_pmset(self):
        control, calls, events = self.setup_controller()
        control.policy.config['testSleepEnabled'] = False
        for second in range(60):
            control.report(dict(unlocked=True, ready=True), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
            self.assertTrue(control.policy.blocked(NOW + second))
        self.assertFalse(calls)
        self.assertTrue(control.status(NOW + 59, 159)['inputReady'])
        control.tick(NOW + 60, 160, os.getuid())
        self.assertEqual(events, ['pause_saved', 'finalize'])
        self.assertFalse(calls)

    def test_healthy_production_shield_stays_visible_beyond_the_sleep_grace(self):
        control, calls, _ = self.setup_controller('production')
        for second in range(90):
            control.report(dict(unlocked=True, ready=True), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
            self.assertTrue(control.policy.blocked(NOW + second))
        self.assertFalse(calls)
        self.assertIsNone(control.deadline)
        self.assertFalse(control.status(NOW + 89, 189)['automaticSleep'])

    def test_no_sleep_test_still_stops_if_input_capture_fails(self):
        control, calls, events = self.setup_controller()
        control.policy.config['testSleepEnabled'] = False
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        control.report(dict(unlocked=True, ready=False), 101)
        control.tick(NOW + 1, 101, os.getuid())
        self.assertFalse(calls)
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_sleep_after_twenty_seconds_and_no_sleep_after_stop(self):
        control, calls, events = self.setup_controller()
        for second in range(21):
            control.report(dict(unlocked=True, ready=True), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
            if second < 20: self.assertFalse(calls)
        self.assertEqual(calls, [['/usr/bin/pmset', 'sleepnow']])
        control.shutdown('test_button')
        control.shutdown('test_button')
        control.tick(NOW + 21, 121, os.getuid())
        self.assertEqual(len(calls), 1)
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_explicit_sleep_releases_filter_before_pmset_on_a_visible_shield(self):
        for mode in ('production', 'shield'):
            with self.subTest(mode=mode):
                control, calls, events = self.setup_controller(mode)
                if mode == 'shield':
                    control.policy.config['testSleepEnabled'] = False
                control.report(dict(unlocked=True, ready=True), 100)
                control.tick(NOW, 100, os.getuid())
                response = control.request_sleep(NOW, 100)
                self.assertTrue(response['ok'] and response['sleepPending'])
                self.assertFalse(calls)
                control.report(dict(unlocked=True, ready=False), 100.25)
                control.tick(NOW + .25, 100.25, os.getuid())
                self.assertFalse(calls)
                control.tick(NOW + .5, 100.5, os.getuid())
                self.assertEqual(calls, [['/usr/bin/pmset', 'sleepnow']])
                control.tick(NOW + .75, 100.75, os.getuid())
                self.assertFalse(control.stopping)
                self.assertFalse(events)

    def test_explicit_stop_cancels_pending_sleep(self):
        control, calls, _ = self.setup_controller()
        control.report(dict(unlocked=True, ready=True), 100)
        self.assertTrue(control.request_sleep(NOW, 100)['ok'])
        control.shutdown('test_button')
        control.tick(NOW + 1, 101, os.getuid())
        self.assertFalse(calls)

    def test_failed_manual_sleep_reports_error_and_keeps_protection(self):
        control, _, _ = self.setup_controller()
        control.policy.config['testSleepEnabled'] = False
        control.report(dict(unlocked=True, ready=True), 100)
        self.assertTrue(control.request_sleep(NOW, 100)['sleepPending'])
        control.execute = lambda args: subprocess.CompletedProcess(args, 1)
        control.tick(NOW + .5, 100.5, os.getuid())
        reply = control.status(NOW + .5, 100.5)
        self.assertTrue(reply['sleepError'])
        self.assertTrue(reply['blocked'])
        self.assertFalse(reply['sleepPending'])

    def test_manual_sleep_is_rejected_on_password_screen_or_stale_health(self):
        control, calls, _ = self.setup_controller()
        self.assertFalse(control.request_sleep(NOW, 100)['ok'])
        control.report(dict(unlocked=False, ready=False), 100)
        self.assertFalse(control.request_sleep(NOW, 100)['ok'])
        control.report(dict(unlocked=True, ready=True), 100)
        self.assertFalse(control.request_sleep(NOW + 2, 102)['ok'])
        self.assertFalse(calls)

    def test_reboot_reconstructs_production_policy_and_recovers_missing_agent(self):
        before = policy()
        # Recreate from JSON as a fresh boot would, without activation or resetting state.
        state = json.loads(json.dumps(before.state))
        config = json.loads(json.dumps(before.config))
        restored = core.Policy(config, KEY, state)
        calls = []
        def execute(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 1 if 'print' in args else 0, b'', b'')
        control = runtime.Controller(restored, execute=execute)
        control.tick(NOW + 120, 5, 0)  # login/FileVault screen: no sleep or interception.
        self.assertFalse(calls)
        self.assertFalse(restored.state['paused'])
        control.recover(6, NOW + 120)
        self.assertTrue(any('bootstrap' in args for args in calls))
        self.assertTrue(any('kickstart' in args for args in calls))
        self.assertTrue(restored.blocked(NOW + 120))
        control.report(dict(unlocked=True, ready=True), 7)
        control.tick(NOW + 122, 7, os.getuid())
        self.assertIsNone(control.deadline)

    def test_reboot_preserves_remaining_extension_then_blocks_again(self):
        before = policy()
        before.extend(NOW)
        restored = policy(state=json.loads(json.dumps(before.state)))
        self.assertFalse(restored.blocked(NOW + 120))
        self.assertTrue(restored.blocked(NOW + 900))
        self.assertFalse(restored.extend(NOW + 900)['ok'])

    def test_production_only_starts_the_agent_during_effective_blocks(self):
        calls = []
        def execute(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, b'state = exited\n', b'')
        control = runtime.Controller(policy(), execute=execute)
        control.recover(100, NOW - 301)
        self.assertEqual(calls, [])
        control.recover(101, NOW)
        self.assertEqual([args[1] for args in calls], ['print', 'kickstart'])
        self.assertNotIn('-k', calls[-1])
        calls.clear()
        control.policy.extend(NOW)
        control.recover(103, NOW + 1)
        self.assertEqual(calls, [])
        control.recover(104, NOW + 900)
        self.assertEqual([args[1] for args in calls], ['print', 'kickstart'])
        calls.clear()
        self.assertTrue(control.redeem(core.totp(KEY, int((NOW + 900) // 30)), NOW + 900, 104)['ok'])
        control.recover(106, NOW + 901)
        self.assertEqual(calls, [])
        control.recover(107, NOW + 86400)
        self.assertEqual([args[1] for args in calls], ['print', 'kickstart'])

    def test_autostart_disabled_waits_for_logout_not_fast_user_switching(self):
        control, _, events = self.setup_controller('production')
        uid = control.policy.config['targetUID']
        control.policy.config['serviceAutoStart'] = False
        domain = f'gui/{uid}'
        print_domain = ['/bin/launchctl', 'print', domain]
        exists = subprocess.CompletedProcess(print_domain, 0, b'', b'')
        missing = subprocess.CompletedProcess(print_domain, 113, b'', b'Could not find domain for user gui')
        control.execute = mock.Mock(side_effect=[exists, missing])
        control.tick(NOW, 100, uid)
        control.tick(NOW + 2, 102, uid + 1)
        self.assertEqual(events, [])
        self.assertFalse(control.policy.state['paused'])
        control.tick(NOW + 4, 104, 0)
        self.assertEqual(control.execute.call_args_list, [mock.call(print_domain), mock.call(print_domain)])
        self.assertEqual(events, ['pause_saved', 'finalize'])
        self.assertEqual(control.policy.state['reason'], 'autostart_disabled')

    def test_reboot_after_test_deadline_cannot_turn_test_into_permanent_protection(self):
        before = policy('shield')
        restored = policy('shield', state=json.loads(json.dumps(before.state)))
        events = []
        control = runtime.Controller(restored, publish=lambda: events.append('pause'), finish=lambda: events.append('finish'))
        control.tick(NOW + 63, 5, os.getuid())
        self.assertEqual(events, ['pause', 'finish'])
        self.assertFalse(restored.blocked(NOW + 63))
        self.assertEqual(restored.state['reason'], 'test_timeout')

    def test_production_waits_for_a_sustained_filter_failure(self):
        control, calls, _ = self.setup_controller('production')
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        for second in range(1, 4):
            control.report(dict(unlocked=True, ready=False), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
            if second < 3:
                self.assertFalse(calls)
        self.assertEqual(calls, [['/usr/bin/pmset', 'sleepnow']])

    def test_production_sleep_attempt_is_saved_before_pmset_and_failure_pauses(self):
        control, _, events = self.setup_controller('production')
        saved = []
        control.policy.save = saved.append
        def failed_sleep(args):
            self.assertEqual(args, ['/usr/bin/pmset', 'sleepnow'])
            self.assertEqual(saved[-1]['automaticSleepPeriod'], control.policy.current_period(NOW))
            return subprocess.CompletedProcess(args, 1)
        control.execute = mock.Mock(side_effect=failed_sleep)
        for second in range(5):
            control.report(dict(unlocked=True, ready=False), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
        control.execute.assert_called_once()
        self.assertEqual(saved[-1]['reason'], 'filter_unavailable')
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_production_continued_filter_failure_after_wake_does_not_sleep_again(self):
        control, calls, events = self.setup_controller('production')
        for second in range(3):
            control.report(dict(unlocked=True, ready=False), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
        self.assertEqual(len(calls), 1)
        control.report(dict(unlocked=False, ready=False, woke=True), 110)
        control.tick(NOW + 10, 110, os.getuid())
        self.assertFalse(events)
        for second in range(11, 16):
            control.report(dict(unlocked=True, ready=False), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
        self.assertEqual(calls, [['/usr/bin/pmset', 'sleepnow']])
        self.assertEqual(control.policy.state['reason'], 'filter_unavailable')
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_production_filter_recovery_after_wake_keeps_the_shield(self):
        control, calls, events = self.setup_controller('production')
        for second in range(3):
            control.report(dict(unlocked=True, ready=False), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
        control.report(dict(unlocked=True, ready=True, woke=True), 110)
        for second in range(10, 18):
            control.report(dict(unlocked=True, ready=True), 100 + second)
            control.tick(NOW + second, 100 + second, os.getuid())
        self.assertEqual(calls, [['/usr/bin/pmset', 'sleepnow']])
        self.assertFalse(events)
        self.assertTrue(control.policy.blocked(NOW + 17))

    def test_first_heartbeat_allows_appkit_activation_but_cannot_disable_enforcement(self):
        control, calls, _ = self.setup_controller()
        control.report(dict(unlocked=True, ready=False), 100)
        control.tick(NOW, 100, os.getuid())
        self.assertFalse(calls)
        control.report(dict(unlocked=True, ready=True), 100.25)
        control.tick(NOW + 0.25, 100.25, os.getuid())
        self.assertFalse(calls)
        broken, failed_calls, _ = self.setup_controller('production')
        for second in range(3):
            broken.report(dict(unlocked=True, ready=False), 100 + second)
            broken.tick(NOW + second, 100 + second, os.getuid())
        self.assertEqual(failed_calls, [['/usr/bin/pmset', 'sleepnow']])

    def test_shield_test_stops_if_keyboard_filter_fails(self):
        control, calls, events = self.setup_controller()
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        control.report(dict(unlocked=True, ready=False), 101)
        control.tick(NOW + 1, 101, os.getuid())
        self.assertTrue(control.stopping)
        self.assertTrue(control.policy.state['paused'])
        self.assertFalse(calls)
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_shield_test_stops_on_missing_heartbeat_instead_of_restarting_or_sleeping(self):
        control, calls, events = self.setup_controller()
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        control.tick(NOW + 2, 102, os.getuid())
        control.recover(105, NOW + 5)
        self.assertFalse(calls)
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_stale_heartbeat_cannot_kill_a_running_gui(self):
        control, calls, _ = self.setup_controller('production')
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        control.recover(105, NOW + 5)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][1], 'print')
        self.assertFalse(any('kickstart' in args for args in calls))

    def test_shield_test_crash_is_not_restarted(self):
        control, calls, events = self.setup_controller()
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        def exited(args):
            calls.append(args)
            return subprocess.CompletedProcess(args, 0, b'state = exited\n', b'')
        control.execute = exited
        control.recover(104, NOW + 4)
        self.assertEqual(len(calls), 1)
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_login_screen_is_not_slept_or_filtered(self):
        control, calls, _ = self.setup_controller()
        control.report(dict(unlocked=False, ready=False), 100)
        control.tick(NOW, 100, os.getuid())
        self.assertFalse(calls)

    def test_wake_does_not_use_unlocked_status_from_before_sleep(self):
        control, calls, _ = self.setup_controller('production')
        control.report(dict(unlocked=True, ready=True), 100)
        control.tick(NOW, 100, os.getuid())
        control.tick(NOW + 3600, 101, os.getuid())
        self.assertFalse(calls)
        self.assertFalse(control.health['unlocked'])
        control.report(dict(unlocked=False, ready=False, woke=True), 101.1)
        control.tick(NOW + 3600.1, 101.1, os.getuid())
        self.assertFalse(calls)
        control.report(dict(unlocked=True, ready=True), 102)
        control.tick(NOW + 3601, 102, os.getuid())
        self.assertIsNone(control.deadline)

    def test_expired_test_stops_before_a_sleep_request(self):
        control, calls, events = self.setup_controller()
        control.tick(NOW + 61, 100, os.getuid())
        self.assertFalse(calls)
        self.assertEqual(events, ['pause_saved', 'finalize'])

    def test_stop_still_finalizes_if_disk_writes_fail(self):
        def fail(): raise OSError('simulated failure')
        events = []
        control = runtime.Controller(policy('control', save=lambda _: fail()),
                                     publish=fail, finish=lambda: events.append('finalized'))
        control.shutdown('test_button')
        self.assertTrue(control.stopping)
        self.assertEqual(events, ['finalized'])


class SocketTests(unittest.TestCase):
    def test_real_local_socket_stop_and_authenticated_health(self):
        value = policy('control', secret=None)
        events = []
        controller = runtime.Controller(value, publish=lambda: events.append('pause'),
                                        finish=lambda: events.append('finish'))
        with tempfile.TemporaryDirectory(prefix='nls-') as folder:
            path = str(Path(folder) / 'socket')
            with runtime.Server(path, controller) as server:
                thread = threading.Thread(target=server.serve_forever,
                                          kwargs={'poll_interval': 0.01}, daemon=True)
                thread.start()
                def request(data):
                    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
                        connection.settimeout(2)
                        connection.connect(path)
                        connection.sendall(json.dumps(data).encode() + b'\n')
                        with connection.makefile('rb') as stream: return json.loads(stream.readline())
                try:
                    with mock.patch.object(runtime.time, 'time', return_value=NOW):
                        self.assertFalse(request(dict(command='status'))['paused'])
                        self.assertEqual(request(dict(command='sleep_now'))['error'], 'untrusted_client')
                        self.assertEqual(request(dict(command='power_off'))['error'], 'unknown_command')
                        request(dict(command='status', agent=True, ready=True, unlocked=True))
                        self.assertEqual(controller.health['at'], 0)
                        self.assertTrue(request(dict(command='test_stop'))['paused'])
                        self.assertTrue(request(dict(command='test_stop'))['paused'])
                        self.assertTrue(request(dict(command='status'))['paused'])
                        self.assertEqual(events, ['pause', 'finish'])
                finally:
                    server.shutdown(); thread.join(timeout=2)

    def test_stale_rollback_cannot_disable_a_new_generation(self):
        with mock.patch.object(daemon, 'require_root'), \
             mock.patch.object(core, 'read_secure', return_value=json.dumps(dict(generation='new', paused=False))), \
             mock.patch.object(runtime, 'persist_pause') as pause, \
             mock.patch.object(runtime, 'detached_finalizer') as finish:
            daemon.rollback(0, 'old', os.getuid())
            pause.assert_not_called(); finish.assert_not_called()

    def test_independent_rollback_finalizes_even_if_pause_cannot_be_saved(self):
        with mock.patch.object(daemon, 'require_root'), \
             mock.patch.object(core, 'read_secure', return_value=json.dumps(dict(generation='test', paused=False))), \
             mock.patch.object(runtime, 'persist_pause', side_effect=OSError('disk full')), \
             mock.patch.object(runtime, 'detached_finalizer') as finish:
            with self.assertRaises(OSError):
                daemon.rollback(0, 'test', 501)
            finish.assert_called_once_with(501)


if __name__ == '__main__': unittest.main()
