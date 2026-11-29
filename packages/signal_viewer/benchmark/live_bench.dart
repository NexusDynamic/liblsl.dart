// Cost of one live update at audio rates: the spectrogram and the trace
// envelope, before and after the incremental rewrite.
//
//   dart run benchmark/live_bench.dart
//   dart compile exe benchmark/live_bench.dart -o b && ./b
//   dart compile wasm -O4 benchmark/live_bench.dart -o b.wasm  (then node)
//   dart compile js -O4 benchmark/live_bench.dart -o b.js && node b.js
//
// -O4 as the web builds use it (no bounds or type checks).
//
// Pure Dart (no Flutter), so it runs on the VM, as JS and as wasm. Image
// uploads are not included; the old path also re-uploaded the whole image
// each update, the new one a 64-column tile.
// ignore_for_file: avoid_print

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fftea/fftea.dart';
import 'package:signal_core/signal_core.dart';
import 'package:signal_viewer/src/display/power.dart';
import 'package:signal_viewer/src/sources/columns.dart';

const rate = 44100.0;
const windowS = 10.0;
const columns = 1200;
const plotPx = 400;

/// Data arriving between updates (~30 updates a second).
const perUpdate = 1470;

final capacity = (rate * 60).ceil() + 1;
final ring = Float64List(capacity);
var written = 0;
final rng = math.Random(1);

void push(int count) {
  for (var i = 0; i < count; i++) {
    final t = written / rate;
    ring[written % capacity] =
        math.sin(2 * math.pi * 440 * t) + 0.1 * (rng.nextDouble() - 0.5);
    written++;
  }
}

/// The old window read: NaN fill, `%` per sample, then a second copy.
Float64List oldWindow(int from, int to) {
  final n = to - from;
  final col = Float64List(n)..fillRange(0, n, double.nan);
  final first = math.max(0, written - capacity);
  for (var o = math.max(from, first); o < math.min(to, written); o++) {
    col[o - from] = ring[o % capacity];
  }
  return Float64List.fromList(col);
}

void newRead(int from, int to, Float64List dest) {
  final first = math.max(0, written - capacity);
  final a = math.max(from, first), z = math.min(to, written);
  if (a > from) dest.fillRange(0, a - from, double.nan);
  copyRing(ring, capacity, a, z, dest, a - from);
  if (z < to) dest.fillRange(z - from, to - from, double.nan);
}

/// Stands in for `viridis()`, which returned a new Color per pixel.
class _Rgb {
  final double r, g, b;
  _Rgb(this.r, this.g, this.b);
}

_Rgb _viridis(double t) => _Rgb(0.27 + 0.7 * t, 0.0 + 0.9 * t, 0.33 - 0.2 * t);

int oldSpectrogram() {
  final windowTicks = (windowS * rate).round();
  final x = oldWindow(written - windowTicks, written);
  var n = 64;
  while (n < rate / 4 && n < 2048) {
    n *= 2;
  }
  final frames = math.min(columns, x.length - n + 1);
  final hop = (x.length - n) / (frames - 1);
  final rows = n ~/ 2;
  final fft = FFT(n);
  final hann = Float64List(n);
  for (var i = 0; i < n; i++) {
    hann[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1));
  }
  final db = Float64List(frames * rows);
  final frame = Float64List(n);
  var top = double.negativeInfinity;
  for (var f = 0; f < frames; f++) {
    final start = (f * hop).round();
    var mean = 0.0, count = 0;
    for (var i = 0; i < n; i++) {
      final v = x[start + i];
      if (v.isFinite) {
        mean += v;
        count++;
      }
    }
    mean = count > 0 ? mean / count : 0;
    for (var i = 0; i < n; i++) {
      final v = x[start + i];
      frame[i] = (v.isFinite ? v - mean : 0) * hann[i];
    }
    final spec = fft.realFft(frame);
    for (var r = 0; r < rows; r++) {
      final c = spec[r + 1];
      final v = 10 * math.log(c.x * c.x + c.y * c.y + 1e-20) / math.ln10;
      db[f * rows + r] = v;
      if (v > top) top = v;
    }
  }
  final pixels = Uint8List(frames * rows * 4);
  for (var f = 0; f < frames; f++) {
    for (var r = 0; r < rows; r++) {
      final t = ((db[f * rows + r] - (top - 70)) / 70).clamp(0.0, 1.0);
      final c = _viridis(t);
      final o = ((rows - 1 - r) * frames + f) * 4;
      pixels[o] = (c.r * 255).round();
      pixels[o + 1] = (c.g * 255).round();
      pixels[o + 2] = (c.b * 255).round();
      pixels[o + 3] = 255;
    }
  }
  return pixels.length;
}

final lut = Uint32List.fromList([for (var i = 0; i < 256; i++) 0xFF000000 | i]);
late SpectrogramEngine engine;

int newSpectrogram() {
  final e = engine;
  final u = e.update(
    written - (windowS * rate).round() - e.n,
    written,
    newRead,
  );
  if (u == null) return 0;
  // Pixels of the newest tile, as the view builds them for upload.
  const tile = 64;
  final rows = e.rows;
  final px = Uint32List(tile * rows);
  final i = ((u.to - 1) / tile).floor();
  for (var x = 0; x < tile; x++) {
    final k = i * tile + x;
    if (!e.has(k)) continue;
    final levels = e.levelsOf(k);
    for (var r = 0, o = (rows - 1) * tile + x; r < rows; r++) {
      px[o] = lut[levels[r]];
      o -= tile;
    }
  }
  return px.length;
}

final scratch = Float64List(capacity);

