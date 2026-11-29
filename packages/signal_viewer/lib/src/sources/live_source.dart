import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:signal_core/signal_core.dart';

import '../model/stream_info.dart';
import 'columns.dart';
import 'live_buffers.dart';
import 'stream_source.dart';

/// One tab's view of live data (a device or an LSL stream): the newest
/// [liveBufferS] seconds.
///
/// Processed data (reference, filters, mean) is kept in an
/// [LiveProcessor] that takes in each new sample once, so a redraw only
/// copies the window instead of filtering it again.
class LiveStreamSource implements StreamSource, TickSamples {
  final LiveData session;
  @override
  final StreamInfo info;

  LiveProcessor? _processor;

  LiveStreamSource(this.session, this.info);

  int get _capacity => (liveBufferS * info.rate).ceil() + 1;

  /// The processor for [spec], brought up to date with the newest samples.
  LiveProcessor _processed(DerivedSpec spec) {
    var p = _processor;
    if (p == null || p.spec != spec) {
      p = _processor = LiveProcessor(
        spec,
        info.channelCount,
        info.rate,
        _capacity,
      );
    }
    final range = session.tickRange(info.channels, info.rate);
    if (range == null) return p;
    final (first, end) = range;
    var from = p.started ? math.max(p.end, first) : first;
    from = math.max(from, end - _capacity);
    if (end > from) {
      final cols = session.columnsAt(info.channels, info.rate, from, end);
      if (cols != null) p.append(cols, from);
    }
    return p;
  }

  /// Columns over [t0, t1) with [derived] applied, and their start time.
  /// Fresh lists, or with [scratch] this source's reused ones (valid until
  /// the next call).
  (List<Float64List>, double)? _window(
    double t0,
    double t1,
    DerivedSpec derived, {
    bool scratch = false,
  }) {
    if (info.irregular) return null;
    final from = (t0 * info.rate).floor();
    final to = (t1 * info.rate).ceil();
    final n = math.max(0, to - from);
    final start = from / info.rate;
    if (derived.isIdentity) {
      final s = session;
      if (scratch && s is LiveColumnsInto) {
        final cols = _scratch(info.channels.length, n);
        if (!(s as LiveColumnsInto).columnsInto(
          info.channels,
          info.rate,
          from,
          to,
          cols,
        )) {
          return null;
        }
        return (cols, start);
      }
      final cols = s.columnsAt(info.channels, info.rate, from, to);
      return cols == null ? null : (cols, start);
    }
    final p = _processed(derived);
    if (!scratch) return (p.read(from, to), start);
    final cols = _scratch(p.outputCount, n);
    for (var c = 0; c < cols.length; c++) {
      p.readChannel(c, from, to, cols[c]);
    }
    return (cols, start);
  }

  List<Float64List> _buffers = const [];

  /// [count] reused columns of length [n] (views of larger buffers).
  List<Float64List> _scratch(int count, int n) {
    if (_buffers.length != count || (count > 0 && _buffers.first.length < n)) {
      final cap = math.max(n, _buffers.isEmpty ? 0 : _buffers.first.length);
      _buffers = [for (var c = 0; c < count; c++) Float64List(cap)];
    }
    return [for (final b in _buffers) Float64List.sublistView(b, 0, n)];
  }

  // -- TickSamples ------------------------------------------------------------

  @override
  (int, int)? tickRange(DerivedSpec spec) {
    if (info.irregular) return null;
    if (spec.isIdentity) return session.tickRange(info.channels, info.rate);
    final p = _processed(spec);
    return p.started && p.end > p.begin ? (p.begin, p.end) : null;
  }

  @override
  void readTicks(
    int channel,
    int from,
    int to,
    DerivedSpec spec,
    Float64List dest,
  ) {
    final n = math.max(0, to - from);
    if (spec.isIdentity) {
      if (channel >= info.channels.length) {
        dest.fillRange(0, n, double.nan);
        return;
      }
      final refs = [info.channels[channel]];
      final s = session;
      final view = Float64List.sublistView(dest, 0, n);
      if (s is LiveColumnsInto &&
          (s as LiveColumnsInto).columnsInto(refs, info.rate, from, to, [
            view,
          ])) {
        return;
      }
      final cols = s.columnsAt(refs, info.rate, from, to);
      if (cols == null) {
        dest.fillRange(0, n, double.nan);
      } else {
        dest.setRange(0, n, cols.first);
      }
      return;
    }
    final p = _processed(spec);
    if (channel >= p.outputCount) {
      dest.fillRange(0, n, double.nan);
      return;
    }
    p.readChannel(channel, from, to, dest);
  }

  @override
  bool get live => true;

  @override
  Listenable get changes => session.changes;

  @override
  double? get derivedProgress => null;

  @override
  bool get indexing => false;

  @override
  double get end => session.now;

  @override
  double get start => math.max(0, end - liveBufferS);

  @override
  Future<Envelope?> envelope(
    double t0,
    double t1,
    int bins,
    DerivedSpec derived, {
    bool binStats = false,
  }) async {
    // Reused columns: the envelope is made from them before this returns.
    final w = _window(t0, t1, derived, scratch: true);
    if (w == null) return null;
    final (cols, start) = w;
    return envelopeOf(cols, start, info.rate, t0, t1, bins, binStats: binStats);
  }

  @override
  Future<SignalWindow?> read(double t0, double t1, DerivedSpec derived) async {
    final w = _window(t0, t1, derived);
    if (w == null) return null;
    final (cols, start) = w;
    // Fresh columns: the caller keeps them.
    return SignalWindow(start, info.rate, cols);
  }

  @override
  EventSamples events() => session.events(info.streamIndices.first);
}
