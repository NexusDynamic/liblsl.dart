import 'package:flutter/foundation.dart';
import 'package:signal_core/signal_core.dart';

import '../model/stream_info.dart';
import '../model/view_settings.dart';

/// Samples of an irregular stream (events), all in memory.
class EventSamples {
  final Float64List times;

  /// Values per channel, as the source keeps them (64-bit unless it was
  /// asked to save memory, see [SamplePrecision]).
  final List<List<double>> channels;

  /// The samples of a string stream (LSL markers) per channel; [channels]
  /// then hold their numeric values, or NaN.
  final List<List<String>>? text;

  /// Whether each sample is a moment (drawn as a tick with its [text])
  /// rather than a level that holds until the next.
  final bool markers;

  const EventSamples(
    this.times,
    this.channels, {
    this.text,
    this.markers = false,
  });

  int get length => times.length;

  static final empty = EventSamples(Float64List(0), const []);
}

/// The data behind one tab: a group of ports of a recording or of a live
/// device.
abstract class StreamSource {
  StreamInfo get info;

  bool get live;

  /// Time range with data, in seconds.
  double get start;
  double get end;

  /// Fires when new data is available (live samples, indexing progress, a
  /// finished derived summary).
  Listenable get changes;

  /// Progress (0-1) of a derived summary being built, or null.
  double? get derivedProgress;

  /// Whether a recording is still being indexed, so [end] grows.
  bool get indexing;

  /// Shape of the regular stream over [t0, t1] reduced to [bins].
  Future<Envelope?> envelope(
    double t0,
    double t1,
    int bins,
    DerivedSpec derived, {
    bool binStats = false,
  });

  /// Full-resolution samples of the regular stream over [t0, t1).
  Future<SignalWindow?> read(double t0, double t1, DerivedSpec derived);

  /// Samples of an irregular stream.
  EventSamples events();
}

/// A live source's samples by tick: sample numbers on the grid of its
/// rate, tick `t` at `t / rate` seconds. For views that keep their own
/// state across updates (e.g. a spectrogram), so they read only what is
/// new.
abstract interface class TickSamples {
  /// Ticks [first, end) with data for [spec], or null if there are none.
  (int, int)? tickRange(DerivedSpec spec);

  /// Ticks [from, to) of output [channel] for [spec] into
  /// `dest[0]`..`dest[to - from - 1]`, NaN where there is no data.
  void readTicks(
    int channel,
    int from,
    int to,
    DerivedSpec spec,
    Float64List dest,
  );
}

/// The processing a tab asks for, from its settings.
DerivedSpec derivedSpec(StreamInfo info, ViewSettings s, List<int> lanes) {
  if (info.irregular) return DerivedSpec.none;
  final mode = info.canReference ? s.refMode : RefMode.recorded;
  final average = mode == RefMode.average;
  final refs = s.refChannels.toList()..sort();
  return DerivedSpec(
    highpass: info.filterable ? s.highpass ?? 0 : 0,
    notch: info.filterable ? s.notch ?? 0 : 0,
    averageReference: average,
    exclude: average ? s.bad : const {},
    referenceOf: switch (mode) {
      RefMode.channel when refs.isNotEmpty => [refs.first],
      RefMode.subset when refs.isNotEmpty => refs,
      _ => null,
    },
    meanOf: s.mean && info.canMean
        ? [
            for (final c in lanes)
              if (!s.bad.contains(c)) c,
          ]
        : null,
  );
}
