from datetime import datetime
import json
from pathlib import Path
import unittest
from unittest import mock

import core
import manage
import runtime
import schedule_plan as plan


def stamp(value): return datetime.fromisoformat(value).timestamp()


class SchedulePlanTests(unittest.TestCase):
    def setUp(self):
        self.config = dict(core.default_config(501), scheduleConfigured=True)
        self.now = stamp('2026-11-18T23:30:00+03:00')

    def test_initial_schedule_is_saved_immediately_only_while_paused(self):
        value, result = plan.edit(core.default_config(501), True, 1320, 420, 'Asia/Tokyo', self.now)
        self.assertTrue(result['initial'])
        self.assertEqual(value['timeZone'], 'Asia/Tokyo')
        value, result = plan.edit(core.default_config(501), False, 1320, 420, 'Asia/Tokyo', self.now)
        self.assertFalse(result['initial'])
        self.assertEqual(value['timeZone'], 'Europe/Moscow')

    def test_current_overnight_interval_cannot_be_shortened(self):
        value, pending = plan.edit(self.config, False, 1320, 420, 'Europe/Moscow', self.now)
        self.assertEqual(pending['effectiveAt'], stamp('2026-11-19T00:00:00+03:00'))
        self.assertIsNotNone(plan.current_period(value, stamp('2026-11-19T07:59:59+03:00')))
        self.assertIsNone(plan.current_period(value, stamp('2026-11-19T08:00:00+03:00')))
        self.assertIsNotNone(plan.current_period(value, stamp('2026-11-19T22:00:00+03:00')))

    def test_overlapping_new_period_is_merged_and_extension_not_restored(self):
        state = {**core.default_state(), 'paused': False}
        original = core.Policy(self.config, state=state)
        original.extend(self.now)
        value, _ = plan.edit(self.config, False, 60, 600, 'Europe/Moscow', self.now)
        restarted = core.Policy(value, state=original.state)
        after = stamp('2026-11-19T09:00:00+03:00')
        self.assertTrue(restarted.blocked(after))
        self.assertFalse(restarted.extend(after)['ok'])
        self.assertEqual(plan.current_period(value, after)[1], stamp('2026-11-19T10:00:00+03:00'))

    def test_repeat_edit_replaces_pending_revision_and_survives_restart(self):
        first, _ = plan.edit(self.config, True, 1200, 400, 'UTC', self.now)
        second, _ = plan.edit(first, True, 1300, 500, 'Asia/Tokyo', self.now + 30)
        loaded = json.loads(json.dumps(second))
        self.assertEqual(len(loaded['scheduleRevisions']), 1)
        self.assertEqual(plan.effective(loaded, self.now)['timeZone'], 'Europe/Moscow')
        at = loaded['scheduleRevisions'][0]['effectiveAt']
        self.assertEqual(plan.effective(loaded, at - 1)['timeZone'], 'Europe/Moscow')
        self.assertEqual(plan.effective(loaded, at)['timeZone'], 'Asia/Tokyo')

    def test_timezone_intervals_are_absolute_not_assumed_moscow(self):
        value = dict(self.config, startMinute=1320, endMinute=420, timeZone='America/New_York')
        inside = stamp('2026-11-19T03:00:00+00:00')
        outside = stamp('2026-11-19T13:00:00+00:00')
        self.assertIsNotNone(plan.current_period(value, inside))
        self.assertIsNone(plan.current_period(value, outside))
        tokyo = dict(value, timeZone='Asia/Tokyo')
        self.assertIsNone(plan.current_period(tokyo, inside))

    def test_timezone_edit_never_becomes_effective_today_in_either_zone(self):
        from zoneinfo import ZoneInfo
        value, pending = plan.edit(self.config, True, 1320, 420, 'America/New_York', self.now)
        self.assertGreater(datetime.fromtimestamp(pending['effectiveAt'], ZoneInfo('America/New_York')).date(),
                           datetime.fromtimestamp(self.now, ZoneInfo('America/New_York')).date())
        revised, _ = plan.edit(value, True, 1300, 400, 'Asia/Tokyo', self.now + 1)
        self.assertEqual(len(revised['scheduleRevisions']), 1)

    def test_dst_gap_and_repeated_hour_are_deterministic(self):
        value = dict(self.config, startMinute=150, endMinute=240, timeZone='America/New_York')
        period = plan.current_period(value, stamp('2026-03-08T03:45:00-04:00'))
        self.assertEqual(period[0], stamp('2026-03-08T03:30:00-04:00'))
        value['startMinute'] = 90
        period = plan.current_period(value, stamp('2026-11-01T01:45:00-05:00'))
        self.assertEqual(period[0], stamp('2026-11-01T01:30:00-04:00'))

    def test_compaction_preserves_period_identity_and_used_extension(self):
        value, _ = plan.edit(self.config, True, 1320, 420, 'Europe/Moscow', self.now)
        later = self.now + 10 * 86400
        before = plan.current_period(value, later)[2]
        updated, _ = plan.edit(value, False, 1300, 400, 'UTC', later)
        self.assertEqual(plan.current_period(updated, later)[2], before)

    def test_invalid_equal_times_and_unknown_zone_do_not_modify_input(self):
        before = json.dumps(self.config)
        for start, end, zone in [(10, 10, 'UTC'), (0, 1440, 'UTC'), (100, 200, 'Not/AZone')]:
            with self.assertRaises((ValueError, KeyError)):
                plan.edit(self.config, True, start, end, zone, self.now)
        self.assertEqual(json.dumps(self.config), before)

    def test_cli_writes_config_without_activating_or_stopping_protection(self):
        import tempfile
        with tempfile.TemporaryDirectory() as folder:
            destination = Path(folder) / 'config.json'
            def read(path, private=False):
                return json.dumps({'paused': True})
            with mock.patch.object(manage, 'require_root'), \
                 mock.patch.object(manage, 'config', return_value=self.config), \
                 mock.patch.object(core, 'CONFIG', destination), \
                 mock.patch.object(core, 'read_secure', side_effect=read), \
                 mock.patch.object(manage.time, 'time', return_value=self.now), \
                 mock.patch.object(runtime, 'stop_jobs') as stop:
                manage.save_schedule(1320, 420, 'UTC', 501)
            self.assertEqual(json.loads(destination.read_text())['scheduleRevisions'][0]['timeZone'], 'UTC')
            stop.assert_not_called()

    def test_localizations_cover_all_keys_and_preserve_placeholders(self):
        catalog = json.loads((Path(__file__).parents[1] / 'Resources/Localizations.json').read_text())
        self.assertEqual(len(catalog), 11)
        for language, values in catalog.items():
            self.assertEqual(set(values), set(catalog['en']), language)
            for key, value in values.items():
                self.assertTrue(value.strip(), (language, key))
                self.assertEqual(value.count('%1'), catalog['en'][key].count('%1'), (language, key))


if __name__ == '__main__': unittest.main()
