/// [HubCore] with no server: peers reach it over [HubLink.pair].
///
/// This is how a browser page hosts a room — the same admission, identity and
/// routing rules as the server hub, with the links supplied by the caller. The
/// server hub's own suites (`ws_basic_security_test.dart` and the rest) cover
/// those rules in depth; these tests prove the link seam carries them,
/// including the close codes a client needs to tell refusal from a drop.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:peer_coordinator/hub_core.dart';
import 'package:peer_coordinator/peer_coordinator.dart';
import 'package:peer_coordinator/websocket.dart';
import 'package:test/test.dart';

const _session = 'CoreSession';
const _secret = 'correct-horse-battery-staple';

PeerDescriptor _descriptor(String uid) => PeerDescriptor.fromJson({
  'streamName': 'coordination',
  'sessionName': _session,
  'nodeId': 'node-$uid',
  'nodeUId': uid,
  'nodeRole': 'participant',
  'endpointId': '$_session/$uid/coordination',
  'capabilities': <String>[],
  'extra': <String, String>{},
});

void main() {
  late HubCore hub;
  final connections = <WsConnection>[];

  setUp(() {
    hub = HubCore(
      credentials: HubCredentials(session: _session, secret: _secret),
    );
  });

  tearDown(() async {
    for (final connection in connections) {
      await connection.close();
    }
    connections.clear();
    await hub.close();
  });

  /// A client whose link to [hub] is in memory.
  WsConnection client({String secret = _secret}) {
    final connection = WsConnection(
      Uri.parse('memory:hub'),
      credentials: HubCredentials(session: _session, secret: secret),
      connector: () async {
        final (local, remote) = HubLink.pair();
        hub.accept(remote);
        return local;
      },
    );
    connections.add(connection);
    return connection;
  }

  test('a peer authenticates over an in-memory link', () async {
    final connection = client();
    await connection.connect(nodeUId: 'alice');
    expect(connection.isConnected, isTrue);
    expect(hub.connectionCount, 1);
    expect(hub.pendingCount, 0);
  });

  test('a wrong secret is refused with the unauthorized close code', () async {
    final connection = client(secret: 'wrong');
    await expectLater(
      connection.connect(nodeUId: 'mallory'),
      throwsA(
        isA<HubConnectionException>().having(
          (e) => e.code,
          'code',
          HubCloseCode.unauthorized,
        ),
      ),
    );
    expect(hub.connectionCount, 0);
  });

  test('ending the session tells peers why', () async {
    final connection = client();
    await connection.connect(nodeUId: 'alice');
    await hub.endSession(reason: 'host left');
    await Future<void>.delayed(Duration.zero);
    expect(connection.closedBy?.code, HubCloseCode.sessionClosed);
    expect(connection.closedBy?.reason, 'host left');
  });

  test('a closed hub refuses new links', () async {
    await hub.endSession();
    final connection = client();
    await expectLater(
      connection.connect(nodeUId: 'late'),
      throwsA(
        isA<HubConnectionException>().having(
          (e) => e.code,
          'code',
          HubCloseCode.sessionClosed,
        ),
      ),
    );
  });

  test('signals are forwarded between peers, sender verified', () async {
    final alice = client();
    final bob = client();
    await alice.connect(nodeUId: 'alice');
    await bob.connect(nodeUId: 'bob');
    await alice.announce(_descriptor('alice'));
    await bob.announce(_descriptor('bob'));

    final received = bob.signals.first;
    alice.sendSignal(
      fromEndpointId: '$_session/alice/coordination',
      toEndpointId: '$_session/bob/coordination',
      payload: {'hello': 'bob'},
    );
    final signal = await received.timeout(const Duration(seconds: 2));
    expect(signal.fromEndpointId, '$_session/alice/coordination');
    expect(signal.payload, {'hello': 'bob'});
  });

  test('HubLink.pair copies binary frames across', () async {
    final (a, b) = HubLink.pair();
    final frame = Uint8List.fromList([1, 2, 3]);
    final received = b.stream.first;
    a.add(frame);
    frame[0] = 9; // the sender reuses its buffer
    final got = await received as Uint8List;
    expect(got, [1, 2, 3]);
    await a.close(4000, 'bye');
    expect(b.closeCode, 4000);
    expect(b.closeReason, 'bye');
    expect(b.isOpen, isFalse);
  });
}
