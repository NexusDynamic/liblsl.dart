import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:signal_core/signal_core.dart';

import '../../display/colors.dart';
import '../../sources/stream_source.dart';
import '../../model/stream_info.dart';
import '../stream_controller.dart';
import 'stream_plot.dart';
import 'trace_painter.dart';

/// A tab's plot in its current view ([StreamController.view]). Rebuilt
/// only when the view changes: each view listens to what it shows.
class TabPlot extends StatelessWidget {
  final StreamController controller;
  final PlotStyle style;
  final void Function(int channel)? onRename;

  const TabPlot({
    super.key,
    required this.controller,
    required this.style,
    this.onRename,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<PlotView>(
    valueListenable: controller.viewListenable,
    builder: (context, view, _) => switch (view) {
      PlotView.traces => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => StreamPlot(
          key: ObjectKey(controller),
          controller: controller,
          style: style,
          onRename: onRename,
        ),
      ),
      PlotView.spectrogram => SpectrogramView(
        key: ValueKey((controller, 'spectrogram')),
        controller: controller,
        style: style,
      ),
      PlotView.xy => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => XyView(
          key: ValueKey((controller, 'xy')),
          controller: controller,
          style: style,
        ),
      ),
    },
  );
}

/// Keeps the full-resolution samples of the controller's window up to date
/// (throttled to [interval]): on settings and window changes, and on new
/// data of a live source.
mixin _WindowSamples<T extends StatefulWidget> on State<T> {
  StreamController get controller;
  Duration get interval;

  SignalWindow? samples;
  bool _busy = false;
  bool _again = false;
  Timer? _throttle;
  (double, double, DerivedSpec)? _last;
  StreamController? _listening;

  void startSamples() {
    _listen(controller);
    _fetch();
  }

  void stopSamples() {
    _listen(null);
    _throttle?.cancel();
  }

  void _listen(StreamController? c) {
    final old = _listening;
    if (old != null) {
      old.removeListener(_changed);
      old.source.changes.removeListener(_changed);
    }
    _listening = c;
    if (c != null) {
      c.addListener(_changed);
      if (c.live) c.source.changes.addListener(_changed);
    }
  }

  void _changed() {
    final c = controller;
    if (!c.active) return;
    final key = (c.t0, c.t1, c.spec);
    if (!c.live && key == _last) return;
    if (_throttle != null) return;
    _throttle = Timer(interval, () {
      _throttle = null;
      _fetch();
    });
  }

  Future<void> _fetch() async {
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      final c = controller;
      _last = (c.t0, c.t1, c.spec);
      final w = await c.source.read(c.t0, c.t1, c.spec);
      if (!mounted) return;
      samples = w;
      onSamples();
      setState(() {});
    } catch (_) {
      // Nothing to show for this window.
    } finally {
      _busy = false;
      if (_again && mounted) {
        _again = false;
        unawaited(_fetch());
      }
    }
  }

  /// New [samples] arrived.
  void onSamples() {}
}

/// Laid-out text, cached across frames (see [TracePainter.plotText]).
TextPainter _text(String s, PlotStyle style, {double size = 11}) =>
    TracePainter.plotText(
      s,
      style.dark ? Colors.white70 : Colors.black87,
      size: size,
      fontFamily: style.fontFamily,
    );

String _hz(double v) => v >= 1000
    ? '${(v / 1000).toStringAsFixed(v >= 10000 ? 0 : 1)} kHz'
    : '${v.toStringAsFixed(0)} Hz';

// -- spectrogram --------------------------------------------------------------

/// Frames (columns) per tile image of the spectrogram.
const _tileFrames = 64;

/// Margins of the spectrogram's plot area.
const _specLeft = 64.0, _specBottom = 22.0, _specTop = 8.0, _specRight = 12.0;

/// A spectrogram of one channel over the window: frequency up, time right,
/// power in dB as colour (viridis, the top 70 dB).
///
/// Live, frames are computed as their samples arrive ([SpectrogramEngine])
/// and kept as tile images of [_tileFrames] columns, so an update computes
/// and uploads only what is new, and scrolling only moves the tiles. The
/// image, the time axis and the rest (frame, frequency axis, label) are
/// separate layers, each repainted only when it changes.
class SpectrogramView extends StatefulWidget {
  final StreamController controller;
  final PlotStyle style;

  const SpectrogramView({
    super.key,
    required this.controller,
    required this.style,
  });

  @override
  State<SpectrogramView> createState() => SpectrogramViewState();
}

/// State of a [SpectrogramView].
class SpectrogramViewState extends State<SpectrogramView> {
  StreamController get c => widget.controller;

