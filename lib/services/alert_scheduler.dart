import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../core/games.dart';
import '../core/reset_time.dart';
import '../core/serial_queue.dart';
import '../data/models.dart';
import 'notification_service.dart';

/// Turns app state into concrete scheduled notifications.
/// Called whenever energy, NTE weekly state or settings change.
class AlertScheduler {
  AlertScheduler._();

  /// Re-planning is cancel + schedule. Overlapping calls must not interleave,
  /// or an older plan's alarm can outlive the newer plan that cancelled it.
  static final _queue = SerialQueue();

  static String _fmtTime(DateTime t) {
    final now = DateTime.now();
    final sameDay =
        t.year == now.year && t.month == now.month && t.day == now.day;
    return sameDay
        ? DateFormat('HH:mm').format(t)
        : DateFormat('EEE HH:mm').format(t);
  }

  /// Cancels both energy alerts (cap warning + summary) of one account.
  static Future<void> cancelEnergy(GameId game, int accountId) =>
      _queue.run(() => _cancelEnergy(game, accountId));

  static Future<void> _cancelEnergy(GameId game, int accountId) async {
    final ns = NotificationService.instance;
    await ns.cancel(NotificationService.capWarnId(game.index, accountId));
    await ns.cancel(NotificationService.summaryId(game.index, accountId));
  }

  /// Whether [st]'s account may fire energy alerts at all.
  static bool canAlert(EnergyState st, AppSettings settings) =>
      settings.notificationsEnabled &&
      st.notifyCap &&
      settings.isAccountActive(st.game, st.accountId);

  /// When [st]'s one energy alert is due (possibly in the past): [silent] for
  /// the Sleep Safe morning summary, otherwise the cap warning. null = the
  /// main pool was set at/above its cap, so there is nothing to announce.
  ///
  /// Derived from the anchor rather than from the current time, so re-planning
  /// always arrives at the same alert, also once the cap was reached.
  @visibleForTesting
  static ({DateTime at, DateTime capAt, bool silent})? planEnergy(
    EnergyState st,
    AppSettings settings,
  ) {
    final capAt = st.projectAt(st.updatedAt).capAt;
    if (capAt == null) return null;
    bool asleep(DateTime t) =>
        settings.sleepSafeEnabled && settings.isAsleep(t);

    // Sleep Safe: cap lands inside the quiet window -> suppress the alarm,
    // deliver a silent morning summary with the overnight reserve instead.
    if (asleep(capAt)) {
      return (
        at: settings.summaryTimeAfter(capAt),
        capAt: capAt,
        silent: true,
      );
    }
    // Warn 30 minutes ahead, or on waking up when that is still at night.
    final warnAt = capAt.subtract(const Duration(minutes: 30));
    return (
      at: asleep(warnAt) ? settings.wakeTimeAfter(warnAt) : warnAt,
      capAt: capAt,
      silent: false,
    );
  }

  /// Re-plans the cap warning (or Sleep Safe silent summary) for one account.
  ///
  /// An alert that is already due is left as it is, whether delivered or not:
  /// re-planning on every launch must not repeat it. [fresh] marks a change
  /// the user just made to the timer or its alert, which does warn right away
  /// when the cap is less than 30 minutes off.
  static Future<void> rescheduleEnergy(
    EnergyState st,
    AppSettings settings, {
    bool fresh = false,
  }) =>
      _queue.run(() async {
        final plan = canAlert(st, settings) ? planEnergy(st, settings) : null;
        if (plan == null) return _cancelEnergy(st.game, st.accountId);

        final ns = NotificationService.instance;
        final warnId =
            NotificationService.capWarnId(st.game.index, st.accountId);
        final summaryId =
            NotificationService.summaryId(st.game.index, st.accountId);
        await ns.cancel(plan.silent ? warnId : summaryId);

        final now = DateTime.now();
        var at = plan.at;
        if (!at.isAfter(now)) {
          if (!fresh) return;
          at = now.add(const Duration(minutes: 1));
          if (plan.silent || !at.isBefore(plan.capAt)) {
            return _cancelEnergy(st.game, st.accountId);
          }
        }

        final g = st.game.config;
        // "HSR", or "HSR · Alt" for a named account / a game showing several.
        final prefix =
            settings.withAccountLabel(g.shortName, st.game, st.accountId);

        if (plan.silent) {
          final morning = st.projectAt(at);
          final banked = morning.reserve - st.projectAt(plan.capAt).reserve;
          final body = g.hasReserve
              ? '${g.energyName} capped at ${_fmtTime(plan.capAt)} while you '
                  'slept. $banked banked overnight in ${g.reserveName} '
                  '(${morning.reserve}/${g.reserveCap}).'
              : '${g.energyName} capped at ${_fmtTime(plan.capAt)} while you '
                  'slept — regeneration has been idle since.';
          await ns.cancel(summaryId);
          await ns.scheduleAt(
            id: summaryId,
            title: '$prefix: overnight cap summary',
            body: body,
            when: at,
            silent: true,
          );
          return;
        }

        final tail = g.hasReserve
            ? 'after that it only trickles into ${g.reserveName}.'
            : 'after that regeneration stops.';
        await ns.cancel(warnId);
        await ns.scheduleAt(
          id: warnId,
          title: '$prefix: ${g.energyName} nearly full',
          body: 'Hits ${st.effectiveCap} at ${_fmtTime(plan.capAt)} — $tail',
          when: at,
        );
      });

