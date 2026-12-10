import 'package:flutter_test/flutter_test.dart';
import 'package:thruwire/core/utils/backoff.dart';

void main() {
  group('reconnectDelay', () {
    test('doubles from 1s and stops at the 10s cap', () {
      final seconds = [for (var i = 0; i < 7; i++) reconnectDelay(i).inSeconds];
      expect(seconds, [1, 2, 4, 8, 10, 10, 10]);
    });

    test('honours custom base and max', () {
      const base = Duration(milliseconds: 100);
      const max = Duration(milliseconds: 350);
      expect(reconnectDelay(0, base: base, max: max).inMilliseconds, 100);
      expect(reconnectDelay(1, base: base, max: max).inMilliseconds, 200);
      expect(reconnectDelay(2, base: base, max: max).inMilliseconds, 350);
    });

    test('is safe for huge or negative attempt counts', () {
      expect(reconnectDelay(100000), const Duration(seconds: 10));
      expect(reconnectDelay(-5), const Duration(seconds: 1));
    });
  });
}
