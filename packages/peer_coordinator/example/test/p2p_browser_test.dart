/// A serverless room over real WebRTC, in a real browser: a host and two
/// guests in one page, set up with invite and answer codes exactly as people
/// would pass them, then chatting through the host.
///
///     flutter test --platform chrome test/p2p_browser_test.dart
///
/// Host candidates only (no STUN), so it needs no network beyond the machine.
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:peer_coordinator_example/src/chat/chat_message.dart';
import 'package:peer_coordinator_example/src/chat/chat_session.dart';
import 'package:peer_coordinator_example/src/p2p/invite_codec.dart';
import 'package:peer_coordinator_example/src/p2p/p2p_room.dart';

void main() {
  test('host and two guests chat over data channels', () async {
    final host = P2pHost(room: 'browser_room', stunServers: const []);
    final hostSession = ChatSession(
      displayName: 'host',
      roomName: host.room,
      transportConfig: host.transportConfig,
    );
    expect(
      await hostSession.connect(),
      isTrue,
      reason: hostSession.failureReason,
    );
    expect(hostSession.isCoordinator.value, isTrue);

    List<ChatMessage> lines(ChatSession s) =>
        s.messages.value.where((m) => m.kind == ChatMessageKind.chat).toList();
    Future<void> until(bool Function() ok, String what) async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (!ok()) {
        if (DateTime.now().isAfter(deadline)) fail('timed out: $what');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    Future<(ChatSession, P2pGuest)> invite(String name) async {
      final pending = await host.createInvite();
      final link = inviteLink(Uri.parse('https://x.test/chat/'), pending.code);
      final guest = P2pGuest(
        RoomInvite.decode(link.toString()),
        stunServers: const [],
      );
      final answer = await guest.answer();
      host.acceptAnswer(pending, answer);
      await guest.opened;
      // Each end sees the channel open on its own schedule.
      await until(
        () => pending.status.value == InviteStatus.connected,
        'the host hands $name to its hub',
      );
      final session = ChatSession(
        displayName: name,
        roomName: guest.invite.room,
        transportConfig: guest.transportConfig,
      );
      expect(await session.connect(), isTrue, reason: session.failureReason);
      return (session, guest);
    }

    final (ana, anaLink) = await invite('ana');
    final (bo, boLink) = await invite('bo');

    await until(() => hostSession.roster.value.length == 3, 'roster of 3');
    await ana.send('hello from ana');
    await until(() => lines(bo).isNotEmpty, 'bo receives ana');
    expect(lines(bo).single.fromName, 'ana');

    // The host leaving ends the room for both guests.
    await hostSession.leave();
    await host.close();
    await until(
      () =>
          ana.status.value == ChatStatus.disconnected &&
          bo.status.value == ChatStatus.disconnected,
      'guests see the room close',
    );
    await anaLink.close();
    await boLink.close();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
