/// Starting a room versus joining one, over a hub ([ChatRole]).
///
/// What these pin down is speed and the failure a person sees. With an
/// election, the first node into an empty room waits out the whole election
/// window to learn that nobody is there, which in the app is most of
/// fifteen seconds. A host skips the election, and a guest stops at the first
/// coordinator it finds, so neither should wait for anything. The timings
/// here use the app's own two-second discovery interval, not the shrunken ones
/// the other tests use, because the waiting is the thing being tested.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:peer_coordinator/hub_core.dart';
import 'package:peer_coordinator/websocket.dart';
import 'package:peer_chat/src/chat/chat_session.dart';

const _room = 'roles_test_room';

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

  ChatSession session(String name, ChatRole role) {
    final session = ChatSession(
      displayName: name,
      roomName: _room,
      role: role,
      transportConfig: WebSocketTransportConfig(
        hubUri: Uri.parse('p2p:$_room'),
        credentials: HubCredentials(session: _room, secret: secret),
        connector: () async {
          final (local, remote) = HubLink.pair();
          hub.accept(remote);
          return local;
        },
      ),
    );
    sessions.add(session);
    return session;
  }

  /// Connects, and says how long it took.
  Future<Duration> timedConnect(
    ChatSession session, {
    Duration? timeout,
  }) async {
    final clock = Stopwatch()..start();
    await session.connect(timeout: timeout ?? const Duration(seconds: 15));
    return clock.elapsed;
  }

  test('a host opens the room and a guest joins it, both at once', () async {
    final host = session('host', ChatRole.host);
    expect(await timedConnect(host), lessThan(const Duration(seconds: 1)));
    expect(host.status.value, ChatStatus.connected);
    expect(host.isCoordinator.value, isTrue);

    final guest = session('ana', ChatRole.guest);
    expect(await timedConnect(guest), lessThan(const Duration(seconds: 1)));
    expect(
      guest.status.value,
      ChatStatus.connected,
      reason: guest.failureReason,
    );
    expect(guest.isCoordinator.value, isFalse);
  });

  test('a guest with nobody to join fails and says why', () async {
    final guest = session('ana', ChatRole.guest);
    await timedConnect(guest, timeout: const Duration(seconds: 3));
    expect(guest.status.value, ChatStatus.failed);
    expect(guest.failureReason, contains('Nobody is hosting room'));
  });
}
