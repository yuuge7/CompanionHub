import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/store.dart';
import '../providers/providers.dart';
import '../services/engine_link.dart';
import '../services/notification_service.dart';
import 'energy_screen.dart';
import 'pity_screen.dart';
import 'settings_screen.dart';
import 'tasks_screen.dart';

class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell>
    with WidgetsBindingObserver {
  int _index = 0;
  StreamSubscription? _overlaySub;

  static const _titles = [
    'Energy Timers',
    'Pity Forecaster',
    'Daily Tasks',
    'Settings',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    // The overlay bubble pings us after writing task checks to Hive.
    _overlaySub = EngineLink.app.listen().listen((message) {
      if (message == EngineLink.tasksChanged) {
        ref.read(tasksProvider.notifier).reload();
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // The exact-alarm request leaves the app for a system screen, so only
      // the first launch makes it; Settings offers it again.
      final askExact = !Store.exactAlarmsAsked;
      if (askExact) await Store.setExactAlarmsAsked();
      await NotificationService.instance
          .requestPermissions(exactAlarms: askExact);
      // Re-plan all alarms + refresh the home widget from persisted state.
      if (mounted) ref.read(startupProvider);
    });
  }

  @override
  void dispose() {
    _overlaySub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Pick up anything the overlay wrote while we were backgrounded.
      ref.read(tasksProvider.notifier).reload();
      ref.read(nteWeeklyProvider.notifier).rearmBurnWarning();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_titles[_index])),
      body: IndexedStack(
        index: _index,
        children: const [
          EnergyScreen(),
          PityScreen(),
          TasksScreen(),
          SettingsScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.bolt_outlined),
            selectedIcon: Icon(Icons.bolt),
            label: 'Energy',
          ),
          NavigationDestination(
            icon: Icon(Icons.casino_outlined),
            selectedIcon: Icon(Icons.casino),
            label: 'Pity',
          ),
          NavigationDestination(
            icon: Icon(Icons.checklist_outlined),
            selectedIcon: Icon(Icons.checklist),
            label: 'Tasks',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
