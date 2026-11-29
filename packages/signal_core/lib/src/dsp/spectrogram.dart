import 'dart:math' as math;
import 'dart:typed_data';

import 'fft.dart';

/// Fills `dest[0]`..`dest[to - from - 1]` with the samples of ticks
/// [from, to) of one channel, NaN where there are none.
typedef TickRead = void Function(int from, int to, Float64List dest);

/// What [SpectrogramEngine.update] changed.
class SpectrogramUpdate {
  /// Frames computed: [from, to).
  final int from, to;

  /// Whether the colour reference moved, so the levels of every frame
  /// changed (not only those of [from, to)).
  final bool recoloured;

  const SpectrogramUpdate(this.from, this.to, {this.recoloured = false});
}

/// A spectrogram that is computed incrementally: power in dB per frame,
/// with frames on a fixed grid of ticks (sample numbers), so a frame is
/// computed once and stays where it is while the data scrolls.
///
/// Frame `k` covers ticks `[k·hop, k·hop + n)`. The newest [capacity]
/// frames are kept, as colour levels from 0 (the bottom of the range, or
/// quieter) to 255 (the loudest frame kept, [top]). The reference only
/// moves when the loudest frame kept changes by more than [hysteresisDb],
/// so the colours do not flicker as frames come and go.
///
/// Rows run from low to high frequency: bins 1 to n/2, max-pooled into
/// [rows] rows.
class SpectrogramEngine {
  final double rate;

  /// FFT length, a power of two.
  final int n;

  /// Ticks between frames.
  final int hop;

  /// Rows of each frame: a power of two up to n/2.
  final int rows;

  /// Frames kept.
  final int capacity;

  /// dB below [top] that the colours span.
  final double rangeDb;

  /// How far the loudest frame must move before the levels are redone.
  final double hysteresisDb;

  final RealFft _fft;
  final Float64List _window;
  final Float64List _frame;
  final Float64List _power;

  /// dB per row of each slot (frame `k` is in slot `k % capacity`).
  final Float32List _db;

  /// Loudest row of each slot.
  final Float32List _max;

  /// Which frame each slot holds, or null.
  final List<int?> _frameOf;
  final Uint8List _levels;

  Float64List _span = Float64List(0);

  /// Frames [_first, _end) may be kept (see [has]); null before the first.
  int? _first, _end;
  double? _top;

  SpectrogramEngine({
    required this.rate,
    required this.n,
    required this.hop,
    required this.rows,
    required this.capacity,
    this.rangeDb = 70,
    this.hysteresisDb = 1.5,
  }) : _fft = RealFft(n),
       _window = _hann(n),
       _frame = Float64List(n),
       _power = Float64List(n ~/ 2 + 1),
       _db = Float32List(capacity * rows),
       _max = Float32List(capacity),
       _frameOf = List<int?>.filled(capacity, null),
       _levels = Uint8List(capacity * rows) {
    if (hop < 1) throw ArgumentError.value(hop, 'hop');
    if (rows < 1 || rows > n ~/ 2 || (n ~/ 2) % rows != 0) {
      throw ArgumentError.value(rows, 'rows', 'must divide n/2');
    }
    if (capacity < 1) throw ArgumentError.value(capacity, 'capacity');
  }

  /// FFT length for a stream at [rate] Hz: frames of about a quarter
  /// second (EEG) down to ~40 ms (audio), 64 to [max].
  static int fftSizeFor(double rate, {int max = 2048}) {
    var n = 64;
    while (n < rate / 4 && n < max) {
      n *= 2;
    }
    return n;
  }

  /// Ticks between frames for about [columns] frames over [windowS].
  static int hopFor(double rate, double windowS, int columns) =>
      math.max(1, (windowS * rate / math.max(1, columns)).ceil());

  /// Rows for a plot [heightPx] tall: the smallest power of two at least
  /// that tall, but no more than n/2 or [max].
  static int rowsFor(int n, int heightPx, {int max = 512}) {
    final limit = math.min(n ~/ 2, max);
    var r = 1;
    while (r < heightPx && r < limit) {
      r *= 2;
    }
    return math.min(r, limit);
  }

  static Float64List _hann(int n) {
    final w = Float64List(n);
    for (var i = 0; i < n; i++) {
      w[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / (n - 1));
    }
    return w;
  }

