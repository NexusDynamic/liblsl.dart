import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:signal_viewer/signal_viewer.dart';

void main() {
  // A sine of amplitude a has an RMS of a / √2, all within its band.
  for (final rate in [256.0, 500.0]) {
    test('band power of a 10 Hz sine at $rate Hz', () {
      final x = [
        for (var i = 0; i < rate * 8; i++)
          3 * math.sin(2 * math.pi * 10 * i / rate) + 0.5,
      ];
      expect(bandPower(x, rate, 'alpha'), closeTo(3 / math.sqrt2, 0.05));
      expect(bandPower(x, rate, 'beta'), lessThan(0.1));
      expect(bandPower(x, rate, 'rms'), closeTo(3 / math.sqrt2, 0.01));
    });
  }
}