Object oldEnvelope() {
  final from = written - (windowS * rate).round();
  final cols = [oldWindow(from, written)];
  return oldEnvelopeOf(
    cols,
    from / rate,
    rate,
    from / rate,
    written / rate,
    1800,
  );
}

Object newEnvelope() {
  final from = written - (windowS * rate).round();
  final view = Float64List.sublistView(scratch, 0, written - from);
  newRead(from, written, view);
  return envelopeOf(
    [view],
    from / rate,
    rate,
    from / rate,
    written / rate,
    1800,
  );
}

// -- band power: EEG, 32 channels at 500 Hz, a 10 s window ---------------

const eegRate = 500.0, eegChannels = 32;
final eeg = [
  for (var c = 0; c < eegChannels; c++)
    Float64List.fromList([
      for (var i = 0; i < eegRate * 10; i++)
        math.sin(2 * math.pi * 10 * i / eegRate + c) + rng.nextDouble() * 0.2,
    ]),
];

/// The previous Bluestein DFT on fftea's Float64x2 (two seconds at 500 Hz
/// is 1000 samples, not a power of two).
class OldBluestein {
  final FFT fft;
  final Float64x2List chirp, kernel, buf;
  OldBluestein._(this.fft, this.chirp, this.kernel, this.buf);
  factory OldBluestein(int n) {
    var m = 1;
    while (m < 2 * n - 1) {
      m <<= 1;
    }
    final chirp = Float64x2List(n);
    for (var k = 0; k < n; k++) {
      final a = math.pi * ((k * k) % (2 * n)) / n;
      chirp[k] = Float64x2(math.cos(a), -math.sin(a));
    }
    final kernel = Float64x2List(m);
    kernel[0] = Float64x2(1, 0);
    for (var k = 1; k < n; k++) {
      kernel[k] = kernel[m - k] = Float64x2(chirp[k].x, -chirp[k].y);
    }
    final fft = FFT(m)..inPlaceFft(kernel);
    return OldBluestein._(fft, chirp, kernel, Float64x2List(m));
  }
  static Float64x2 _mul(Float64x2 p, Float64x2 q) =>
      Float64x2(p.x * q.x - p.y * q.y, p.x * q.y + p.y * q.x);
  void power(Float64List x, Float64List out) {
    final n = chirp.length, a = buf;
    for (var k = 0; k < n; k++) {
      a[k] = chirp[k] * Float64x2.splat(x[k]);
    }
    a.fillRange(n, a.length, Float64x2.zero());
    fft.inPlaceFft(a);
    for (var k = 0; k < a.length; k++) {
      a[k] = _mul(a[k], kernel[k]);
    }
    fft.inPlaceInverseFft(a);
    for (var k = 0; k <= n ~/ 2; k++) {
      final c = _mul(a[k], chirp[k]);
      out[k] = c.x * c.x + c.y * c.y;
    }
  }
}

/// Welch segments of every channel through [power], as [bandPower] does.
Object welch(void Function(Float64List x, Float64List out) power) {
  const seg = 1000, step = 500;
  final buf = Float64List(seg), out = Float64List(seg ~/ 2 + 1);
  var sum = 0.0;
  for (final x in eeg) {
    for (var s = 0; s + seg <= x.length; s += step) {
      buf.setRange(0, seg, x, s);
      power(buf, out);
      sum += out[20];
    }
  }
  return sum;
}

final oldDft = OldBluestein(1000);
final newDft = RealDft(1000);

void bench(String name, Object Function() update, {int reps = 60}) {
  // Warm up.
  for (var i = 0; i < 5; i++) {
    push(perUpdate);
    update();
  }
  final sw = Stopwatch()..start();
  final times = <double>[];
  for (var i = 0; i < reps; i++) {
    push(perUpdate);
    final t = sw.elapsedMicroseconds;
    update();
    times.add((sw.elapsedMicroseconds - t) / 1000);
  }
  times.sort();
  final mean = times.reduce((a, b) => a + b) / times.length;
  print(
    '${name.padRight(28)} mean ${mean.toStringAsFixed(2).padLeft(8)} ms'
    '   median ${times[times.length ~/ 2].toStringAsFixed(2).padLeft(8)} ms'
    '   max ${times.last.toStringAsFixed(2).padLeft(8)} ms',
  );
}

void main() {
  push((rate * 12).round());
  final n = SpectrogramEngine.fftSizeFor(rate);
  final hop = SpectrogramEngine.hopFor(rate, windowS, columns);
  engine = SpectrogramEngine(
    rate: rate,
    n: n,
    hop: hop,
    rows: SpectrogramEngine.rowsFor(n, plotPx),
    capacity: (windowS * rate / hop).ceil() + 2,
  );
  print(
    '44.1 kHz, ${windowS.toStringAsFixed(0)} s window, $perUpdate samples '
    'per update (FFT $n, hop $hop)',
  );
  bench('spectrogram, old', oldSpectrogram, reps: 15);
  bench('spectrogram, new', newSpectrogram);
  bench('trace envelope, old', oldEnvelope);
  bench('trace envelope, new', newEnvelope);
  print('band power, 32 channels at 500 Hz, 10 s (288 DFTs of 1000)');
  bench('band power DFTs, old', () => welch(oldDft.power), reps: 15);
  bench('band power DFTs, new', () => welch(newDft.power), reps: 15);
  bench('bandPower(), all channels', () {
    var s = 0.0;
    for (final x in eeg) {
      s += bandPower(x, eegRate, 'alpha');
    }
    return s;
  }, reps: 15);
}

// The previous envelope, for comparison.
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
