import 'dart:math' as math;
import 'dart:typed_data';

import 'package:signal_core/signal_core.dart'
    show RealDft, dftFlops, goertzelFlops, goertzelPower;

/// Signal power for colouring traces. Every metric is an amplitude in the
/// signal's own unit: RMS after removing the mean, or for a band the square
/// root of the Welch power spectral density summed over that band (the RMS
/// of the signal within the band).
const bands = <String, (double, double)>{
  'delta': (1, 4),
  'theta': (4, 8),
  'alpha': (8, 13),
  'beta': (13, 30),
  'gamma': (30, 45),
};

const metrics = ['rms', 'delta', 'theta', 'alpha', 'beta', 'gamma'];

String metricLabel(String metric) {
  if (metric == 'rms') return 'RMS';
  final (lo, hi) = bands[metric]!;
  const symbols = {
    'delta': 'δ',
    'theta': 'θ',
    'alpha': 'α',
    'beta': 'β',
    'gamma': 'γ',
  };
  return '${symbols[metric]} $metric ${_g(lo)}–${_g(hi)} Hz';
}

String _g(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toString();

const minBinS = 0.5;

/// Band power needs the raw samples, which is only done for windows up to
/// this long.
const maxBandWindowS = 600.0;

/// Heatmap bin length: at least two cycles of a band's lowest frequency.
double binLength(String metric) {
  final band = bands[metric];
  if (band == null) return minBinS;
  return math.max(minBinS, 2 / band.$1);
}

/// Heatmap bins for a window: [binLength], but no more than about
/// [maxBins] over the window, rounded to a 1-2-5 value so bins stay put
/// while scrolling.
double heatmapBin(String metric, double windowS, {int maxBins = 400}) {
  var bin = binLength(metric);
  final min = windowS / maxBins;
  if (bin < min) {
    for (final step in _series) {
      if (step >= min) {
        bin = step;
        break;
      }
    }
  }
  return bin;
}

final _series = [
  for (var e = -1; e <= 5; e++)
    for (final s in [1.0, 2.0, 5.0]) s * math.pow(10, e),
];

/// Power of a band in [x] sampled at [rate] Hz (Welch, Hann window,
/// segments of up to two seconds with 50% overlap, like SciPy's defaults).
/// NaN if it cannot be computed.
double bandPower(List<double> x, double rate, String metric) {
  final band = bands[metric];
  if (band == null) return _std(x);
  final (lo, hi) = band;
  final n = x.length;
  if (n < 4 || rate <= 0 || hi >= rate / 2) return double.nan;
  final seg = math.min(n, (rate * 2).floor());
  final step = seg ~/ 2;
  final w = _Segment.of(seg);
  final window = w.window, windowSq = w.windowSq;
  final df = rate / seg;
  final kLo = (lo / df).ceil();
  final kHi = math.min((hi / df).ceil() - 1, seg ~/ 2);
  if (kHi < kLo) return double.nan;
  // Only the band's bins are needed: Goertzel for those when that is
  // cheaper than the whole spectrum.
  final direct = goertzelFlops(seg, kHi - kLo + 1) < dftFlops(seg);
  final psd = Float64List(kHi - kLo + 1);
  final buf = w.buf, spectrum = w.spectrum;
  var count = 0;
  for (var start = 0; start + seg <= n; start += step == 0 ? seg : step) {
    var mean = 0.0;
    for (var i = 0; i < seg; i++) {
      mean += x[start + i];
    }
    mean /= seg;
    for (var i = 0; i < seg; i++) {
      buf[i] = (x[start + i] - mean) * window[i];
    }
    if (!direct) w.dft.power(buf, spectrum);
    for (var k = kLo; k <= kHi; k++) {
      final power = direct ? goertzelPower(buf, 0, seg, k) : spectrum[k];
      var p = power / (rate * windowSq);
      if (k != 0 && !(seg.isEven && k == seg ~/ 2)) p *= 2;
      psd[k - kLo] += p;
    }
    count++;
  }
  if (count == 0) return double.nan;
  var sum = 0.0;
  for (final p in psd) {
    sum += p / count;
  }
  return math.sqrt(sum * df);
}

double _std(List<double> x) {
  var n = 0;
  var mean = 0.0;
  for (final v in x) {
    if (v.isNaN) continue;
    n++;
    mean += v;
  }
  if (n < 2) return double.nan;
  mean /= n;
  var ss = 0.0;
  for (final v in x) {
    if (v.isNaN) continue;
    ss += (v - mean) * (v - mean);
  }
  return math.sqrt(ss / n);
}

/// Band power in consecutive bins of [binS] seconds aligned on multiples
/// of [binS]: `(first bin start, values per channel)`. A bin with less than
/// half its samples gives NaN.
(double, List<Float64List>) binnedBandPower(
  List<List<double>> channels,
  double start,
  double rate,
  String metric,
  double binS,
) {
  final n = channels.isEmpty ? 0 : channels.first.length;
  if (n == 0) return (start, const []);
  final first = (start / binS).floor() * binS;
  final end = start + n / rate;
  final count = ((end - first) / binS).ceil();
  final out = [
    for (final _ in channels)
      Float64List(count)..fillRange(0, count, double.nan),
  ];
  final needed = math.max(4, 0.5 * binS * rate);
  for (var b = 0; b < count; b++) {
    final i0 = math.max(0, ((first + b * binS - start) * rate).ceil());
    final i1 = math.min(n, ((first + (b + 1) * binS - start) * rate).ceil());
    if (i1 - i0 < needed) continue;
    for (var c = 0; c < channels.length; c++) {
      final x = channels[c];
      out[c][b] = bandPower(
        x is Float64List
            ? Float64List.sublistView(x, i0, i1)
            : x.sublist(i0, i1),
        rate,
        metric,
      );
    }
  }
  return (first, out);
}

/// The 2nd and 98th percentiles of the finite values, for colour levels.
(double, double)? percentileLevels(Iterable<double> values) {
  final xs = [
    for (final v in values)
      if (v.isFinite) v,
  ]..sort();
  if (xs.isEmpty) return null;
  double pct(double p) {
    final pos = p / 100 * (xs.length - 1);
    final i = pos.floor();
    final f = pos - i;
    return i + 1 < xs.length ? xs[i] * (1 - f) + xs[i + 1] * f : xs[i];
  }

  final lo = pct(2), hi = pct(98);
  return (lo, hi > lo ? hi : lo + math.max(lo.abs(), 1e-12));
}

/// The Hann window, DFT and buffers of one Welch segment length, kept for
/// the next call: band power is computed for every channel, with the same
/// length each time. (Not shared between isolates; each keeps its own.)
class _Segment {
  final Float64List window;
  final double windowSq;
  final Float64List buf, spectrum;
  final RealDft dft;

  _Segment._(this.window, this.windowSq, this.buf, this.spectrum, this.dft);

  static _Segment? _last;

  static _Segment of(int seg) {
    final last = _last;
    if (last != null && last.window.length == seg) return last;
    final window = Float64List(seg);
    var windowSq = 0.0;
    for (var i = 0; i < seg; i++) {
      window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / seg);
      windowSq += window[i] * window[i];
    }
    return _last = _Segment._(
      window,
      windowSq,
      Float64List(seg),
      Float64List(seg ~/ 2 + 1),
      RealDft(seg),
    );
  }
}
