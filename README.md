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

## Rebuild from Source

```bash
./build.sh
```

