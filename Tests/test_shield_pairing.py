import base64
from contextlib import ExitStack
from datetime import datetime
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest import mock
from urllib.parse import parse_qs, urlsplit

import core
import runtime


NOW = datetime.fromisoformat('2026-11-18T20:05:00+00:00').timestamp()
UID = 501


class ShieldPairingTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        temporary = stack.enter_context(tempfile.TemporaryDirectory())
        self.root = Path(temporary)
        self.secret_path = self.root / 'secret.json'
        self.state_path = self.root / 'state.json'
        self.socket_path = str(self.root / 's.sock')
        self.mono = 100
        self.commands = []
        config = core.default_config(UID)
        self.policy = core.Policy(config, state={**core.default_state(), 'paused': False},
                                  save=lambda state: core.atomic_json(self.state_path, state))
        self.controller = runtime.Controller(self.policy, execute=self.execute)
        stack.enter_context(mock.patch.object(core, 'STATE_DIR', self.root))
        stack.enter_context(mock.patch.object(core, 'RUNTIME', self.root / 'runtime.json'))
        stack.enter_context(mock.patch.object(runtime, 'peer_uid', return_value=UID))
        self.agent = stack.enter_context(mock.patch.object(runtime, 'agent_peer', return_value=True))
        stack.enter_context(mock.patch.object(runtime, 'time',
            SimpleNamespace(time=lambda: self.now, monotonic=lambda: self.mono)))
        stack.enter_context(mock.patch.object(runtime, 'console_uid', return_value=UID))
        server = stack.enter_context(runtime.Server(self.socket_path, self.controller))
        thread = threading.Thread(target=server.serve_forever, kwargs={'poll_interval': .01})
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)

    @property
    def now(self):
        return NOW + self.mono - 100

    def execute(self, arguments):
        self.commands.append(arguments)
        return subprocess.CompletedProcess(arguments, 0)

    def request(self, command, **data):
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(1)
            connection.connect(self.socket_path)
            connection.sendall(json.dumps(dict(command=command, **data)).encode() + b'\n')
            with connection.makefile('rb') as response:
                return json.loads(response.readline())

    def ready(self):
        self.request('status', agent=True, unlocked=True, ready=True)

    def start(self):
        self.ready()
        response = self.request('shield_pair_begin')
        self.assertTrue(response['ok'], response)
        uri = urlsplit(response['pairingUri'])
        self.assertEqual((uri.scheme, uri.netloc), ('otpauth', 'totp'))
        parameters = parse_qs(uri.query)
        self.assertEqual(parameters['issuer'], ['NightLock'])
        self.assertEqual(parameters['period'], ['30'])
        return response, base64.b32decode(parameters['secret'][0])

    def test_only_a_trusted_agent_with_an_active_ready_shield_can_request_pairing(self):
        self.ready()
        self.agent.return_value = False
        for command in ('shield_pair_begin', 'shield_pair_confirm', 'shield_pair_cancel'):
            self.assertEqual(self.request(command), {'ok': False, 'error': 'untrusted_client'})
        self.agent.return_value = True
        self.request('status', agent=True, unlocked=False, ready=False)
        self.assertEqual(self.request('shield_pair_begin')['error'], 'pairing_unavailable')
        self.policy.state['paused'] = True
        self.ready()
        self.assertEqual(self.request('shield_pair_begin')['error'], 'pairing_unavailable')
        self.assertFalse(self.secret_path.exists())

    def test_confirmation_persists_the_new_secret_without_pausing_or_reusing_the_code(self):
        _, secret = self.start()
        self.assertFalse(self.secret_path.exists())
        confirm = self.request('shield_pair_confirm', code=core.totp(secret, int(self.now // 30)))
        self.assertTrue(confirm['ok'] and confirm['paired'] and confirm['blocked'])
        self.assertNotIn('pairingUri', confirm)
        self.assertEqual(self.secret_path.stat().st_mode & 0o777, 0o600)
        self.assertEqual(base64.b32decode(json.loads(self.secret_path.read_text())['secret']), secret)
        self.assertEqual(json.loads((self.root / 'pairing.json').read_bytes()), {'paired': True})
        self.assertEqual(json.loads(self.state_path.read_text())['lastCounter'], int(self.now // 30))
        self.assertEqual(self.request('shield_pair_begin')['error'], 'pairing_unavailable')

    def test_existing_secret_on_disk_prevents_starting_enrollment(self):
        core.atomic_json(self.secret_path, {'secret': 'unchanged'})
        self.ready()
        self.assertEqual(self.request('shield_pair_begin'), {'ok': False, 'error': 'pairing_unavailable'})
        self.assertEqual(json.loads(self.secret_path.read_text()), {'secret': 'unchanged'})

    def test_cancel_rejects_confirmation_and_reopening_creates_a_different_secret(self):
        _, original = self.start()
        self.assertTrue(self.request('shield_pair_cancel')['ok'])
        self.assertEqual(self.request('shield_pair_confirm', code=core.totp(original, int(self.now // 30)))['error'],
                         'pairing_expired')
        _, next_secret = self.start()
        self.assertNotEqual(original, next_secret)
        self.assertFalse(self.secret_path.exists())

    def test_expired_pairing_is_discarded_even_while_shield_remains_ready(self):
        response, secret = self.start()
        self.mono += response['pairingExpiresIn'] + 1
        self.ready()
        self.assertEqual(self.request('shield_pair_confirm', code=core.totp(secret, int(self.now // 30)))['error'],
                         'pairing_expired')
        self.assertFalse(self.secret_path.exists())

    def test_failed_confirmation_is_rate_limited_and_eventually_discards_pairing(self):
        self.start()
        self.assertEqual(self.request('shield_pair_confirm', code='bogus')['error'], 'pairing_invalid_code')
        self.assertEqual(self.request('shield_pair_confirm', code='bogus')['error'], 'pairing_rate_limited')
        for _ in range(4):
            self.mono += 2
            self.ready()
            error = self.request('shield_pair_confirm', code='bogus')['error']
        self.assertEqual(error, 'pairing_attempts_exhausted')
        self.assertFalse(self.secret_path.exists())

    def test_reopening_qr_keeps_production_visible_and_retains_input_failure_fallback(self):
        finalize = mock.Mock()
        self.controller.finish = finalize
        first, _ = self.start()
        self.controller.tick(self.now, self.mono, UID)
        self.mono += 21
        self.ready()
        self.controller.tick(self.now, self.mono, UID)
        self.assertFalse(self.commands)
        self.assertTrue(self.request('shield_pair_cancel')['ok'])
        self.start()
        self.mono = 100 + first['pairingExpiresIn'] - .25
        self.ready()
        self.controller.tick(self.now, self.mono, UID)
        status = self.request('status')
        self.assertFalse(status['sleepPending'])
        self.assertFalse(status['automaticSleep'])
        self.assertFalse(self.commands)
        self.mono = 100 + first['pairingExpiresIn'] + 1
        self.ready()
        self.controller.tick(self.now, self.mono, UID)
        self.assertFalse(self.commands)
        for second in range(3):
            self.mono += 1
            self.controller.report(dict(unlocked=True, ready=False), self.mono)
            self.controller.tick(self.now, self.mono, UID)
            if second < 2:
                self.assertFalse(self.commands)
        self.assertEqual(self.commands, [['/usr/bin/pmset', 'sleepnow']])
        self.assertTrue(self.request('status')['blocked'])
        finalize.assert_not_called()


if __name__ == '__main__':
    unittest.main()
