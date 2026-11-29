# AI三等分 (AI Trio Tile)

[English](./README.md) | 简体中文

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](#系统要求)
[![Architecture](https://img.shields.io/badge/Universal-arm64%20%2B%20x86__64-0071E3)](#系统要求)
[![Swift](https://img.shields.io/badge/Swift-零依赖原生应用-F05138?logo=swift&logoColor=white)](#从源码编译)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](./LICENSE)

一款**零第三方依赖的原生 macOS 窗口平铺小工具**：把图标放进程序坞（Dock），**一键将 Codex、Gemini、Antigravity 三等分并排铺满屏幕**；已是三等分状态时再点一下，自动隐藏 Gemini 并切换为 **Codex + Antigravity 两等分**。原生兼容 **台前调度（Stage Manager）** 与多显示器环境。

<p align="center">
  <img src="./assets/preview-icon.png" width="144" alt="AI三等分 应用图标" />
</p>

---

## 核心功能

- **一键三等分 ↔ 两等分智能切换**：
  - **首次点击**：自动启动/唤出 **Codex**、**Gemini**、**Antigravity**，按左中右三等分无缝铺满屏幕可见区域。
  - **三等分状态下再次点击**：自动隐藏 **Gemini**，将 **Codex** 与 **Antigravity** 两等分并排展开。
- **完整适配台前调度（Stage Manager）**：自动检测系统台前调度开关；若目标应用分散在不同窗口组，自动将窗口移至目标屏幕、避让左侧缩略图条并模拟 `Shift + 点击` 合并到同一当前工作区。
- **自动启动与状态恢复**：未启动的应用自动打开；已隐藏、最小化或处于原生全屏模式的窗口会自动恢复后再精准排版。
- **多显示器智能选屏**：优先选择外接桌面大屏（物理对角线 `≥ 24"` 且可见宽度最大者），单屏时直接使用当前屏幕，也可通过 `--display <名称关键词>` 指定目标显示器。
- **零常驻开销**：以轻量触发型应用（`LSUIElement`）运行，排版完成即退出，不占菜单栏、不常驻后台内存。

---

## 系统要求

- **macOS 13 (Ventura)** 及以上版本（Universal 通用二进制，同时支持 **Apple Silicon `arm64`** 与 **Intel `x86_64`**）
- 目标桌面端应用：

| 位置 | 应用 | Bundle Identifier | 兜底路径 |
| :--- | :--- | :--- | :--- |
| 左列 | **Codex** | `com.openai.codex` | `/Applications/ChatGPT.app` |
| 中列（三等分） | **Gemini** | `com.google.GeminiMacOS` | `/Applications/Gemini.app` |
| 右列 | **Antigravity** | `com.google.antigravity` | `/Applications/Antigravity.app` |

> 若本机仅安装了其中部分应用，工具会自动跳过缺失项，将剩余可用应用均匀铺满屏幕。

---

## 安装方式

### 方式一：直接下载 Release 安装包（推荐）

1. 前往 [GitHub Releases](https://github.com/hongtang-me/ai-trio-tile/releases) 下载 `AITrioTile-v1.0.0-universal.zip`。
2. 解压后将 `AI三等分.app` 拖入 `/Applications`（或 `~/Applications`）。
3. 由于发行包采用**本地临时签名（ad-hoc）**、未经过付费 Apple Developer ID 公证，首次打开时 macOS 可能提示“已损坏”或“无法验证开发者”。请在终端执行一次以下命令移除下载隔离属性：

   ```bash
   xattr -cr /Applications/AI三等分.app
   ```
   > 若放在 `~/Applications`，请将路径改为 `~/Applications/AI三等分.app`。

4. 将 `AI三等分.app` 拖入程序坞（Dock）固定，或通过聚焦搜索（Spotlight）/ Raycast 启动。
5. 首次运行时按弹窗指引前往 **系统设置 → 隐私与安全性 → 辅助功能**，打开「AI三等分」的开关；授权完成后会自动立即执行排版，以后每次点击直接生效。

### 方式二：从源码编译

仅需系统自带的 Apple Command Line Tools（`xcode-select --install`），无需安装 Xcode 工程或第三方依赖。

```bash
git clone https://github.com/hongtang-me/ai-trio-tile.git
cd ai-trio-tile
./build.sh --install
```

脚本会自动编译 Universal（`arm64` + `x86_64`）二进制、生成 `.icns` 图标、校验 `Info.plist` 与签名、运行单元测试并安装到 `~/Applications/AI三等分.app`。若本机钥匙串存在 `Apple Development` 代码签名证书，`--install` 会自动为本机副本使用固定证书签名，避免后续重编译时反复重新授予辅助功能权限。

---

## 使用说明

| 操作 | 效果 |
| :--- | :--- |
| **单击 `AI三等分.app`（Dock / Spotlight）** | 自动切换 **三等分**（Codex + Gemini + Antigravity）与 **两等分**（Codex + Antigravity，隐藏 Gemini） |

### 命令行参数（可配合快捷指令 / Raycast / 脚本使用）

```bash
# 强制三等分排列
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --3

# 强制两等分排列（并隐藏 Gemini）
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --2

# 按名称关键词指定目标显示器
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --display "Studio Display"

# 输出调试日志与最终窗口坐标尺寸
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --verbose

# 运行内置单元测试（无需辅助功能权限）
/Applications/AI三等分.app/Contents/MacOS/AITrioTile --unit-test
```

---

## 权限与隐私说明

- **为何需要「辅助功能」权限**：macOS 仅允许经用户明确授权的应用通过 Accessibility API（`AXUIElement`）调整其他应用窗口位置与大小，以及在台前调度模式下模拟 `Shift + 点击` 合并窗口组。
- **隐私与网络**：纯本地原生 Swift 应用，仅调用苹果系统框架（`AppKit`、`ApplicationServices`、`CoreGraphics`），零网络请求、零统计上报、不读取任何聊天内容或用户文件。
- **商标声明**：本项目为独立开源效率工具，与 OpenAI、Google 无官方隶属或背书关系；涉及的品牌名称与图标元素归各自商标所有者所有。

---

## 卸载方式

1. 将 `AI三等分.app` 从 `/Applications`（或 `~/Applications`）与程序坞中移除。
2. 如需彻底撤销权限，可在 **系统设置 → 隐私与安全性 → 辅助功能** 中删除「AI三等分」条目。

---

## 开源协议

本项目基于 [MIT License](./LICENSE) 开源。
