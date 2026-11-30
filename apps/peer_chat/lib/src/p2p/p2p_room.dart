/// A chat room with no server: the host's page is the hub.
///
/// The host runs a [HubCore] in-process. Every guest reaches it over one WebRTC
/// data channel, set up by hand with an invite code and an answer code (see
/// `invite_codec.dart`), and the host's own node reaches it over an in-memory
/// [HubLink.pair]. Above the link everything is the ordinary WebSocket
/// transport — authentication, discovery, election, the coordinator relaying
/// chat — so `ChatSession` cannot tell this room from one on a real hub.
///
/// The shape is a star, which is what chat already is: a participant's line
/// only ever reaches the coordinator, and the coordinator relays it. So the
/// host relaying every byte costs nothing a hub-backed room did not already
/// pay, and no third party carries a byte of it unless the user adds a TURN
/// server. STUN servers, if any, only tell each peer its own public address.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:peer_coordinator/hub_core.dart';
import 'package:peer_coordinator/websocket.dart';

import 'invite_codec.dart';

/// Public STUN servers, used unless the user says otherwise.
///
/// STUN only answers "what does my address look like from outside", which is
/// what crossing a NAT needs; it never sees the room's traffic. TURN is
/// opt-in ([TurnServer]): it is what gets through networks STUN cannot, but
/// only by carrying the traffic itself.
const List<String> defaultStunServers = [
  'stun:stun.l.google.com:19302',
  'stun:stun1.l.google.com:19302',
];

/// The data channel's negotiated id. Both ends create it; neither announces it.
const int _channelId = 0;

/// The longest to wait for ICE candidate gathering before using what there is.
///
/// Rarely reached: see [_settleDelay].
const Duration _gatherTimeout = Duration(seconds: 8);

/// How long after the last useful candidate to call gathering done.
///
/// Gathering seldom finishes by itself once STUN is involved: a STUN probe
/// from an interface with no route out (IPv6 without a v6 uplink, a container
/// bridge, a VPN) is retried for many seconds before it is given up. Waiting
/// for it made every invite and answer code take the full [_gatherTimeout],
/// although the host candidates arrive at once and the server-reflexive one
/// within a round trip to the STUN server.
const Duration _settleDelay = Duration(milliseconds: 750);

/// How often a waiting guest re-adds the host's candidates. Firefox gives up
/// about eleven seconds after its last pair fails; see
/// [P2pGuest._keepCheckingUntilOpen].
const Duration _recheckInterval = Duration(seconds: 5);

/// Prefixes the one text frame that is not a hub frame: the close notice that
/// carries a hub close code across, which a data channel has no field for.
/// Hub frames are JSON objects, so they never start with a NUL.
const String _closeNotice = '\u0000close';

/// What can go wrong, as the sentence a person needs.
const String iceFailedMessage =
    'Could not connect directly. One of you may be behind a strict firewall '
    'or a symmetric NAT (common on mobile data and corporate networks). Try '
    'again from the same network or a different one, or add a TURN relay.';

/// A TURN server: a relay for when no direct route between two peers exists.
///
/// Only a fallback. Every route ICE finds is ranked, relayed ones last, so a
/// TURN server carries the room's traffic only when nothing direct works.
/// When it does, the traffic is still end-to-end encrypted: a data channel
/// runs over DTLS between the two browsers, and each side checks the other's
/// certificate against the fingerprint in the invite or answer code, which
/// never passes through the relay. What the relay operator sees is who is
/// talking to whom, when, and how much.
///
/// Each side brings its own, if any; an invite never carries one, because the
/// credentials are the operator's and not the room's. One side having a relay
/// is enough for the two to connect through it.
class TurnServer {
  const TurnServer({required this.url, this.username, this.credential});

  /// `turn:host:port` or `turns:host:port`, optionally with `?transport=tcp`.
  final String url;
  final String? username;
  final String? credential;

  Map<String, Object?> toIceServer() => {
    'urls': url,
    if (username != null && username!.isNotEmpty) 'username': username,
    if (credential != null && credential!.isNotEmpty) 'credential': credential,
  };
}

