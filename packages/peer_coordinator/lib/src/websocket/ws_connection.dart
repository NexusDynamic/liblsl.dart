import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:peer_coordinator/framework.dart';
import 'package:peer_coordinator/src/websocket/ws_auth.dart';
import 'package:peer_coordinator/src/websocket/ws_limits.dart';
import 'package:peer_coordinator/src/websocket/ws_protocol.dart';
import 'package:peer_coordinator/src/hub/hub_link.dart';

/// A relayed message addressed to one of this node's endpoints.
class WsInbound {
  const WsInbound({
    required this.streamName,
    required this.fromEndpointId,
    required this.payload,
  });

  final String streamName;
  final String fromEndpointId;

  /// A JSON-decoded map for control messages, or a [Uint8List] sample frame.
  final Object payload;
}

/// A signalling payload from one peer to another, forwarded by the hub.
///
/// The hub never looks inside [payload] — it checks only that the sender owns
/// [fromEndpointId] — so this carries whatever two peers need to establish a
/// direct connection between themselves. That is what lets a peer-to-peer
/// transport use this hub for discovery and connection setup while its data
/// never crosses it.
class WsSignal {
  const WsSignal({
    required this.fromEndpointId,
    required this.toEndpointId,
    required this.payload,
  });

  /// The endpoint that sent this, as the hub verified it.
  final String fromEndpointId;

  /// One of this connection's own endpoints.
  final String toEndpointId;

  /// Whatever the sender put in. JSON-decoded, and meaningful only to the
  /// transport at both ends.
  final Object? payload;
}

/// The single WebSocket a node holds to the hub.
///
/// All of a node's endpoints — its coordination stream plus every data stream
/// — share one connection, so this owns the socket and demultiplexes on the
/// way in.
///
/// Talks through a [HubLink]. By default that is a WebSocket to [hubUri]
/// (`package:web_socket_channel`, one API over `dart:io` sockets on the VM and
/// the browser's `WebSocket` on the web), which is what lets this file stay in
/// the web-safe part of the package. Pass [connector] to reach a hub some
/// other way — a WebRTC data channel to a browser-hosted [HubCore], say.
class WsConnection {
  WsConnection(
    this.hubUri, {
    required this.credentials,
    this.maxFrameBytes = WsLimits.defaultMaxFrameBytes,
    this.connector,
  });

  /// The hub's address. Dialled unless [connector] is given, in which case it
  /// only names the hub in logs.
  final Uri hubUri;

  /// Opens the link to the hub instead of dialling [hubUri].
  final HubConnector? connector;

  /// The session name and shared secret this connection authenticates with.
  ///
  /// The secret is used as an HMAC key and never sent, so it is safe on plain
  /// `ws://` — though the session's *traffic* is not, which is what the reverse
  /// proxy in `deploy/` is for.
  final HubCredentials credentials;

  /// Largest frame this connection will send, in bytes.
  ///
  /// Checked locally so an over-size frame fails here, with a stack trace
  /// pointing at the caller, instead of being killed at the hub as a protocol
  /// error several layers away from the cause.
  final int maxFrameBytes;

  HubLink? _channel;
  StreamSubscription<dynamic>? _subscription;

  /// Completes when the hub answers the challenge, or completes with error.
  Completer<void>? _authenticated;

  /// The session epoch the hub admitted this connection into.
  int? _epoch;

  /// Why the hub hung up, once it has.
  HubConnectionException? _closedBy;

  final StreamController<WsInbound> _inbound =
      StreamController<WsInbound>.broadcast();
  final StreamController<WsSignal> _signals =
      StreamController<WsSignal>.broadcast();
  final StreamController<WsFrame> _control =
      StreamController<WsFrame>.broadcast();

  /// endpointId -> hub-assigned slot, learned from `welcome`.
  final Map<String, int> _slots = {};
  final Map<String, Completer<int>> _pendingSlots = {};

  bool _closed = false;
  int _nextQueryId = 1;

  /// Relayed traffic for this node's endpoints.
  Stream<WsInbound> get inbound => _inbound.stream;

  /// Control frames from the hub, for callers that need them directly
  /// (query results, peer departures).
  Stream<WsFrame> get control => _control.stream;

  /// Signalling frames addressed to one of this connection's endpoints.
  ///
  /// A convenience over filtering [control]: a peer-to-peer transport reads this
  /// to set up its direct connections, and nothing else on the socket concerns
  /// it. Broadcast, like the others, so several streams can listen.
  Stream<WsSignal> get signals => _signals.stream;

  bool get isConnected => _channel != null && !_closed;

  /// The session generation the hub admitted this connection into.
  ///
  /// Null before the handshake completes. A hub that has since ended and
  /// reopened its session is at a higher epoch, and this connection's
  /// credentials no longer work — which is the point.
  int? get epoch => _epoch;

  /// Why the hub closed this connection, if it did and said so.
  ///
  /// Lets a caller tell "wrong secret" ([HubCloseCode.unauthorized]) from "the
  /// session is over" ([HubCloseCode.sessionClosed]) from an ordinary network
  /// drop, which decides whether retrying is pointless or the only sane move.
  HubConnectionException? get closedBy => _closedBy;

