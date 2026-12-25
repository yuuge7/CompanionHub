import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/games.dart';
import '../core/reset_time.dart';
import '../data/models.dart';
import '../data/store.dart';
import '../services/alert_scheduler.dart';
import '../services/engine_link.dart';
import '../services/widget_service.dart';

/// 1-second ticker driving live countdowns and energy projections.
/// Built on an explicit Timer (not Stream.periodic) so the timer is
/// deterministically cancelled when the container is disposed.
final clockProvider = StreamProvider<DateTime>((ref) {
  final controller = StreamController<DateTime>();
  final timer = Timer.periodic(
    const Duration(seconds: 1),
    (_) => controller.add(DateTime.now()),
  );
  ref.onDispose(() {
    timer.cancel();
    controller.close();
  });
  return controller.stream;
});

// ===================== Settings =====================

final settingsProvider =
    NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => Store.settings();

  Future<void> update(AppSettings s) async {
    final before = state;
    final rosterChanged = s.rosterKey != before.rosterKey;
    state = s;
    await _save();
    if (rosterChanged) {
      // Per-account notifiers *read* the roster instead of watching it:
      // update() reads them to re-plan alerts, and Riverpod rejects reading a
      // provider that watches you (CircularDependencyError). Rebuild them by
      // hand now that an account was added or removed.
      ref
        ..invalidate(energyProvider)
        ..invalidate(pityPlansProvider)
        ..invalidate(tasksProvider)
        ..invalidate(nteWeeklyProvider);
      await ref.read(energyProvider.notifier).persistNewAnchors();
    }
    // Settings affect every scheduled alert -> re-plan them all. This covers
    // every stored account, so accounts that just became inactive (hidden
    // game, multi-account mode off) get their alerts cancelled too.
    await ref.read(energyProvider.notifier).rescheduleAlerts(
        fresh: (st) => !AlertScheduler.canAlert(st, before));
    await AlertScheduler.rescheduleBurnWarning(
        ref.read(nteWeeklyProvider), state);
    // Hidden games / widget accounts change what the home widget shows.
    await WidgetService.push(
        ref.read(pityPlansProvider), ref.read(energyProvider), state);
  }

  Future<void> _save() async {
    await Store.saveSettings(state);
    EngineLink.overlay.send(EngineLink.settingsChanged);
  }

  Future<void> addAccount(GameId g, String name) =>
      update(state.withAccountAdded(g, name));

  Future<void> renameAccount(Account a, String name) =>
      update(state.withAccountRenamed(a, name));

  /// Deletes [a] and everything stored for it. The main account can't be
  /// removed.
  Future<void> removeAccount(Account a) async {
    if (a.isMain) return;
    // The account leaves the roster below, so the blanket re-plan in update()
    // no longer sees it: cancel its alerts explicitly first.
    await AlertScheduler.cancelEnergy(a.game, a.id);
    await Store.deleteAccountData(a);
    await update(state.withAccountRemoved(a));
  }

  Future<void> setWidgetAccount(Account a) =>
      update(state.withWidgetAccount(a));

  /// Moves the card at [from] of the shown accounts to index [to]. Only the
  /// order changes, so no alert or widget needs re-planning.
  Future<void> moveAccount(int from, int to) async {
    state = state.withVisibleAccountMoved(from, to);
    await _save();
  }
}

/// Games currently shown in tabs/overlay/widget, in canonical order.
final visibleGamesProvider = Provider<List<GameId>>(
    (ref) => ref.watch(settingsProvider).visibleGames);

/// Accounts currently shown in tabs/overlay, in the user's card order.
final visibleAccountsProvider = Provider<List<Account>>(
    (ref) => ref.watch(settingsProvider).visibleAccounts);


// ===================== Module A: Energy =====================

/// Energy anchors keyed by [Account.key].
final energyProvider =
    NotifierProvider<EnergyNotifier, Map<String, EnergyState>>(
        EnergyNotifier.new);

class EnergyNotifier extends Notifier<Map<String, EnergyState>> {
  @override
  Map<String, EnergyState> build() =>
      {for (final a in ref.read(settingsProvider).allAccounts) a.key: Store.energy(a)};

  EnergyState of(Account a) => state[a.key] ?? EnergyState.initial(a);

