/// The hub's logic, without a server: for hosting a room from a browser.
///
/// Web-safe, unlike `package:peer_coordinator/hub.dart`. Hand [HubCore] a
/// [HubLink] per peer — a WebRTC data channel, or [HubLink.pair] for the
/// hosting page's own node — and point each peer's `WebSocketTransportConfig`
/// at its end of the link with `connector`. The security model is the same as
/// the server hub's: everyone holding the secret is in one trust domain.
library;

export 'src/hub/hub_core.dart' show HubCore, HubSessionStatus;
export 'src/hub/hub_link.dart' show HubConnector, HubLink, WebSocketHubLink;
export 'src/websocket/ws_auth.dart' show HubCloseCode, HubCredentials;
export 'src/websocket/ws_limits.dart' show WsLimits;
