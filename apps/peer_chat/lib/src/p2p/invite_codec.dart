/// The two codes a serverless room is set up with: an invite and an answer.
///
/// A code is just a session description, with every ICE candidate already
/// inside it, plus — for an invite — the required information to
/// be admitted to the room. Nothing else is ever exchanged out of band.
library;

import 'dart:convert';

/// Bumped if the shape changes, so an old link fails with a clear message
/// rather than a confusing one.
const int _version = 1;

/// What a host hands one guest.
///
/// Carries the room's secret, so it is as sensitive as the room itself: anyone
/// holding a valid invite (and the matching answer accepted by the host) is a
/// full member. An invite is good for exactly one guest — it holds the offer of
/// one peer connection — and dies with the host's page.
class RoomInvite {
  const RoomInvite({
    required this.room,
    required this.secret,
    required this.offerSdp,
  });

  /// The coordination session name. Doubles as the hub session name.
  final String room;

  /// The room's shared secret: the HMAC key for the host's in-page hub.
  final String secret;

  /// The host's offer, ICE candidates included.
  final String offerSdp;

  String encode() =>
      _pack({'v': _version, 'r': room, 'k': secret, 'o': offerSdp});

  /// Accepts a bare code or a whole link with `#join=<code>` in it, since
  /// people paste whichever they were sent.
  static RoomInvite decode(String text) {
    final json = _unpack(_codeFrom(text, 'join'), 'invite');
    final room = json['r'], secret = json['k'], offer = json['o'];
    if (room is! String || secret is! String || offer is! String) {
      throw const FormatException('This invite is incomplete.');
    }
    return RoomInvite(room: room, secret: secret, offerSdp: offer);
  }
}

/// What a guest sends back to the host.
class RoomAnswer {
  const RoomAnswer(this.answerSdp);

  /// The guest's answer, ICE candidates included.
  final String answerSdp;

  String encode() => _pack({'v': _version, 'a': answerSdp});

  static RoomAnswer decode(String text) {
    final json = _unpack(_codeFrom(text, 'answer'), 'answer');
    final answer = json['a'];
    if (answer is! String) {
      throw const FormatException('This answer code is incomplete.');
    }
    return RoomAnswer(answer);
  }
}

/// The fragment of a link that carries [code], for a page at [base].
///
/// A fragment because browsers never send it to the server: the page that
/// serves this app sees a request for the app and nothing about the room.
Uri inviteLink(Uri base, String code) => base.replace(fragment: 'join=$code');

/// The invite code in [uri]'s fragment, if it has one.
String? inviteCodeIn(Uri uri) {
  final fragment = uri.fragment;
  if (!fragment.startsWith('join=')) return null;
  final code = fragment.substring('join='.length);
  return code.isEmpty ? null : code;
}

/// Strips a link down to its code, tolerating whitespace and line breaks that
/// messengers like to add.
String _codeFrom(String text, String key) {
  final trimmed = text.replaceAll(RegExp(r'\s+'), '');
  final marker = trimmed.indexOf('$key=');
  return marker < 0 ? trimmed : trimmed.substring(marker + key.length + 1);
}

String _pack(Map<String, Object?> json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

Map<String, Object?> _unpack(String code, String kind) {
  if (code.isEmpty) throw FormatException('Paste the $kind code.');
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(code))));
  } catch (_) {
    throw FormatException('That is not an $kind code.');
  }
  if (json is! Map<String, Object?>) {
    throw FormatException('That is not an $kind code.');
  }
  if (json['v'] != _version) {
    throw FormatException('This $kind is from a different version of the app.');
  }
  // An invite pasted where an answer belongs (or the reverse) is the likeliest
  // mistake there is; name it.
  if (kind == 'answer' && json.containsKey('o')) {
    throw const FormatException(
      'That is an invite, not an answer — paste what the guest sent back.',
    );
  }
  if (kind == 'invite' && json.containsKey('a')) {
    throw const FormatException(
      'That is an answer code — it goes to the host, not into Join.',
    );
  }
  return json;
}
