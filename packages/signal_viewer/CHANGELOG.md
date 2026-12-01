## 0.3.0

- Migrate from `flutter/material.dart` to `material_ui/material_ui.dart`.
- Requires Flutter >=3.47.0 (Dart ^3.13.0), since `material_ui` does.

## 0.2.4

- Live spectrograms are smooth at audio rates. Before, a live spectrogram
  was only redrawn when the trace view's automatic scale happened to change,
  and each redraw recomputed the whole window (about 1200 FFTs at 44.1 kHz,
  plus a colour object per pixel and a full image upload). Now new frames
  are computed as samples arrive (`SpectrogramEngine`), at most once per
  display frame, and kept as tile images of 64 columns, so an update
  computes and uploads only what is new. The image, the time axis and the
  rest of the plot are separate layers that repaint only when they change.
  Time labels are at round times that move with the data.
- Tabs showing the spectrogram or XY view no longer fetch trace data,
  band power and channel quality in the background. The XY view follows
  live data again (it too only updated on scale changes).
- The live trace view reads its window into reused columns instead of
  allocating new ones for every frame, and `envelopeOf` reduces a window in
  one pass with each bin's samples walked as a run: about 5× faster for a
  10 s window at 44.1 kHz.
- `LiveColumnsInto`: an optional interface for `LiveData` to fill columns
  the caller keeps (`ringColumns(into: ...)`). `TickSamples`: a live
  source's samples by tick, for views that keep their own state.
  `RegularRing.read` and `copy` copy in at most two runs.
- `TabPlot` is rebuilt only when the view changes
  (`StreamController.viewListenable`).
- Band power (power colouring) is about 3× faster natively and 10× on
  the web: only the band's bins are computed (Goertzel) when that is
  cheaper than a whole spectrum, the window and DFT tables are kept for
  the next channel, and the DFT no longer uses fftea's `Float64x2`, which
  is emulated on wasm and JS. `fftea` is no longer a dependency.
- `viridisLut`: viridis as 256 RGBA pixels.
- Requires `signal_core` ^0.3.1.

## 0.2.3

- Added wakelock toggle for all platforms (it's pretty annoying when
  the screen turns off while you're watching an EEG signal).
- Removed a few unnecessary widget rebuilds.

## 0.2.2

- `SyntheticProvider` and `SyntheticSession`: synthetic test signals made
  in the app and shown as live streams, with markers as a stream of their
  own and simulated dropouts. The provider adds *Test > Synthetic stream…*
  and a button on the welcome screen.
- `SynthForm`, the fields for choosing a synthetic signal, for providers
  that send one elsewhere.
- Requires `signal_core` ^0.3.0.

## 0.2.1

- Live trace and event plots sweep by default: a cursor moves from left to
  right and draws over the previous pass, so the data already drawn stays
  still. The *Live display* chip of a live tab switches it between sweeping
  and scrolling, and Preferences > Appearance sets the choice for new live
  tabs. Spectrograms continue to scroll.
- `ViewSettings.liveDisplay` and `Preferences.liveDisplay` (`LiveDisplay`).

## 0.2.0

- Samples are shown as recorded: live buffers, events and windows keep
  64-bit values (`EventSamples.channels` is `List<List<double>>`).
- Preferences > Memory: *Store samples as 32-bit floats* saves memory for
  recordings opened afterwards; the status bar says when it is on.
- `SourceSession.exactSamples` and `channelFormat`, for playing a
  recording back exactly; `SourceSession.precisionWarning`, shown as a
  warning on the tab (e.g. 64-bit integers in a browser).
- Requires `signal_core` ^0.2.0.

## 0.1.2

- The status bar shows progress of all loading files.
- `AppState.busy(label, work)` shows a label and a progress bar in the
  status bar while a provider works in the background.
- Other tab and open file management improvements.

## 0.1.1

- A theme button in the toolbar switches between the system, light and dark
  themes. The setting is the one in Preferences.
- `ViewerConfig.theme` and `ViewerConfig.darkTheme` replace the themes
  derived from `seedColor` when an application supplies its own.

## 0.1.0

- Initial version, extracted from hyprview 0.5.1: the viewer (tabs, plots,
  controls, dialogs, preferences) with `SourceProvider`s for what it opens.
