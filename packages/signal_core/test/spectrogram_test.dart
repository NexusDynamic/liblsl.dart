import 'dart:math' as math;
import 'dart:typed_data';

import 'package:signal_core/signal_core.dart';
import 'package:test/test.dart';

void main() {
  const rate = 1000.0;
  // A 125 Hz sine plus a little noise, by tick.
  final rng = math.Random(1);
  final noise = Float64List.fromList([
    for (var i = 0; i < 20000; i++) rng.nextDouble() * 1e-3,
  ]);
  double sample(int t) => math.sin(2 * math.pi * 125 * t / rate) + noise[t];

  void read(int from, int to, Float64List dest) {
    for (var t = from; t < to; t++) {
      dest[t - from] = t < 0 ? double.nan : sample(t);
    }
  }

  SpectrogramEngine engine({int capacity = 100}) => SpectrogramEngine(
    rate: rate,
    n: 256,
    hop: 50,
    rows: 64,
    capacity: capacity,
  );

  test('computes only complete frames, once', () {
    final e = engine();
    expect(e.update(0, 255, read), isNull);
    final u = e.update(0, 256, read)!;
    expect((u.from, u.to), (0, 1));
    expect(e.update(0, 300, read), isNull);
    final v = e.update(0, 306, read)!;
    expect((v.from, v.to), (1, 2));
  });

  test('pieces give the same frames as one update', () {
    final whole = engine()..update(0, 5000, read);
    final parts = engine();
    for (var end = 300; end <= 5000; end += 137) {
      parts.update(0, end, read);
    }
    parts.update(0, 5000, read);
    expect(parts.endFrame, whole.endFrame);
    for (var k = parts.firstFrame!; k < parts.endFrame!; k++) {
      expect(parts.has(k), isTrue);
      expect(parts.dbOf(k), whole.dbOf(k), reason: 'frame $k');
      expect(parts.levelsOf(k), whole.levelsOf(k), reason: 'frame $k');
    }
  });

  test('keeps the newest frames and skips a backlog', () {
    final e = engine(capacity: 10);
    final u = e.update(0, 19000, read)!;
    expect(u.to - u.from, 10);
    expect(e.has(u.from - 1), isFalse);
    expect(e.has(u.to - 1), isTrue);
    expect(e.frameTime(0), closeTo(0.128, 1e-12));
  });

  test('a sine is loudest in its row', () {
    final e = engine()..update(0, 2000, read);
    final k = e.endFrame! - 1;
    final db = e.dbOf(k);
    var best = 0;
    for (var r = 1; r < db.length; r++) {
      if (db[r] > db[best]) best = r;
    }
    // Rows pool two bins of 1000/256 Hz each, starting at bin 1.
    final hz = (1 + best * 2 + 0.5) * rate / 256;
    expect(hz, closeTo(125, 8));
    expect(e.levelsOf(k)[best], greaterThan(250));
    expect(e.top, closeTo(db[best], 1.5));
  });

  test('frames start at the first tick on the grid', () {
    final e = engine();
    final u = e.update(1001, 2000, read)!;
    expect(u.from, 21); // ceil(1001 / 50)
  });

  test('sizes', () {
    expect(SpectrogramEngine.fftSizeFor(44100), 2048);
    expect(SpectrogramEngine.fftSizeFor(250), 64);
    expect(SpectrogramEngine.fftSizeFor(1000), 256);
    expect(SpectrogramEngine.hopFor(44100, 10, 1200), 368);
    expect(SpectrogramEngine.rowsFor(2048, 300), 512);
    expect(SpectrogramEngine.rowsFor(2048, 200), 256);
    expect(SpectrogramEngine.rowsFor(64, 300), 32);
  });
}
