import 'dart:ui';

import 'package:companion_hub/core/serial_queue.dart';
import 'package:companion_hub/services/engine_link.dart';
import 'package:companion_hub/services/overlay_service.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('expanded panel', () {
    const portrait = Size(411, 914);
    const landscape = Size(914, 411);

    /// Edges of the panel on the screen for a bubble at ([x], [y]). [reported]
    /// is the screen as the overlay engine knows it.
    Rect place(Size screen, double x, double y, [Size? reported]) {
      final size = OverlayService.panelSize(reported ?? screen);
      final at = OverlayService.panelPosition(
          OverlayPosition(x, y), size, reported ?? screen);
      return Rect.fromCenter(
        center: Offset(screen.width - at.x - size.width / 2,
            screen.height / 2 + at.y),
        width: size.width,
        height: size.height,
      );
    }

    test('stays on the screen wherever the bubble is', () {
      for (final screen in [portrait, landscape, const Size(280, 653)]) {
        for (final x in [-20.0, 0.0, screen.width - 68]) {
          for (final y in [-screen.height / 2, -40.0, screen.height / 2]) {
            for (final reported in [screen, screen.flipped]) {
              final r = place(screen, x, y, reported);
              expect(r.left, greaterThanOrEqualTo(0));
              expect(r.right, lessThanOrEqualTo(screen.width));
              expect(r.top, greaterThan(0));
              expect(r.bottom, lessThan(screen.height));
            }
          }
        }
      }
    });

    test('keeps its full size on a tablet', () {
      expect(OverlayService.panelSize(const Size(800, 1280)),
          const Size(300, 420));
    });

    test('opens next to a bubble far from the default spot', () {
      // Bottom of a portrait screen, left edge of a landscape one.
      expect(place(portrait, 0, 400).bottom, greaterThan(800));
      expect(place(landscape, 846, 0).left, 0);
    });
  });

  test('engine link reaches the current listener only', () async {
    EngineLink.overlay.send('nobody listens'); // must not throw
    final first = <Object?>[];
    final second = <Object?>[];
    final a = EngineLink.app.listen().listen(first.add);
    EngineLink.app.send(EngineLink.tasksChanged);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final b = EngineLink.app.listen().listen(second.add);
    EngineLink.app.send(EngineLink.settingsChanged);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(first, [EngineLink.tasksChanged]);
    expect(second, [EngineLink.settingsChanged]);
    await a.cancel();
    await b.cancel();
  });

  test('serial queue keeps order and survives failures', () async {
    final queue = SerialQueue();
    final log = <String>[];
    Future<void> op(String name, int ms) => queue.run(() async {
          log.add('$name start');
          await Future<void>.delayed(Duration(milliseconds: ms));
          log.add('$name end');
        });
    final a = op('a', 20);
    final failed = queue.run<void>(() async => throw StateError('x'));
    final b = op('b', 1);
    await expectLater(failed, throwsStateError);
    await Future.wait([a, b]);
    expect(log, ['a start', 'a end', 'b start', 'b end']);
  });
}
