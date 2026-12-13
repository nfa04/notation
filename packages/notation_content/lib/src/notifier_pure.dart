/// Copies of `Listenable`, `ValueListenable`, `ChangeNotifier` and `ValueNotifier` of Flutter's `foundation` library, for a program
/// without Flutter. They keep the same rules: a listener that is removed while the listeners are being called is not called any more,
/// one that is added meanwhile waits for the next change, and a notifier that was disposed may not be used.
library;

/// Something that tells its listeners when it changed.
abstract class Listenable {
  const Listenable();

  void addListener(void Function() listener);
  void removeListener(void Function() listener);
}

/// A [Listenable] that has a value.
abstract class ValueListenable<T> extends Listenable {
  const ValueListenable();

  T get value;
}

/// A [Listenable] that keeps a list of listeners and calls them when told to.
class ChangeNotifier implements Listenable {
  final List<void Function()?> _listeners = [];
  int _count = 0;
  int _notifying = 0;
  int _reentrantlyRemoved = 0;
  bool _disposed = false;

  bool get hasListeners => _count > 0;

  bool _debugAssertNotDisposed() {
    assert(() {
      if (_disposed) throw StateError('A $runtimeType was used after being disposed.');
      return true;
    }());
    return true;
  }

  @override
  void addListener(void Function() listener) {
    assert(_debugAssertNotDisposed());
    _listeners.add(listener);
    _count++;
  }

  @override
  void removeListener(void Function() listener) {
    for (var i = 0; i < _listeners.length; i++) {
      if (_listeners[i] == listener) {
        if (_notifying > 0) {
          // (the list is being walked: the place is emptied and the list is made shorter when the walk is over)
          _listeners[i] = null;
          _reentrantlyRemoved++;
        } else {
          _listeners.removeAt(i);
        }
        _count--;
        return;
      }
    }
  }

  void dispose() {
    assert(_debugAssertNotDisposed());
    assert(_notifying == 0, 'dispose() was called while the listeners were being called.');
    _disposed = true;
    _listeners.clear();
    _count = 0;
  }

  /// Calls every listener that was there when this was called. An error of one is thrown after the others were called.
  void notifyListeners() {
    assert(_debugAssertNotDisposed());
    if (_count == 0) return;
    _notifying++;
    final end = _listeners.length;
    Object? error;
    StackTrace? trace;
    for (var i = 0; i < end; i++) {
      try {
        _listeners[i]?.call();
      } catch (e, s) {
        error ??= e;
        trace ??= s;
      }
    }
    _notifying--;
    if (_notifying == 0 && _reentrantlyRemoved > 0) {
      _listeners.removeWhere((l) => l == null);
      _reentrantlyRemoved = 0;
    }
    if (error != null) Error.throwWithStackTrace(error, trace!);
  }
}

/// A [ChangeNotifier] that holds one value and tells when it is set to another.
class ValueNotifier<T> extends ChangeNotifier implements ValueListenable<T> {
  ValueNotifier(this._value);

  T _value;

  @override
  T get value => _value;
  set value(T v) {
    if (_value == v) return;
    _value = v;
    notifyListeners();
  }

  @override
  String toString() => '$runtimeType($_value)';
}
