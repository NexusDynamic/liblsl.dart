/// The one connection between a node and a hub, whatever carries it.
///
/// Web-safe. A [HubLink] is what [WsConnection] talks through on the client
/// side and what [HubCore] holds per peer on the hub side; neither cares
/// whether the bytes travel over a WebSocket, a WebRTC data channel or an
/// in-memory pipe. That is what lets a browser page *be* the hub for a room of
/// peers that reach it directly (see `package:peer_coordinator/hub_core.dart`).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:web_socket_channel/web_socket_channel.dart';

/// A message-oriented, ordered, reliable link carrying text and binary frames.
///
/// Frames arrive on [stream] as a `String` (control) or a `List<int>` (a
/// sample frame), exactly as a WebSocket delivers them. [close] takes the same
/// code and reason a WebSocket close does, and the far end reads them back
/// from [closeCode] and [closeReason] once its [stream] is done — the hub's
/// close codes ([HubCloseCode]) are how a client tells "wrong secret" from
/// "the session is over", so a link that lost them would make every refusal
/// look like a network drop.
abstract interface class HubLink {
  /// Inbound frames. Single-subscription; done when the link closes.
  Stream<Object?> get stream;

  /// Sends one frame: a `String` or a `List<int>`.
  ///
  /// Silently dropped once the link is closed, as a WebSocket sink would.
  void add(Object data);

  /// Whether [add] still goes anywhere.
  bool get isOpen;

  /// Closes the link, telling the far end [code] and [reason].
  Future<void> close([int? code, String? reason]);

  /// The code the far end closed with, once [stream] is done.
  int? get closeCode;

  /// The reason the far end closed with, once [stream] is done.
  String? get closeReason;

  /// Two links joined back to back, in memory.
  ///
  /// For a node in the same process as its hub — the host of a browser-hosted
  /// room — and for tests. Binary frames are copied on the way across, because
  /// a hub rewrites a sample frame's slot in place and a sender is free to
  /// reuse its buffer; over a real socket neither side can see the other's
  /// memory, and this keeps it that way.
  static (HubLink, HubLink) pair() {
    final a = _MemoryHubLink();
    final b = _MemoryHubLink();
    a._peer = b;
    b._peer = a;
    return (a, b);
  }
}

/// Opens a link to a hub. Used in place of dialling `hubUri` when given.
typedef HubConnector = Future<HubLink> Function();

/// A [HubLink] over a `package:web_socket_channel` socket.
///
/// The default client link: it works on the VM and in the browser.
class WebSocketHubLink implements HubLink {
  WebSocketHubLink(this._channel);

  /// Dials [uri] and waits for the socket to open.
  static Future<WebSocketHubLink> connect(
    Uri uri, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final channel = WebSocketChannel.connect(uri);
    await channel.ready.timeout(timeout);
    return WebSocketHubLink(channel);
  }

  final WebSocketChannel _channel;
  bool _closed = false;

  @override
  Stream<Object?> get stream => _channel.stream.cast<Object?>();

  @override
  void add(Object data) {
    if (_closed) return;
    _channel.sink.add(data);
  }

  @override
  bool get isOpen => !_closed && _channel.closeCode == null;

  @override
  Future<void> close([int? code, String? reason]) async {
    _closed = true;
    await _channel.sink.close(code, reason);
  }

  @override
  int? get closeCode => _channel.closeCode;

  @override
  String? get closeReason => _channel.closeReason;
}

class _MemoryHubLink implements HubLink {
  late _MemoryHubLink _peer;
  final StreamController<Object?> _inbound = StreamController<Object?>();
  bool _closed = false;
  int? _closeCode;
  String? _closeReason;

  @override
  Stream<Object?> get stream => _inbound.stream;

  @override
  void add(Object data) {
    if (_closed || _peer._closed) return;
    // Copied: see [HubLink.pair].
    final frame = data is List<int> ? Uint8List.fromList(data) : data;
    _peer._inbound.add(frame);
  }

  @override
  bool get isOpen => !_closed;

  @override
  Future<void> close([int? code, String? reason]) async {
    if (_closed) return;
    _closed = true;
    _closeCode = code;
    _closeReason = reason;
    if (!_peer._closed) {
      _peer._closed = true;
      _peer._closeCode = code;
      _peer._closeReason = reason;
      unawaited(_peer._inbound.close());
    }
    unawaited(_inbound.close());
  }

  @override
  int? get closeCode => _closeCode;

  @override
  String? get closeReason => _closeReason;
}
