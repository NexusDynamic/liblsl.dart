import 'dart:math' as math;
import 'dart:typed_data';

import 'package:signal_core/signal_core.dart';
import 'package:test/test.dart';

void main() {
  (Float64List, Float64List) naive(List<double> x) {
    final n = x.length;
    final re = Float64List(n ~/ 2 + 1), im = Float64List(n ~/ 2 + 1);
    for (var k = 0; k <= n ~/ 2; k++) {
      for (var t = 0; t < n; t++) {
        final a = -2 * math.pi * k * t / n;
        re[k] += x[t] * math.cos(a);
        im[k] += x[t] * math.sin(a);
      }
    }
    return (re, im);
  }

  for (final n in [2, 4, 8, 64, 256, 1024]) {
    test('RealFft matches the DFT for n = $n', () {
      final rng = math.Random(n);
      final x = Float64List.fromList([
        for (var i = 0; i < n; i++) rng.nextDouble() * 2 - 1,
      ]);
      final (er, ei) = naive(x);
      final fft = RealFft(n);
      final re = Float64List(fft.bins), im = Float64List(fft.bins);
      fft.transform(x, re, im);
      final p = Float64List(fft.bins);
      fft.power(x, p);
      for (var k = 0; k < fft.bins; k++) {
        expect(re[k], closeTo(er[k], 1e-9 * n), reason: 're[$k]');
        expect(im[k], closeTo(ei[k], 1e-9 * n), reason: 'im[$k]');
        expect(
          p[k],
          closeTo(er[k] * er[k] + ei[k] * ei[k], 1e-8 * n * n),
          reason: 'power[$k]',
        );
      }
    });
  }

  test('RealFft reads at an offset', () {
    final x = Float64List.fromList([for (var i = 0; i < 40; i++) i * 0.1]);
    final fft = RealFft(32);
    final a = Float64List(fft.bins), b = Float64List(fft.bins);
    fft.power(x, a, 5);
    fft.power(Float64List.sublistView(x, 5, 37), b);
    expect(a, b);
  });

  test('RealFft rejects lengths that are not a power of two', () {
    expect(() => RealFft(12), throwsArgumentError);
    expect(() => RealFft(1), throwsArgumentError);
  });

  for (final n in [1, 3, 12, 250, 500, 1000]) {
    test('RealDft matches the DFT for n = $n', () {
      final rng = math.Random(n);
      final x = Float64List.fromList([
        for (var i = 0; i < n + 3; i++) rng.nextDouble() * 2 - 1,
      ]);
      final (er, ei) = naive(Float64List.sublistView(x, 3, 3 + n));
      final dft = RealDft(n);
      final p = Float64List(dft.bins);
      dft.power(x, p, 3);
      for (var k = 0; k < dft.bins; k++) {
        expect(
          p[k],
          closeTo(er[k] * er[k] + ei[k] * ei[k], 1e-8 * n * n),
          reason: 'power[$k]',
        );
      }
    });
  }

  test('ComplexFft inverse undoes forward', () {
    final rng = math.Random(9);
    final re = Float64List.fromList([
      for (var i = 0; i < 64; i++) rng.nextDouble(),
    ]);
    final im = Float64List.fromList([
      for (var i = 0; i < 64; i++) rng.nextDouble(),
    ]);
    final r = Float64List.fromList(re), s = Float64List.fromList(im);
    ComplexFft(64)
      ..forward(r, s)
      ..inverse(r, s);
    for (var i = 0; i < 64; i++) {
      expect(r[i], closeTo(re[i], 1e-12));
      expect(s[i], closeTo(im[i], 1e-12));
    }
  });

  test('goertzelPower matches the DFT', () {
    final rng = math.Random(4);
    for (final n in [7, 64, 1000]) {
      final x = Float64List.fromList([
        for (var i = 0; i < n + 2; i++) rng.nextDouble() * 2 - 1,
      ]);
      final (er, ei) = naive(Float64List.sublistView(x, 2, 2 + n));
      for (var k = 0; k <= n ~/ 2; k += math.max(1, n ~/ 9)) {
        expect(
          goertzelPower(x, 2, n, k),
          closeTo(er[k] * er[k] + ei[k] * ei[k], 1e-8 * n),
          reason: 'n $n bin $k',
        );
      }
    }
  });
}
