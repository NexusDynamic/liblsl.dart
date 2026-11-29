// An inlet whose outlet goes away, inside a Flutter app.
//
// liblsl throws (and catches) a C++ exception in its receive thread when
// the connection drops. On Linux, libflutter_linux_gtk.so exports an
// unwinder of its own, and with a shared libstdc++ that exception ended in
// std::terminate, taking the app down with it. This runs the scenario in
// a real Flutter process (`flutter test integration_test -d linux`), where
// the plain `dart test` suite cannot see it.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:liblsl/lsl.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('an inlet outlives its outlet', (tester) async {
    await tester.runAsync(() async {
      LSL.setConfigContent(
        LSLApiConfig(
          ipv6: IPv6Mode.disable,
          resolveScope: ResolveScope.link,
          listenAddress: '127.0.0.1',
          addressesOverride: ['224.0.0.183'],
          knownPeers: ['127.0.0.1'],
          sessionId: 'LSLStreamLossTest',
        ),
      );
      const name = 'StreamLossTest';
      final info = await LSL.createStreamInfo(
        streamName: name,
        channelCount: 1,
        channelFormat: LSLChannelFormat.float32,
        sampleRate: 1000,
        sourceId: name,
      );
      final outlet = await LSL.createOutlet(
        streamInfo: info,
        useIsolates: false,
      );
      final resolved = await LSL.resolveStreamsByProperty(
        property: LSLStreamProperty.name,
        value: name,
        waitTime: 5,
        minStreamCount: 1,
      );
      expect(resolved, isNotEmpty);
      // As the viewer receives: recovering, with a listener thread.
      final inlet = await LSL.createInlet<double>(
        streamInfo: resolved.first,
        useIsolates: false,
      );
      outlet.waitForConsumerSync(timeout: 5);
      var received = 0;
      final subscription = inlet.chunkStream().listen(
        (c) => received += c.timestamps.length,
      );
      for (var i = 0; i < 200; i++) {
        outlet.pushSampleSync([i.toDouble()]);
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (received == 0 && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(received, greaterThan(0));

      // The sender goes away; liblsl's receive thread sees the connection
      // drop and starts recovering. The process must survive that.
      await outlet.destroy();
      await Future<void>.delayed(const Duration(seconds: 4));

      await subscription.cancel();
      await inlet.destroy();
      info.destroy();
      for (final r in resolved) {
        r.destroy();
      }
    });
  });
}
