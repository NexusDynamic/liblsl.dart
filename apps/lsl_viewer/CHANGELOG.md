## 0.4.0

- Migrate from `flutter/material.dart` to `material_ui/material_ui.dart`.
- Requires Flutter >=3.47.0 (Dart ^3.13.0), since `material_ui` does.
- Requires `signal_viewer` ^0.3.0, `signal_viewer_lsl` ^0.4.0,
  `signal_viewer_serial` ^0.3.0, `signal_viewer_xdf` ^0.3.0.

## 0.3.9

- Live spectrogram performance, keeps up with streaming audio.
- Live traces are faster as well.
- Linux: No longer crashes when an LSL stream sender goes away.
- Web: Cross origin isolation so rendering works on a worker thread.
- Requires `signal_viewer` ^0.2.4, `signal_viewer_lsl` ^0.3.7, `signal_viewer_serial` ^0.2.4.

## 0.3.8

- Updated to flutter 3.50.1, web WASM now supports safari, ff, etc.

## 0.3.7

- Remove vendored `usb_serial` and replace with upstream `usb_serial` `^0.6.0` which no longer breaks on modern gradle (and removed `jcenter` dependency).

## 0.3.6

- Requires `signal_viewer` ^0.2.3.
- Requires `signal_viewer_lsl` ^0.3.6.
- Requires `signal_viewer_serial` ^0.2.3.
- Requires `signal_viewer_xdf` ^0.2.3.

## 0.3.5

- *Test > Synthetic stream…* shows a synthetic signal without LSL: sines,
  a test pattern, EEG with or without artefacts, line noise, or a stress
  signal for many channels at high rates, with markers and simulated
  dropouts. *LSL > Test outlets…* sends the same signals over LSL.
- Requires `signal_viewer` ^0.2.2.
- Requires `signal_viewer_lsl` ^0.3.5.
- Requires `signal_viewer_serial` ^0.2.2.
- Requires `signal_viewer_xdf` ^0.2.2.

## 0.3.4

- Live streams are drawn as a sweep by default; each tab can switch to a
  scrolling window, and Preferences sets the default.
- Requires `signal_viewer` ^0.2.1.
- Requires `signal_viewer_lsl` ^0.3.4.
- Requires `signal_viewer_serial` ^0.2.1.
- Requires `signal_viewer_xdf` ^0.2.1.

## 0.3.3

- Requires `signal_viewer_lsl` ^0.3.3.

## 0.3.2

- Requires `signal_viewer_lsl` ^0.3.2.

## 0.3.1

- Requires `signal_viewer_lsl` ^0.3.1.

## 0.3.0

- Values are kept and shown as recorded instead of as 32-bit floats.
  The initial versions used that for memory efficiency, so it stays as
  an option, but is disabled by default. This could be useful for the
  web version mainly.
- Replaying a recording sends each stream in exactly as recorded.
- 64-bit integer streams in the web app show a warning because the
  browser rounds values beyond ±2^53.

## Unreleased

- OpenBCI Cyton: the *Cyton* menu for board settings, test signals,
  electrode impedance, markers and SD card recording, and tabs for channels
  used for EMG; SD card recordings (`OBCI_XX.TXT`) open as recordings
  (`signal_viewer_serial` ^0.2.0).
- The macOS app sandbox now permits serial and USB devices, so the Cyton and
  other serial devices can be opened, and files chosen in the open and save
  dialogs.
- The macOS icon is opaque, so that macOS fills the icon shape with it.

## 0.2.2

- Cascaded performance improvements for the UI from `signal_viewer` ^0.1.2.

## 0.2.1

- Requires `signal_viewer_lsl` ^0.2.1.

## 0.2.0

- Event-driven LSL sample delivery
- Per-hop timing for bridged streams
- Bridge option to skip jitter smoothing and time correction
- Updated to liblsl 1.1.0

## 0.1.1

- Placeholder app icon

## 0.1.0

- Initial version
- Live LSL stream viewer
- XDF recording viewer
- Serial device support on desktop, web and Android
- Publish streams from a browser through the LSL bridge
