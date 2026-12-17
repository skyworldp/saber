# Saber on touchscreen macOS

The AppKit monitor in `macos/Runner/MainFlutterWindow.swift` replaces tablet
contacts inside the Flutter view with an ordered event channel. Position,
time, pressure, tilt and tool travel together. Ordinary mouse events (including
one-finger drags), scroll and magnify stay on the engine path. The canvas
reads pen contacts directly while the viewer handles hand gestures. Palm
rejection stays in the driver.

## Writing

- Open an editable note and choose the fountain pen or pencil for variable
  width. Ballpoint and highlighter retain their fixed-width styles.
- Turn off the toolbar hand icon for one-finger pan. Leave the canvas pan
  lock off. Turn the hand icon on to draw with a finger. In Settings → Writing,
  show the finger toggle and enable automatic disabling to switch to pan on
  the first pen stroke. A hidden toggle keeps its fixed setting.
- In Settings → Writing, **Hard-press to erase** defaults on. Adjust
  **Pressure threshold** from 55% to 98% (default 85%). Raise it if normal
  writing triggers erasing. The new controls use English labels in all locales.
- Hold pressure for 40 ms, then scrub. The eraser stays active until lift or
  cancellation. A mark within 250 ms or eight page units is discarded.
  Longer lead-in ink is saved separately and protected during that scrub.
  The inverted tip erases immediately, even with hard-press disabled.

## Build and download

The checkout's origin points to upstream. Substitute your GitHub account
and fork name below. Run the remote-add command only once.

```sh
git remote add fork https://github.com/YOUR_ACCOUNT/saber.git
git push -u fork macos-touch-stylus
```

In GitHub Actions open **Saber macOS ARM64**, then the successful run.
Download **Saber-macos-arm64** under Artifacts and unzip it to obtain
`Saber-macos-arm64.dmg`. The workflow also supports **Run workflow** on this
branch. It uses the pinned Flutter submodule, checked-in translations,
analysis, stylus and eraser tests, and an ARM64 release build. The app is
ad-hoc signed without an Apple developer identity and is not notarized.

## Device checks

Verify light and heavy fountain pen lines, a stationary firm press over
existing ink, relaxed scrubbing, lift and redraw, inverted erasing, and undo.
With finger drawing off, alternate rapid finger pans, two-finger zooms and
pen strokes. Check for stray dots and confirm a pen lift outside the window
or loss of focus ends temporary erasing. The bridge expects AppKit tablet
mouse-down contacts and a proximity event to identify an inverted tool.
