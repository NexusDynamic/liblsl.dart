import 'dart:math' as math;
import 'dart:typed_data';

import 'package:signal_core/signal_core.dart';

SignalStats columnStats(List<double> x, [int from = 0, int? to]) {
  to ??= x.length;
  final s = SignalStats();
  var n = 0;
  var mn = double.infinity, mx = double.negativeInfinity;
  var shift = double.nan, sum = 0.0, sumSq = 0.0;
  for (var i = from; i < to; i++) {
    final v = x[i];
    if (v.isNaN) continue;
    if (n == 0) shift = v;
    if (v < mn) mn = v;
    if (v > mx) mx = v;
    final d = v - shift;
    sum += d;
    sumSq += d * d;
    n++;
  }
  if (n == 0) return s;
  final m = sum / n;
  return SignalStats(
    mn,
    mx,
    shift + m,
    math.sqrt(math.max(0, sumSq / n - m * m)),
    n,
  );
}

/// Reduce evenly spaced columns (first sample at [start]) to an envelope
/// over [t0, t1] with [bins] bins, like [ChunkedSignalEngine.envelope].
///
/// One pass over each column: the bins' extremes and the column's
/// statistics together, walking each bin's run of samples.
Envelope envelopeOf(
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
      stats: [for (final c in cols) columnStats(c, from, to)],
      samplingRate: rate,
    );
  }
  final startF = (t0 - start) * rate;
  // Sample i is in bin floor((i - startF) / spb); bin b starts at edges[b].
  int binOf(int i) => ((i - startF) / spb).floor();
  final edges = Int32List(bins + 1);
  for (var b = 0; b <= bins; b++) {
    var e = (startF + b * spb).ceil();
    while (binOf(e - 1) >= b) {
      e--;
    }
    while (binOf(e) < b) {
      e++;
    }
    edges[b] = e.clamp(from, to);
  }
  Float32List nans() => Float32List(bins)..fillRange(0, bins, double.nan);
  final mins = [for (final _ in cols) nans()];
  final maxs = [for (final _ in cols) nans()];
  final means = binStats ? [for (final _ in cols) nans()] : null;
  final stds = binStats ? [for (final _ in cols) nans()] : null;
  final stats = <SignalStats>[];
  for (var c = 0; c < cols.length; c++) {
    final col = cols[c], mn = mins[c], mx = maxs[c];
    // The column's statistics, shifted by its first value for precision.
    var shift = double.nan;
    for (var i = from; i < to; i++) {
      if (!col[i].isNaN) {
        shift = col[i];
        break;
      }
    }
    if (shift.isNaN) {
      stats.add(SignalStats());
      continue;
    }
    var count = 0;
    var cMin = double.infinity, cMax = double.negativeInfinity;
    var sum = 0.0, sumSq = 0.0;
    // Samples outside every bin count for the column only.
    void tally(int a, int z) {
      for (var i = a; i < z; i++) {
        final v = col[i];
        if (v.isNaN) continue;
        if (v < cMin) cMin = v;
        if (v > cMax) cMax = v;
        final d = v - shift;
        sum += d;
        sumSq += d * d;
        count++;
      }
    }

    tally(from, edges[0]);
    for (var b = 0; b < bins; b++) {
      final a = edges[b], z = edges[b + 1];
      if (z <= a) continue;
      var lo = double.infinity, hi = double.negativeInfinity;
      var k = 0;
      var bSum = 0.0, bSumSq = 0.0;
      for (var i = a; i < z; i++) {
        final v = col[i];
        if (v.isNaN) continue;
        if (v < lo) lo = v;
        if (v > hi) hi = v;
        final d = v - shift;
        bSum += d;
        bSumSq += d * d;
        k++;
      }
      if (k == 0) continue;
      mn[b] = lo;
      mx[b] = hi;
      if (lo < cMin) cMin = lo;
      if (hi > cMax) cMax = hi;
      sum += bSum;
      sumSq += bSumSq;
      count += k;
      if (means != null) {
        // Shifted by the bin's first value, for precision.
        var first = 0.0;
        for (var i = a; i < z; i++) {
          if (!col[i].isNaN) {
            first = col[i];
            break;
          }
        }
        var s1 = 0.0, s2 = 0.0;
        for (var i = a; i < z; i++) {
          final v = col[i];
          if (v.isNaN) continue;
          final e = v - first;
          s1 += e;
          s2 += e * e;
        }
        final m = s1 / k;
        means[c][b] = first + m;
        stds![c][b] = math.sqrt(math.max(0, s2 / k - m * m));
      }
    }
    tally(edges[bins], to);
    final m = sum / count;
    stats.add(
      SignalStats(
        cMin,
        cMax,
        shift + m,
        math.sqrt(math.max(0, sumSq / count - m * m)),
        count,
      ),
    );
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