Map<String, Object?> _rtcConfig(List<String> stunServers, TurnServer? turn) => {
  'iceServers': [
    for (final url in stunServers) {'urls': url},
    if (turn != null) turn.toIceServer(),
  ],
  'sdpSemantics': 'unified-plan',
};

/// A [HubLink] over one reliable, ordered WebRTC data channel.
///
/// Built as soon as the channel exists, before it opens, so that nothing the
/// far end sends the moment it opens — the hub's challenge, typically — can
/// arrive before anyone is listening: [stream] buffers until it is read.
class DataChannelHubLink implements HubLink {
  DataChannelHubLink._(this._connection, this._channel) {
    _channel.onMessage = (message) {
      if (_closed) return;
      if (message.isBinary) {
        _inbound.add(message.binary);
        return;
      }
      final text = message.text;
      if (text.startsWith(_closeNotice)) {
        try {
          final notice = jsonDecode(text.substring(_closeNotice.length)) as Map;
          _finish(notice['c'] as int?, notice['r'] as String?);
        } catch (_) {
          _finish(null, null);
        }
        return;
      }
      _inbound.add(text);
    };
    _channel.onDataChannelState = (state) {
      if (state == RTCDataChannelState.RTCDataChannelOpen &&
          !_opened.isCompleted) {
        _opened.complete();
      } else if (state == RTCDataChannelState.RTCDataChannelClosed ||
          state == RTCDataChannelState.RTCDataChannelClosing) {
        _finish(null, 'connection lost');
      }
    };
    _connection.onConnectionState = (state) {
      // Only once the channel has opened. Before that, "failed" means nothing
      // final: the guest's side starts checking the moment its answer code
      // exists, and when nothing answers — the host has not pasted the code
      // yet, and its NAT drops packets from an address it has never sent to —
      // the browser calls the connection failed after about fifteen seconds.
      // It is not: once the host applies the answer, the host's checks arrive
      // and the same connection comes up. Closing it here cut every guest off
      // before a person could possibly have sent their code back. How long a
      // host waits after pasting is bounded by [opened]'s timeout instead.
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed &&
          _opened.isCompleted) {
        _finish(null, 'connection lost');
      }
    };
  }

  /// A peer connection with the room's one negotiated data channel.
  static Future<DataChannelHubLink> open(
    List<String> stunServers,
    TurnServer? turn,
  ) async {
    final connection = await createPeerConnection(
      _rtcConfig(stunServers, turn),
    );
    final channel = await connection.createDataChannel(
      'hub',
      RTCDataChannelInit()
        ..negotiated = true
        ..id = _channelId
        ..ordered = true,
    );
    return DataChannelHubLink._(connection, channel);
  }

  final Completer<void> _opened = Completer<void>();

  /// Completes when the channel opens; fails if the connection fails first or
  /// [timeout] passes.
  Future<void> opened({Duration timeout = const Duration(seconds: 20)}) =>
      _opened.future.timeout(
        timeout,
        onTimeout: () => throw const P2pException(iceFailedMessage),
      );

  /// Whether the channel has opened (and so [opened] has completed).
  bool get hasOpened => _opened.isCompleted && !_closed;

  RTCPeerConnection get connection => _connection;

  final RTCPeerConnection _connection;
  final RTCDataChannel _channel;
  final StreamController<Object?> _inbound = StreamController<Object?>();
  bool _closed = false;
  int? _closeCode;
  String? _closeReason;

  @override
  Stream<Object?> get stream => _inbound.stream;

  @override
  bool get isOpen => !_closed;

  @override
  void add(Object data) {
    if (_closed) return;
    final message = switch (data) {
      String text => RTCDataChannelMessage(text),
      Uint8List bytes => RTCDataChannelMessage.fromBinary(bytes),
      List<int> bytes => RTCDataChannelMessage.fromBinary(
        Uint8List.fromList(bytes),
      ),
      _ => throw ArgumentError.value(data, 'data', 'not a String or bytes'),
    };
    unawaited(_channel.send(message).catchError((Object _) {}));
  }

  void _finish(int? code, String? reason) {
    if (_closed) return;
    _closed = true;
    if (!_opened.isCompleted) {
      _opened.completeError(const P2pException(iceFailedMessage));
      // Nobody may be waiting; the failure is reported through [opened].
      unawaited(_opened.future.catchError((Object _) {}));
    }
    _closeCode = code;
    _closeReason = reason;
    unawaited(_inbound.close());
    unawaited(_shutdown());
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (_closed) return;
    try {
      await _channel.send(
        RTCDataChannelMessage(
          '$_closeNotice${jsonEncode({'c': code, 'r': reason})}',
        ),
      );
    } catch (_) {
      // Already gone; the far end will see the channel close instead.
    }
    _finish(code, reason);
  }

  Future<void> _shutdown() async {
    // A beat for the close notice to leave before the transport goes.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    for (final close in [_channel.close, _connection.close]) {
      try {
        await close();
      } catch (e) {
        debugPrint('p2p: closing: $e');
      }
    }
  }

  @override
  int? get closeCode => _closeCode;

  @override
  String? get closeReason => _closeReason;
}

