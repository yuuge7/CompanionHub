/// Runs async operations one at a time, in call order. A failing operation
/// reports its error to its own caller and doesn't block the ones after it.
class SerialQueue {
  Future<void>? _tail;

  Future<T> run<T>(Future<T> Function() op) {
    final previous = _tail;
    final result = previous == null ? op() : previous.then((_) => op());
    late final Future<void> tail;
    tail = result.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    });
    _tail = tail;
    return result;
  }
}
