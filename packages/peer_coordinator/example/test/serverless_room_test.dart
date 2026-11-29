/// A serverless room without the WebRTC: the same in-page [HubCore] a
/// `P2pHost` runs, with every peer's data channel replaced by [HubLink.pair].
///
/// What this proves is the part that is new: that a hub with no server under
/// it carries a whole chat — authentication, election, the coordinator's
/// relay, and the room closing when the host goes. The data channel itself is
/// a browser's business and is checked by hand (see README).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:peer_coordinator/hub_core.dart';
import 'package:peer_coordinator/websocket.dart';
import 'package:peer_coordinator_example/src/chat/chat_message.dart';
import 'package:peer_coordinator_example/src/chat/chat_session.dart';

const _room = 'serverless_test_room';

void main() {
  late String secret;
  late HubCore hub;
  late List<ChatSession> sessions;

  setUp(() {
    secret = HubCredentials.generateSecret();
    hub = HubCore(
      credentials: HubCredentials(session: _room, secret: secret),
    );
    sessions = [];
  });

  tearDown(() async {
    for (final session in sessions.reversed) {
      try {
        await session.leave();
      } catch (_) {}
    }
    await hub.close();
  });

  /// Joins a node over an in-memory link, as the host's own node does and as
  /// a guest does over its data channel.
  Future<ChatSession> join(String name, {String? withSecret}) async {
    final session = ChatSession(
      displayName: name,
      roomName: _room,
      transportConfig: WebSocketTransportConfig(
        hubUri: Uri.parse('p2p:$_room'),
        credentials: HubCredentials(
          session: _room,
          secret: withSecret ?? secret,
        ),
        connector: () async {
          final (local, remote) = HubLink.pair();
          hub.accept(remote);
          return local;
        },
      ),
      maxNodes: 3,
      heartbeatInterval: const Duration(milliseconds: 50),
      discoveryInterval: const Duration(milliseconds: 25),
      nodeTimeout: const Duration(milliseconds: 400),
    );
    sessions.add(session);
    await session.connect(timeout: const Duration(seconds: 2));
    return session;
  }

  List<ChatMessage> chatLines(ChatSession session) => session.messages.value
      .where((m) => m.kind == ChatMessageKind.chat)
      .toList(growable: false);

  Future<void> waitFor(bool Function() condition, String what) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition()) {
      if (!DateTime.now().isBefore(deadline)) fail('timed out: $what');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('the host coordinates and relays between guests', () async {
    final host = await join('host');
    final guestA = await join('ana');
    final guestB = await join('bo');
    expect(host.status.value, ChatStatus.connected);
    expect(host.isCoordinator.value, isTrue);
    expect(guestA.isCoordinator.value, isFalse);

    await guestA.send('hi from ana');
    await waitFor(() => chatLines(guestB).isNotEmpty, 'bo sees the line');
    expect(chatLines(guestB).single.fromName, 'ana');
    expect(chatLines(host).single.text, 'hi from ana');
  });

  test('a guest with the wrong secret is not admitted', () async {
    await join('host');
    final intruder = await join('eve', withSecret: 'not-the-secret');
    expect(intruder.status.value, ChatStatus.failed);
    expect(hub.connectionCount, 1);
  });

  test('the host closing the room ends it for every guest', () async {
    final host = await join('host');
    final guest = await join('ana');
    await waitFor(() => guest.roster.value.length == 2, 'roster of two');

    // What P2pHost does on leaving: the host's session first, then the hub.
    await host.leave();
    await hub.endSession(reason: 'the host closed the room');

    await waitFor(
      () => guest.status.value == ChatStatus.disconnected,
      'the guest notices',
    );
  });
}