/// Sets [description] as the local description and returns it with its ICE
/// candidates: once gathering finishes, once the candidates worth having have
/// settled (see [_settleDelay]), or once [_gatherTimeout] passes.
///
/// "Worth having" is one candidate of each type in [waitFor]: `srflx` (the
/// one that crosses a NAT) with STUN servers, `relay` with a TURN server.
/// With neither, any candidate will do. A relay candidate comes last, after
/// an allocation round trip to the TURN server, which is why it is waited
/// for by name and not just by settling.
///
/// Non-trickle on purpose: a code is pasted once, so every candidate has to be
/// in it.
Future<String> _gatheredDescription(
  RTCPeerConnection connection,
  RTCSessionDescription description, {
  required Set<String> waitFor,
}) async {
  final gathered = Completer<void>();
  final missing = {...waitFor};
  Timer? settle;
  void done() {
    if (!gathered.isCompleted) gathered.complete();
  }

  // Both handlers go on before the description does: gathering starts with
  // setLocalDescription, and a candidate that arrived before anyone listened
  // would leave this waiting out the whole timeout.
  connection.onIceGatheringState = (state) {
    if (state == RTCIceGatheringState.RTCIceGatheringStateComplete) done();
  };
  connection.onIceCandidate = (candidate) {
    final line = candidate.candidate;
    if (line == null || line.isEmpty) {
      done(); // end of candidates
      return;
    }
    missing.removeWhere((type) => line.contains(' typ $type'));
    if (missing.isEmpty) {
      settle?.cancel();
      settle = Timer(_settleDelay, done);
    }
  };
  try {
    await connection.setLocalDescription(description);
    if (connection.iceGatheringState ==
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      done();
    }
    await gathered.future.timeout(_gatherTimeout, onTimeout: () {});
  } finally {
    settle?.cancel();
    connection
      ..onIceGatheringState = null
      ..onIceCandidate = null;
  }
  final local = await connection.getLocalDescription();
  final sdp = local?.sdp;
  if (sdp == null) throw StateError('No local session description');
  return sdp;
}

/// The candidate types worth waiting for, given these ICE servers.
Set<String> _candidateTypes(List<String> stunServers, TurnServer? turn) => {
  if (stunServers.isNotEmpty) 'srflx',
  if (turn != null) 'relay',
};

class P2pException implements Exception {
  const P2pException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Where one invite has got to.
enum InviteStatus { awaitingAnswer, connecting, connected, failed }

/// One guest's way in: an invite link, and later their answer.
class PendingInvite {
  PendingInvite._(this.id, this.code, this._link);

  final int id;

  /// The invite code. Put it in a link with [inviteLink].
  final String code;

  final DataChannelHubLink _link;
  bool _handedToHub = false;

  final ValueNotifier<InviteStatus> status = ValueNotifier(
    InviteStatus.awaitingAnswer,
  );
  String? error;

