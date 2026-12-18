# SidecarGuard

By [V1Y0h](https://github.com/V1Y0h).

[中文](#中文说明) | [English](#english)

---

## 中文说明

**SidecarGuard** 是一款极轻量的 macOS 原生菜单栏工具，专门解决 **Mac + iPad Pro 随航（Sidecar）** 运行 **CLIP STUDIO PAINT（CSP）** 时偶发出现的**「假性卡死」**问题（画布/按钮/保存全无响应，但软件本身并未崩溃）。

### 为什么会出现假性卡死？（根因分析）

通过实时采样卡死状态下的 CSP 主线程堆栈，可以定位到非常明确的调用链：

```text
-[NSWindow(NSEventRouting) _reallySendEvent:isDelayedEvent:]
  -> _routeRightMouseDownEvent (AppKit)
    -> CLIP STUDIO PAINT 内部右键追踪循环 (nextEventMatchingMask:untilDate:inMode:dequeue:)
```

结合 Apple 的 Sidecar 触控模拟机制，完整触发链路如下：
1. 在 iPad 随航上，**手掌/手指长按屏幕**会被 macOS 翻译为 `rightMouseDown` → `rightMouseUp`；
2. 绘图过程中一旦误触触发了 `rightMouseDown`，紧接着 Apple Pencil 落笔触发防误触（Palm Rejection）掐断触控流，导致 **`rightMouseUp` 事件丢失**；
3. CSP 默认将右键长按绑定为「临时切换吸管」，因此主线程一直停在等待 `rightMouseUp` 的同步事件循环里，表现为彻底假死（此时如果去点顶部菜单栏保存，还会叠一层 `NSMenuTrackingSession` 循环）。

### SidecarGuard 如何解决？

SidecarGuard 使用 macOS 原生只读 `CGEventTap`（`.listenOnly`，不拦截也不延迟正常笔迹），在后台静默监测：
- **自动无感修复**：当检测到 CSP 收到了 `rightMouseDown` 却迟迟未收到 `rightMouseUp`，且此时你已经再次落笔（`leftMouseDown` / `leftMouseDragged`）、移动指针（`mouseMoved`）或静止超时且物理右键并未按下时，毫秒级自动补发一个底层 `rightMouseUp` 事件，瞬间解除卡死。
- **一键手动急救**：支持菜单栏点击或全局快捷键 `⌃⌥⌘U`（Control + Option + Command + U），自动补发 `Esc` + `rightMouseUp`，即使已经误点菜单栏也能一键解开，保住未保存的画稿。
- **极简低耗**：纯 Swift + AppKit / CoreGraphics，零第三方依赖，常驻内存极低，支持开机自启。

### 构建与使用

要求：**macOS 13.0+**，已安装 Xcode Command Line Tools（`swiftc`）。

也可以直接到 [Releases](https://github.com/V1Y0h/SidecarGuard/releases) 下载预编译版本（Apple Silicon / arm64，ad-hoc 签名，首次打开可能需要在「系统设置 → 隐私与安全性」中允许）。

```bash
chmod +x scripts/build_app.sh
./scripts/build_app.sh
open dist/SidecarGuard.app
```

首次启动时：
1. 在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 **SidecarGuard**（`CGEventTap` 监听与补发鼠标事件所必需，本工具完全开源、无联网）。
2. 勾选完成后，顶部菜单栏图标会自动变为盾牌对勾，表示已开始保护 CLIP STUDIO PAINT。
3. 可将 `dist/SidecarGuard.app` 拖入 `/Applications`（应用程序）文件夹，并在菜单栏中开启「开机自动启动」。

---

## English

**SidecarGuard** is a lightweight, zero-dependency native macOS menu bar utility that prevents and fixes the **"pseudo-freeze" (unresponsive canvas / unable to save)** bug when using **Clip Studio Paint (CSP)** with **iPad Pro Sidecar** (both wired USB-C and wireless).

### Root Cause

Sampling a frozen Clip Studio Paint process reveals that the app has **not** crashed—its main thread is stuck inside a synchronous event-tracking loop initiated by `_routeRightMouseDownEvent`:

1. macOS Sidecar translates a stationary finger/palm long-press on the iPad into `rightMouseDown` → `rightMouseUp`.
2. When Apple Pencil palm rejection interrupts that touch mid-gesture, Sidecar can **drop the matching `rightMouseUp` event**.
3. CSP (which binds right-click-and-hold to temporary Eyedropper by default) remains trapped in `nextEventMatchingMask:` waiting forever for `rightMouseUp`.

### Features

- **Automatic Recovery**: Uses a passive `.listenOnly` `CGEventTap` (never delays or alters drawing strokes) to detect dropped `rightMouseUp` events and immediately inject a synthetic `rightMouseUp`.
- **Emergency Rescue Hotkey (`⌃⌥⌘U`)**: Sends `Esc` (to exit any stacked menu bar tracking loop) followed by `rightMouseUp` so you can immediately save your unsaved canvas.
- **Minimal & Native**: Pure Swift, zero external dependencies, menu-bar-only (`LSUIElement`), supports Launch at Login (`SMAppService`).

### Build & Run

Requires **macOS 13.0+** and Xcode Command Line Tools. A prebuilt Apple Silicon (arm64) build is available on [Releases](https://github.com/V1Y0h/SidecarGuard/releases) (ad-hoc signed; allow it in System Settings → Privacy & Security on first launch).

```bash
chmod +x scripts/build_app.sh
./scripts/build_app.sh
open dist/SidecarGuard.app
```

Grant **Accessibility** permission when prompted (`System Settings → Privacy & Security → Accessibility`), and SidecarGuard will start automatically.

## License

MIT License.
