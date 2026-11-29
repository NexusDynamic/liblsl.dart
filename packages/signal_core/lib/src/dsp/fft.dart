import 'dart:math' as math;
import 'dart:typed_data';

// The FFTs here work on plain `Float64List`s (separate real and imaginary
// parts), not on `Float64x2`: dart2wasm and dart2js emulate the SIMD types
// with objects, which makes them about 15× slower than scalar code there,
// and the web (wasm first, JS as the fallback) is a main target. They do
// not allocate per call.

/// The in-place FFT of complex signals of one power-of-two length [m].
class ComplexFft {
  /// Length of the signals.
  final int m;

  /// Bit-reversed index of each position.
  final Int32List _rev;

  /// cos and sin of 2πk/m for k < m/2.
  final Float64List _cos, _sin;

  ComplexFft._(this.m, this._rev, this._cos, this._sin);

  factory ComplexFft(int m) {
    if (m < 1 || m & (m - 1) != 0) {
      throw ArgumentError.value(m, 'm', 'must be a power of two');
    }
    final rev = Int32List(m);
    var bits = 0;
    while ((1 << bits) < m) {
      bits++;
    }
    for (var i = 0; i < m; i++) {
      var r = 0;
      for (var b = 0; b < bits; b++) {
        if (i & (1 << b) != 0) r |= 1 << (bits - 1 - b);
      }
      rev[i] = r;
    }
    final half = math.max(1, m ~/ 2);
    final cos = Float64List(half), sin = Float64List(half);
    for (var k = 0; k < half; k++) {
      final a = 2 * math.pi * k / m;
      cos[k] = math.cos(a);
      sin[k] = math.sin(a);
    }
    return ComplexFft._(m, rev, cos, sin);
  }

  /// The DFT of [re] + i·[im] (the first [m] of each), in place.
  void forward(Float64List re, Float64List im) {
    _permute(re, im);
    _butterflies(re, im, -1);
  }

  /// The inverse DFT (with the 1/m), in place.
  void inverse(Float64List re, Float64List im) {
    _permute(re, im);
    _butterflies(re, im, 1);
    final s = 1 / m;
    for (var i = 0; i < m; i++) {
      re[i] *= s;
      im[i] *= s;
    }
  }

  void _permute(Float64List re, Float64List im) {
    final rev = _rev;
    for (var i = 0; i < m; i++) {
      final j = rev[i];
      if (j > i) {
        final r = re[i], s = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = r;
        im[j] = s;
      }
    }
  }

  /// Radix-2 butterflies on bit-reversed input; [sign] is the sign of the
  /// exponent: -1 forward, 1 inverse.
  @pragma('vm:unsafe:no-bounds-checks')
  void _butterflies(Float64List re, Float64List im, int sign) {
    final cos = _cos, sin = _sin, m = this.m;
    final s = sign.toDouble();
    for (var size = 2; size <= m; size <<= 1) {
      final half = size >> 1;
      final step = m ~/ size;
      for (var start = 0; start < m; start += size) {
        var k = 0;
        for (var j = start; j < start + half; j++) {
          final l = j + half;
          final wr = cos[k], wi = s * sin[k];
          final lr = re[l], li = im[l];
          final tr = wr * lr - wi * li;
          final ti = wr * li + wi * lr;
          final jr = re[j], ji = im[j];
          re[l] = jr - tr;
          im[l] = ji - ti;
          re[j] = jr + tr;
          im[j] = ji + ti;
          k += step;
        }
      }
    }
  }
}

/// The FFT of real signals of one power-of-two length [n].
///
/// A real signal of length n is transformed as a complex signal of length
/// n/2 (even samples real, odd imaginary), then split into the spectrum of
/// the real signal.
class RealFft {
  /// Length of the signals.
  final int n;

  final ComplexFft _fft;

  /// cos and sin of 2πk/n for k ≤ n/2: the split's twiddles.
  final Float64List _wc, _ws;

  /// The complex FFT, in place.
  final Float64List _re, _im;

  RealFft._(this.n, this._fft, this._wc, this._ws, this._re, this._im);