  Future<void> _close() async {
    if (_handedToHub) return; // the hub closes it
    await _link.close();
  }
}

/// The host of a serverless room.
///
/// Owns the in-page hub and every guest's peer connection. Build one, join a
/// `ChatSession` with [transportConfig] and `ChatRole.host` *before*
/// inviting anyone — the host has to be the coordinator — then hand out
/// invites.
class P2pHost {
  P2pHost({
    required this.room,
    this.stunServers = defaultStunServers,
    this.turn,
  }) : secret = HubCredentials.generateSecret() {
    _hub = HubCore(
      credentials: HubCredentials(session: room, secret: secret),
    );
  }

  final String room;
  final String secret;
  final List<String> stunServers;

  /// An optional relay for guests no direct route reaches. See [TurnServer].
  final TurnServer? turn;
  late final HubCore _hub;
  int _nextInvite = 0;
  bool _closed = false;

  /// Every invite made in this room, newest last.
  final ValueNotifier<List<PendingInvite>> invites = ValueNotifier(const []);

  /// The host's own transport: the hub, reached in memory.
  WebSocketTransportConfig get transportConfig => WebSocketTransportConfig(
    hubUri: Uri.parse('p2p:host'),
    credentials: HubCredentials(session: room, secret: secret),
    connector: () async {
      final (local, remote) = HubLink.pair();
      _hub.accept(remote);
      return local;
    },
  );

  /// Makes a fresh, single-use invite.
  Future<PendingInvite> createInvite() async {
    if (_closed) throw StateError('The room is closed');
    final link = await DataChannelHubLink.open(stunServers, turn);
    final connection = link.connection;
    final sdp = await _gatheredDescription(
      connection,
      await connection.createOffer({}),
      waitFor: _candidateTypes(stunServers, turn),
    );
    final invite = PendingInvite._(
      _nextInvite++,
      RoomInvite(room: room, secret: secret, offerSdp: sdp).encode(),
      link,
    );
    invites.value = [...invites.value, invite];
    return invite;
  }

  /// Applies a guest's answer to [invite]; they join once the channel opens.
  ///
  /// Throws [FormatException] for a code that is not an answer. Connection
  /// failures land in [PendingInvite.status] and [PendingInvite.error].
  void acceptAnswer(PendingInvite invite, String answerCode) {
    if (invite.status.value != InviteStatus.awaitingAnswer) {
      throw const FormatException('This invite has already been used.');
    }
    final answer = RoomAnswer.decode(answerCode);
    invite.status.value = InviteStatus.connecting;
    invite.error = null;
    unawaited(_connect(invite, answer));
  }

  Future<void> _connect(PendingInvite invite, RoomAnswer answer) async {
    try {
      await invite._link.connection.setRemoteDescription(
        RTCSessionDescription(answer.answerSdp, 'answer'),
      );
      await invite._link.opened();
      if (_closed) return;
      invite._handedToHub = true;
      _hub.accept(invite._link);
      invite.status.value = InviteStatus.connected;
    } catch (e) {
      invite.error = e is P2pException ? e.message : '$e';
      invite.status.value = InviteStatus.failed;
      await invite._link.close();
    }
  }

  /// Ends the room for everyone. Call after the host's session has left, so
  /// the coordinator's goodbye goes out first.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _hub.endSession(reason: 'the host closed the room');
    await _hub.close();
    for (final invite in invites.value) {
      await invite._close();
    }
  }
}

/// A guest joining with an invite.
///
/// [answer] makes the code to send back; [opened] completes once the host has
/// pasted it and the data channel is up. Only then join a `ChatSession` with
/// [transportConfig] — the hub is not reachable before.
class P2pGuest {
  P2pGuest(this.invite, {this.stunServers = defaultStunServers, this.turn});

  final RoomInvite invite;
  final List<String> stunServers;

  /// An optional relay, if no direct route reaches the host. See [TurnServer].
  final TurnServer? turn;

  DataChannelHubLink? _link;
  bool _used = false;
  Timer? _keepChecking;