  /// Re-anchors [a] at the current time. Values left out keep their
  /// projected current value, so e.g. editing the main pool doesn't lose the
  /// reserve that accrued since the last update, and saving without touching
  /// the pool that is regenerating doesn't restart its current point.
  Future<void> setEnergy(
    Account a, {
    int? energy,
    int? reserve,
    int? cap,
  }) async {
    final now = DateTime.now();
    final prev = of(a);
    final snap = prev.projectAt(now);
    final cfg = a.game.config;

    // Anchors hold whole points only: move the anchor back by the time that
    // already went into the next one.
    var carriedMinutes = 0.0;
    if (energy == null) {
      if (!snap.atCap) {
        carriedMinutes = (snap.exact - snap.current) * cfg.normalRateMinutes;
      } else if (reserve == null && cfg.hasReserve && !snap.reserveFull) {
        carriedMinutes =
            (snap.exactReserve - snap.reserve) * cfg.reserveRateMinutes!;
      }
    }
    final st = prev.copyWith(
      energy: (energy ?? snap.current).clamp(0, kEnergyInputLimit),
      reserve: cfg.hasReserve
          ? (reserve ?? snap.reserve).clamp(0, cfg.reserveCap!)
          : 0,
      cap: cap,
      updatedAtMs:
          now.millisecondsSinceEpoch - (carriedMinutes * 60000).floor(),
    );
    state = {...state, a.key: st};
    await Store.saveEnergy(st);
    await AlertScheduler.rescheduleEnergy(st, ref.read(settingsProvider),
        fresh: true);
    await WidgetService.push(
        ref.read(pityPlansProvider), state, ref.read(settingsProvider));
  }

  /// Applies a delta to the *projected current* main pool (e.g. "-60
  /// spent"); the reserve is untouched, as in-game.
  Future<void> adjust(Account a, int delta) async {
    final current = of(a).projectAt(DateTime.now()).current;
    await setEnergy(a, energy: current + delta);
  }

  Future<void> setNotify(Account a, bool on) async {
    final st = of(a).copyWith(notifyCap: on);
    state = {...state, a.key: st};
    await Store.saveEnergy(st);
    await AlertScheduler.rescheduleEnergy(st, ref.read(settingsProvider),
        fresh: true);
  }

  /// Saves the starting anchor (0 as of now) of accounts that have none yet.
  /// Without it they would start over from 0 on every launch.
  Future<void> persistNewAnchors() async {
    for (final key in state.keys.toList()) {
      final st = state[key];
      if (st != null && !Store.hasEnergy(key)) await Store.saveEnergy(st);
    }
  }

  /// Re-plans every account's alert. State is read anew for each one, so an
  /// edit made meanwhile isn't overwritten by an outdated plan. For [fresh]
  /// see [AlertScheduler.rescheduleEnergy].
  Future<void> rescheduleAlerts({bool Function(EnergyState st)? fresh}) async {
    for (final key in state.keys.toList()) {
      final st = state[key];
      if (st == null) continue;
      await AlertScheduler.rescheduleEnergy(st, ref.read(settingsProvider),
          fresh: fresh?.call(st) ?? false);
    }
  }
}

// ===================== Module B: Pity plans =====================

/// Pity plans keyed by [Account.key].
final pityPlansProvider =
    NotifierProvider<PityPlansNotifier, Map<String, PityPlan>>(
        PityPlansNotifier.new);

class PityPlansNotifier extends Notifier<Map<String, PityPlan>> {
  @override
  Map<String, PityPlan> build() => {
        for (final a in ref.read(settingsProvider).allAccounts) a.key: Store.pityPlan(a)
      };

  PityPlan of(Account a) => state[a.key] ?? PityPlan.initial(a);

  Future<void> update(PityPlan p) async {
    state = {...state, p.key: p};
    await Store.savePityPlan(p);
    // keep the home widget in sync
    await WidgetService.push(
        state, ref.read(energyProvider), ref.read(settingsProvider));
  }

  Future<void> pushWidget() => WidgetService.push(
      state, ref.read(energyProvider), ref.read(settingsProvider));
}

// ===================== Module C: Daily tasks =====================

