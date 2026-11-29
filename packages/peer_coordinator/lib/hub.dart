/// The WebSocket relay hub.
///
/// **Server-side only.** This library imports `dart:io`, so it is deliberately
/// not exported from `package:peer_coordinator/peer_coordinator.dart` — that
/// barrel has to stay web-safe. Browser clients connect *to* a hub; they never
/// host one.
///
/// ## Security posture
///
/// This is research software. Every peer that authenticates is inside one trust
/// domain: it can see every other peer, and subscribe to every stream. The
/// secret is the whole boundary, so hand it only to people you would let run
/// code in your session, and put the hub behind a reverse proxy rather than on
/// a public interface — see `deploy/` for a compose stack that does that.
///
/// What the hub *does* guarantee:
///
/// * nothing happens on a connection before it proves knowledge of the shared
///   secret, and an unauthenticated socket holds a nonce and a timer, no more;
/// * a peer cannot publish, relay or signal under another peer's identity,
///   because every endpoint id is checked against the `nodeUId` it
///   authenticated as;
/// * no single frame can make the hub allocate without bound;
/// * ending a session disconnects everyone and invalidates every outstanding
///   credential, so participants cannot rejoin afterwards.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:peer_coordinator/framework.dart';
import 'package:peer_coordinator/src/hub/hub_core.dart';
import 'package:peer_coordinator/src/hub/hub_link.dart';
import 'package:peer_coordinator/src/websocket/metered_socket.dart';
import 'package:peer_coordinator/src/websocket/ws_auth.dart';
import 'package:peer_coordinator/src/websocket/ws_limits.dart';

export 'package:peer_coordinator/src/hub/hub_core.dart'
    show HubCore, HubSessionStatus;
export 'package:peer_coordinator/src/hub/hub_link.dart'
    show HubConnector, HubLink, WebSocketHubLink;
export 'package:peer_coordinator/src/websocket/ws_auth.dart'
    show HubCloseCode, HubCredentials;
export 'package:peer_coordinator/src/hub/hub_admin.dart' show HubAdminServer;
export 'package:peer_coordinator/src/websocket/ws_limits.dart' show WsLimits;

/// A [HubCore] behind an HTTP server that upgrades to WebSockets.
///
/// Everything a hub decides — admission, identity binding, routing, limits —
/// is in [HubCore]. This class owns only the listening socket, the upgrade
/// (with its frame-size cap and optional byte metering) and keepalive pings.
class CoordinationHub {
  CoordinationHub._(this._server, this._core);

  final HttpServer _server;
  final HubCore _core;

  /// Resource limits. Fixed for the hub's lifetime — [WsLimits.maxFrameBytes]
  /// in particular is handed to the WebSocket upgrade per connection and cannot
  /// change under a live socket.
  WsLimits get limits => _core.limits;

  /// The port the hub is listening on.
  int get port => _server.port;

  /// Where clients should point a `WebSocketTransportConfig`.
  ///
  /// Always `ws://`: the hub never terminates TLS itself. A `wss://` deployment
  /// puts a reverse proxy in front, and clients use the proxy's address.
  Uri get uri => Uri(scheme: 'ws', host: _server.address.host, port: port);

  /// The one session this hub hosts.
  String get sessionName => _core.sessionName;

  /// The current session generation. See [HubCore.epoch].
  int get epoch => _core.epoch;

  HubSessionStatus get status => _core.status;

  /// Number of authenticated clients.
  int get connectionCount => _core.connectionCount;

  /// Sockets that have connected but not yet authenticated.
  int get pendingCount => _core.pendingCount;

  /// Number of registered endpoints across all clients.
  int get endpointCount => _core.endpointCount;

  /// See [HubCore.subscribersFor].
  Set<String> subscribersFor({
    required String streamName,
    required String producerEndpointId,
  }) => _core.subscribersFor(
    streamName: streamName,
    producerEndpointId: producerEndpointId,
  );

  /// Starts a hub for one session.
  ///
  /// [credentials] is required rather than optional on purpose: an open relay
  /// is not a mode this package offers, not even as a default, because the
  /// failure is silent and total.
  ///
  /// Pass `port: 0` (the default) for an ephemeral port, so tests can run in
  /// parallel without colliding; read [port] afterwards.
  ///
  /// [sessionTtl] closes the session automatically once it elapses — the point
  /// being that an experiment can be scheduled to end without anyone having to
  /// remember to end it.
  static Future<CoordinationHub> serve({
    required HubCredentials credentials,
    InternetAddress? address,
    int port = 0,
    WsLimits limits = const WsLimits(),
    Duration? sessionTtl,
  }) async {
    final server = await HttpServer.bind(
      address ?? InternetAddress.loopbackIPv4,
      port,
      shared: false,
    );
    final hub = CoordinationHub._(
      server,
      HubCore(credentials: credentials, limits: limits, sessionTtl: sessionTtl),
    );
    unawaited(hub._accept());
    logger.info(
      'Coordination hub listening on port ${hub.port} for session '
      '"${credentials.session}" (epoch ${hub.epoch})',
    );
    return hub;
  }

