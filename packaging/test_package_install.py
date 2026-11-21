from contextlib import nullcontext
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from scripts import package_install


class PackageInstallTests(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        root = Path(self.folder.name)
        self.config = root / 'config.json'
        self.marker = root / 'runtime.json'
        self.private_state = root / 'state.json'
        self.config.write_text('{"targetUID": 502}')
        self.marker.write_text('{"paused": true}')
        self.private_state.write_text('{"paused": true}')
        core = package_install.core
        read_secure = core.read_secure
        patches = (
            patch.object(core, 'CONFIG', self.config),
            patch.object(core, 'RUNTIME', self.marker),
            patch.object(core, 'STATE_DIR', root),
            patch.object(core, 'read_secure', lambda path, private=False: read_secure(path, private, os.getuid())),
            patch.object(package_install.manage, 'loaded', return_value=False),
        )
        self.private_state.chmod(0o600)
        for item in patches:
            item.start()
            self.addCleanup(item.stop)

    def test_paused_update_preserves_existing_target_account(self):
        self.assertEqual(package_install.paused_target_uid(), 502)

    def test_armed_marker_refuses_update_even_when_jobs_are_unloaded(self):
        self.marker.write_text('{"paused": false}')
        with self.assertRaisesRegex(ValueError, 'Stop NightLock'):
            package_install.paused_target_uid()

    def test_loaded_agent_refuses_update_even_when_markers_are_paused(self):
        with patch.object(package_install.manage, 'loaded',
                          side_effect=lambda job: job == 'gui/502/local.nightlock.agent'):
            with self.assertRaisesRegex(ValueError, 'Stop NightLock'):
                package_install.paused_target_uid()

    def test_private_state_must_also_be_paused(self):
        self.private_state.write_text('{"paused": false}')
        with self.assertRaisesRegex(ValueError, 'Stop NightLock'):
            package_install.paused_target_uid()

    def test_update_rechecks_protection_after_entering_shared_lock(self):
        self.marker.write_text('{"paused": false}')
        with patch.object(package_install, 'choose_installation', return_value=('update', 502)), \
                patch.object(package_install, 'bundle_version', return_value=(2, 1, 0)), \
                patch.object(package_install, 'verified_code_hash', return_value=b'1234'), \
                patch.object(package_install.manage.runtime, 'pairing_lock', return_value=nullcontext()), \
                patch.object(package_install.manage, 'update') as update:
            with self.assertRaisesRegex(ValueError, 'Stop NightLock'):
                package_install.main('postinstall', '/')
            update.assert_not_called()
