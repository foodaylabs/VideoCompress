import 'package:flutter_test/flutter_test.dart';
import 'package:video_compress/video_compress.dart';

void main() {
  test('progress subscriptions are independent', () async {
    final progress = ObservableBuilder<double>();
    final firstValues = <double>[];
    final secondValues = <double>[];

    final firstSubscription = progress.subscribe(firstValues.add);
    final secondSubscription = progress.subscribe(secondValues.add);

    expect(progress.notSubscribed, isFalse);

    progress.next(25);
    await pumpEventQueue();
    firstSubscription.unsubscribe();
    await pumpEventQueue();
    progress.next(50);
    await pumpEventQueue();

    expect(firstValues, [25]);
    expect(secondValues, [25, 50]);

    secondSubscription.unsubscribe();
    await pumpEventQueue();
    expect(progress.notSubscribed, isTrue);
  });
}
