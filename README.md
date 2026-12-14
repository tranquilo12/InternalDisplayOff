# InternalDisplayOff

A macOS menu bar utility that disables and re-enables a MacBook's built-in display while external monitors are attached, keeping the built-in keyboard, Touch ID, trackpad, and speakers active without closing the lid.

<p align="center">
  <img src="./Screenshot/menubar-light.png" alt="InternalDisplayOff in Light Mode" width="360" />
  &nbsp;&nbsp;
  <img src="./Screenshot/menubar-dark.png" alt="InternalDisplayOff in Dark Mode" width="360" />
</p>

## Capabilities

- **Spatial display map:** Mirrors your real-world display layout with live resolution, refresh rate, and diagonal size on hover. Single-click displays to stage changes, double-click to solo a display, or right-click for direct actions.
- **One-click built-in toggle:** Primary toggle button inside the popover, `Option + Click` on the menu bar icon for immediate toggling, and `Right-click` for a native menu with display scenes.
- **Customizable global shortcut:** Defaults to `⌃⌘D` and can be rebound in Settings.
- **External display brightness:** Inline brightness sliders in the popover plus `F1`/`F2` key rerouting when the built-in display is off. Supports Apple/USB-C monitors via `DisplayServices` and third-party monitors via VESA DDC/CI over Apple Silicon `IOAVService`, with a floating brightness OSD.
- **Display scenes:** Built-in scenes (*All Displays*, *External Only*, *Focus [size]*, *Built-in Only*) alongside custom saved scenes with inline creation, renaming, and deletion.
- **Automation:** Optional Launch at Login, Auto Mode (disables the built-in display after a configurable 1s, 2s, or 4s delay when an external monitor connects), and sleep/wake state persistence.
- **Safety recovery:** Refuses to turn off the last active display, persists disabled external display IDs across crashes, backs up the built-in display ID to `~/.internal_display_backup_id`, and restores all displays automatically on unplug or quit.

## Requirements

- macOS 14.0 (Sonoma) or later (uses native Liquid Glass views on macOS 26+)
- Xcode 16+ / Swift 6 toolchain
- At least one external display connected to turn off the built-in screen

## Build & Test

```bash
# Run unit tests
swift test

# Build app bundle (pass --test to run tests first)
./build.sh

# Launch
open build/InternalDisplayOff.app

# Install to Applications
cp -r build/InternalDisplayOff.app /Applications/
```

You can also open `InternalDisplayOff.xcodeproj` in Xcode and build the `InternalDisplayOff` scheme directly.

## Permissions

| Permission | Used For |
| --- | --- |
| **Accessibility** | Rerouting `F1`/`F2` brightness keys via `CGEventTap` when the built-in display is off |

Settings shows the live Accessibility status with a link to **System Settings -> Privacy & Security -> Accessibility**. Once granted, key monitoring activates without restarting the app.

To keep Accessibility permissions intact across local rebuilds, create a self-signed code signing certificate named `InternalDisplayOff Dev` in Keychain Access, or pass `SIGN_IDENTITY="Your Certificate" ./build.sh`.

## Controls

| Input | Action |
| --- | --- |
| `⌃⌘D` (customizable) | Toggle built-in display on/off |
| Left-click menu bar icon | Open control panel |
| `⌥` + Left-click menu bar icon | Toggle built-in display immediately |
| Right-click menu bar icon | Open quick-actions and Scenes menu |
| Click display in map | Stage enable/disable change |
| Double-click display in map | Solo display immediately |
| `F1` / `F2` | Adjust external display brightness (when built-in is off and rerouting is enabled) |

## Technical Notes

- Display toggling uses SkyLight's `SLSConfigureDisplayEnabled` (falling back to `CGSConfigureDisplayEnabled`) inside CoreGraphics display configuration transactions. Because these are private APIs, the app is not Mac App Store compatible.
- The safety monitor only runs while the built-in display is turned off, and the popover tears down its SwiftUI hosting controller on close to keep idle CPU usage near zero.
- Project layout:
  - `Sources/App/`: application entry point, status bar icon, quick menu, popover lifecycle
  - `Sources/Models/`: display state, spatial layout calculation, hotkey bindings, preferences
  - `Sources/Services/`: display bridge and manager, scene manager, launch item service, DDC/DisplayServices brightness controller, Carbon/CGEventTap hotkey manager
  - `Sources/UI/`: popover views, spatial map, brightness sliders, scene bar, settings, floating HUD
  - `Tests/InternalDisplayOffTests/`: Swift Testing unit suite covering state transitions, origin shifts, spatial layout, scenes, DDC/CI framing, and media key parsing

## Credits

Originally based on [RonaldPark89/InternalDisplayOff](https://github.com/RonaldPark89/InternalDisplayOff).
