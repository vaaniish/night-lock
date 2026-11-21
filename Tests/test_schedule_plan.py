from datetime import datetime
import json
from pathlib import Path
import unittest

import core
import schedule_plan as plan


def stamp(value): return datetime.fromisoformat(value).timestamp()


class SchedulePlanTests(unittest.TestCase):
    def setUp(self):
        self.config = dict(core.default_config(501), scheduleConfigured=True)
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
