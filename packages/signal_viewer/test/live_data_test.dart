import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:signal_viewer/signal_viewer.dart';

void main() {
  group('envelopeOf matches the straightforward reduction', () {
    final rng = math.Random(3);
    List<Float64List> data(int n, {double nan = 0.05}) => [
      for (var c = 0; c < 3; c++)
        Float64List.fromList([
          for (var i = 0; i < n; i++)
            rng.nextDouble() < nan ? double.nan : rng.nextDouble() * 10 - c,
        ]),
    ];

    void same(Envelope a, Envelope b) {
      expect(a.samples, b.samples);
      expect(a.start, b.start);
      expect(a.step, b.step);
      for (var c = 0; c < a.min.length; c++) {
        final pairs = [(a.min[c], b.min[c]), (a.max[c], b.max[c])];
        if (a.binMean != null) {
          pairs.add((a.binMean![c], b.binMean![c]));
          pairs.add((a.binStd![c], b.binStd![c]));
        }
        for (final (x, y) in pairs) {
          expect(x.length, y.length);
          for (var i = 0; i < x.length; i++) {
            if (y[i].isNaN) {
              expect(x[i].isNaN, isTrue, reason: 'ch $c bin $i');
            } else {
              expect(x[i], closeTo(y[i], 1e-4), reason: 'ch $c bin $i');
            }
          }
        }
        final s = a.stats[c], t = b.stats[c];
        expect(s.count, t.count);
        expect(s.min, t.min);
        expect(s.max, t.max);
        expect(s.mean, closeTo(t.mean, 1e-9));
        expect(s.std, closeTo(t.std, 1e-9));
      }
    }

    for (final (rate, t0, t1, bins) in [
      (100.0, 0.0, 10.0, 37),
      (250.0, 1.003, 9.71, 400),
      (44100.0, 2.0, 12.0, 1200),
      (500.0, 0.5, 1.0, 1000), // samples
      (1000.0, -0.25, 3.3, 7),
    ]) {
      test('rate $rate, [$t0, $t1], $bins bins', () {
        final start = 0.4;
        final cols = data(((t1 - start) * rate).ceil() + 10);
        for (final binStats in [false, true]) {
          same(
            envelopeOf(cols, start, rate, t0, t1, bins, binStats: binStats),
            oldEnvelopeOf(cols, start, rate, t0, t1, bins, binStats: binStats),
          );
        }
      });
    }
  });

  test('RegularRing.read wraps and fills NaN outside what is kept', () {
    final ring = RegularRing(1, 0.1); // capacity 7
    expect(ring.capacity, 7);
    for (var i = 0; i < 10; i++) {
      ring.add([i.toDouble()]);
    }
    final d = Float64List(12);
    ring.read(0, 1, 13, d);
    expect(d.sublist(0, 2).every((v) => v.isNaN), isTrue);
    expect(d.sublist(2, 9), [3.0, 4, 5, 6, 7, 8, 9]);
    expect(d.sublist(9).every((v) => v.isNaN), isTrue);
    final into = [Float64List(3)];
    expect(
      ringColumns({0: ring}, [const ChannelRef(0, 0)], 0.1, 5, 8, into: into),
      isNotNull,
    );
    expect(into.first, [5.0, 6, 7]);
  });
}

// The previous implementation, as a reference.
Envelope oldEnvelopeOf(
  List<Float64List> cols,
  double start,
  double rate,
  double t0,
  double t1,
  int bins, {
  bool binStats = false,
}) {
  final n = cols.isEmpty ? 0 : cols.first.length;
  final from = ((t0 - start) * rate).floor().clamp(0, n);
  final to = ((t1 - start) * rate).ceil().clamp(from, n);
  final spb = (t1 - t0) * rate / bins;
  final stats = [for (final c in cols) columnStats(c, from, to)];
  if (spb <= 2) {
    final values = [
      for (final c in cols) Float32List.fromList(c.sublist(from, to)),
    ];
    return Envelope(
      samples: true,
      start: start + from / rate,
      step: 1 / rate,
      min: values,
      max: values,
      stats: stats,
      samplingRate: rate,
    );
  }
  Float32List nans() => Float32List(bins)..fillRange(0, bins, double.nan);
  final mins = [for (final _ in cols) nans()];
  final maxs = [for (final _ in cols) nans()];
  final means = binStats ? [for (final _ in cols) nans()] : null;
  final stds = binStats ? [for (final _ in cols) nans()] : null;
  final startF = (t0 - start) * rate;
  for (var c = 0; c < cols.length; c++) {
    final col = cols[c], mn = mins[c], mx = maxs[c];
    var current = -1;
    final acc = SignalStats();
    void flush() {
      if (current >= 0 && means != null) {
        means[c][current] = acc.mean;
        stds![c][current] = acc.std;
      }
    }

    for (var i = from; i < to; i++) {
      final v = col[i];
      if (v.isNaN) continue;
      final b = ((i - startF) / spb).floor();
      if (b < 0 || b >= bins) continue;
      if (mn[b].isNaN || v < mn[b]) mn[b] = v;
      if (mx[b].isNaN || v > mx[b]) mx[b] = v;
      if (means != null) {
        if (b != current) {
          flush();
          acc.clear();
          current = b;
        }
        acc.merge(v, v, v, 0, 1);
      }
    }
    flush();
  }
  return Envelope(
    samples: false,
    start: t0,
    step: (t1 - t0) / bins,
    min: mins,
    max: maxs,
    stats: stats,
    samplingRate: rate,
    binMean: means,
    binStd: stds,
  );
}