  /// Opens the socket and completes the authentication handshake.
  ///
  /// The hub sends a challenge the instant the socket opens and honours nothing
  /// else until it is answered, so this does not return until the hub has said
  /// `authOk` — a caller that gets a future back can assume the connection is
  /// usable. Throws [HubConnectionException] if the hub refuses.
  Future<void> connect({
    Duration timeout = const Duration(seconds: 10),
    required String nodeUId,
  }) async {
    if (_channel != null) return;
    final connect = connector;
    final channel = connect != null
        ? await connect().timeout(timeout)
        : await WebSocketHubLink.connect(hubUri, timeout: timeout);
    _channel = channel;
    _nodeUId = nodeUId;
    final authenticated = _authenticated = Completer<void>();

    _subscription = channel.stream.listen(
      _onData,
      onDone: _onClosed,
      onError: (Object e) {
        logger.warning('WebSocket error on $hubUri: $e');
        _onClosed();
      },
    );

    // The handshake shares the connect timeout: a hub that accepts the socket
    // and then says nothing is no more usable than one that never accepted it.
    await authenticated.future.timeout(
      timeout,
      onTimeout: () {
        unawaited(close());
        throw const HubConnectionException(
          null,
          'hub did not complete the authentication handshake',
        );
      },
    );
    logger.fine('Connected to hub at $hubUri as $nodeUId (epoch $_epoch)');
  }

  String? _nodeUId;

  /// Answers the hub's challenge.
  void _respondToChallenge(WsFrame frame) {
    final nonce = frame.payload['nonce'] as String?;
    final nodeUId = _nodeUId;
    if (nonce == null || nodeUId == null) {
      _failAuth(
        const HubConnectionException(null, 'malformed challenge from hub'),
      );
      return;
    }
    // The hub names its current epoch in the challenge, so the proof is bound
    // to the generation actually being joined rather than to a guess. A proof
    // captured from an earlier generation names an epoch the hub has moved past
    // and is refused.
    final epoch = frame.payload['epoch'] as int? ?? 1;
    _epoch = epoch;
    _send(
      WsFrame(WsControl.auth, {
        'session': credentials.session,
        'epoch': epoch,
        'nodeUId': nodeUId,
        'proof': HubCredentials.computeProof(
          secret: credentials.secret,
          nonce: nonce,
          session: credentials.session,
          epoch: epoch,
          nodeUId: nodeUId,
        ),
      }).encode(),
    );
  }

  void _failAuth(HubConnectionException error) {
    _closedBy = error;
    final completer = _authenticated;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
  }

  void _onData(dynamic data) {
    if (data is String) {
      final WsFrame frame;
      try {
        frame = WsFrame.decode(data);
      } catch (e) {
        logger.warning('Discarding malformed control frame: $e');
        return;
      }
      switch (frame.type) {
        case WsControl.challenge:
          _respondToChallenge(frame);
        case WsControl.authOk:
          _epoch = frame.payload['epoch'] as int? ?? _epoch;
          final completer = _authenticated;
          if (completer != null && !completer.isCompleted) completer.complete();
        case WsControl.welcome:
          final endpointId = frame.payload['endpointId'] as String;
          final slot = frame.payload['slot'] as int;
          _slots[endpointId] = slot;
          _pendingSlots.remove(endpointId)?.complete(slot);
        case WsControl.message:
          _inbound.add(
            WsInbound(
              streamName: frame.payload['stream'] as String,
              fromEndpointId: frame.payload['from'] as String,
              payload: frame.payload['payload'] as Object,
            ),
          );
        case WsControl.signal:
          _signals.add(
            WsSignal(
              fromEndpointId: frame.payload['from'] as String,
              toEndpointId: frame.payload['to'] as String,
              payload: frame.payload['payload'],
            ),
          );
        default:
          break;
      }
      _control.add(frame);
    } else if (data is List<int>) {
      final bytes = data is Uint8List ? data : Uint8List.fromList(data);
      if (!WsSampleFrame.isSample(bytes)) return;
      final producer = _endpointForSlot(WsSampleFrame.sourceSlotOf(bytes));
      _inbound.add(
        WsInbound(
          streamName: '', // resolved by the subscribing stream via srcSlot
          fromEndpointId: producer ?? '',
          payload: bytes,
        ),
      );
    }
  }

  String? _endpointForSlot(int slot) {
    for (final entry in _slots.entries) {
      if (entry.value == slot) return entry.key;
    }
    return null;
  }

