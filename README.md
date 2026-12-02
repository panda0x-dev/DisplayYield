<div align="center">

<img src="assets/AppIcon-1024.png" alt="DisplayYield App Icon" width="128" height="128" />

# DisplayYield

**Yield any macOS monitor to your Windows PC in one click.**

A lightweight, 100% native macOS menu bar utility that cleanly cuts the video signal to a chosen display — letting your monitor auto-switch to a Windows PC (or console) on DisplayPort/HDMI without unplugging cables or trapping your cursor on a dark screen.

[![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B-0f172a?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/panda0x-dev/DisplayYield/releases)
[![Apple Silicon & Intel](https://img.shields.io/badge/Apple_Silicon_%26_Intel-Native_Swift-2563eb?style=for-the-badge&logo=swift&logoColor=white)](https://github.com/panda0x-dev/DisplayYield)
[![Zero Dependencies](https://img.shields.io/badge/Dependencies-Zero-10b981?style=for-the-badge)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-f59e0b?style=for-the-badge)](LICENSE)

[**Website & Interactive Demo**](https://panda0x-dev.github.io/DisplayYield/) · [**Download Latest Release**](https://github.com/panda0x-dev/DisplayYield/releases/latest) · [**How It Works**](#how-it-works)

<br />

<img src="assets/hero-showcase.jpg" alt="DisplayYield Dual Monitor Handoff" width="100%" style="border-radius: 14px;" />

</div>

---

## Why DisplayYield?

If you share one monitor between a **Mac** and a **Windows PC** (for example, Mac on HDMI/USB-C and Windows PC on DisplayPort), turning on your Windows PC won't wake that monitor while macOS is still driving an active video signal to it.

Apps that only dim brightness or paint a black overlay **don't cut the video signal**, so your monitor never auto-switches — and your cursor and windows still get lost on the darkened screen.

**DisplayYield fixes both problems at once:**
1. It cuts the real WindowServer video signal (`CGSConfigureDisplayEnabled`) to the chosen monitor.
2. macOS immediately moves your windows and cursor bounds to your remaining display(s).
3. Your monitor detects signal loss and automatically wakes on your **Windows PC's DisplayPort/HDMI input** (or switches immediately via built-in **DDC/CI**).
4. When you're done on Windows, click **Reclaim to Mac** (or press `⌃⌥⌘W`) to pull the screen straight back.

---

## Features

| Feature | Details |
| :--- | :--- |
| **True Signal Disconnect** | Cuts the hardware video output via macOS CoreGraphics/SkyLight (`CGSConfigureDisplayEnabled`) — works across USB-C, DisplayPort, HDMI, and adapters. |
| **Apple Silicon DDC/CI Input Switch** | Directly switches monitor inputs (`DP 1`, `DP 2`, `HDMI 1`, `HDMI 2`, `USB-C`) via `IOAVServiceWriteI2C` (VCP `0x60`), plus a one-click **Switch Input & Yield** combo. |
| **Identical Dual-Monitor Ready** | Uses hardware display UUIDs, spatial position tags (`Left`, `Right · Main`), refresh rate, transport type, custom display nicknames, and a floating **Identify HUD** overlay so identical monitors (e.g. dual MSI MAG272CQR) are never confused. |
| **Zero-Permission Global Hotkeys** | Built on Carbon Event Manager — `⌃⌥⌘W` toggles your starred display and `⌃⌥⌘R` restores all displays with **no Accessibility permission prompt**. |
| **Safety Guard Built-In** | Prevents disabling your last active display, remembers yielded monitors even if they drop off the online list, and optionally restores all monitors automatically on quit. |
| **Featherweight Native SwiftUI** | Pure Swift + SwiftUI + AppKit with **zero third-party dependencies** and native Launch at Login (`SMAppService`). |

---

## Installation

### Option 1 — Download Pre-Built App (Recommended)

1. Download the latest `.dmg` or `.zip` from [**GitHub Releases**](https://github.com/panda0x-dev/DisplayYield/releases/latest).
2. Drag **`DisplayYield.app`** into your `/Applications` folder.
3. Because DisplayYield is an open-source ad-hoc signed build, if macOS Gatekeeper warns on first launch, either **Right-click → Open** or run:
   ```bash
   xattr -cr /Applications/DisplayYield.app
   open /Applications/DisplayYield.app
   ```

### Option 2 — Build from Source

Requires only macOS 13+ and Apple Command Line Tools (full Xcode is **not** required):

```bash
git clone https://github.com/panda0x-dev/DisplayYield.git
cd DisplayYield
./scripts/build-app.sh
cp -R dist/DisplayYield.app /Applications/
open /Applications/DisplayYield.app
```

---

## Monitor Setup Tip

For seamless automatic switching when macOS cuts the video signal:
- Open your monitor's on-screen menu (OSD) and enable **Auto Input Switch / Auto Scan**.
- Alternatively, on Apple Silicon Macs whose monitor supports **DDC/CI**, enable **DDC/CI** in the monitor OSD and use **Input → Switch to DisplayPort 1 & Yield** directly from DisplayYield.

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌃ ⌥ ⌘ W` | **Yield / Reclaim** your starred target display (click the ⭐ icon on any monitor card to choose it) |
| `⌃ ⌥ ⌘ R` | **Restore All** yielded displays immediately back to macOS |
| **Right-click** menu bar icon | Quick context menu for instant toggle, restore, or display identification |

---

## How It Works

```mermaid
flowchart LR
    A[Click 'Yield to PC'<br/>or press ⌃⌥⌘W] --> B{DDC Switch<br/>requested?}
    B -- Yes --> C[IOAVServiceWriteI2C<br/>VCP 0x60 → DP/HDMI]
    C --> D[CGSConfigureDisplayEnabled<br/>enabled = false]
    B -- No --> D
    D --> E[macOS cuts video signal<br/>& moves windows to active screen]
    E --> F[Monitor detects no signal<br/>& auto-switches to Windows PC]
```

### Project Structure

```text
DisplayYield/
├── Package.swift                                  # Zero-dependency Swift package
├── Resources/Info.plist                           # Menu bar agent bundle metadata (LSUIElement)
├── scripts/build-app.sh                           # Release compiler + .app / .zip / .dmg packager
├── docs/                                          # GitHub Pages interactive showcase site
└── Sources/DisplayYield/
    ├── DisplayYieldApp.swift                      # NSStatusItem + NSPopover lifecycle
    ├── Models/DisplayDevice.swift                 # Display & DDCInputSource models
    ├── Services/
    │   ├── CoreDisplayBridge.swift                # CGSConfigureDisplayEnabled + CoreDisplay metadata
    │   ├── DDCController.swift                    # Apple Silicon IOAVService I2C DDC/CI engine
    │   ├── DisplayManager.swift                   # State, safety guard, UUID caching, Launch at Login
    │   └── HotkeyManager.swift                    # Carbon global hotkeys (⌃⌥⌘W, ⌃⌥⌘R)
    └── UI/
        ├── MenuBarPopoverView.swift               # Native SwiftUI menu bar popover
        └── IdentifyOverlayController.swift        # Floating translucent Identify HUD panels
```

---

## License

Released under the [MIT License](LICENSE). Built by [Anıl Şahin](https://github.com/panda0x-dev).
