import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signal_viewer/signal_viewer.dart';

void main() {
  testWidgets('a live spectrogram computes new frames as samples arrive', (
    tester,
  ) async {
    var now = 0.0;
    final session = SyntheticSession(
      'audio',
      const SynthOptions(
        spec: SynthSpec(preset: SynthPreset.sines, channels: 1, rate: 8000),
      ),
      clock: () => now,
      tick: null,
    );
    final c = StreamController(
      session.sourceFor(session.info),
      const ViewSettings(windowS: 2),
    );
    addTearDown(() async {
      c.dispose();
      await session.close();
    });
    c.active = true;
    c.setView(PlotView.spectrogram);
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 600,
          height: 300,
          child: TabPlot(controller: c, style: const PlotStyle(dark: true)),
        ),
      ),
    );
    final state = tester.state<SpectrogramViewState>(
      find.byType(SpectrogramView),
    );
    expect(state.frames, isNull);

    Future<void> advance(double to) async {
      now = to;
      session.pump();
      await tester.pump();
      // Let the tile images decode (real time, outside the fake clock).
      for (var i = 0; i < 50 && state.tileCount == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    await advance(1);
    final (first, end) = state.frames!;
    expect(end, greaterThan(first));
    expect(state.tileCount, greaterThan(0));

    await advance(1.5);
    final (first2, end2) = state.frames!;
    // Only the new frames are computed; the old ones are kept.
    expect(first2, first);
    expect(end2, greaterThan(end));

    // Well past the window: the oldest frames and tiles are dropped.
    await advance(6);
    final (first3, end3) = state.frames!;
    expect(first3, greaterThan(first));
    expect(end3, greaterThan(end2));
    expect(tester.takeException(), isNull);

    // Back to traces: the trace data is fetched again.
    c.setView(PlotView.traces);
    await tester.pump();
    expect(find.byType(StreamPlot), findsOneWidget);
  });
}
