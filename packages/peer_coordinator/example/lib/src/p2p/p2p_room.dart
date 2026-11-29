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
/// pay, and no third party ever carries a byte of it. STUN servers, if any,
/// only tell each peer its own public address.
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
/// what crossing a NAT needs; it never sees the room's traffic. There is
/// deliberately no TURN: a TURN-relayed connection sends every byte through
/// someone else's server, which is the one thing this mode promises not to do.
const List<String> defaultStunServers = [
  'stun:stun.l.google.com:19302',
  'stun:stun1.l.google.com:19302',
];

/// The data channel's negotiated id. Both ends create it; neither announces it.
const int _channelId = 0;

/// How long to wait for ICE candidate gathering before using what there is.
const Duration _gatherTimeout = Duration(seconds: 8);

/// Prefixes the one text frame that is not a hub frame: the close notice that
/// carries a hub close code across, which a data channel has no field for.
/// Hub frames are JSON objects, so they never start with a NUL.
const String _closeNotice = '\u0000close';

/// What can go wrong, as the sentence a person needs.
const String iceFailedMessage =
    'Could not connect directly. One of you may be behind a strict firewall '
    'or a symmetric NAT (common on mobile data and corporate networks). Try '
    'again from the same network, or from a different one.';

Map<String, Object?> _rtcConfig(List<String> stunServers) => {
  'iceServers': [
    for (final url in stunServers) {'urls': url},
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
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _finish(null, 'connection lost');
      }
    };
  }

  /// A peer connection with the room's one negotiated data channel.
  static Future<DataChannelHubLink> open(List<String> stunServers) async {
    final connection = await createPeerConnection(_rtcConfig(stunServers));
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

/// The local description once candidate gathering has finished, or once
/// [_gatherTimeout] has passed, whichever comes first.
///
/// Non-trickle on purpose: a code is pasted once, so every candidate has to be
/// in it.
Future<String> _gatheredDescription(RTCPeerConnection connection) async {
  final gathered = Completer<void>();
  connection.onIceGatheringState = (state) {
    if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
        !gathered.isCompleted) {
      gathered.complete();
    }
  };
  if (connection.iceGatheringState ==
      RTCIceGatheringState.RTCIceGatheringStateComplete) {
    gathered.complete();
  }
  await gathered.future.timeout(_gatherTimeout, onTimeout: () {});
  final local = await connection.getLocalDescription();
  final sdp = local?.sdp;
  if (sdp == null) throw StateError('No local session description');
  return sdp;
}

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
/// `ChatSession` with [transportConfig] *before* inviting anyone — the host
/// has to be the coordinator, and the first node in elects itself — then hand
/// out invites.
class P2pHost {
  P2pHost({required this.room, this.stunServers = defaultStunServers})
    : secret = HubCredentials.generateSecret() {
    _hub = HubCore(
      credentials: HubCredentials(session: room, secret: secret),
    );
  }

  final String room;
  final String secret;
  final List<String> stunServers;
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
    final link = await DataChannelHubLink.open(stunServers);
    final connection = link.connection;
    await connection.setLocalDescription(await connection.createOffer({}));
    final sdp = await _gatheredDescription(connection);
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
  P2pGuest(this.invite, {this.stunServers = defaultStunServers});

  final RoomInvite invite;
  final List<String> stunServers;

  DataChannelHubLink? _link;
  bool _used = false;

  /// Builds the answer code for [invite].
  Future<String> answer() async {
    final link = _link = await DataChannelHubLink.open(stunServers);
    final connection = link.connection;
    await connection.setRemoteDescription(
      RTCSessionDescription(invite.offerSdp, 'offer'),
    );
    await connection.setLocalDescription(await connection.createAnswer({}));
    return RoomAnswer(await _gatheredDescription(connection)).encode();
  }

  /// Completes when the host has accepted the answer and the link is up.
  ///
  /// No time limit by default: the host may take a while to paste the answer.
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
  Future<void> close() async => _link?.close();
}
