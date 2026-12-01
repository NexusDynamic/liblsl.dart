## Unreleased

- `example` app migrated from `flutter/material.dart` to `material_ui/material_ui.dart`.
- Requires Flutter >=3.47.0 (Dart ^3.13.0), since `material_ui` does.

## 0.2.5

- Requires `webrtc_coordinator` ^0.2.4.
- Requires `peer_coordinator` ^0.4.5.

## 0.2.4

- Requires `webrtc_coordinator` ^0.2.3.
- Requires `peer_coordinator` ^0.4.4.

## 0.2.3

- Requires `peer_coordinator` ^0.4.3 and `webrtc_coordinator` ^0.2.2.

## 0.2.2

- Bump `peer_coordinator` to 0.4.0

## 0.2.1

- Fixed hang for connection not reporting open status

## 0.2.0

- Version bump to match `webrtc_coordinator` 0.2.0, which fixes hashing on JS.

## 0.1.0

- Initial release: `flutterWebrtcAdapterFactory`, an `RtcPeerAdapter` for
  `webrtc_coordinator` backed by real `flutter_webrtc` peer connections.
