import 'package:hive_flutter/hive_flutter.dart';

import '../core/games.dart';
import '../core/serial_queue.dart';
import 'models.dart';

/// Thin Hive wrapper. Everything is stored as plain JSON maps so no code
/// generation (TypeAdapters / build_runner) is required.
///
/// NOTE on the overlay: the floating bubble runs in a second FlutterEngine in
/// the same process, with its own Hive instance on the same files. Hive is not
/// built for that: every open box caches its contents *and its write position*,
/// so writing through a box the other engine has written to since it was opened
/// overwrites the other engine's data and corrupts the file. Hence:
///  * the tasks box, which both engines write, is reopened before each write;
///  * the overlay only opens the boxes it needs, and never writes settings;
///  * each engine tells the other when to re-read (see EngineLink).
class Store {
  Store._();

  static const _energyBox = 'energy';
  static const _pityBox = 'pity';
  static const _tasksBox = 'tasks';
  static const _nteBox = 'nte';
  static const _settingsBox = 'settings';

  static late Box _energy;
  static late Box _pity;
  static late Box _tasks;
  static late Box _nte;
  static late Box _settings;

  /// What the shared boxes held when last read. Reads go through these, so
  /// they keep working while a box is being reopened.
  static Map<dynamic, dynamic> _tasksView = const {};
  static Map<dynamic, dynamic> _settingsView = const {};

  /// Keeps overlapping reopen/write sequences from closing each other's box.
  static final _sharedBoxes = SerialQueue();

  static bool _ready = false;

  static Future<void> init() async {
    if (_ready) return;
    await Hive.initFlutter();
    _energy = await Hive.openBox(_energyBox);
    _pity = await Hive.openBox(_pityBox);
    _nte = await Hive.openBox(_nteBox);
    _tasks = await Hive.openBox(_tasksBox);
    _settings = await Hive.openBox(_settingsBox);
    _tasksView = _tasks.toMap();
    _settingsView = _settings.toMap();
    _ready = true;
  }

  /// [init] for the overlay engine: only the boxes the bubble uses.
  static Future<void> initOverlay() async {
    if (_ready) return;
    await Hive.initFlutter();
    _tasks = await _openShared(_tasksBox);
    _settings = await _openShared(_settingsBox);
    _tasksView = _tasks.toMap();
    _settingsView = _settings.toMap();
    _ready = true;
  }

  /// Opens a box the other engine may be writing to right now. Hive's crash
  /// recovery would truncate a half-written entry, so retry first and only
  /// recover when the damage turns out to be permanent.
  static Future<Box> _openShared(String name) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        return await Hive.openBox(name, crashRecovery: false);
      } on HiveError {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    return Hive.openBox(name);
  }

  static Future<Box> _reopen(Box box) async {
    try {
      await box.close();
    } on Exception {
      // The other engine already deleted the lock file both share. The box
      // itself is closed by then.
    }
    return _openShared(box.name);
  }

  // ---- Energy ----
  static bool hasEnergy(String accountKey) => _energy.containsKey(accountKey);

  static EnergyState energy(Account a) {
    final raw = _energy.get(a.key);
    if (raw is Map) return EnergyState.fromJson(a, raw);
    return EnergyState.initial(a);
  }

  static Future<void> saveEnergy(EnergyState s) async {
    await _energy.put(s.key, s.toJson());
    await _energy.flush();
  }

  // ---- Pity plans ----
  static PityPlan pityPlan(Account a) {
    final raw = _pity.get(a.key);
    if (raw is Map) return PityPlan.fromJson(a, raw);
    return PityPlan.initial(a);
  }

  static Future<void> savePityPlan(PityPlan p) async {
    await _pity.put(p.key, p.toJson());
    await _pity.flush();
  }

  // ---- Daily tasks: key "<account key>:<index>" -> checkedAt epoch ms ----
  static String taskKey(Account a, int index) => '${a.key}:$index';

  static int? taskCheckedAtMs(Account a, int index) {
    final v = _tasksView[taskKey(a, index)];
    return v is int ? v : null;
  }

  /// Checks a task off at [checkedAtMs], or unchecks it when that is null.
  static Future<void> setTaskCheckedAt(
          Account a, int index, int? checkedAtMs) =>
      _writeTasks((box) => checkedAtMs == null
          ? box.delete(taskKey(a, index))
          : box.put(taskKey(a, index), checkedAtMs));

  static Future<void> _writeTasks(Future<void> Function(Box box) write) =>
      _sharedBoxes.run(() async {
        _tasks = await _reopen(_tasks);
        await write(_tasks);
        await _tasks.flush();
        _tasksView = _tasks.toMap();
      });

  /// Re-reads task state from disk after the other engine wrote it.
  static Future<void> reloadTasks() => _sharedBoxes.run(() async {
        _tasks = await _reopen(_tasks);
        _tasksView = _tasks.toMap();
      });

  /// Re-reads settings from disk. Overlay engine only: the app is the only
  /// one writing them, so its own copy is always current.
  static Future<void> reloadSettings() => _sharedBoxes.run(() async {
        _settings = await _reopen(_settings);
        _settingsView = _settings.toMap();
      });

  // ---- NTE weekly: key "weekly" (main account) / "weekly@<id>" ----
  static String _nteKey(Account a) =>
      a.isMain ? 'weekly' : 'weekly@${a.id}';

  static NteWeeklyState nteWeekly(Account a) {
    final raw = _nte.get(_nteKey(a));
    if (raw is Map) return NteWeeklyState.fromJson(raw);
    return NteWeeklyState.initial();
  }

  static Future<void> saveNteWeekly(Account a, NteWeeklyState s) async {
    await _nte.put(_nteKey(a), s.toJson());
    await _nte.flush();
  }

  // ---- Account removal ----
  /// Wipes everything stored for [a] so a later account reusing its id
  /// starts from a clean slate.
  static Future<void> deleteAccountData(Account a) async {
    await _energy.delete(a.key);
    await _energy.flush();
    await _pity.delete(a.key);
    await _pity.flush();
    await _writeTasks((box) => box.deleteAll(
        [for (final k in box.keys) if ('$k'.startsWith('${a.key}:')) k]));
    if (a.game == GameId.nte) {
      await _nte.delete(_nteKey(a));
      await _nte.flush();
    }
  }

  // ---- Settings ----
  static AppSettings settings() {
    final raw = _settingsView['app'];
    if (raw is Map) return AppSettings.fromJson(raw);
    return const AppSettings();
  }

  static Future<void> saveSettings(AppSettings s) =>
      _putSetting('app', s.toJson());

  /// Whether the exact-alarm system screen was already opened on launch.
  static bool get exactAlarmsAsked =>
      _settingsView['exactAlarmsAsked'] == true;

  static Future<void> setExactAlarmsAsked() =>
      _putSetting('exactAlarmsAsked', true);

  static Future<void> _putSetting(String key, Object value) async {
    _settingsView = {..._settingsView, key: value};
    await _settings.put(key, value);
    await _settings.flush();
  }
}
