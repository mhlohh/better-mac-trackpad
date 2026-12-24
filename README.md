# BetterMacTrackpad

A lightweight native macOS menu bar utility for **Apple Silicon MacBooks** that turns the left and right edges of your built-in Force Touch trackpad into smooth single-finger sliders:

- **Right edge:** slide **up** to increase volume, **down** to decrease volume.
- **Left edge:** slide **up** to increase built-in display brightness, **down** to decrease brightness.
- **Cursor freeze:** automatically holds the pointer still while you slide (optional; requires Accessibility permission).
- **HUD & Haptics:** native-style frosted translucent HUD overlay and subtle Force Touch detent ticks (plus endpoint cues at 0% / 100%).
- **Live visualizer:** compact menu bar popover displaying active edge strips and live finger position dots, with sliders for edge width and sensitivity, invert toggles, and Launch at Login.

## Requirements

- MacBook with **Apple Silicon** (M1/M2/M3/M4+) and Force Touch trackpad
- **macOS 13 Ventura** or later
- Xcode Command Line Tools (`xcode-select --install`) if building locally

## Install

### Homebrew (Apple Silicon)

```bash
brew install --cask mhlohh/tap/better-mac-trackpad
```

### Build from Source

```bash
# Run unit tests
make test

# Build, bundle, and ad-hoc sign dist/BetterMacTrackpad.app
make app

# Install to /Applications
make install
```

Or download `BetterMacTrackpad-arm64.dmg` from the [GitHub Releases](https://github.com/mhlohh/better-mac-trackpad/releases) page once the macOS workflow completes.

### First Launch (Ad-hoc Signed App)

Because release builds are ad-hoc signed without paid Apple Developer notarization, macOS Gatekeeper may block the first launch on Sequoia+:

1. Open **System Settings → Privacy & Security → Security** and click **Open Anyway**, **or**
2. Run once in Terminal:
   ```bash
   xattr -cr /Applications/BetterMacTrackpad.app
   ```

### Permissions

- **Core edge sliding, HUD, and haptics:** work immediately with **no permissions required** (`MultitouchSupport` reads trackpad contacts directly).
- **Cursor freezing while sliding:** requires **Accessibility** permission. Click **Grant** in the menu bar popover (or enable `BetterMacTrackpad` in **System Settings → Privacy & Security → Accessibility**). If not granted, volume and brightness sliding still works gracefully without suppressing pointer movement.

## Diagnostics Mode

If gestures feel off or you want to verify `MTTouch` layout validation on your macOS version, run:

```bash
/Applications/BetterMacTrackpad.app/Contents/MacOS/BetterMacTrackpad --diagnose
```

It streams normalized `(x, y)` coordinates, touch size, detected edge zone, gesture events, and framework/device status for 15 seconds.

## Project Layout

- `Sources/EdgeGestureCore/` — Pure Swift, `Sendable`, unit-tested gesture state machine (`EdgeGestureEngine`), models, `HapticDetentTracker`, and `SettingsStore`.
- `Sources/BetterMacTrackpad/`
  - `Trackpad/` — Dynamically loaded `MultitouchSupport.framework` reader with runtime `MTTouch` layout validation & sleep/wake recovery, plus dedicated-thread `CGEventTap` `CursorSuppressor`.
  - `System/` — Core Audio `VolumeController`, dynamic `DisplayServices.framework` `BrightnessController`, Force Touch `HapticsController`, and `SMAppService` `LaunchAtLoginManager`.
  - `UI/` — Translucent floating `HUDWindowController`, `TrackpadVisualizerView`, and `MenuBarPopoverView`.
- `Tests/EdgeGestureCoreTests/` — Unit tests for gesture recognition, safety guards, haptics, and settings persistence.
- `scripts/build-app.sh` — Packages and ad-hoc signs `dist/BetterMacTrackpad.app`.
- `.github/workflows/build.yml` — Automated `macos-15` Apple Silicon test, build, sign, and artifact upload workflow.

## Notes & Scope

- **Brightness** targets the MacBook's built-in display via `DisplayServices.framework`. External DDC monitors over HDMI/USB-C are out of scope for v1.
- **Volume** controls the active default macOS output device via Core Audio. Fixed-volume outputs (some HDMI or aggregate devices) are detected and reported in the popover footer.
- **Private APIs** (`MultitouchSupport.framework` and `DisplayServices.framework`) are loaded dynamically via `dlopen`/`dlsym` with runtime validation so future macOS updates fail safely instead of crashing.
