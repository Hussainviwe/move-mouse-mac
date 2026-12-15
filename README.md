# MoveMouse for macOS

A lightweight, native macOS menu bar app that keeps your Mac awake and prevents idle status by subtly moving the mouse cursor at a configurable interval.

## Features

- **Menu Bar App**: Lives quietly in the macOS menu bar with no Dock icon.
- **Movement Styles**:
  - **Subtle (1 px)**: Nudges the cursor 1 px and immediately back — virtually invisible.
  - **Small Circle**: Traces a small smooth circle around the current cursor position.
  - **Gentle Hop**: Moves 12–28 px in a random direction within display bounds.
- **Configurable Interval**: `10s`, `30s`, `1m`, `2m`, or `5m` with a live countdown.
- **Pause While Active**: Automatically resets the countdown when you are typing or moving the mouse.
- **Prevent Display Sleep**: Uses macOS `IOKit` power assertions to keep the display awake while active.
- **Move Now**: Trigger an immediate cursor movement from the popover.

## Similar to Windows Move Mouse

- **Prevents idle/sleep**: Periodically moves the mouse cursor on a timer and keeps the display awake (`IOKit` power assertion).
- **Subtle or visible movement**: Supports a virtually invisible 1 px nudge-and-back (like Windows Move Mouse's stealth mode), plus Small Circle and Gentle Hop.
- **Pauses when you're active**: Automatically resets the countdown while you are typing or moving the mouse yourself.
- **Lives in the menu bar**: Runs quietly in the top-right macOS menu bar (like the Windows system tray) with no Dock icon.

## What MoveMouse Changes

| Item | Does MoveMouse change it? |
| --- | --- |
| Company documents | No |
| Personal files | No |
| Photos and videos | No |
| iCloud data | No |
| macOS system files | No |
| CrowdStrike | No |
| GlobalProtect VPN | No |
| Mouse cursor position | Yes, temporarily |
| Display sleep behaviour | Yes, temporarily |
| MoveMouse preferences | Yes, saved locally |
| Accessibility permission | Requests permission |

## Run

Double-click `MoveMouse.app` in Finder, or run from Terminal:

```bash
open "MoveMouse.app"
```

To install it in your Applications folder:

```bash
cp -R "MoveMouse.app" /Applications/
```

## Accessibility Permission

On macOS, posting HID mouse events (`CGEvent`) to reset system/app idle timers works most reliably when **MoveMouse** is allowed under:

`System Settings → Privacy & Security → Accessibility`

If permission hasn't been granted yet, the popover displays an **Allow** button to open the prompt.

## Build from Source

`MoveMouse.app` is not committed to the repository—it is generated automatically from the source code.

**Requirements:** macOS with Xcode Command Line Tools (`swiftc`). If needed, install them with `xcode-select --install`.

```bash
./build.sh
open "MoveMouse.app"
```

Running `./build.sh` compiles `Sources/MoveMouseApp.swift` with `Resources/Info.plist`, creates `MoveMouse.app` in the project folder, and ad-hoc signs it.

