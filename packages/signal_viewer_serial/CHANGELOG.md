## 0.3.0

- Migrate from `flutter/material.dart` to `material_ui/material_ui.dart`.
- Requires Flutter >=3.47.0 (Dart ^3.13.0), since `material_ui` does.
- Requires `signal_viewer` ^0.3.0, `signal_viewer_xdf` ^0.3.0.

## 0.2.4

- `SerialStreamSession` and `CytonSession` implement `LiveColumnsInto`
  (live views read without allocating).
- Requires `signal_viewer` ^0.2.4.

## 0.2.3

- Requires `signal_viewer` ^0.2.3.
- Requires `signal_viewer_xdf` ^0.2.3.

## 0.2.2

- Requires `openbci_cyton` ^0.2.1.
- Requires `signal_viewer` ^0.2.2.
- Requires `signal_viewer_xdf` ^0.2.2.

## 0.2.1

- Requires `signal_viewer` ^0.2.1.
- Requires `signal_viewer_xdf` ^0.2.1.

## 0.2.0

- The *Cyton* menu for a connected OpenBCI Cyton: board settings (channel
  use, power, gain, input, bias, SRB2, SRB1, test signals), pausing,
  electrode impedance, markers, and SD card recording at up to 16 kHz.
- Channels used for EMG or other signals appear in tabs of their own.
- The marker board mode, with a tab of the board's markers.
- `CytonSdProvider` opens the Cyton's SD card recordings (`OBCI_XX.TXT`),
  read and converted to XDF in pieces.
- Requires `signal_viewer` ^0.2.0.

## 0.1.1

- Requires `signal_viewer` ^0.2.0.

## 0.1.0

- Initial version: `SerialStreamProvider` and `SerialStreamSession` read
  lines of numbers (or name:value pairs) from serial ports as live streams.
