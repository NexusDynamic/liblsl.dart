import 'package:flutter_test/flutter_test.dart';
import 'package:peer_coordinator_example/src/p2p/invite_codec.dart';

/// A datachannel-only offer as Chrome makes it, candidates included.
const _offer =
    'v=0\r\n'
    'o=- 4611731400430051336 2 IN IP4 127.0.0.1\r\n'
    's=-\r\n'
    't=0 0\r\n'
    'a=group:BUNDLE 0\r\n'
    'a=extmap-allow-mixed\r\n'
    'a=msid-semantic: WMS\r\n'
    'm=application 54111 UDP/DTLS/SCTP webrtc-datachannel\r\n'
    'c=IN IP4 203.0.113.7\r\n'
    'a=candidate:1 1 udp 2113937151 3f6c1e1e-6b1a.local 54111 typ host '
    'generation 0 network-cost 999\r\n'
    'a=candidate:2 1 udp 1677729535 203.0.113.7 54111 typ srflx raddr 0.0.0.0 '
    'rport 0 generation 0 network-cost 999\r\n'
    'a=end-of-candidates\r\n'
    'a=ice-ufrag:Zx1F\r\n'
    'a=ice-pwd:3bXwq1mK9Jb3m+2p8Y4f4N0R\r\n'
    'a=ice-options:trickle\r\n'
    'a=fingerprint:sha-256 6B:8B:F0:65:5F:78:E2:51:3B:AC:6F:F3:3F:46:1B:35:'
    'DC:B8:5F:64:1A:24:C2:43:F0:A1:58:D0:A1:2C:19:08\r\n'
    'a=setup:actpass\r\n'
    'a=mid:0\r\n'
    'a=sctp-port:5000\r\n'
    'a=max-message-size:262144\r\n';

void main() {
  const invite = RoomInvite(
    room: 'lounge',
    secret: 'k3y-with/odd+chars=',
    offerSdp: _offer,
  );

  test('an invite survives a round trip unchanged', () {
    final decoded = RoomInvite.decode(invite.encode());
    expect(decoded.room, 'lounge');
    expect(decoded.secret, 'k3y-with/odd+chars=');
    expect(decoded.offerSdp, _offer);
  });

  test('a whole link decodes, even with whitespace a messenger added', () {
    final link = inviteLink(
      Uri.parse('https://example.org/liblsl.dart/chat/'),
      invite.encode(),
    );
    expect(link.fragment, startsWith('join='));
    final mangled =
        ' ${link.toString().substring(0, 40)}\n'
        '${link.toString().substring(40)} ';
    expect(RoomInvite.decode(mangled).offerSdp, _offer);
    expect(inviteCodeIn(link), invite.encode());
  });

  test('codes stay link-sized', () {
    // Long, but well within what a URL and a chat message can carry.
    expect(invite.encode().length, lessThan(2000));
  });

  test('an answer survives a round trip', () {
    expect(
      RoomAnswer.decode(const RoomAnswer(_offer).encode()).answerSdp,
      _offer,
    );
  });

  test('pasting one code where the other belongs is named', () {
    expect(
      () => RoomAnswer.decode(invite.encode()),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('invite, not an answer'),
        ),
      ),
    );
    expect(
      () => RoomInvite.decode(const RoomAnswer(_offer).encode()),
      throwsA(isA<FormatException>()),
    );
    expect(() => RoomInvite.decode('not a code'), throwsFormatException);
    expect(() => RoomInvite.decode(''), throwsFormatException);
  });
}
