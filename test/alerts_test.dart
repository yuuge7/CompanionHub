import 'package:companion_hub/core/games.dart';
import 'package:companion_hub/core/reset_time.dart';
import 'package:companion_hub/data/models.dart';
import 'package:companion_hub/services/alert_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('energy alert', () {
    // Default Sleep Safe window: 23:00-07:00, summary at 08:00.
    const settings = AppSettings();

    /// Re:1999 (1 per 6 minutes, cap 240) reaching its cap at [capAt].
    EnergyState cappingAt(DateTime capAt) => EnergyState(
          game: GameId.re1999,
          energy: 140,
          updatedAtMs:
              capAt.subtract(const Duration(hours: 10)).millisecondsSinceEpoch,
        );

    test('warns 30 minutes ahead during the day', () {
      final plan = AlertScheduler.planEnergy(
          cappingAt(DateTime(2026, 7, 10, 15)), settings)!;
      expect(plan.at, DateTime(2026, 7, 10, 14, 30));
      expect(plan.silent, isFalse);
    });

    test('cap at night becomes a silent summary the next morning', () {
      for (final capAt in [
        DateTime(2026, 7, 10, 23, 30),
        DateTime(2026, 7, 11, 3),
      ]) {
        final plan = AlertScheduler.planEnergy(cappingAt(capAt), settings)!;
        expect(plan.at, DateTime(2026, 7, 11, 8));
        expect(plan.silent, isTrue);
      }
    });

    test('no alarm at night when the cap itself falls after waking up', () {
      final plan = AlertScheduler.planEnergy(
          cappingAt(DateTime(2026, 7, 10, 7, 10)), settings)!;
      expect(plan.at, DateTime(2026, 7, 10, 7),
          reason: '06:40 is still inside the sleep window');
      expect(plan.silent, isFalse);
      expect(
          AlertScheduler.planEnergy(cappingAt(DateTime(2026, 7, 10, 7, 10)),
                  settings.copyWith(sleepSafeEnabled: false))!
              .at,
          DateTime(2026, 7, 10, 6, 40));
    });

    test('sleeping past the summary hour does not delay it by a day', () {
      final late =
          settings.copyWith(sleepStartMinutes: 2 * 60, sleepEndMinutes: 600);
      final plan = AlertScheduler.planEnergy(
          cappingAt(DateTime(2026, 7, 10, 8, 30)), late)!;
      expect(plan.at, DateTime(2026, 7, 10, 10));
      expect(plan.silent, isTrue);
    });

    test('nothing to announce when set at or above the cap', () {
      final st = EnergyState(
          game: GameId.re1999,
          energy: 240,
          updatedAtMs: DateTime(2026, 7, 10).millisecondsSinceEpoch);
      expect(AlertScheduler.planEnergy(st, settings), isNull);
    });
  });

  group('burn warning', () {
    const settings = AppSettings();
    final reset = GameId.nte.config.reset;
    // A Wednesday, whatever the time zone.
    final now = DateTime.utc(2026, 7, 8, 12);
    final weekStart = lastWeeklyReset(DateTime.monday, reset, now);
    final thisReset = nextWeeklyReset(DateTime.monday, reset, now);
    final nextReset = nextWeeklyReset(DateTime.monday, reset, thisReset);
    Map<String, NteWeeklyState> weekly(List<bool> done, [DateTime? start]) => {
          'nte': NteWeeklyState(
              tycoonLevel: 1,
              done: done,
              weekStartMs: (start ?? weekStart).millisecondsSinceEpoch),
        };

    test('lists what is unfinished this week', () {
      final plan = AlertScheduler.planBurnWarning(
          weekly([true, true, true, false]), settings, now)!;
      expect(plan.resetAt, thisReset);
      expect(plan.at.isBefore(thisReset), isTrue);
      expect(plan.at.hour, kNteBurnWarningHour);
      expect(plan.lines, ['Realm of Greed']);
    });

    test('once done, next week is planned with every limit open', () {
      final plan = AlertScheduler.planBurnWarning(
          weekly([true, true, true, true]), settings, now)!;
      expect(plan.resetAt, nextReset);
      expect(plan.lines, [kNteWeeklyTasks.join(', ')]);
    });

    test('after this week\'s slot, next week does not repeat its leftovers',
        () {
      final plan = AlertScheduler.planBurnWarning(
          weekly([true, true, true, false]),
          settings,
          AlertScheduler.burnWarningTime(thisReset)
              .add(const Duration(minutes: 1)))!;
      expect(plan.resetAt, nextReset);
      expect(plan.lines, [kNteWeeklyTasks.join(', ')]);
    });

    test('last week\'s ticks do not count for this week', () {
      final plan = AlertScheduler.planBurnWarning(
          weekly([true, true, true, true],
              weekStart.subtract(const Duration(days: 7))),
          settings,
          now)!;
      expect(plan.resetAt, thisReset);
      expect(plan.lines, [kNteWeeklyTasks.join(', ')]);
    });

    test('none while NTE is hidden', () {
      expect(
          AlertScheduler.planBurnWarning(
              {}, settings.copyWith(hiddenGames: {GameId.nte}), now),
          isNull);
    });
  });

  group('NTE weekly state', () {
    const week = Duration(days: 7);
    final start = DateTime.utc(2026, 7, 6, 5).millisecondsSinceEpoch;
    final st = NteWeeklyState(
        tycoonLevel: 9, done: [true, false, true, false], weekStartMs: start);

    test('a new week wipes the checklist and keeps the level', () {
      final next = st.forWeek(start + week.inMilliseconds);
      expect(next.done, everyElement(isFalse));
      expect(next.tycoonLevel, 9);
      expect(next.weekStartMs, start + week.inMilliseconds);
      expect(st.forWeek(start), same(st));
    });

    test('anchors in device time from older versions are the same week', () {
      final hours = const Duration(hours: 3).inMilliseconds;
      expect(st.forWeek(start + hours).done, st.done);
      expect(st.forWeek(start + hours).weekStartMs, start + hours);
    });

    test('a checklist saved with another task count still loads', () {
      expect(NteWeeklyState.fromJson({'done': [true]}).done,
          [true, false, false, false]);
      expect(NteWeeklyState.fromJson({'done': List.filled(9, true)}).done,
          List.filled(kNteWeeklyTasks.length, true));
    });
  });

  group('pity plan projection', () {
    PityPlan plan(DateTime target) => PityPlan(
          game: GameId.hsr,
          currency: 1000,
          dailyIncome: 60,
          weeklyIncome: 100,
          targetDateMs: target.millisecondsSinceEpoch,
        );
    final evening = DateTime(2026, 7, 10, 21);

    test('counts calendar days whatever the time of day', () {
      expect(plan(DateTime(2026, 7, 11)).daysToTarget(evening), 1);
      expect(plan(DateTime(2026, 7, 11)).projectedCurrency(evening), 1060);
      expect(plan(DateTime(2026, 7, 17)).projectedCurrency(evening),
          1000 + 7 * 60 + 100);
    });

    test('a target in the past adds nothing', () {
      expect(plan(DateTime(2026, 7, 1)).daysToTarget(evening), 0);
      expect(plan(DateTime(2026, 7, 1)).projectedCurrency(evening), 1000);
    });
  });
}