  /// Tile images shown now.
  @visibleForTesting
  int get tileCount => _tiles.length;

  /// The engine's frames: [first, end), or null before the first.
  @visibleForTesting
  (int, int)? get frames => switch (_engine) {
    SpectrogramEngine(firstFrame: final a?, endFrame: final b?) => (a, b),
    _ => null,
  };

  /// Repaints the image and the time axis: new frames, a new tile, the
  /// window moved.
  final _tick = _Tick();

  SpectrogramEngine? _engine;

  /// What [_engine] was made for, see [_config].
  Object? _engineConfig;

  /// Tile images by index: tile `i` holds frames `[i, i + 1) × _tileFrames`.
  Map<int, ui.Image> _tiles = {};

  /// The newest upload of each tile; older ones are dropped on arrival.
  final Map<int, int> _uploads = {};
  int _upload = 0;

  /// Columns (frames over the window) and rows (pixels high) for the
  /// plot's size, once laid out.
  int _columns = 0, _height = 0;
  bool _scheduled = false;

  // Recordings: the whole window, recomputed when it changes.
  bool _busy = false, _again = false;
  Timer? _throttle;
  Object? _fetched;

  StreamController? _listening;

  @override
  void initState() {
    super.initState();
    _listen(c);
  }

  @override
  void didUpdateWidget(SpectrogramView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _listen(widget.controller);
      _reset();
      _request();
    }
  }

  @override
  void dispose() {
    _listen(null);
    _throttle?.cancel();
    _reset();
    _tick.dispose();
    super.dispose();
  }

  void _listen(StreamController? next) {
    final old = _listening;
    if (old != null) {
      old.removeListener(_onController);
      old.source.changes.removeListener(_onData);
    }
    _listening = next;
    if (next != null) {
      next.addListener(_onController);
      if (next.live) next.source.changes.addListener(_onData);
    }
  }

  /// Drop the engine and the tiles.
  void _reset() {
    _engine = null;
    _engineConfig = null;
    _fetched = null;
    for (final t in _tiles.values) {
      t.dispose();
    }
    _tiles = {};
    _uploads.clear();
  }

  int get _channel => c.spectrogramChannel.clamp(0, c.info.channelCount - 1);

  /// What the engine depends on besides the window's position.
  Object _config() =>
      (c.info.rate, c.windowS, _columns, _height, _channel, c.spec);

  /// Settings or the window changed (rare while live).
  void _onController() {
    if (!mounted) return;
    _request();
    // The labels (channel, rate) may have changed.
    setState(() {});
    _tick.ping();
  }

  void _onData() => _request();

  /// Bring the image up to date: live once per frame at most, recordings
  /// throttled.
  void _request() {
    if (!mounted || _columns == 0 || !c.active) return;
    if (!c.live) {
      _requestRecording();
      return;
    }
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _scheduled = false;
      if (mounted) _updateLive();
    });
  }

  SpectrogramEngine _newEngine(double rate, double windowS) {
    final ticks = math.max(16, (windowS * rate).floor());
    var n = SpectrogramEngine.fftSizeFor(rate);
    while (n > 16 && n > ticks) {
      n ~/= 2;
    }
    final hop = SpectrogramEngine.hopFor(rate, windowS, _columns);
    return SpectrogramEngine(
      rate: rate,
      n: n,
      hop: hop,
      rows: SpectrogramEngine.rowsFor(n, _height),
      capacity: (ticks / hop).ceil() + 2,
    );
  }

  void _updateLive() {
    final src = c.source;
    final rate = c.info.rate;
    if (src is! TickSamples || rate <= 0 || !c.active) return;
    final ticks = src as TickSamples;
    final spec = c.spec;
    final config = _config();
    var e = _engine;
    if (e == null || config != _engineConfig) {
      _reset();
      e = _engine = _newEngine(rate, c.windowS);
      _engineConfig = config;
    }
    final range = ticks.tickRange(spec);
    if (range == null) return;
    final (first, end) = range;
    final from = math.max(first, ((src.end - c.windowS) * rate).floor() - e.n);
    final ch = _channel;
    final u = e.update(
      from,
      end,
      (a, z, dest) => ticks.readTicks(ch, a, z, spec, dest),
    );
    if (u != null) _refreshTiles(e, u);
    _tick.ping();
  }

  /// Upload the tiles [u] changed, and drop those that left the window.
  void _refreshTiles(SpectrogramEngine e, SpectrogramUpdate u) {
    final lo = _tileOf(e.firstFrame!);
    _tiles.removeWhere((i, img) {
      if (i >= lo) return false;
      img.dispose();
      _uploads.remove(i);
      return true;
    });
    final from = u.recoloured ? lo : math.max(lo, _tileOf(u.from));
    final to = _tileOf(u.to - 1);
    for (var i = from; i <= to; i++) {
      final id = _uploads[i] = ++_upload;
      _decode(e, i).then((img) {
        if (!mounted || !identical(_engine, e) || _uploads[i] != id) {
          img.dispose();
          return;
        }
        _tiles.remove(i)?.dispose();
        _tiles[i] = img;
        _tick.ping();
      });
    }
  }

  static int _tileOf(int frame) => (frame / _tileFrames).floor();

  /// Tile [i] of [e] as an image: one column per frame, low frequencies
  /// at the bottom, transparent where there is no frame.
  static Future<ui.Image> _decode(SpectrogramEngine e, int i) {
    final rows = e.rows;
    final px = Uint32List(_tileFrames * rows);
    final lut = viridisLut;
    for (var x = 0; x < _tileFrames; x++) {
      final k = i * _tileFrames + x;
      if (!e.has(k)) continue;
      final levels = e.levelsOf(k);
      for (var r = 0, o = (rows - 1) * _tileFrames + x; r < rows; r++) {
        px[o] = lut[levels[r]];
        o -= _tileFrames;
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      px.buffer.asUint8List(),
      _tileFrames,
      rows,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  // -- recordings -------------------------------------------------------------

  void _requestRecording() {
    if (_engine == null && !_busy) {
      unawaited(_fetchRecording());
      return;
    }
    if (_throttle != null) return;
    _throttle = Timer(const Duration(milliseconds: 150), () {
      _throttle = null;
      if (mounted) unawaited(_fetchRecording());
    });
  }

  Future<void> _fetchRecording() async {
    final t0 = c.t0, t1 = c.t1;
    final key = (t0, t1, _config());
    if (key == _fetched) return;
    if (_busy) {
      _again = true;
      return;
    }
    _busy = true;
    try {
      final config = _config();
      final w = await c.source.read(t0, t1, c.spec);
      if (!mounted) return;
      _fetched = key;
      if (w == null || w.length < 16) return;
      final x = w.channels[_channel.clamp(0, w.channels.length - 1)];
      final rate = w.samplingRate;
      final e = _newEngine(rate, t1 - t0);
      final first = (w.start * rate).round();
      e.update(first, first + x.length, (a, z, dest) {
        for (var t = a; t < z; t++) {
          final i = t - first;
          dest[t - a] = i >= 0 && i < x.length ? x[i] : double.nan;
        }
      });
      final end = e.endFrame;
      final tiles = <int, ui.Image>{};
      if (end != null) {
        final images = [
          for (var i = _tileOf(e.firstFrame!); i <= _tileOf(end - 1); i++)
            _decode(e, i).then((img) => tiles[i] = img),
        ];
        await Future.wait(images);
      }
      if (!mounted || _fetched != key) {
        for (final t in tiles.values) {
          t.dispose();
        }
        return;
      }
      _reset();
      _fetched = key;
      _engine = e;
      _engineConfig = config;
      _tiles = tiles;
      _tick.ping();
    } catch (_) {
      // Nothing to show for this window.
    } finally {
      _busy = false;
      if (_again && mounted) {
        _again = false;
        unawaited(_fetchRecording());
      }
    }
  }

  // -- layout -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        final size = box.biggest;
        final plot = Rect.fromLTRB(
          _specLeft,
          _specTop,
          size.width - _specRight,
          size.height - _specBottom,
        );
        if (plot.width <= 0 || plot.height <= 0) return const SizedBox();
        final columns = math.max(64, math.min(1200, plot.width.round()));
        final height = math.max(16, (plot.height * dpr).round());
        if (columns != _columns || height != _height) {
          _columns = columns;
          _height = height;
          WidgetsBinding.instance.addPostFrameCallback((_) => _request());
        }
        final info = c.info;
        return Stack(
          children: [
            Positioned.fromRect(
              rect: plot,
              child: RepaintBoundary(
                child: CustomPaint(painter: _SpectrogramImagePainter(this)),
              ),
            ),
            Positioned.fill(
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _SpectrogramFramePainter(
                    plot,
                    info.rate,
                    info.labels[_channel],
                    widget.style,
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: plot.bottom,
              bottom: 0,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _TimeAxisPainter(
                    this,
                    plot.left,
                    plot.width,
                    widget.style,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Tick extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// The tiles, placed by time over the window.
class _SpectrogramImagePainter extends CustomPainter {
  final SpectrogramViewState s;

  _SpectrogramImagePainter(this.s) : super(repaint: s._tick);

  @override
  void paint(Canvas canvas, Size size) {
    final e = s._engine;
    final t0 = s.c.t0, t1 = s.c.t1;
    if (e == null || t1 <= t0 || s._tiles.isEmpty) return;
    canvas.clipRect(Offset.zero & size);
    // Not antialiased, so tiles meet without seams.
    final paint = Paint()
      ..filterQuality = FilterQuality.low
      ..isAntiAlias = false;
    // Left edge of frame k's column: half a hop before its centre.
    double x(int k) =>
        ((k * e.hop + e.n / 2 - e.hop / 2) / e.rate - t0) /
        (t1 - t0) *
        size.width;
    for (final MapEntry(key: i, value: img) in s._tiles.entries) {
      final x0 = x(i * _tileFrames), x1 = x((i + 1) * _tileFrames);
      if (x1 < 0 || x0 > size.width) continue;
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        Rect.fromLTRB(x0, 0, x1, size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SpectrogramImagePainter old) => old.s != s;
}

/// What only changes with the settings: the frame, the frequency axis and
/// the channel's name.
class _SpectrogramFramePainter extends CustomPainter {
  final Rect plot;
  final double rate;
  final String channel;
  final PlotStyle style;

  _SpectrogramFramePainter(this.plot, this.rate, this.channel, this.style);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = style.dark ? Colors.white24 : Colors.black26
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    canvas.drawRect(plot, line);
    if (rate > 0) {
      for (final f in [0.0, rate / 8, rate / 4, rate * 3 / 8, rate / 2]) {
        final y = plot.bottom - f / (rate / 2) * plot.height;
        final tp = _text(_hz(f), style, size: 10);
        tp.paint(canvas, Offset(plot.left - tp.width - 6, y - tp.height / 2));
      }
    }
    _text(channel, style).paint(canvas, Offset(plot.left + 6, plot.top + 4));
  }

  @override
  bool shouldRepaint(_SpectrogramFramePainter old) =>
      old.plot != plot ||
      old.rate != rate ||
      old.channel != channel ||
      old.style != style;
}

/// Time labels under the plot, at round times that move with the data.
class _TimeAxisPainter extends CustomPainter {
  final SpectrogramViewState s;
  final double left, width;
  final PlotStyle style;

  _TimeAxisPainter(this.s, this.left, this.width, this.style)
    : super(repaint: s._tick);

  @override
  void paint(Canvas canvas, Size size) {
    final t0 = s.c.t0, t1 = s.c.t1;
    if (t1 <= t0 || width <= 0) return;
    final step = _niceStep((t1 - t0) / 5);
    final digits = step >= 1 ? 0 : (-math.log(step) / math.ln10).ceil();
    for (var k = (t0 / step).ceil(); k * step <= t1 + 1e-9; k++) {
      final t = k * step;
      final x = left + (t - t0) / (t1 - t0) * width;
      final tp = _text(t.toStringAsFixed(digits), style, size: 10);
      tp.paint(canvas, Offset(x - tp.width / 2, 4));
    }
  }

  @override
  bool shouldRepaint(_TimeAxisPainter old) =>
      old.s != s ||
      old.left != left ||
      old.width != width ||
      old.style != style;
}

/// The smallest 1-2-5 step at least [min].
double _niceStep(double min) {
  if (!(min > 0)) return 1;
  final p = math.pow(10, (math.log(min) / math.ln10).floor()).toDouble();
  for (final m in [1.0, 2.0, 5.0, 10.0]) {
    if (m * p >= min) return m * p;
  }
  return 10 * p;
}

// -- XY -------------------------------------------------------------------------

/// Two channels against each other over the window (e.g. gaze or a
/// position): a trail that fades from the oldest sample to the newest.
class XyView extends StatefulWidget {
  final StreamController controller;
  final PlotStyle style;

  const XyView({super.key, required this.controller, required this.style});

  @override
  State<XyView> createState() => _XyViewState();
}

class _XyViewState extends State<XyView> with _WindowSamples<XyView> {
  @override
  StreamController get controller => widget.controller;

  @override
  Duration get interval => const Duration(milliseconds: 33);

  @override
  void initState() {
    super.initState();
    startSamples();
  }

  @override
  void dispose() {
    stopSamples();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final w = samples;
    final n = c.info.channelCount;
    final xc = c.xChannel.clamp(0, n - 1), yc = c.yChannel.clamp(0, n - 1);
    return CustomPaint(
      size: Size.infinite,
      painter: _XyPainter(
        w == null || xc >= w.channels.length ? null : w.channels[xc],
        w == null || yc >= w.channels.length ? null : w.channels[yc],
        c.info.labels[xc],
        c.info.labels[yc],
        prettyUnit(c.info.unit(xc)),
        widget.style,
      ),
    );
  }
}

class _XyPainter extends CustomPainter {
  final List<double>? x, y;
  final String xLabel, yLabel, unit;
  final PlotStyle style;

  _XyPainter(this.x, this.y, this.xLabel, this.yLabel, this.unit, this.style);

  static const _pad = 48.0;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(
      _pad,
      12,
      size.width - 16,
      size.height - _pad * 0.6,
    );
    if (plot.width <= 0 || plot.height <= 0) return;
    final grid = Paint()
      ..color = style.dark ? Colors.white24 : Colors.black26
      ..style = PaintingStyle.stroke;
    canvas.drawRect(plot, grid);
    final xs = x, ys = y;
    if (xs == null || ys == null) return;
    var x0 = double.infinity, x1 = double.negativeInfinity;
    var y0 = double.infinity, y1 = double.negativeInfinity;
    final n = math.min(xs.length, ys.length);
    for (var i = 0; i < n; i++) {
      final a = xs[i], b = ys[i];
      if (!a.isFinite || !b.isFinite) continue;
      x0 = math.min(x0, a);
      x1 = math.max(x1, a);
      y0 = math.min(y0, b);
      y1 = math.max(y1, b);
    }
    if (!x0.isFinite) return;
    if (x1 - x0 < 1e-9) {
      x0 -= 1;
      x1 += 1;
    }
    if (y1 - y0 < 1e-9) {
      y0 -= 1;
      y1 += 1;
    }
    final px = (x1 - x0) * 0.05, py = (y1 - y0) * 0.05;
    x0 -= px;
    x1 += px;
    y0 -= py;
    y1 += py;
    Offset at(double a, double b) => Offset(
      plot.left + (a - x0) / (x1 - x0) * plot.width,
      plot.bottom - (b - y0) / (y1 - y0) * plot.height,
    );
    final base = style.dark ? const Color(0xFF7FD4FF) : const Color(0xFF1565C0);
    final stroke = Paint()
      ..strokeWidth = style.lineWidth
      ..isAntiAlias = style.antialias;
    // Draw in slices, older ones fainter.
    const slices = 16;
    Offset? prev;
    for (var s = 0; s < slices; s++) {
      final path = Path();
      final from = n * s ~/ slices, to = n * (s + 1) ~/ slices;
      var started = false;
      if (prev != null) {
        path.moveTo(prev.dx, prev.dy);
        started = true;
      }
      for (var i = from; i < to; i++) {
        final a = xs[i], b = ys[i];
        if (!a.isFinite || !b.isFinite) {
          started = false;
          prev = null;
          continue;
        }
        final o = at(a, b);
        if (started) {
          path.lineTo(o.dx, o.dy);
        } else {
          path.moveTo(o.dx, o.dy);
          started = true;
        }
        prev = o;
      }
      canvas.drawPath(
        path,
        stroke
          ..style = PaintingStyle.stroke
          ..color = base.withValues(alpha: 0.15 + 0.85 * (s + 1) / slices),
      );
    }
    if (prev != null) {
      canvas.drawCircle(prev, 4, Paint()..color = base);
    }
    String num(double v) => v.abs() >= 100 || v == 0
        ? v.toStringAsFixed(0)
        : v.toStringAsPrecision(3);
    final u = unit.isEmpty ? '' : ' $unit';
    _text(
      '$xLabel$u',
      style,
    ).paint(canvas, Offset(plot.center.dx - 20, plot.bottom + 12));
    _text(
      num(x0 + px),
      style,
      size: 10,
    ).paint(canvas, Offset(plot.left, plot.bottom + 2));
    final xr = _text(num(x1 - px), style, size: 10);
    xr.paint(canvas, Offset(plot.right - xr.width, plot.bottom + 2));
    canvas.save();
    canvas.translate(4, plot.center.dy + 20);
    canvas.rotate(-math.pi / 2);
    _text('$yLabel$u', style).paint(canvas, Offset.zero);
    canvas.restore();
    final yt = _text(num(y1 - py), style, size: 10);
    yt.paint(canvas, Offset(plot.left - yt.width - 4, plot.top));
    final yb = _text(num(y0 + py), style, size: 10);
    yb.paint(canvas, Offset(plot.left - yb.width - 4, plot.bottom - yb.height));
  }

  @override
  bool shouldRepaint(_XyPainter old) => true;
}