  /// Evening slot of the burn warning for the week ending at [resetAt].
  static DateTime burnWarningTime(DateTime resetAt) =>
      lastHourBefore(kNteBurnWarningHour, resetAt);

  /// The next burn warning: this week's while its slot is still ahead and
  /// something is unfinished, otherwise next week's, when every limit is open
  /// again. That one is planned right away because nothing else wakes the app
  /// up to do it. null = no NTE account is active.
  @visibleForTesting
  static ({DateTime at, DateTime resetAt, List<String> lines})? planBurnWarning(
    Map<String, NteWeeklyState> weeklies,
    AppSettings settings,
    DateTime now,
  ) {
    if (settings.isHidden(GameId.nte)) return null;
    final reset = GameId.nte.config.reset;
    final weekStart = lastWeeklyReset(kNteWeeklyResetWeekday, reset, now)
        .millisecondsSinceEpoch;

    List<String> unfinished({required bool thisWeek}) => [
          for (final a in settings.activeAccountsOf(GameId.nte))
            if ((thisWeek ? weeklies[a.key]?.forWeek(weekStart) : null)
                case final s when s == null || !s.allDone)
              (settings.labelsAccount(GameId.nte, a.id) ? '${a.label}: ' : '') +
                  [
                    for (var i = 0; i < kNteWeeklyTasks.length; i++)
                      if (s == null || !s.done[i]) kNteWeeklyTasks[i],
                  ].join(', '),
        ];

    final resetAt = nextWeeklyReset(kNteWeeklyResetWeekday, reset, now);
    final at = burnWarningTime(resetAt);
    final lines = unfinished(thisWeek: true);
    if (at.isAfter(now) && lines.isNotEmpty) {
      return (at: at, resetAt: resetAt, lines: lines);
    }
    final after = nextWeeklyReset(kNteWeeklyResetWeekday, reset, resetAt);
    return (
      at: burnWarningTime(after),
      resetAt: after,
      lines: unfinished(thisWeek: false),
    );
  }

  /// NTE burn warning: one ping on the evening before the weekly reset,
  /// covering every active NTE account whose weekly limits are unfinished.
  /// [weeklies] is keyed by [Account.key]. [keepShown] leaves a warning that
  /// was already delivered in the notification shade.
  static Future<void> rescheduleBurnWarning(
    Map<String, NteWeeklyState> weeklies,
    AppSettings settings, {
    bool keepShown = false,
  }) =>
      _queue.run(() async {
        final ns = NotificationService.instance;
        final plan =
            settings.notificationsEnabled && settings.burnWarningEnabled
                ? planBurnWarning(weeklies, settings, DateTime.now())
                : null;
        // Scheduling replaces a pending alarm with the same id by itself.
        if (plan == null || !keepShown) {
          await ns.cancel(NotificationService.burnWarningId);
        }
        if (plan == null) return;
        await ns.scheduleAt(
          id: NotificationService.burnWarningId,
          title: 'NTE: weekly limits reset ${_fmtTime(plan.resetAt)}',
          body: 'Still unfinished — ${plan.lines.join('; ')}. '
              'Burn them before the reset!',
          when: plan.at,
        );
      });
}
