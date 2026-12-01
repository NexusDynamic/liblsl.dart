## 2.1.0

- Migrate from `flutter/material.dart` to `material_ui/material_ui.dart`.
- Requires Flutter >=3.47.0 (Dart ^3.13.0), since `material_ui` does.

## 2.0.8

- Requires `liblsl` ^1.2.2, `liblsl_coordinator` ^0.6.3.
- Updated `liblsl` addresses a segfault on linux when a thread throws an exception.

## 2.0.7

- Updated `flutter_fullscreen` to ^2.0.1.

## 2.0.6

- Requires `timing_core` ^0.2.2.

## 2.0.5

- Requires `liblsl_coordinator` ^0.6.2.
- Requires `peer_coordinator` ^0.4.5.
- Requires `webrtc_coordinator` ^0.2.4.
- Requires `webrtc_coordinator_flutter` ^0.2.5.

## 2.0.4

- Requires `liblsl_coordinator` ^0.6.1.
- Requires `peer_coordinator` ^0.4.4.
- Requires `webrtc_coordinator` ^0.2.3.
- Requires `webrtc_coordinator_flutter` ^0.2.4.

## 2.0.3

- Requires `liblsl` ^1.2.0, `liblsl_coordinator` ^0.6.0,
  `peer_coordinator` ^0.4.3, `webrtc_coordinator` ^0.2.2,
  `webrtc_coordinator_flutter` ^0.2.3 and `timing_core` ^0.2.1.

## 2.0.2

- Updated to `liblsl` ^1.1.3.
- Updated to `timing_core` ^0.2.0.
- Disable share icon on Linux (shareplus doesn't support linux), the path
  of the recorded file is visible in the UI for each session entry.
- The raw LSL sweep runs every condition three times, and randomises the order.
- A run that fails on a device is listed among its results.
- Interactive test: touches are recorded from
  `PlatformDispatcher.onPointerDataPacket`, and include the OS reported
  timestamp.
- Sized buffers are used to avoid growing lists.


## 2.0.1

- Requires `liblsl` ^1.1.2.
- Requires `liblsl_coordinator` ^0.5.3.

## 2.0.0

- Rebuilt on peer_coordinator
- Run logs saved as XDF
- Option to receive event-driven on the LSL backend
- WebSocket loopback test
- Updated Android Gradle Plugin
- Signed Android builds
