import 'dart:isolate';
import 'dart:ui';

/// Messages between the app's engine and the overlay bubble's engine.
///
/// flutter_overlay_window's own `shareData` can't do this: its native side
/// never replies to the overlay (awaiting the call hangs forever), and on the
/// first launch it delivers the overlay's messages back to the overlay instead
/// of to the app. Both engines live in one process, so a named port reaches
/// the other side directly. Sending to an engine that isn't running is a no-op.
enum EngineLink {
  app,
  overlay;

  static const tasksChanged = 'tasks_changed';
  static const settingsChanged = 'settings_changed';

  String get _portName => 'companion_hub.$name';

  /// Sends [message] to this engine.
  void send(String message) =>
      IsolateNameServer.lookupPortByName(_portName)?.send(message);

  /// Messages sent to this engine, which must be the one calling. Takes over
  /// from any earlier listener; cancelling the subscription closes the port.
  Stream<dynamic> listen() {
    final port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_portName);
    IsolateNameServer.registerPortWithName(port.sendPort, _portName);
    return port;
  }
}
