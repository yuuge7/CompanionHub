import 'dart:io';

import 'package:companion_hub/core/games.dart';
import 'package:companion_hub/data/models.dart';
import 'package:companion_hub/data/store.dart';
import 'package:companion_hub/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_harness.dart';

/// Real glyph widths: the default test font is far wider than Roboto.
Future<void> _loadRoboto() async {
  // <flutter>/bin/cache/artifacts/engine/<platform>/flutter_tester
  var dir = File(Platform.resolvedExecutable).parent;
  while (!Directory('${dir.path}/material_fonts').existsSync()) {
    if (dir.path == dir.parent.path) fail('Flutter material_fonts not found');
    dir = dir.parent;
  }
  final loader = FontLoader('Roboto');
  for (final f in ['Regular', 'Medium', 'Bold']) {
    loader.addFont(File('${dir.path}/material_fonts/Roboto-$f.ttf')
        .readAsBytes()
        .then(ByteData.sublistView));
  }
  await loader.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initAppHarness();
    await _loadRoboto();
    // The widest cards: three digits in the main pool, four in the reserve.
    for (final g in GameId.values) {
      await Store.saveEnergy(EnergyState(
        game: g,
        energy: g.config.normalCap,
        reserve: g.config.reserveCap ?? 0,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ));
    }
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('nothing overflows on a 360dp phone at font scale $scale',
        (tester) async {
      tester.view.physicalSize = const Size(360, 3000);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);

      await tester.pumpWidget(const ProviderScope(child: CompanionHubApp()));
      await tester.pump();
      // An overflow is reported as an exception, which fails the test.
      for (final tab in ['Pity', 'Tasks', 'Settings', 'Energy']) {
        await tester.tap(find.text(tab).last);
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}
