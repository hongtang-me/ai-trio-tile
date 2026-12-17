# AI Trio Tile / AI Quad Tile (v2.2)

English | [简体中文](./README_ZH.md)

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](#requirements)
[![Architecture](https://img.shields.io/badge/Universal-arm64%20%2B%20x86__64-0071E3)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-Zero%20Dependencies-F05138?logo=swift&logoColor=white)](#build-from-source)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

A **zero-dependency, native macOS Menu Bar window tiler** upgraded from the original 3-column utility to a **full 2×2 quad-screen & multi-preset workspace manager** — featuring a 160Hz-smooth interactive cross-split ratio canvas, offline local habit learning & smart recommendations, multi-scene presets, customizable global shortcuts, Electron/Chromium-hardened Accessibility placement, Stage Manager compatibility, and debounced display-change auto-tiling.

<p align="center">
  <img src="./assets/preview-icon.png" width="144" alt="AI Trio Tile App Icon" />
</p>

---

## Features

- **Interactive Split Canvas (2×2 Quad, 3-Column & 2-Column)**:
  - Live visual preview inside both the menu bar popover and Settings window showing each slot's real app icon, running status, and target pixel size.
  - Drag dividers or center handles in **2×2 Quad** (`25%–75%`), **2-Column** (`25%–75%`), and **3-Column** (each column `≥ 15%`, with smooth divider pushing) with gentle magnetic detents (`50%`, `1/3`, `2/3`), per-app min-size anti-overlap guards, double-click/one-click equal reset, and configurable window gap & outer screen padding.
- **Multi-Scene Preset Management**:
  - Ships with **四分屏默认** (`Douyin` / `Codex` / `Antigravity` / `Orca`) selected by default, while retaining classic **AI 三等分（经典）** (`Codex` / `Gemini` / `Antigravity`) and **AI 两等分（经典）** (`Codex` / `Antigravity`, hiding `Gemini`).
  - Create, duplicate, rename, switch, and delete presets; bind any installed/running macOS app per slot (strictly matched by **Bundle ID** with path fallback); pin each preset to a target monitor (remembered by UUID & name, gracefully falling back to the primary display when unplugged).
- **Hardened AXUIElement Placement Engine**:
  - Accurate AppKit (bottom-left) to Accessibility (top-left) multi-display coordinate conversion using each monitor's `visibleFrame`.
  - Tuned for Electron / Chromium / modern desktop apps: positions first then resizes, supports cross-display moves, retries on min-size/scale bounce, avoids tiny floating/sheet popups (`AXStandardWindow` preference), and preserves Stage Manager group merging.
  - Non-blocking background auto-launch & window readiness polling.
- **Local Offline Habit Learning & Smart Recommendations (v2.1)**:
  - Pure local storage (`~/Library/Application Support/AITrioTile/habits.json`), strictly recording only app Bundle IDs, layout slots, ratios, display keys, and time buckets — **never reads window titles or private content**.
  - **14-day exponential decay** (500-event rolling cap, `< 1 ms` inference) powering contextual **"✨ 猜你想要"** layout suggestions (weighted Jaccard + display + time bucket, with positive/negative and 60s regret feedback), per-slot **"猜你想放 Top-3"** & duplicate-free optimal **"智能补位"**, and conditional **"黄金比例"** memory per app combination.
  - Restrained by design: hides recommendations when your active preset already matches, and lets you toggle learning, toggle low-frequency passive window observation, or clear all learned data anytime in Settings.
- **160Hz-Smooth Architecture**:
  - Pre-downsampled 64×64 icon cache, isolated drag draft state & leaf hover views, zero main-thread disk I/O, and `0.0%` idle CPU usage.
- **Global Shortcuts & Restrained Automation**:
  - Native Carbon global hotkey (default `⌃⌥⌘4`, customizable globally and per preset — no Input Monitoring permission needed).
  - Debounced auto-re-tile on display plug/unplug (`NSApplication.didChangeScreenParametersNotification`, only re-tiles running windows) and opt-in app-launch auto-tiling.
  - Native macOS Light/Dark HIG styling, live Accessibility permission checker, and Launch at Login (`SMAppService`).

---

## Requirements

- **macOS 13 (Ventura)** or later (Universal binary: **Apple Silicon `arm64`** + **Intel `x86_64`**)
- Default Quad Preset bindings (matched strictly by Bundle Identifier):

| Quadrant | App | Bundle Identifier | Fallback Path |
| :--- | :--- | :--- | :--- |
| Top-Left | **抖音** | `com.bytedance.douyin.desktop` | `/Applications/抖音.app` |
| Top-Right | **Codex** | `com.openai.codex` | `/Applications/ChatGPT.app` |
| Bottom-Left | **Antigravity** | `com.google.antigravity` | `/Applications/Antigravity.app` |
| Bottom-Right | **Orca** | `com.stablyai.orca` | `/Applications/Orca.app` |

---

## Build & Install from Source

Requires Apple Command Line Tools (Swift 6+). No Xcode project or third-party dependencies needed:

```bash
# Run SwiftPM unit tests
swift test

# Build Universal Release app and zip in dist/
./build.sh

# Build, backup existing ~/Applications/AI三等分.app, and install with fixed Apple Development cert + Hardened Runtime
./build.sh --install
```

---

## CLI Mode

Launching with no arguments runs the persistent menu bar app; passing action flags executes one-shot CLI operations:

```bash
# Tile default 2x2 quad preset
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --4 --verbose

# Tile classic 3-column / 2-column presets
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --3
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --2

# Tile a specific saved preset or display
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --preset "四分屏默认" --display "27G7S-PRO+"

# Read-only status diagnostic (displays, AX trust, and current window frames)
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --status

# Built-in self-check
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --unit-test
```

---

## License

[MIT](./LICENSE) © 2026 hongtang-me
