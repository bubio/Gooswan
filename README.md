# Gooswan

<p align="center">
  <picture>
    <source media="(max-width: 600px) and (prefers-color-scheme: dark)" srcset="assets/readme/header-narrow-dark.svg">
    <source media="(max-width: 600px)" srcset="assets/readme/header-narrow-light.svg">
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/header-dark.svg">
    <img src="assets/readme/header-light.svg" alt="Gooswan — WonderSwan / WonderSwan Color emulator for macOS, Windows and Linux, written in Goose. A pixel swan floats on a monochrome LCD." width="880">
  </picture>
</p>

A WonderSwan / WonderSwan Color emulator for macOS, Windows and Linux, written in [Goose](https://github.com/aardappel/goose). Supports keyboard/gamepad controls, vertical games, save states, display scaling, enhanced audio, light/dark themes with accent colors and [Swan Revival Link Play](docs/user-guide.md#swan-revival-link-play).

<p align="center">
  <a href="https://github.com/bubio/Gooswan/releases/latest">
    <img src="https://img.shields.io/github/v/release/bubio/Gooswan" alt="Latest Release">
  </a>
  <a href="https://github.com/bubio/Gooswan/releases/latest">
    <img src="https://img.shields.io/github/downloads/bubio/Gooswan/total.svg" alt="Downloads">
  </a>
  <a href="https://github.com/bubio/Gooswan/actions/workflows/ci.yml">
    <img src="https://github.com/bubio/Gooswan/actions/workflows/ci.yml/badge.svg" alt="CI">
  </a>
</p>

<p align="center">
  <img src="docs/screenshot.png" alt="Gooswan running WonderBreakanoid" width="784"><br>
  <sub>Game: <a href="https://github.com/xdanieldzd/WonderBreakanoid">WonderBreakanoid</a> by xdaniel (MIT)</sub>
</p>

## Features

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/readme/features-dark.svg">
    <img src="assets/readme/features-light.svg" alt="Features: rewind (hold Backspace, about 95 seconds), fast-forward (hold Tab, 2x), 10 save-state slots per ROM, Swan Revival link play, vertical games with auto-rotate, enhanced audio and Smooth video filter" width="880">
  </picture>
</p>

- **Rewind** — hold Backspace to step back through about 95 seconds of snapshots; release to resume.
- **Fast-forward** — hold Tab (or Emu > Fast Forward 2x) to play at twice speed.
- **Save states** — ten slots per ROM, each showing its save date and time.
- **Link play** — online cable play through [Swan Revival](docs/user-guide.md#swan-revival-link-play).
- **Vertical games** — detected from the cartridge footer; the screen and pads rotate automatically.
- **Sound and picture** — enhanced 48 kHz audio, nearest/bilinear/Smooth sampling, 1–4x scaling, fullscreen, light/dark themes with accent colors, and F12 screenshots.

## Download

Download the ZIP for your system from [Releases](https://github.com/bubio/Gooswan/releases/latest) and extract it.

| Platform | Release archive |
| --- | --- |
| macOS 13.5+ (Apple Silicon) | `gooswan-<version>-macos-arm64.zip` |
| macOS 13.5+ (Intel) | `gooswan-<version>-macos-x86_64.zip` |
| Windows x64 | `gooswan-<version>-windows-x86_64.zip` |
| Linux x64 | `gooswan-<version>-linux-x86_64-{deb,rpm,appimage}.zip` |

The [user guide](docs/user-guide.md) covers installation, first launch and verifying the download. Bring your own `.ws` or `.wsc` ROM. A BIOS is optional.

## Play

Open a ROM with **File > Open ROM** or drag a `.ws`/`.wsc` file onto the window. The default keyboard controls are the arrow keys for X-pad, W/A/S/D for Y-pad, X for A, Z for B, and Enter for Start. Remap keyboard and gamepad controls in **Settings > Input**. Keep ROMs in a writable folder for cartridge saves.

See the [user guide](docs/user-guide.md#controls-and-menus) for shortcuts, display options, BIOS setup and save data.

## Build and develop

```sh
sh scripts/build.sh
./app/gooswan                 # Windows: ./app/gooswan.exe
```

The build fetches the pinned Goose compiler with bundled SDL3. The [development guide](https://github.com/bubio/Gooswan/blob/main/docs/development.md) lists prerequisites and explains the source layout. The [testing guide](https://github.com/bubio/Gooswan/blob/main/docs/testing.md) covers regression checks and accuracy. See the [packaging guide](https://github.com/bubio/Gooswan/blob/main/docs/packaging.md) to build native release ZIPs.
