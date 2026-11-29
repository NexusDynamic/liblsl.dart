import 'dart:math' as math;
import 'dart:typed_data';

import '../precision.dart';
import '../requests.dart';
import 'sos.dart';

/// Causal processing of a live stream for display, one block at a time.
///
/// Samples are appended as they arrive; each is referenced and filtered
/// once, with filter state carried across blocks, and kept in a ring buffer
/// of [capacity] samples. Reading a window then only copies. This is what
/// makes a redraw cheap no matter how long the filters take to settle.
///
/// Positions are ticks: sample numbers on the stream's sample grid.
class LiveProcessor {
  final DerivedSpec spec;
  final int channelCount;
  final int capacity;

  final SosStreamFilter _filter;
  final List<List<double>> _out;

  /// Tick of the first sample kept, and one past the last processed.
  int _begin = 0;
  int _end = 0;
  bool _started = false;

  LiveProcessor(
    this.spec,
    this.channelCount,
    double rate,
    this.capacity, {
    SamplePrecision precision = SamplePrecision.exact,
  }) : _filter = SosStreamFilter(
         Sos.display(rate, highpass: spec.highpass, notch: spec.notch),
         channelCount,
       ),
       _out = List.generate(
         channelCount + (spec.meanOf != null ? 1 : 0),
         (_) => precision.column(capacity),
       );

  /// Number of output channels: one per input, plus the mean trace if
  /// [DerivedSpec.meanOf] is set.
  int get outputCount => _out.length;

  bool get started => _started;

  /// One past the last processed tick.
  int get end => _end;

  /// First tick still in the buffer.
  int get begin => math.max(_begin, _end - capacity);

  /// Process [cols] (one list per input channel, raw samples starting at
  /// tick [start]) and keep the result. The columns are modified.
  ///
  /// Blocks should follow each other. A block that overlaps what was
  /// processed is trimmed; after a gap, the filters restart.
  void append(List<List<double>> cols, int start) {
    if (cols.isEmpty) return;
    final n = cols.first.length;
    var from = 0;
    if (!_started) {
      _started = true;
      _begin = _end = start;
    } else if (start < _end) {
      from = _end - start; // already have these
      if (from >= n) return;
    } else if (start > _end) {
      _filter.reset();
      if (start - _end >= capacity) {
        _begin = start;
      } else {
        _fillNaN(_end, start);
      }
      _end = start;
    }
    applyReference(cols, spec, from: from, to: n);
    if (_filter.active) {
      for (var c = 0; c < channelCount; c++) {
        _filterRuns(c, cols[c], from, n);
      }
    }
    final meanOf = spec.meanOf;
    var slot = _end % capacity;
    for (var i = from; i < n; i++, slot = slot + 1 == capacity ? 0 : slot + 1) {
      for (var c = 0; c < channelCount; c++) {
        _out[c][slot] = cols[c][i];
      }
      if (meanOf != null) {
        var sum = 0.0;
        var count = 0;
        for (final c in meanOf) {
          final v = cols[c][i];
          if (v.isNaN) continue;
          sum += v;
          count++;
        }
        _out[channelCount][slot] = count == 0 ? double.nan : sum / count;
      }
    }
    _end += n - from;
  }

  /// Filter the stretches of [x] without NaN; the filter restarts after
  /// each gap.
  void _filterRuns(int channel, List<double> x, int from, int to) {
    var i = from;
    while (i < to) {
      if (x[i].isNaN) {
        _filter.reset(channel);
        i++;
        continue;
      }
      var j = i;
      while (j < to && !x[j].isNaN) {
        j++;
      }
      _filter.process(channel, x, from: i, to: j);
      i = j;
    }
  }

  void _fillNaN(int from, int to) {
    for (final o in _out) {
      var slot = from % capacity;
      for (var t = from; t < to; t++) {
        o[slot] = double.nan;
        if (++slot == capacity) slot = 0;
      }
    }
  }

  /// Processed samples of ticks [from, to) of each output channel, NaN
  /// where there are none.
  List<Float64List> read(int from, int to) {
    final n = math.max(0, to - from);
    return [
      for (var c = 0; c < _out.length; c++)
        readChannel(c, from, to, Float64List(n)),
    ];
  }

  /// Processed samples of ticks [from, to) of output channel [channel]
  /// into [dest] (at least `to - from` long), NaN where there are none.
  Float64List readChannel(int channel, int from, int to, Float64List dest) {
    final n = math.max(0, to - from);
    final a = math.max(from, begin), z = math.min(to, _end);
    if (z <= a) {
      dest.fillRange(0, n, double.nan);
      return dest;
    }
    if (a > from) dest.fillRange(0, a - from, double.nan);
    if (z < to) dest.fillRange(z - from, n, double.nan);
    copyRing(_out[channel], capacity, a, z, dest, a - from);
    return dest;
  }
}

/// Copy ordinals [from, to) of a ring buffer of [capacity] (ordinal `o` in
/// slot `o % capacity`) into [dest] at [offset], in at most two runs.
void copyRing(
  List<double> ring,
  int capacity,
  int from,
  int to,
  List<double> dest,
  int offset,
) {
  if (to <= from) return;
  final s = from % capacity;
  final first = math.min(to - from, capacity - s);
  dest.setRange(offset, offset + first, ring, s);
  if (first < to - from) {
    dest.setRange(offset + first, offset + to - from, ring, 0);
  }
}
