import 'dart:async';

import 'dart:ui';

class ObservableBuilder<T> {
  final StreamController<T> _observable = StreamController.broadcast();

  bool get notSubscribed => !_observable.hasListener;

  void next(T value) {
    _observable.add(value);
  }

  Subscription subscribe(void Function(T event) onData,
      {Function? onError, void Function()? onDone, bool? cancelOnError}) {
    final streamSubscription = _observable.stream.listen(onData,
        onError: onError, onDone: onDone, cancelOnError: cancelOnError);
    return Subscription(() {
      unawaited(streamSubscription.cancel());
    });
  }
}

class Subscription {
  final VoidCallback unsubscribe;
  const Subscription(this.unsubscribe);
}