  /// See [HubCore.endSession].
  Future<void> endSession({String reason = 'session ended'}) =>
      _core.endSession(reason: reason);

  /// See [HubCore.openSession].
  void openSession({required String secret, Duration? ttl}) =>
      _core.openSession(secret: secret, ttl: ttl);

  /// See [HubCore.revoke].
  Future<void> revoke(String nodeUId, {String reason = 'revoked'}) =>
      _core.revoke(nodeUId, reason: reason);

  Future<void> _accept() async {
    await for (final request in _server) {
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        request.response
          ..statusCode = HttpStatus.badRequest
          ..write('Expected a WebSocket upgrade request');
        await request.response.close();
        continue;
      }
      // Refused before the upgrade, so a closed or full hub never allocates a
      // socket.
      final refusal = _core.refusal;
      if (refusal != null) {
        if (_core.status == HubSessionStatus.open) {
          logger.warning(
            'Hub: refusing connection, at capacity '
            '(${limits.maxConnections})',
          );
        }
        request.response
          ..statusCode = HttpStatus.serviceUnavailable
          ..write(refusal);
        await request.response.close();
        continue;
      }
      try {
        // maxPayloadLength is the hub's only real defence against a frame
        // sized to exhaust memory: the SDK rejects at the frame's *length
        // header*, before a byte of payload is buffered, and checks the
        // post-inflate size too, so it also covers a deflate bomb. Note it is
        // per frame rather than per message — a fragmented message can still
        // accumulate across continuation frames, and no reverse proxy caps
        // WebSocket frames either, so a cumulative byte-rate limit is the
        // remaining gap. Post-auth that is a trusted-peer problem; pre-auth,
        // the handshake deadline bounds it.
        final socket = limits.maxInboundBytesPerSecond == null
            ? await WebSocketTransformer.upgrade(
                request,
                maxPayloadLength: limits.maxFrameBytes,
              )
            : await _upgradeMetered(request, limits.maxInboundBytesPerSecond!);
        if (socket == null) continue;
        socket.pingInterval = limits.pingInterval;
        _core.accept(_IoHubLink(socket));
      } catch (e) {
        logger.warning('Failed to upgrade connection: $e');
      }
    }
  }

  /// Upgrades [request] like `WebSocketTransformer.upgrade`, but beneath a
  /// [ByteBudget] (see [WsLimits.maxInboundBytesPerSecond]). No compression
  /// is negotiated. Null when the request is not a valid upgrade (it has
  /// already been answered).
  Future<WebSocket?> _upgradeMetered(HttpRequest request, int perSecond) async {
    final key = request.headers.value('sec-websocket-key');
    final version = request.headers.value('sec-websocket-version');
    if (key == null || version != '13') {
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
      return null;
    }
    final accept = base64.encode(
      sha1
          .convert(utf8.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
          .bytes,
    );
    request.response
      ..statusCode = HttpStatus.switchingProtocols
      ..headers.set(HttpHeaders.connectionHeader, 'Upgrade')
      ..headers.set(HttpHeaders.upgradeHeader, 'websocket')
      ..headers.set('Sec-WebSocket-Accept', accept);
    final raw = await request.response.detachSocket();
    final burst =
        limits.inboundBurstBytes ??
        (limits.maxFrameBytes * 2 > perSecond
            ? limits.maxFrameBytes * 2
            : perSecond);
    return WebSocket.fromUpgradedSocket(
      MeteredSocket(
        raw,
        ByteBudget(capacity: burst, perSecond: perSecond),
        onExceeded: () => logger.warning(
          'Hub: dropping a connection over its inbound byte budget',
        ),
      ),
      serverSide: true,
      maxPayloadLength: limits.maxFrameBytes,
    );
  }

  /// Stops the hub and closes every connection.
  Future<void> close() async {
    await _core.close();
    await _server.close(force: true);
    logger.info('Coordination hub stopped');
  }
}

/// A server-side `dart:io` [WebSocket] as a [HubLink].
class _IoHubLink implements HubLink {
  _IoHubLink(this._socket);

  final WebSocket _socket;

  @override
  Stream<Object?> get stream => _socket.cast<Object?>();

  @override
  void add(Object data) => _socket.add(data);

  @override
  bool get isOpen => _socket.readyState == WebSocket.open;

  @override
  Future<void> close([int? code, String? reason]) =>
      _socket.close(code, reason);

  @override
  int? get closeCode => _socket.closeCode;

  @override
  String? get closeReason => _socket.closeReason;
}