  factory RealFft(int n) {
    if (n < 2 || n & (n - 1) != 0) {
      throw ArgumentError.value(n, 'n', 'must be a power of two, at least 2');
    }
    final m = n ~/ 2;
    final wc = Float64List(m + 1), ws = Float64List(m + 1);
    for (var k = 0; k <= m; k++) {
      final a = 2 * math.pi * k / n;
      wc[k] = math.cos(a);
      ws[k] = math.sin(a);
    }
    return RealFft._(n, ComplexFft(m), wc, ws, Float64List(m), Float64List(m));
  }

  /// Number of bins of the spectrum: 0 to n/2 (the Nyquist frequency).
  int get bins => n ~/ 2 + 1;

  /// The spectrum of `x[offset]`..`x[offset + n - 1]`: bins 0 to n/2 into
  /// [re] and [im] (each at least [bins] long).
  void transform(
    List<double> x,
    Float64List re,
    Float64List im, [
    int offset = 0,
  ]) {
    _load(x, offset);
    final m = n ~/ 2, zr = _re, zi = _im, wc = _wc, ws = _ws;
    final r0 = zr[0], i0 = zi[0];
    re[0] = r0 + i0;
    im[0] = 0;
    re[m] = r0 - i0;
    im[m] = 0;
    for (var k = 1; k < m; k++) {
      final ar = zr[k], ai = zi[k];
      final br = zr[m - k], bi = zi[m - k];
      // E = (Z[k] + conj Z[m-k]) / 2, O = (Z[k] - conj Z[m-k]) / 2i.
      final er = 0.5 * (ar + br), ei = 0.5 * (ai - bi);
      final or = 0.5 * (ai + bi), oi = -0.5 * (ar - br);
      // X[k] = E + e^(-2πik/n) O.
      final c = wc[k], s = ws[k];
      re[k] = er + c * or + s * oi;
      im[k] = ei + c * oi - s * or;
    }
  }

  /// The power (|X|²) of bins 0 to n/2 of `x[offset]`..`x[offset + n - 1]`
  /// into [out] (at least [bins] long).
  @pragma('vm:unsafe:no-bounds-checks')
  void power(List<double> x, Float64List out, [int offset = 0]) {
    _load(x, offset);
    final m = n ~/ 2, zr = _re, zi = _im, wc = _wc, ws = _ws;
    final r0 = zr[0], i0 = zi[0];
    out[0] = (r0 + i0) * (r0 + i0);
    out[m] = (r0 - i0) * (r0 - i0);
    for (var k = 1; k < m; k++) {
      final ar = zr[k], ai = zi[k];
      final br = zr[m - k], bi = zi[m - k];
      final er = 0.5 * (ar + br), ei = 0.5 * (ai - bi);
      final or = 0.5 * (ai + bi), oi = -0.5 * (ar - br);
      final c = wc[k], s = ws[k];
      final xr = er + c * or + s * oi;
      final xi = ei + c * oi - s * or;
      out[k] = xr * xr + xi * xi;
    }
  }

  /// The pairs of [x] as a complex signal, transformed into [_re], [_im].
  void _load(List<double> x, int offset) {
    final m = n ~/ 2, re = _re, im = _im;
    for (var i = 0; i < m; i++) {
      re[i] = x[offset + 2 * i];
      im[i] = x[offset + 2 * i + 1];
    }
    _fft.forward(re, im);
  }
}

/// The DFT of real signals of any length [n] (at least 1). A power of two
/// goes through [RealFft]; other lengths (two seconds at 500 Hz is 1000
/// samples) through Bluestein's algorithm on a power-of-two [ComplexFft].
class RealDft {
  /// Length of the signals.
  final int n;

  final RealFft? _real;
  final ComplexFft? _fft;

  /// exp(-iπk²/n), k < n.
  final Float64List? _cr, _ci;

  /// The FFT of the conjugate chirp, wrapped around to the padded length.
  final Float64List? _kr, _ki;
  final Float64List? _ar, _ai;

  RealDft._(
    this.n,
    this._real,
    this._fft,
    this._cr,
    this._ci,
    this._kr,
    this._ki,
    this._ar,
    this._ai,
  );