  /// Builds the answer code for [invite].
  Future<String> answer() async {
    final link = _link = await DataChannelHubLink.open(stunServers, turn);
    final connection = link.connection;
    await connection.setRemoteDescription(
      RTCSessionDescription(invite.offerSdp, 'offer'),
    );
    final code = RoomAnswer(
      await _gatheredDescription(
        connection,
        _passiveDtls(await connection.createAnswer({})),
        waitFor: _candidateTypes(stunServers, turn),
      ),
    ).encode();
    _keepCheckingUntilOpen(link);
    return code;
  }

  /// Re-adds the host's candidates every [_recheckInterval] until the channel
  /// opens, so that the guest's ICE agent never runs out of pairs to check.
  ///
  /// The guest starts checking the moment its answer exists, and nothing
  /// answers until the host pastes it. Chrome calls the connection failed after
  /// about fifteen seconds but keeps answering incoming checks, so it comes up
  /// when the host's checks arrive. Firefox does not: its ICE fails for good
  /// about eleven seconds in, and a host that pastes later than that fails
  /// too, relay or no relay. Re-adding a candidate whose pair has failed
  /// starts a fresh pair, which keeps Firefox checking for as long as this
  /// runs. Measured with a TURN relay, with the host pasting three minutes
  /// later: Firefox guests failed every time without this and connected with
  /// it. It also keeps the guest's NAT bindings and TURN permissions towards
  /// the host fresh, which the host's checks need to get in.
  ///
  /// It has to start straight away: re-adding after Firefox has failed does
  /// not revive it.
  void _keepCheckingUntilOpen(DataChannelHubLink link) {
    final lines = invite.offerSdp.split(RegExp(r'\r?\n'));
    final candidates = [
      for (final line in lines)
        if (line.startsWith('a=candidate:')) line.substring(2).trim(),
    ];
    if (candidates.isEmpty) return;
    final mid = lines
        .firstWhere((l) => l.startsWith('a=mid:'), orElse: () => 'a=mid:0')
        .substring('a=mid:'.length)
        .trim();
    _keepChecking?.cancel();
    _keepChecking = Timer.periodic(_recheckInterval, (_) {
      if (!link.isOpen || link.hasOpened) {
        _keepChecking?.cancel();
        return;
      }
      for (final candidate in candidates) {
        unawaited(
          link.connection
              .addCandidate(RTCIceCandidate(candidate, mid, 0))
              .catchError((Object _) {}),
        );
      }
    });
  }

  /// [answer] with the guest as the DTLS server, so that the host starts the
  /// handshake.
  ///
  /// A browser's answer normally makes the answerer the DTLS client, which
  /// starts the handshake as soon as ICE connects. On a network where the
  /// guest reaches the host straight away, that is the moment the answer code
  /// exists, long before the host has pasted it. The host cannot complete a
  /// handshake without the answer, so the guest keeps retrying, and after
  /// about three and a half minutes it gives up for good. Copying a code
  /// through a messenger and back can take longer than that. As the server, the
  /// guest just waits for the host's hello, which comes once the host has
  /// applied the answer. Offers say `actpass`, so either role is a valid
  /// answer; this only picks the other one.
  static RTCSessionDescription _passiveDtls(RTCSessionDescription answer) =>
      RTCSessionDescription(
        answer.sdp?.replaceAll('a=setup:active', 'a=setup:passive'),
        answer.type,
      );

  /// Completes when the host has accepted the answer and the link is up.
  ///
  /// No time limit: the host may take a while to paste the answer, and the
  /// link does not give up on its own before then (see
  /// [DataChannelHubLink]'s connection-state handler). If the host's attempt
  /// fails, only the host finds out; the guest page says as much.
  Future<void> get opened {
    final link = _link;
    if (link == null) throw StateError('Call answer() first');
    return link.opened(timeout: const Duration(days: 1));
  }

  WebSocketTransportConfig get transportConfig => WebSocketTransportConfig(
    hubUri: Uri.parse('p2p:${invite.room}'),
    credentials: HubCredentials(session: invite.room, secret: invite.secret),
    connector: () async {
      if (_used) throw StateError('An invite admits one connection');
      _used = true;
      await opened;
      return _link!;
    },
  );

  /// Tears the connection down. Harmless once the session has closed it.
  Future<void> close() async {
    _keepChecking?.cancel();
    await _link?.close();
  }
}
