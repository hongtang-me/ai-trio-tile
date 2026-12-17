# AI三等分 / AI四分屏 (AI Trio Tile v2.2)

[English](./README.md) | 简体中文

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](#系统要求)
[![Architecture](https://img.shields.io/badge/Universal-arm64%20%2B%20x86__64-0071E3)](#系统要求)
[![Swift](https://img.shields.io/badge/Swift-零依赖原生应用-F05138?logo=swift&logoColor=white)](#从源码编译)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

一款**零第三方依赖的原生 macOS 菜单栏四分屏 & 多场景窗口排布工具**（由原「AI三等分」平滑升级而来）：常驻菜单栏，提供 **160Hz 丝滑可视化拖拽十字分割比例画布**、**纯离线本地习惯学习与智能推荐**、**多场景预设管理**、**一键全局快捷键**与**显示器插拔自动归位**；默认开箱内置「**四分屏默认（抖音 / Codex / Antigravity / Orca）**」场景，同时完整保留原有「**AI 三等分**」与「**AI 两等分**」经典预设及台前调度（Stage Manager）兼容能力。

<p align="center">
  <img src="./assets/preview-icon.png" width="144" alt="AI三等分 应用图标" />
</p>

---

## 核心功能

- **可视化全模式拖拽分割画布（四分屏 / 三等分 / 两等分）**：
  - 菜单栏弹出面板与独立设置窗口均内置交互画布，实时展示各格位绑定的 App 图标、运行状态与目标像素尺寸；「立即排布」主按钮紧贴模式切换栏下方，最短路径一键触发。
  - **四分屏**（`25%–75%`）、**两等分**（`25%–75%`）与**三等分**（单列 `≥ 15%`，支持双分割线平滑联动推动）均支持直接拖拽分割线/圆钮与精调滑块，带 `50%` / `1/3` / `2/3` 温和磁吸、按应用最小尺寸自动防重叠限位、双击/一键重置等宽，以及窗口间距（Gap）与屏幕外边距（Padding）调节。
- **多场景预设管理**：
  - 默认内置并选中「**四分屏默认**」（左上 抖音 · 右上 Codex · 左下 Antigravity · 右下 Orca），保留「**AI 三等分（经典）**」与「**AI 两等分（经典）**」。
  - 支持新建、复制、重命名、切换、删除场景预设；每格可从运行中/已安装应用或访达选择绑定（按 **Bundle ID** 精确匹配，辅以路径回退）；每个场景支持绑定特定显示器（按 UUID/名称记忆，拔掉时自动优雅回退主屏）。
- **稳健的 AXUIElement 窗口定位引擎**：
  - 精确执行 AppKit（左下原点）到 Accessibility（左上原点）多屏坐标转换，严格基于目标显示器 `visibleFrame` 避开菜单栏与程序坞。
  - 针对 Electron / Chromium / 现代桌面应用（抖音、Antigravity、Codex、Orca）优化：先移动坐标再设尺寸、支持跨屏搬运、遇到最小尺寸或跨屏约束自动二次修正与短暂重试，并优先选取 `AXStandardWindow` 主窗口不误伤浮窗/设置弹窗。
  - 支持后台异步拉起未运行应用并轮询等待主窗口就绪后自动落位，不卡顿主线程；完整保留台前调度（Stage Manager）窗口组合并。
- **纯离线本地习惯学习与智能推荐（v2.1 新增）**：
  - 独立存储于本机 `~/Library/Application Support/AITrioTile/habits.json`，仅记录应用 Bundle ID、象限、比例、显示器与时段，**绝不读取或存储任何窗口标题与私密内容**。
  - 采用 **14 天半衰期时间衰减**与 500 条滚动上限（单次推理 `< 1 ms`），提供上下文 **「✨ 猜你想要」** 整套组合推荐（加权 Jaccard + 显示器 + 时段，带正/负反馈与 60 秒反悔调权）、换应用时的单格 **「猜你想放 Top-3」** 与无重复最大权 **「智能补位」**，以及按应用组合记忆的条件 **「黄金比例」**。
  - 克制不打扰：当前方案已最优时自动隐藏推荐条；设置页可随时开关学习、开关静默拖窗观测或一键清空所有学习记录。
- **160Hz 极速丝滑体验**：
  - 64×64 图标内存预缓存、拖拽草稿态隔离、叶子视图独立 Hover、全异步后台持久化，实机常驻静置 CPU `0.0%`。
- **全局快捷键与克制自动化**：
  - 原生 Carbon 全局快捷键（默认 `⌃⌥⌘4`，可自定义及按场景单独绑定，无需「输入监控」权限）。
  - 支持外接显示器插拔/分辨率变化防抖自动归位（默认开启，仅归位已运行窗口、不意外拉起未打开应用），以及可选的「应用启动自动归位」（默认关闭防误触）。
  - 支持原生浅色/深色模式、开机自启（`SMAppService`）与实时辅助功能权限检测引导。

---

## 系统要求

- **macOS 13 (Ventura)** 及以上版本（Universal 通用二进制，支持 **Apple Silicon `arm64`** 与 **Intel `x86_64`**）
- 默认「四分屏默认」场景绑定（按 Bundle ID 精确匹配）：

| 象限 | 应用 | Bundle Identifier | 兜底路径 |
| :--- | :--- | :--- | :--- |
| 左上 | **抖音** | `com.bytedance.douyin.desktop` | `/Applications/抖音.app` |
| 右上 | **Codex** | `com.openai.codex` | `/Applications/ChatGPT.app` |
| 左下 | **Antigravity** | `com.google.antigravity` | `/Applications/Antigravity.app` |
| 右下 | **Orca** | `com.stablyai.orca` | `/Applications/Orca.app` |

> 所有格位均可在设置窗口中自由更换为任意已安装的 macOS 应用；经典「AI 三等分」与「AI 两等分」预设可直接在菜单栏一键切换。

---

## 从源码编译与安装

仅需 Apple Command Line Tools（Swift 6+），无需完整 Xcode：

```bash
# 运行单元测试
swift test

# 编译 Universal Release 并打包到 dist/
./build.sh

# 编译、备份已有旧版到 ~/Downloads/antigravity/备份/ 并安装到 ~/Applications/AI三等分.app
# （若本机存在 Apple Development 证书，自动使用固定证书 + --options runtime 签名以持久保留辅助功能权限）
./build.sh --install
```

---

## 命令行模式（兼容快捷指令 / Raycast / 脚本）

无参数启动将运行常驻菜单栏 App；传入以下参数则以一次性 CLI 模式执行并退出：

```bash
# 立即排布默认四分屏
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --4 --verbose

# 兼容原三等分 / 两等分
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --3
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --2

# 按名称执行任意保存的场景或指定显示器
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --preset "四分屏默认" --display "27G7S-PRO+"

# 只读诊断当前权限、显示器与四个目标窗口状态（不移动窗口）
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --status

# 内置几何与配置自检
~/Applications/AI三等分.app/Contents/MacOS/AITrioTile --unit-test
```

---

## 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