  /// First frame that may be kept.
  int? get firstFrame => _first;

  /// One past the newest frame computed.
  int? get endFrame => _end;

  /// The dB at the top of the colour range (level 255).
  double? get top => _top;

  /// Whether frame [k] is kept.
  bool has(int k) => _frameOf[_slot(k)] == k;

  int _slot(int k) {
    final s = k % capacity;
    return s < 0 ? s + capacity : s;
  }

  /// Time of the centre of frame [k], in seconds (tick 0 is at 0 s).
  double frameTime(int k) => (k * hop + n / 2) / rate;

  /// Colour levels of frame [k] (kept, see [has]), one per row from low
  /// frequency to high: a view, valid until the next [update].
  Uint8List levelsOf(int k) {
    final o = _slot(k) * rows;
    return Uint8List.sublistView(_levels, o, o + rows);
  }

  /// dB of frame [k] per row (see [levelsOf]).
  Float32List dbOf(int k) {
    final o = _slot(k) * rows;
    return Float32List.sublistView(_db, o, o + rows);
  }

  /// Compute the frames that are complete in ticks [firstTick, endTick)
  /// and not computed yet, reading their samples with [read]. Frames
  /// older than the newest [capacity] are not computed. Returns what
  /// changed, or null if nothing did.
  SpectrogramUpdate? update(int firstTick, int endTick, TickRead read) {
    final kMax = _floorDiv(endTick - n, hop);
    final kMin = _ceilDiv(firstTick, hop);
    var start = math.max(_end ?? kMin, kMin);
    if (kMax - start + 1 > capacity) start = kMax - capacity + 1;
    if (start > kMax) return null;

    final from = start * hop, to = kMax * hop + n;
    final len = to - from;
    if (_span.length < len) {
      _span = Float64List(math.max(len, _span.length * 2));
    }
    final span = _span;
    read(from, to, span);

    final pool = (n ~/ 2) ~/ rows;
    final frame = _frame, window = _window, power = _power;
    for (var k = start; k <= kMax; k++) {
      final o = (k - start) * hop;
      var mean = 0.0, count = 0;
      for (var i = 0; i < n; i++) {
        final v = span[o + i];
        if (v.isFinite) {
          mean += v;
          count++;
        }
      }
      mean = count > 0 ? mean / count : 0;
      for (var i = 0; i < n; i++) {
        final v = span[o + i];
        frame[i] = (v.isFinite ? v - mean : 0) * window[i];
      }
      _fft.power(frame, power);
      final slot = _slot(k);
      final base = slot * rows;
      var top = double.negativeInfinity;
      var bin = 1;
      for (var r = 0; r < rows; r++) {
        var p = power[bin];
        for (var j = 1; j < pool; j++) {
          final q = power[bin + j];
          if (q > p) p = q;
        }
        bin += pool;
        final db = 10 * math.log(p + 1e-20) * math.log10e;
        _db[base + r] = db;
        if (db > top) top = db;
      }
      _max[slot] = top;
      _frameOf[slot] = k;
    }

    final end = kMax + 1;
    _first = math.max(_first ?? start, end - capacity);
    _end = end;

    // The loudest frame kept.
    var loudest = double.negativeInfinity;
    for (var k = _first!; k < end; k++) {
      final s = _slot(k);
      if (_frameOf[s] == k && _max[s] > loudest) loudest = _max[s];
    }
    final old = _top;
    final recolour = old == null || (loudest - old).abs() > hysteresisDb;
    if (recolour) {
      _top = loudest;
      for (var k = _first!; k < end; k++) {
        if (has(k)) _quantise(k);
      }
    } else {
      for (var k = start; k < end; k++) {
        _quantise(k);
      }
    }
    return SpectrogramUpdate(start, end, recoloured: recolour);
  }

  void _quantise(int k) {
    final o = _slot(k) * rows;
    final floor = _top! - rangeDb;
    final scale = 255 / rangeDb;
    for (var r = 0; r < rows; r++) {
      final v = (_db[o + r] - floor) * scale;
      _levels[o + r] = v <= 0
          ? 0
          : v >= 255
          ? 255
          : v.round();
    }
  }

  static int _floorDiv(int a, int b) {
    final q = a ~/ b;
    return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q;
  }

  static int _ceilDiv(int a, int b) => -_floorDiv(-a, b);
}
