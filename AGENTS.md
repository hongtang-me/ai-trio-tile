# AI Trio Tile (AI三等分)

## Project Info

- **Purpose**: Zero-dependency native macOS utility (Universal `arm64` + `x86_64`, macOS 13+) that tiles Codex, Gemini, and Antigravity into 3 equal vertical columns with one click, toggles to a 2-column layout (Codex + Antigravity, hiding Gemini) when clicked again, and automatically merges target windows on Stage Manager.
- **Directory Structure**:
  - `Sources/main.swift` — App entry, Accessibility permission flow, multi-display target selection, window launch/unhide/unminimize/exit-fullscreen orchestration, Stage Manager group merge, 3↔2 column toggle, CLI flags (`--2`, `--3`, `--display`, `--verbose`, `--unit-test`, `--help`).
  - `scripts/make_icon.swift` — Crops `assets/icon_source.jpg` into a continuous macOS squircle `.iconset` and exports a 512px preview PNG.
  - `assets/` — `icon_source.jpg` (source artwork) and `preview-icon.png` (committed README preview PNG).
  - `build.sh` — Compiles Universal (`arm64` + `x86_64`) binary, generates `AppIcon.icns`, writes & lints `Info.plist`, ad-hoc signs & verifies the Release bundle, runs `--unit-test`, and outputs `dist/AI三等分.app` and `dist/AITrioTile-v<version>-universal.zip`.
  - `.github/workflows/ci.yml` — GitHub Actions `macos-15` script lint + Universal build + unit test workflow.
- **Build & Package Command**:
  ```bash
  ./build.sh
  ```
- **CI / Headless Verify Command**:
  ```bash
  ./build.sh --ci
  ```
- **Update README Preview Icon**:
  ```bash
  ./build.sh --update-assets
  ```
- **Local Install Command** (prefers a local Apple Development signing identity when present so TCC Accessibility permission survives rebuilds):
  ```bash
  ./build.sh --install
  ```
- **Lint**: No standalone Swift linter configured; verified via `xcrun swiftc -O` (`arm64` & `x86_64`), `xcrun swiftc -parse scripts/make_icon.swift`, `plutil -lint`, `lipo -archs`, `codesign --verify --deep --strict`, `zsh -n build.sh`, and `AITrioTile --unit-test`.
