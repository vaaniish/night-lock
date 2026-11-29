from datetime import datetime
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import core
import schedule_plan as plan


def stamp(value): return datetime.fromisoformat(value).timestamp()


class SchedulePlanTests(unittest.TestCase):
    def setUp(self):
        self.config = dict(core.default_config(501), timeZone='Europe/Moscow', scheduleConfigured=True)
        self.now = stamp('2026-11-18T23:30:00+03:00')

    def test_save_defers_the_current_daytime_interval_until_the_next_occurrence(self):
        now = stamp('2026-11-18T13:01:00+03:00')
        value, selected = plan.edit(self.config, False, 780, 1140, 'Europe/Moscow', now)
        self.assertEqual(selected['effectiveAt'], now)
        self.assertEqual(plan.effective(value, now)['startMinute'], 780)
        policy = core.Policy(value, state=dict(core.default_state(), paused=False))
        self.assertFalse(policy.blocked(now))
        self.assertFalse(policy.blocked(stamp('2026-11-18T19:00:00+03:00')))
        self.assertTrue(policy.blocked(stamp('2026-11-19T13:00:00+03:00')))

    def test_immediate_save_during_overnight_interval_uses_previous_local_date(self):
        now = stamp('2026-11-19T05:00:00+09:00')
        value, _ = plan.edit(self.config, True, 1320, 420, 'Asia/Tokyo', now)
        self.assertIsNone(plan.current_period(value, now))
        period = plan.current_period(plan.start_current(value, now), now)
        self.assertEqual(period[:2], [stamp('2026-11-18T22:00:00+09:00'), stamp('2026-11-19T07:00:00+09:00')])

    def test_current_overnight_interval_cannot_be_shortened(self):
        value, selected = plan.edit(self.config, False, 1320, 420, 'Europe/Moscow', self.now)
        self.assertEqual(selected['effectiveAt'], self.now)
        self.assertIsNotNone(plan.current_period(value, stamp('2026-11-19T07:59:59+03:00')))
        self.assertIsNone(plan.current_period(value, stamp('2026-11-19T08:00:00+03:00')))
        self.assertIsNotNone(plan.current_period(value, stamp('2026-11-19T22:00:00+03:00')))

    def test_overlapping_new_period_preserves_enforced_end_until_start_now(self):
        saved = dict(self.config, startMinute=780, endMinute=900)
        now = stamp('2026-11-18T13:01:00+03:00')
        original = core.Policy(saved, state=dict(core.default_state(), paused=False))
        original.extend(now)
        value, _ = plan.edit(saved, False, 720, 1140, 'Europe/Moscow', now)
        restarted = core.Policy(json.loads(json.dumps(value)), state=original.state)
        after = stamp('2026-11-18T17:00:00+03:00')
        self.assertEqual(restarted.status(now)['periodEnd'], stamp('2026-11-18T15:00:00+03:00'))
        self.assertFalse(restarted.status(now)['extensionAvailable'])
        self.assertFalse(restarted.blocked(after))
        started = core.Policy(plan.start_current(value, after), state=original.state)
        self.assertTrue(started.blocked(after))
        self.assertFalse(started.extend(after)['ok'])
        self.assertEqual(started.status(after)['periodEnd'], stamp('2026-11-18T19:00:00+03:00'))

    def test_starting_an_overlapping_window_after_the_retained_end_keeps_the_used_allowance(self):
        original = dict(self.config, startMinute=1320, endMinute=1380)
        policy = core.Policy(original, state=dict(core.default_state(), paused=False))
        self.assertTrue(policy.extend(stamp('2026-11-18T22:05:00+03:00'))['ok'])
        value, _ = plan.edit(original, False, 1350, 1410, 'Europe/Moscow',
                             stamp('2026-11-18T22:15:00+03:00'), policy.state['usedNight'],
                             start_next_day=True)
        now = stamp('2026-11-18T23:05:00+03:00')
        restarted = core.Policy(plan.start_current(value, now), state=policy.state)
        self.assertTrue(restarted.blocked(now))
        self.assertFalse(restarted.status(now)['extensionAvailable'])

    def test_edit_cancels_legacy_future_revision(self):
        pending = dict(startMinute=1200, endMinute=400, timeZone='UTC', effectiveAt=self.now + 60)
        value, _ = plan.edit(dict(self.config, scheduleRevisions=[pending]), True, 1300, 500, 'Asia/Tokyo', self.now)
        loaded = json.loads(json.dumps(value))
        self.assertEqual(plan.effective(loaded, self.now)['timeZone'], 'Asia/Tokyo')
        self.assertEqual(plan.effective(loaded, self.now + 60)['timeZone'], 'Asia/Tokyo')

    def test_cancelled_revision_cannot_extend_the_current_restriction(self):
        pending = dict(startMinute=60, endMinute=600, timeZone='Europe/Moscow',
                       effectiveAt=stamp('2026-11-19T00:00:00+03:00'))
        value, _ = plan.edit(dict(self.config, scheduleRevisions=[pending]), False,
                             720, 1020, 'Europe/Moscow', self.now)
        self.assertIsNotNone(plan.current_period(value, stamp('2026-11-19T07:59:59+03:00')))
        self.assertIsNone(plan.current_period(value, stamp('2026-11-19T08:00:00+03:00')))

    def test_timezone_intervals_are_absolute_not_assumed_moscow(self):
        value = dict(self.config, startMinute=1320, endMinute=420, timeZone='America/New_York')
        inside = stamp('2026-11-19T03:00:00+00:00')
        outside = stamp('2026-11-19T13:00:00+00:00')
        self.assertIsNotNone(plan.current_period(value, inside))
        self.assertIsNone(plan.current_period(value, outside))
        tokyo = dict(value, timeZone='Asia/Tokyo')
        self.assertIsNone(plan.current_period(tokyo, inside))

    def test_new_schedule_follows_system_zone_without_saving_again(self):
        value = core.default_config(501)
        self.assertEqual(value['timeZone'], 'auto')
        now = stamp('2026-11-19T21:00:00+00:00')
        with tempfile.TemporaryDirectory() as folder:
            localtime = Path(folder) / 'localtime'
            with mock.patch.object(plan, 'LOCALTIME', localtime, create=True):
                localtime.symlink_to('/var/db/timezone/zoneinfo/Europe/Moscow')
                self.assertIsNotNone(plan.current_period(value, now))
                localtime.unlink()
                localtime.symlink_to('/var/db/timezone/zoneinfo/America/New_York')
                self.assertIsNone(plan.current_period(value, now))
                self.assertIsNotNone(plan.current_period(dict(value, timeZone='Europe/Moscow'), now))

    def test_automatic_schedule_defers_current_window_until_start_now(self):
        with mock.patch.object(Path, 'readlink', return_value=Path('/var/db/timezone/zoneinfo/Asia/Tokyo')):
            now = stamp('2026-11-19T05:00:00+09:00')
            value, _ = plan.edit(self.config, True, 1320, 420, 'auto', now)
            self.assertIsNone(plan.current_period(value, now))
            started = plan.start_current(value, now)
            self.assertEqual(plan.current_period(started, now)[1], stamp('2026-11-19T07:00:00+09:00'))

    def test_changing_system_zone_preserves_active_end_and_used_extension_after_restart(self):
        seen = []
        state = dict(core.default_state(), paused=False)
        value = dict(self.config, timeZone='auto', generation='running')
        end = stamp('2026-11-19T08:00:00+03:00')
        with mock.patch.object(Path, 'readlink', return_value=Path('/var/db/timezone/zoneinfo/Europe/Moscow')) as link:
            policy = core.Policy(value, state=state, save=seen.append)
            self.assertTrue(policy.extend(self.now)['ok'])
            link.return_value = Path('/var/db/timezone/zoneinfo/Asia/Tokyo')
            restored = core.Policy(value, state=json.loads(json.dumps(seen[-1])))
            self.assertTrue(restored.blocked(end - 1))
            self.assertFalse(restored.status(end - 1)['extensionAvailable'])
            self.assertEqual(restored.status(end - 1)['periodEnd'], end)
            self.assertFalse(restored.blocked(end))
            self.assertTrue(restored.blocked(stamp('2026-11-19T23:00:00+09:00')))

    def test_timezone_change_does_not_extend_current_window_when_new_local_hours_overlap(self):
        value = dict(self.config, timeZone='auto', generation='running')
        policy = core.Policy(value, state=dict(core.default_state(), paused=False))
        end = stamp('2026-11-19T08:00:00+03:00')
        with mock.patch.object(Path, 'readlink', return_value=Path('/var/db/timezone/zoneinfo/Europe/Moscow')) as link:
            self.assertEqual(policy.status(self.now)['periodEnd'], end)
            link.return_value = Path('/var/db/timezone/zoneinfo/Europe/London')
            self.assertEqual(policy.status(stamp('2026-11-19T00:00:00+00:00'))['periodEnd'], end)
            self.assertFalse(policy.blocked(end))
            self.assertTrue(policy.blocked(stamp('2026-11-19T23:00:00+00:00')))

    def test_automatic_window_already_open_at_apply_waits_even_after_zone_change(self):
        now = stamp('2026-11-18T21:00:00+00:00')
        with mock.patch.object(Path, 'readlink', return_value=Path('/var/db/timezone/zoneinfo/Europe/London')) as link:
            saved, _ = plan.edit(self.config, True, 1380, 480, 'auto', now)
            link.return_value = Path('/var/db/timezone/zoneinfo/Europe/Moscow')
            self.assertIsNone(plan.current_period(saved, now + 60))
            self.assertIsNotNone(plan.current_period(plan.start_current(saved, now + 60), now + 60))

    def test_automatic_window_is_enforced_even_if_the_snapshot_cannot_be_saved(self):
        value = dict(self.config, timeZone='auto', generation='running')
        with mock.patch.object(Path, 'readlink', return_value=Path('/var/db/timezone/zoneinfo/Europe/Moscow')), \
             self.assertLogs(level='ERROR'):
            policy = core.Policy(value, state=dict(core.default_state(), paused=False),
                                 save=mock.Mock(side_effect=OSError('disk full')))
            self.assertTrue(policy.blocked(self.now))
            self.assertEqual(policy.status(self.now)['periodEnd'], stamp('2026-11-19T08:00:00+03:00'))

    def test_paused_schedule_edit_transfers_consumed_extension_to_overlapping_interval(self):
        saved = dict(self.config, startMinute=780, endMinute=1140)
        now = stamp('2026-11-18T13:01:00+03:00')
        value, _ = plan.edit(saved, True, 720, 900, 'Europe/Moscow', now, '2026-11-18')
        updated, _ = plan.edit(value, True, 730, 900, 'Europe/Moscow', now + 2, '2026-11-18')
        resumed = core.Policy(plan.start_current(updated, now + 2),
                              state=dict(core.default_state(), paused=False, usedNight='2026-11-18'))
        self.assertFalse(resumed.status(now)['extensionAvailable'])
        self.assertFalse(resumed.blocked(stamp('2026-11-18T15:00:00+03:00')))

    def test_dst_gap_and_repeated_hour_are_deterministic(self):
        now = stamp('2026-03-08T03:10:00-04:00')
        value, _ = plan.edit(self.config, True, 150, 240, 'America/New_York', now)
        policy = core.Policy(value, state=dict(core.default_state(), paused=False))
        self.assertFalse(policy.blocked(now))
        after_gap = stamp('2026-03-08T03:45:00-04:00')
        self.assertTrue(policy.blocked(after_gap))
        period = plan.current_period(value, after_gap)
        self.assertEqual(period[0], stamp('2026-03-08T03:30:00-04:00'))
        repeated_hour = stamp('2026-11-01T01:45:00-05:00')
        value, _ = plan.edit(self.config, True, 90, 240, 'America/New_York', repeated_hour)
        self.assertIsNone(plan.current_period(value, repeated_hour))
        period = plan.current_period(plan.start_current(value, repeated_hour), repeated_hour)
        self.assertEqual(period[0], stamp('2026-11-01T01:30:00-04:00'))

    def test_save_defers_both_current_occurrences_when_dst_makes_them_overlap(self):
        now = stamp('2026-03-08T03:15:00-04:00')
        value, _ = plan.edit(self.config, True, 180, 165, 'America/New_York', now)
        armed = core.Policy(value, state=dict(core.default_state(), paused=False))
        self.assertFalse(armed.blocked(now))
        after_first_end = stamp('2026-03-08T04:00:00-04:00')
        self.assertFalse(armed.blocked(after_first_end))
        started = core.Policy(plan.start_current(value, after_first_end), state=armed.state)
        self.assertTrue(started.blocked(after_first_end))

    def test_legacy_revision_identity_survives_an_active_edit(self):
        old = dict(startMinute=1320, endMinute=420, timeZone='Europe/Moscow', effectiveAt=self.now - 86400)
        value = dict(self.config, scheduleRevisions=[old])
        before = plan.current_period(value, self.now)[2]
        updated, _ = plan.edit(value, False, 1300, 400, 'UTC', self.now)
        self.assertEqual(plan.current_period(updated, self.now)[2], before)

    def test_start_now_recognizes_an_active_legacy_revision_inside_its_first_window(self):
        now = stamp('2026-11-18T13:30:00+03:00')
        revision_at = stamp('2026-11-18T13:15:00+03:00')
        active = dict(startMinute=780, endMinute=900, timeZone='Europe/Moscow', effectiveAt=revision_at)
        pending = dict(startMinute=60, endMinute=120, timeZone='Asia/Tokyo', effectiveAt=now + 86400)
        value = dict(self.config, scheduleRevisions=[active, pending])
        started = plan.start_current(value, now)
        self.assertEqual(plan.current_period(started, now), [
            stamp('2026-11-18T13:00:00+03:00'), stamp('2026-11-18T15:00:00+03:00'),
            '2026-11-18@' + str(revision_at),
        ])
        self.assertEqual(started['scheduleRevisions'], [active, pending])

    def test_invalid_equal_times_and_unknown_zone_do_not_modify_input(self):
        before = json.dumps(self.config)
        for start, end, zone in [(10, 10, 'UTC'), (0, 1440, 'UTC'), (100, 200, 'Not/AZone')]:
            with self.assertRaises((ValueError, KeyError)):
                plan.edit(self.config, True, start, end, zone, self.now)
        self.assertEqual(json.dumps(self.config), before)

    def test_localizations_cover_all_keys_and_preserve_placeholders(self):
        catalog = json.loads((Path(__file__).parents[1] / 'Resources/Localizations.json').read_text())
        self.assertEqual(len(catalog), 11)
        for language, values in catalog.items():
            self.assertEqual(set(values), set(catalog['en']), language)
            for key, value in values.items():
                self.assertTrue(value.strip(), (language, key))
                self.assertEqual(value.count('%1'), catalog['en'][key].count('%1'), (language, key))


if __name__ == '__main__': unittest.main()
