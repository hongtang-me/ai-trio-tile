# AI Trio Tile (AI三等分)

English | [简体中文](./README_ZH.md)

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](#requirements)
[![Architecture](https://img.shields.io/badge/Universal-arm64%20%2B%20x86__64-0071E3)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-Zero%20Dependencies-F05138?logo=swift&logoColor=white)](#build-from-source)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

A **zero-dependency, native macOS utility** to tile **Codex**, **Gemini**, and **Antigravity** into **3 equal vertical columns** with a single click — and toggle cleanly to a **2-column** layout (`Codex` + `Antigravity`, hiding `Gemini`) when clicked again. Works seamlessly with **Stage Manager** and multi-display setups.

<p align="center">
  <img src="./assets/preview-icon.png" width="144" alt="AI Trio Tile App Icon" />
</p>

> **Note:** The app bundle name and first-run Accessibility prompt are in Simplified Chinese (`AI三等分.app`).

---

## Features

- **One-Click 3-Column ↔ 2-Column Toggle**:
  - **First click**: Launches/restores **Codex**, **Gemini**, and **Antigravity** and tiles them left-to-right across the full visible screen (`1/3` each, pixel-exact with zero gaps).
  - **Click again while 3-column tiled**: Automatically hides **Gemini** and splits the screen evenly between **Codex** and **Antigravity** (`1/2` each).
- **Full macOS Stage Manager Support**: Automatically detects when Stage Manager (`com.apple.WindowManager`) is enabled, moves target windows onto the target display, reveals the left strip if covered, and merges all target apps into the same active stage via Shift-click.
- **Automatic Window Recovery**: Launches apps that are not running, unhides hidden apps, restores minimized windows, and exits native macOS full-screen before tiling.
- **Smart Multi-Display Selection**: Prefers external desktop displays (`>= 24"` diagonal, widest visible frame), falls back to the widest display on single-screen or virtual setups, and supports `--display <name>` to target a specific monitor.
- **Zero Overhead**: Runs as a lightweight `LSUIElement` trigger app — completes the layout and exits immediately with zero background memory usage or menu bar clutter.

---

## Requirements

- **macOS 13 (Ventura)** or later (Universal binary: **Apple Silicon `arm64`** + **Intel `x86_64`**)
- Target desktop apps installed:

| Column | App | Bundle Identifier | Fallback Path |
| :--- | :--- | :--- | :--- |
| Left | **Codex** | `com.openai.codex` | `/Applications/ChatGPT.app` |
| Center *(3-col)* | **Gemini** | `com.google.GeminiMacOS` | `/Applications/Gemini.app` |
| Right | **Antigravity** | `com.google.antigravity` | `/Applications/Antigravity.app` |

*(Any missing app is skipped gracefully, and the remaining running apps still divide the screen evenly.)*

---

## Installation

### Option 1: Download Prebuilt Release (Recommended)

1. Download `AITrioTile-v1.0.0-universal.zip` from [GitHub Releases](https://github.com/hongtang-me/ai-trio-tile/releases).
2. Unzip it and move `AI三等分.app` to `/Applications` (or `~/Applications`).
3. Because this release is **ad-hoc signed** (not notarized with a paid Apple Developer ID), macOS Gatekeeper may block the first launch with *"cannot be opened"* or *"is damaged"*. Clear the download quarantine attribute once in Terminal:

   ```bash
   xattr -cr /Applications/AI三等分.app
   ```
   *(If you placed it in `~/Applications`, run `xattr -cr ~/Applications/AI三等分.app` instead.)*

4. Drag `AI三等分.app` onto your Dock (or launch via Spotlight / Raycast / Alfred).
5. On first run, follow the prompt to grant **Accessibility** permission in **System Settings → Privacy & Security → Accessibility**. Once enabled, tiling proceeds automatically.

### Option 2: Build from Source

Requires Apple Command Line Tools (`xcode-select --install`). No external packages or Xcode project needed.

```bash
git clone https://github.com/hongtang-me/ai-trio-tile.git
cd ai-trio-tile
./build.sh --install
```

`build.sh` compiles the Universal (`arm64` + `x86_64`) binary, generates `AppIcon.icns`, validates `Info.plist`, runs built-in unit tests, and installs `AI三等分.app` into `~/Applications`. When `--install` is used on a Mac with a local `Apple Development` signing certificate, it automatically signs the local copy with that stable identity so macOS Accessibility permission persists across rebuilds.

---

## Usage

| Action | Behavior |
| :--- | :--- |
| **Click `AI三等分.app` (Dock / Spotlight)** | Auto-toggle between **3 columns** (`Codex` + `Gemini` + `Antigravity`) and **2 columns** (`Codex` + `Antigravity`, hiding `Gemini`) |

### CLI Flags (for Shortcuts / Raycast / Scripts)

```bash
# Force 3-column layout
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --3

# Force 2-column layout (hides Gemini)
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --2

# Target a specific monitor by localized name substring
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --display "Studio Display"

# Print diagnostic logs and final window frames
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --verbose

# Run built-in unit tests (no Accessibility permission needed)
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --unit-test
```

---

## Privacy & Permissions

- **Why Accessibility permission is required**: macOS restricts moving/resizing other apps' windows (`AXUIElement`) and Shift-clicking Stage Manager strip buttons (`CGEvent`) to apps explicitly authorized by the user under **Accessibility**.
- **Zero telemetry**: Purely local Swift binary using Apple system frameworks (`AppKit`, `ApplicationServices`, `CoreGraphics`). Makes no network requests and stores no personal data.
- **Trademark notice**: This is an independent community utility not affiliated with, endorsed by, or sponsored by OpenAI or Google. All product names and logos belong to their respective owners.

---

## Uninstall

1. Remove `AI三等分.app` from `/Applications` (or `~/Applications`) and your Dock.
2. Optionally remove `AI三等分` from **System Settings → Privacy & Security → Accessibility**.

---

## License

[MIT](./LICENSE) © 2026 hongtang-me
