## 2.1.0

- Migrate from `flutter/material.dart` to `material_ui/material_ui.dart`.
- Requires Flutter >=3.47.0 (Dart ^3.13.0), since `material_ui` does.
- Requires `signal_viewer` ^0.3.0.

## 2.0.10

- Web: fix the timing report failing with `Unsupported operation: RawReceivePort`.

## 2.0.9

- Faster live views (`signal_viewer`).
- Web: Cross origin isolation (allows for worker threads).
- Requires `signal_viewer` ^0.2.4.

## 2.0.8

- Updated to flutter 3.50.1, web WASM now supports safari, ff, etc.

## 2.0.7

- Requires `signal_viewer` ^0.2.3.

## 2.0.6

- Requires `signal_viewer` ^0.2.2.
- Requires `timing_core` ^0.2.2.

## 2.0.5

- Requires `signal_viewer` ^0.2.1.

## 2.0.4

- migrate to `launcher_icons` from `flutter_launcher_icons`
- Minor, display 64 bit values in plotted traces (data is unaffected)

## 2.0.3

- Values are kept as recorded instead of as 32-bit floats.
- Requires `signal_viewer` ^0.2.0 and `timing_core` ^0.2.1.

## 2.0.2

- Add run summary statistics.
- The report can show the fitted clock offset or the latest estimate.
- A percentile is left out where there are too few samples for it.
- Logs are read and analysed off the main isolate.
- Updated to `timing_core` ^0.2.0 and `signal_viewer` ^0.1.2.

## 2.0.1

- Updated all dependencies

## 2.0.0

- Rebuilt as a signal_viewer provider
- Reads XDF run logs
- Updated Android Gradle Plugin
- Signed Android builds
