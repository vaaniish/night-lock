from contextlib import ExitStack, nullcontext, redirect_stdout
from datetime import datetime
import io
import json
import unittest
from unittest import mock

import core
import manage


class StartNowDefermentTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.now = datetime.fromisoformat('2026-11-29T23:30:00+00:00').timestamp()
        self.config = dict(core.default_config(501), timeZone='Etc/UTC', scheduleConfigured=True)
        self.state = dict(core.default_state(), paused=False)
        self.context = stack.enter_context(mock.patch.object(manage, 'schedule_context',
                                                            return_value=(self.config, self.state, 'production')))
        self.running = stack.enter_context(mock.patch.object(manage, 'loaded', return_value=True))
        self.probe = stack.enter_context(mock.patch.object(manage, 'require_protection_permission'))
        self.save = stack.enter_context(mock.patch.object(core, 'atomic_json'))
        self.activate = stack.enter_context(mock.patch.object(manage, 'start_protection'))
        stack.enter_context(mock.patch.object(manage, 'require_root'))
        stack.enter_context(mock.patch.object(manage, 'pairing_lock', side_effect=lambda _: nullcontext()))
        stack.enter_context(mock.patch.object(manage.time, 'time', return_value=self.now))

    def start_now(self):
        output = io.StringIO()
        with redirect_stdout(output):
            manage.start_now(501)
        return json.loads(output.getvalue())

    def test_grace_returns_deadline_without_rearming_or_persisting_an_edit(self):
        self.state['allowedUntil'] = self.now + 900
        self.assertEqual(self.start_now(), dict(ok=False, deferredUntil=int(self.now + 900)))
        self.probe.assert_not_called()
        self.save.assert_not_called()
        self.activate.assert_not_called()

    def test_release_arriving_while_permission_is_checked_is_kept(self):
        released = dict(self.state, releasedPeriod=[self.now - 1800, self.now + 3600, 'test-release'])
        self.context.side_effect = [(self.config, self.state, 'production'), (self.config, released, 'production')]
        self.assertEqual(self.start_now(), dict(ok=False, deferredUntil=int(self.now + 3600)))
        self.probe.assert_called_once_with(501)
        self.save.assert_not_called()
        self.activate.assert_not_called()

    def test_paused_after_test_preserves_an_active_production_deferment(self):
        test_config = dict(self.config, mode='shield', testUntil=self.now + 60)
        paused = dict(self.state, paused=True, allowedUntil=self.now + 900, testAllowedUntil=self.now + 60)
        self.context.return_value = (test_config, paused, 'paused')
        self.running.return_value = False
        self.assertEqual(self.start_now(), dict(ok=False, deferredUntil=int(self.now + 900)))
        self.probe.assert_not_called()
        self.activate.assert_not_called()
