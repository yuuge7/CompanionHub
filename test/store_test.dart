import 'package:companion_hub/core/games.dart';
import 'package:companion_hub/data/models.dart';
import 'package:companion_hub/data/store.dart';
import 'package:companion_hub/providers/providers.dart';
import 'package:companion_hub/screens/energy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initAppHarness);

  const hsr = Account(GameId.hsr, Account.mainId);
  const hsrAlt = Account(GameId.hsr, 1);
  const nteAlt = Account(GameId.nte, 1);

  test('removing an account leaves the same id of other games alone', () async {
    final weekly =
        NteWeeklyState.initial().copyWith(tycoonLevel: 20, weekStartMs: 5);
    await Store.saveNteWeekly(nteAlt, weekly);
    await Store.setTaskCheckedAt(nteAlt, 0, 1);
    await Store.setTaskCheckedAt(hsrAlt, 0, 2);
    await Store.setTaskCheckedAt(const Account(GameId.hsr, 10), 0, 3);

    await Store.deleteAccountData(hsrAlt);
    expect(Store.nteWeekly(nteAlt).tycoonLevel, 20);
    expect(Store.taskCheckedAtMs(nteAlt, 0), 1);
    expect(Store.taskCheckedAtMs(hsrAlt, 0), isNull);
    expect(Store.taskCheckedAtMs(const Account(GameId.hsr, 10), 0), 3);

    await Store.deleteAccountData(nteAlt);
    expect(Store.nteWeekly(nteAlt).tycoonLevel, 1);
  });

  test('overlapping task writes and reloads lose nothing', () async {
    final work = [
      for (var i = 0; i < 4; i++) ...[
        Store.setTaskCheckedAt(hsr, i, 100 + i),
        Store.reloadTasks(),
      ],
    ];
    // Readable while the box is being reopened.
    expect(Store.taskCheckedAtMs(hsr, 0), isNull);
    await Future.wait(work);
    await Store.reloadTasks();
    expect([for (var i = 0; i < 4; i++) Store.taskCheckedAtMs(hsr, i)],
        [100, 101, 102, 103]);
  });

  test('re-anchoring keeps the point in progress unless a value is entered',
      () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final energy = container.read(energyProvider.notifier);
    final start = DateTime.now().subtract(const Duration(minutes: 64));
    // 1 per 6 minutes: 10 points plus 4 of the 6 minutes for the next one.
    await Store.saveEnergy(EnergyState(
        game: GameId.hsr,
        energy: 100,
        updatedAtMs: start.millisecondsSinceEpoch));
    container.invalidate(energyProvider);

    await energy.setEnergy(hsr, reserve: 50);
    var st = container.read(energyProvider)['hsr']!;
    expect(st.energy, 110);
    expect(st.reserve, 50);
    expect(DateTime.now().difference(st.updatedAt).inMinutes, 4);

    await energy.setEnergy(hsr, energy: 90);
    st = container.read(energyProvider)['hsr']!;
    expect(st.energy, 90);
    expect(DateTime.now().difference(st.updatedAt).inMinutes, 0);
  });

  test('accounts never touched keep their first anchor across launches',
      () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(Store.hasEnergy('zzz'), isFalse);
    await container.read(energyProvider.notifier).persistNewAnchors();
    final first = container.read(energyProvider)['zzz']!.updatedAtMs;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    container.invalidate(energyProvider);
    expect(container.read(energyProvider)['zzz']!.updatedAtMs, first);
  });

  test('default names skip numbers that are taken', () {
    var s = const AppSettings()
        .withAccountAdded(GameId.hsr, '')
        .withAccountAdded(GameId.hsr, '');
    s = s.withAccountRemoved(s.accountsOf(GameId.hsr)[1]);
    s = s.withAccountAdded(GameId.hsr, '');
    expect(s.accountsOf(GameId.hsr).map((a) => a.label),
        ['Main', 'Account 3', 'Account 4']);
  });

  testWidgets('saving the energy editor twice closes only the editor',
      (tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ProviderScope(
        child: MaterialApp(home: Scaffold(body: EnergyScreen()))));
    await tester.pump();
    await tester.tap(find.text('Wuthering Waves'));
    await tester.pumpAndSettle();

    // Nothing entered: says so inside the sheet and stays open.
    await tester.enterText(find.byKey(const Key('energy-main')), '');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Enter a number'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('energy-main')), '77');
    await tester.tap(find.text('Save'));
    await tester.tap(find.text('Save'));
    for (var i = 0;
        i < 40 && find.byType(TextField).evaluate().isNotEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(EnergyScreen), findsOneWidget);
    expect(find.text('77'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
