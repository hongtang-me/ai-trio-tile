# AI Trio Tile / AI四分屏 (v2.0)

## Project Info

- **Purpose**: Zero-dependency native macOS Menu Bar App (Universal `arm64` + `x86_64`, macOS 13+) upgraded from the v1.0 3-column tiler to a full 2×2 quad-screen & multi-preset window tiler with interactive cross-split ratio canvas, multi-scene presets (defaulting to 抖音 / Codex / Antigravity / Orca while retaining classic 3-column and 2-column presets), global hotkeys, Electron/Chromium-hardened AXUIElement placement, Stage Manager group merge, and display-change / app-launch auto-tiling.
- **Directory Structure**:
  - `Package.swift` — SwiftPM manifest defining `AITileCore` (testable core library), `AITrioTile` (macOS menu bar app + CLI executable), and `AITileCoreTests` (Swift Testing test target).
  - `Sources/AITileCore/` — Pure, `Sendable` core logic:
    - `Models.swift` — `LayoutMode`, `SlotRole`, `AppBinding`, `SplitConfiguration`, `DisplayPreference`, `HotkeyCombo`, `TilePreset`, `AppConfig`.
    - `GeometryEngine.swift` — 2×2 cross-split geometry (with gap, outer padding, ratio/boundary clamping), 3-col / 2-col layouts, AppKit↔AX multi-display coordinate conversion, frame delta & min-size edge clamping helpers.
    - `DisplayResolver.swift` — Multi-display target resolution by CLI query, UUID, localized name, external `>= 24"` auto-selection, primary fallback, and display topology signature.
    - `PresetStore.swift` — Atomic JSON config persistence (`~/Library/Application Support/AITrioTile/config.json`) + v1 legacy config compatibility migration.
    - `CLIConfig.swift` — CLI argument parser (`--4`, `--3`, `--2`, `--preset`, `--tile`, `--display`, `--no-launch`, `--status`, `--dry-run`, `--verbose`, `--unit-test`, `--help`).
  - `Sources/AITrioTile/` — macOS AppKit + SwiftUI menu bar app & Accessibility engine:
    - `main.swift` — Entry point dispatching between one-shot CLI mode and persistent single-instance `NSStatusItem` GUI mode.
    - `AppDelegate.swift` — `NSStatusItem` icon, `NSPopover`, right-click `NSMenu`, Settings `NSWindow`, screen-change & workspace launch/terminate observers.
    - `AccessibilityEngine.swift` — AX trust checks, strict Bundle ID app lookup, `AXStandardWindow` selection, cross-display + Electron/Chromium 2-pass verified placement, Stage Manager merge.
    - `TilingCoordinator.swift` — Central `@MainActor` state & non-blocking background tiling queue, debounced display-change & opt-in app-launch auto-tile.
    - `GlobalHotkeyManager.swift` — Zero-dependency Carbon `RegisterEventHotKey` global & per-preset hotkey manager.
    - `LoginItemManager.swift` — `SMAppService.mainApp` Launch at Login integration.
    - `InstalledAppsCatalog.swift` — Running & installed `.app` discovery with real icons and Bundle IDs.
    - `QuadCanvasView.swift`, `MenuBarPopoverView.swift`, `SettingsWindowView.swift`, `HotkeyRecorderView.swift`, `AppPickerSheet.swift` — Native macOS SwiftUI views (note: uses `@StateObject` instead of `@State` so Swift 6.4+ Command Line Tools without Xcode's `SwiftUIMacros` plugin compiles cleanly).
  - `Tests/AITileCoreTests/AITileCoreTests.swift` — Swift Testing (`import Testing`) unit test suite.
  - `scripts/make_icon.swift` — Crops `assets/icon_source.jpg` into a continuous macOS squircle `.iconset` and exports a 512px preview PNG.
  - `build.sh` — Runs `swift test`, compiles Universal (`arm64` + `x86_64`) Release binary via SwiftPM, generates `AppIcon.icns`, writes & lints `Info.plist`, signs & verifies bundle, runs `--unit-test`, outputs `dist/AI三等分.app` and `dist/AITrioTile-v<version>-universal.zip`, and on `--install` backs up existing `~/Applications/AI三等分.app` before installing with fixed Apple Development certificate + `--options runtime`.
  - `.github/workflows/ci.yml` — GitHub Actions `macos-15` script lint + SwiftPM Universal build + `swift test` workflow.
- **Test Command**:
  ```bash
  swift test
  ```
- **Build & Package Command**:
  ```bash
  ./build.sh
  ```
- **CI / Headless Verify Command**:
  ```bash
  ./build.sh --ci
  ```
- **Local Install Command** (backs up old bundle to `~/Downloads/antigravity/备份/` and signs with fixed `Apple Development` cert + `--options runtime` when available):
  ```bash
  ./build.sh --install
  ```
- **Lint**: No standalone Swift linter configured; verified via `swift test`, `swift build -c release --arch arm64 --arch x86_64`, `xcrun swiftc -parse scripts/make_icon.swift`, `plutil -lint`, `lipo -archs`, `codesign --verify --deep --strict`, `zsh -n build.sh`, and `AITrioTile --unit-test`.
