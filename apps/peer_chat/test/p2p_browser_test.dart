/// A serverless room over real WebRTC, in a real browser: a host and two
/// guests in one page, set up with invite and answer codes exactly as people
/// would pass them, then chatting through the host.
///
///     flutter test --platform chrome test/p2p_browser_test.dart
///
/// Host candidates only (no STUN), so it needs no network beyond the machine.
@TestOn('browser')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:peer_chat/src/chat/chat_message.dart';
import 'package:peer_chat/src/chat/chat_session.dart';
import 'package:peer_chat/src/p2p/invite_codec.dart';
import 'package:peer_chat/src/p2p/p2p_room.dart';

void main() {
  test('host and two guests chat over data channels', () async {
    final host = P2pHost(room: 'browser_room', stunServers: const []);
    final hostSession = ChatSession(
      displayName: 'host',
      roomName: host.room,
      transportConfig: host.transportConfig,
      role: ChatRole.host,
    );
    final opening = Stopwatch()..start();
    expect(
      await hostSession.connect(),
      isTrue,
      reason: hostSession.failureReason,
    );
    expect(hostSession.isCoordinator.value, isTrue);
    // No election to wait out: an election here took most of connect()'s
    // fifteen-second timeout to find the nobody it was always going to find.
    expect(opening.elapsed, lessThan(const Duration(seconds: 3)));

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

  test(
    'a guest survives the host taking a while to paste the answer',
    () async {
      // The case that matters is a host behind a NAT: the guest starts checking
      // the moment its answer exists, the host's NAT drops every check because
      // the host has never sent anything to the guest, and after about fifteen
      // seconds the browser calls the guest's connection failed. Rewriting the
      // offer's candidates to an address nothing answers on (TEST-NET-1) puts
      // the guest in exactly that position on one machine. The host's own
      // checks still reach the guest once it has the answer, as they would
      // through the guest's NAT, and that is what brings the connection up.
      final host = P2pHost(room: 'slow_paste_room', stunServers: const []);
      final pending = await host.createInvite();
      final real = RoomInvite.decode(pending.code);
      final guest = P2pGuest(
        RoomInvite(
          room: real.room,
          secret: real.secret,
          offerSdp: real.offerSdp.replaceAllMapped(
            RegExp(r'(a=candidate:\S+ \d+ \S+ \d+ )\S+( \d+)'),
            (m) => '${m[1]}192.0.2.1${m[2]}',
          ),
        ),
        stunServers: const [],
      );
      final answer = await guest.answer();
      // The guest waits as the DTLS server. As the client it would start the
      // handshake as soon as ICE connected, which on a network where it
      // reaches the host directly is long before the host pastes the answer,
      // and give up for good after about three and a half minutes. Too slow
      // to wait out here, so check the role that prevents it.
      final answerSdp = RoomAnswer.decode(answer).answerSdp;
      expect(answerSdp, contains('a=setup:passive'));
      expect(answerSdp, isNot(contains('a=setup:active')));
      var opened = false;
      Object? failure;
      unawaited(
        guest.opened.then(
          (_) => opened = true,
          onError: (Object e) {
            failure = e;
          },
        ),
      );

      // Past the browser's fifteen seconds, which used to close the link.
      await Future<void>.delayed(const Duration(seconds: 20));
      expect(
        failure,
        isNull,
        reason: 'the guest gave up before the host pasted',
      );
      expect(opened, isFalse);

      host.acceptAnswer(pending, answer);
      await guest.opened;
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      while (pending.status.value != InviteStatus.connected) {
        if (pending.status.value == InviteStatus.failed) fail(pending.error!);
        if (DateTime.now().isAfter(deadline)) fail('host never connected');
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await guest.close();
      await host.close();
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