/// State maps `<account key>:<taskIndex>` -> checkedAt epoch ms. A task counts
/// as checked only if its timestamp is after the game's last daily reset, so
/// items "uncheck themselves" at server reset with zero background work.
final tasksProvider =
    NotifierProvider<TasksNotifier, Map<String, int>>(TasksNotifier.new);

class TasksNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() => _readAll(ref.read(settingsProvider).allAccounts);

  Map<String, int> _readAll(List<Account> accounts) {
    final map = <String, int>{};
    for (final a in accounts) {
      for (var i = 0; i < a.game.config.dailyTasks.length; i++) {
        final ms = Store.taskCheckedAtMs(a, i);
        if (ms != null) map[Store.taskKey(a, i)] = ms;
      }
    }
    return map;
  }

  bool isChecked(Account a, int index, DateTime now) {
    final ms = state[Store.taskKey(a, index)];
    if (ms == null) return false;
    return ms >= lastDailyReset(a.game.config.reset, now)
        .millisecondsSinceEpoch;
  }

  Future<void> toggle(Account a, int index, bool checked) async {
    final checkedAt = checked ? DateTime.now().millisecondsSinceEpoch : null;
    final next = {...state}..remove(Store.taskKey(a, index));
    if (checkedAt != null) next[Store.taskKey(a, index)] = checkedAt;
    state = next;
    await Store.setTaskCheckedAt(a, index, checkedAt);
    EngineLink.overlay.send(EngineLink.tasksChanged);
  }

  /// Reload from disk after the overlay bubble wrote changes.
  Future<void> reload() async {
    await Store.reloadTasks();
    state = _readAll(ref.read(settingsProvider).allAccounts);
  }
}

// ===================== NTE weekly dashboard =====================

/// NTE weekly state keyed by [Account.key] (NTE accounts only), as last saved.
/// Read it through [NteWeeklyNotifier.of], which starts a new week on time even
/// while the app stays open across the reset.
final nteWeeklyProvider =
    NotifierProvider<NteWeeklyNotifier, Map<String, NteWeeklyState>>(
        NteWeeklyNotifier.new);

class NteWeeklyNotifier extends Notifier<Map<String, NteWeeklyState>> {
  static int _currentWeekStart() => lastWeeklyReset(
        kNteWeeklyResetWeekday,
        GameId.nte.config.reset,
        DateTime.now(),
      ).millisecondsSinceEpoch;

  @override
  Map<String, NteWeeklyState> build() => {
        for (final a in ref.read(settingsProvider).accountsOf(GameId.nte))
          a.key: Store.nteWeekly(a),
      };

  /// [a]'s state for the current week.
  NteWeeklyState of(Account a) =>
      (state[a.key] ?? NteWeeklyState.initial()).forWeek(_currentWeekStart());

  Future<void> setTycoonLevel(Account a, int level) async {
    final st =
        of(a).copyWith(tycoonLevel: level.clamp(1, kNteMaxTycoonLevel));
    state = {...state, a.key: st};
    await Store.saveNteWeekly(a, st);
  }

  Future<void> toggleTask(Account a, int index, bool value) async {
    final done = [...of(a).done];
    done[index] = value;
    final st = of(a).copyWith(done: done);
    state = {...state, a.key: st};
    await Store.saveNteWeekly(a, st);
    await AlertScheduler.rescheduleBurnWarning(
        state, ref.read(settingsProvider));
  }

  /// Plans the next burn warning once the previous one was delivered.
  Future<void> rearmBurnWarning() => AlertScheduler.rescheduleBurnWarning(
      state, ref.read(settingsProvider),
      keepShown: true);
}

// ===================== Startup re-scheduling =====================

/// Re-plans every alert from persisted state and refreshes the home widget;
/// read once on app launch so alarms survive reinstalls/reboots even before
/// the boot receiver kicks in.
final startupProvider = FutureProvider<void>((ref) async {
  final energy = ref.read(energyProvider.notifier);
  await energy.persistNewAnchors();
  await energy.rescheduleAlerts();
  await ref.read(nteWeeklyProvider.notifier).rearmBurnWarning();
  await WidgetService.push(ref.read(pityPlansProvider),
      ref.read(energyProvider), ref.read(settingsProvider));
});
