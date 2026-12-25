import 'dart:math';
import 'dart:ui';

import 'package:flutter_overlay_window/flutter_overlay_window.dart';

/// Controls the floating daily-task bubble (Module C).
class OverlayService {
  OverlayService._();

  /// Logical sizes. The expanded panel shrinks to fit phones in landscape: see
  /// [panelSize].
  static const double collapsedDp = 68;
  static const double expandedWidthDp = 300;
  static const double expandedHeightDp = 420;

  /// Free space kept above and below the panel, clear of the system bars.
  static const double _marginDp = 32;

  /// Size of the expanded panel on a [screen] of the given logical size.
  ///
  /// The overlay engine keeps reporting the screen as it was when the engine
  /// started, whatever way it is turned now. So the panel fits the shorter side
  /// both ways, which also keeps it on screen when turned while open.
  static Size panelSize(Size screen) => Size(
        min(expandedWidthDp, screen.shortestSide),
        min(expandedHeightDp, screen.shortestSide - 2 * _marginDp),
      );

  /// Where to put the panel so all of it is on the [screen], as close as
  /// possible to the bubble at [bubble]. Positions follow the window's
  /// centerRight anchor: x counts from the right edge leftwards, y from the
  /// vertical centre downwards.
  static OverlayPosition panelPosition(
      OverlayPosition bubble, Size panel, Size screen) {
    // A side is only known to be the long one when the bubble sits where the
    // short one would have ended already.
    final short = screen.shortestSide;
    final width =
        bubble.x + collapsedDp / 2 > short ? screen.longestSide : short;
    final height = bubble.y.abs() > short / 2 ? screen.longestSide : short;
    final maxX = max(0.0, width - panel.width);
    final maxY = max(0.0, (height - panel.height) / 2 - _marginDp);
    return OverlayPosition(
        bubble.x.clamp(0.0, maxX), bubble.y.clamp(-maxY, maxY));
  }

  static Future<bool> isPermissionGranted() =>
      FlutterOverlayWindow.isPermissionGranted();

  static Future<bool> requestPermission() async =>
      await FlutterOverlayWindow.requestPermission() ?? false;

  static Future<bool> isActive() => FlutterOverlayWindow.isActive();

  static Future<void> show(double devicePixelRatio) async {
    if (await FlutterOverlayWindow.isActive()) return;
    // showOverlay expects raw pixels (unlike resizeOverlay, which takes dp).
    final px = (collapsedDp * devicePixelRatio).round();
    await FlutterOverlayWindow.showOverlay(
      height: px,
      width: px,
      alignment: OverlayAlignment.centerRight,
      flag: OverlayFlag.defaultFlag,
      visibility: NotificationVisibility.visibilityPublic,
      // PositionGravity.auto computes its snap destination in top-left
      // coordinates; with a centerRight-anchored window that animates the
      // bubble toward garbage positions after every drag (violent jitter).
      // "none" = bubble simply stays where the user drops it.
      positionGravity: PositionGravity.none,
      enableDrag: true,
      overlayTitle: 'Companion Hub',
      overlayContent: 'Daily checklist bubble is active',
    );
  }

  static Future<void> hide() async {
    if (await FlutterOverlayWindow.isActive()) {
      await FlutterOverlayWindow.closeOverlay();
    }
  }
}