  factory RealDft(int n) {
    if (n < 1) throw ArgumentError.value(n, 'n', 'must be at least 1');
    if (n >= 2 && n & (n - 1) == 0) {
      return RealDft._(n, RealFft(n), null, null, null, null, null, null, null);
    }
    var m = 1;
    while (m < 2 * n - 1) {
      m <<= 1;
    }
    final cr = Float64List(n), ci = Float64List(n);
    for (var k = 0; k < n; k++) {
      // k² mod 2n keeps the angle small, so it stays exact for long segments.
      final a = math.pi * ((k * k) % (2 * n)) / n;
      cr[k] = math.cos(a);
      ci[k] = -math.sin(a);
    }
    final kr = Float64List(m), ki = Float64List(m);
    kr[0] = 1;
    for (var k = 1; k < n; k++) {
      kr[k] = kr[m - k] = cr[k];
      ki[k] = ki[m - k] = -ci[k];
    }
    final fft = ComplexFft(m)..forward(kr, ki);
    return RealDft._(
      n,
      null,
      fft,
      cr,
      ci,
      kr,
      ki,
      Float64List(m),
      Float64List(m),
    );
  }

  /// Number of bins of the spectrum: 0 to n/2.
  int get bins => n ~/ 2 + 1;

  /// The power (|X|²) of bins 0 to n/2 of `x[offset]`..`x[offset + n - 1]`
  /// into [out] (at least [bins] long).
  @pragma('vm:unsafe:no-bounds-checks')
  void power(List<double> x, Float64List out, [int offset = 0]) {
    final real = _real;
    if (real != null) {
      real.power(x, out, offset);
      return;
    }
    if (n == 1) {
      out[0] = x[offset] * x[offset];
      return;
    }
    final cr = _cr!, ci = _ci!, kr = _kr!, ki = _ki!, ar = _ar!, ai = _ai!;
    final fft = _fft!;
    for (var k = 0; k < n; k++) {
      final v = x[offset + k];
      ar[k] = v * cr[k];
      ai[k] = v * ci[k];
    }
    ar.fillRange(n, ar.length, 0);
    ai.fillRange(n, ai.length, 0);
    fft.forward(ar, ai);
    for (var k = 0; k < ar.length; k++) {
      final pr = ar[k], pi = ai[k], qr = kr[k], qi = ki[k];
      ar[k] = pr * qr - pi * qi;
      ai[k] = pr * qi + pi * qr;
    }
    fft.inverse(ar, ai);
    // X[k] = chirp[k] · a[k], and |chirp[k]| = 1.
    for (var k = 0; k <= n ~/ 2; k++) {
      out[k] = ar[k] * ar[k] + ai[k] * ai[k];
    }
  }
}

/// |X[k]|², bin [k] of the DFT of `x[offset]`..`x[offset + n - 1]`, by
/// Goertzel's recurrence: about 3n flops per bin. Cheaper than an FFT when
/// only a few bins are needed (e.g. one frequency band); see
/// [dftFlops] and [goertzelFlops].
@pragma('vm:unsafe:no-bounds-checks')
double goertzelPower(List<double> x, int offset, int n, int k) {
  final coeff = 2 * math.cos(2 * math.pi * k / n);
  var s1 = 0.0, s2 = 0.0;
  for (var i = offset; i < offset + n; i++) {
    final s0 = x[i] + coeff * s1 - s2;
    s2 = s1;
    s1 = s0;
  }
  return math.max(0, s1 * s1 + s2 * s2 - coeff * s1 * s2);
}

/// Rough cost of [RealDft.power] for length [n], in flops.
double dftFlops(int n) {
  if (n < 2) return 1;
  double log2(int v) => math.log(v) / math.ln2;
  if (n & (n - 1) == 0) return 2.5 * n * log2(n);
  var m = 1;
  while (m < 2 * n - 1) {
    m <<= 1;
  }
  // Two complex FFTs of m, and the products.
  return 10.0 * m * log2(m) + 12.0 * m;
}

/// Rough cost of [goertzelPower] for [bins] bins of length [n], in flops.
double goertzelFlops(int n, int bins) => 3.0 * n * bins;