  void _onClosed() {
    if (_closed) return;
    _closed = true;
    // Recorded before the completers are failed, so a caller that catches the
    // connect error can ask *why* rather than guessing at a bare socket close.
    final code = _channel?.closeCode;
    if (code != null) {
      _closedBy = HubConnectionException(code, _channel?.closeReason);
      logger.fine('Hub closed the connection: $_closedBy');
    }
    // Only meaningful while the handshake is outstanding; a normal close after
    // a successful connect is not an auth failure and must not be recorded as
    // one.
    final authenticating = _authenticated;
    if (authenticating != null && !authenticating.isCompleted) {
      _failAuth(
        _closedBy ??
            const HubConnectionException(
              null,
              'connection closed during the handshake',
            ),
      );
    }
    for (final completer in _pendingSlots.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('Connection closed'));
      }
    }
    _pendingSlots.clear();
  }

  /// Registers (or re-registers) an endpoint and returns its hub slot.
  ///
  /// Set [publish] false for a consumer-only endpoint: it still needs a slot
  /// and a routing identity so the hub can deliver to it, but it must not
  /// appear in publisher discovery.
  Future<int> announce(PeerDescriptor descriptor, {bool publish = true}) async {
    final endpointId = descriptor.endpointId;
    final known = _slots[endpointId];
    _send(
      WsFrame(known == null ? WsControl.hello : WsControl.update, {
        'peer': descriptor.toJson(),
        'publish': publish,
      }).encode(),
    );
    if (known != null) return known;

    final completer = _pendingSlots.putIfAbsent(endpointId, Completer<int>.new);
    return completer.future.timeout(const Duration(seconds: 10));
  }

  int? slotFor(String endpointId) => _slots[endpointId];

  /// Runs a query. Returns its id so it can be cancelled with [unquery].
  int query(DiscoveryQuery q, {bool continuous = false}) {
    final qid = _nextQueryId++;
    _send(
      WsFrame(WsControl.query, {
        'qid': qid,
        'query': q.toJson(),
        'continuous': continuous,
      }).encode(),
    );
    return qid;
  }

  void unquery(int qid) =>
      _send(WsFrame(WsControl.unquery, {'qid': qid}).encode());

  void subscribe({
    required String streamName,
    required String subscriberEndpointId,
    required List<String> producerEndpointIds,
  }) => _send(
    WsFrame(WsControl.subscribe, {
      'stream': streamName,
      'subscriber': subscriberEndpointId,
      'from': producerEndpointIds,
    }).encode(),
  );

  /// Tears down routes installed by [subscribe].
  ///
  /// The hub drops a departed peer's routes on socket close anyway, so this is
  /// about the case that close does not cover: an inlet released while the
  /// producer is still connected and still publishing.
  void unsubscribe({
    required String streamName,
    required String subscriberEndpointId,
    required List<String> producerEndpointIds,
  }) => _send(
    WsFrame(WsControl.unsubscribe, {
      'stream': streamName,
      'subscriber': subscriberEndpointId,
      'from': producerEndpointIds,
    }).encode(),
  );

  void publishMessage({
    required String streamName,
    required String fromEndpointId,
    required Object payload,
  }) => _send(
    WsFrame(WsControl.message, {
      'stream': streamName,
      'from': fromEndpointId,
      'payload': payload,
    }).encode(),
  );

  void publishSample(Uint8List frame) => _send(frame);

  /// Sends an opaque payload to one named endpoint, through the hub.
  ///
  /// The hub forwards it verbatim without looking inside, so what goes in
  /// [payload] is entirely between the two peers — a WebRTC offer, an answer, an
  /// ICE candidate. It must be JSON-encodable.
  void sendSignal({
    required String fromEndpointId,
    required String toEndpointId,
    required Object? payload,
  }) => _send(
    WsFrame(WsControl.signal, {
      'from': fromEndpointId,
      'to': toEndpointId,
      'payload': payload,
    }).encode(),
  );

  void _send(Object data) {
    final channel = _channel;
    if (channel == null || _closed) return;
    _checkFrameSize(data);
    try {
      channel.add(data);
    } catch (e) {
      logger.warning('Failed to send on $hubUri: $e');
    }
  }

  /// Refuses to send a frame the hub would reject anyway.
  ///
  /// The hub caps inbound frames and kills the connection on a violation, which
  /// is a terrible way to learn that a data stream was configured with too many
  /// channels. Failing here instead puts the error at the call site.
  ///
  /// On the sample hot path this is one `lengthInBytes` read. For control text
  /// it is a comparison in the common case: UTF-8 cannot expand a string beyond
  /// four bytes per code unit, so anything under a quarter of the cap is
  /// provably fine and only a genuinely large frame pays for an exact count.
  void _checkFrameSize(Object data) {
    final int bytes;
    if (data is TypedData) {
      bytes = data.lengthInBytes;
    } else if (data is List<int>) {
      bytes = data.length;
    } else if (data is String) {
      if (data.length <= maxFrameBytes ~/ 4) return;
      bytes = utf8.encode(data).length;
    } else {
      return;
    }
    if (bytes > maxFrameBytes) {
      throw WsFrameTooLargeException(bytes: bytes, limit: maxFrameBytes);
    }
  }

  Future<void> close() async {
    if (_channel == null) return;
    _closed = true;
    await _subscription?.cancel();
    await _channel?.close();
    _channel = null;
    unawaited(_inbound.close());
    unawaited(_control.close());
    unawaited(_signals.close());
  }
}
