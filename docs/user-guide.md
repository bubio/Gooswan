# User guide

[Back to README](../README.md)

## Install and launch

Choose your platform's ZIP from [Releases](https://github.com/bubio/Gooswan/releases/latest) and extract it. Replace `<version>` in the commands with the downloaded version.

| Package | Install or launch |
| --- | --- |
| macOS | Move `Gooswan/Gooswan.app` to Applications and open it. |
| Windows | Open `Gooswan/Gooswan.exe`. |
| Linux deb | Run `sudo apt install ./Gooswan/gooswan_<version>_amd64.deb`. |
| Linux rpm | Run `sudo dnf install ./Gooswan/gooswan-<version>-1.x86_64.rpm`. |
| Linux AppImage | Run `chmod +x Gooswan/Gooswan.AppImage`, then open it. If FUSE is unavailable, run `APPIMAGE_EXTRACT_AND_RUN=1 ./Gooswan/Gooswan.AppImage`. |

The deb and rpm packages install a desktop entry and the `gooswan` command. Use `sudo apt remove gooswan` or `sudo dnf remove gooswan` to uninstall. The app embeds SDL3, the Nikumaru font and the window icon. Keep the license documents when redistributing.

Linux needs a working desktop session and a Vulkan-capable graphics driver. Builds use Ubuntu 22.04's glibc 2.35 baseline. CI checks deb on Ubuntu 22.04 / Debian 12, rpm on Fedora 43, and AppImage on Ubuntu 22.04 / Fedora 43. AppImage uses the system window/audio libraries and driver. The deb and rpm packages declare runtime library dependencies.

The macOS app is ad-hoc signed but not notarized. If Gatekeeper blocks a download you trust, run the following command.

```bash
xattr -dr com.apple.quarantine /Applications/Gooswan.app
```

### Verify the release ZIPs

Place the six ZIPs alongside the release's `SHA256SUMS` file. Run `sha256sum --check SHA256SUMS` on Linux or `shasum -a 256 --check SHA256SUMS` on macOS.

## Open a game

ROMs and BIOS images are not distributed. Open your `.ws` or `.wsc` ROM from **File > Open ROM**, or drag and drop the file onto the window. Direct cartridge boot runs without a BIOS. The source build also accepts a ROM path in the terminal. **File > Open Recent...** lists the last ten ROMs with a thumbnail of the last frame shown for each (captured when you switch ROMs, reset, or quit, in display orientation, so vertical games appear rotated); ROMs opened before thumbnails existed show a placeholder until they are played and left again. **Clear History** in that dialog also deletes the stored thumbnails, which live as small raw files under `thumbnails/` in the configuration directory, keyed by the ROM's full-path hash like save data.

```bash
./app/gooswan                     # open a ROM from File > Open ROM
./app/gooswan path/to/game.wsc
./app/gooswan --help              # show CLI usage (-h also works), then exit
```

## Controls and menus

### Default controls

- Arrow keys = X-pad
- `W A S D` = Y-pad
- `X` = A, `Z` = B
- `Enter` = Start
- Gamepad: D-pad = X-pad, South = B, East = A, Start = Start
- `Esc` = close Settings, About, Recent ROMs or Link Play, or leave fullscreen

The File / Emu / View menus expose ROM history, save/load state, settings, pause/reset, 1–4x window scales, fullscreen, left/right rotation, nearest/bilinear/smooth sampling, and the status-bar volume slider (click the speaker icon to mute). **Settings > A/V** holds the video filter, enhanced audio and appearance. The **Smooth** filter uses Catmull-Rom interpolation: letters and edges stay crisp and visibly sharper than bilinear, without the corner-rounding of pixel-art scalers that changes how text looks. Enhanced audio (on by default) runs the sound core at 48 kHz, averages each sample under a window blended between a plain average and a triangular one, integrates HyperVoice, removes the DC offset, soft-clips peaks, and resamples with a band-limited filter, which reduces aliasing in fast waveforms and PCM voice; turn it off for Swanium-identical 24 kHz point samples. The game image retains its aspect ratio. Keyboard and gamepad buttons can be rebound in **Settings > Input**. Press Escape to cancel capture. Ctrl+O/S/L/P/R opens a ROM, saves/loads state, pauses, or resets. Ctrl+1–4 sets the window scale, and Ctrl+Up/Left/Right sets normal, left or right rotation. Hold Backspace to rewind: Gooswan keeps about 95 seconds of snapshots in memory, steps back at about twice play speed while the key is held, and resumes from where you release it. Rewind is unavailable during Swan Revival Link Play, and loading a ROM, resetting, or loading a state clears the history. Hold Tab to fast-forward at twice play speed (audio is muted while fast-forwarding), or toggle it with Emu > Fast Forward 2x; it is also unavailable during link play, and loading a ROM turns the toggle off. Gooswan also keeps resume data for each game: quitting or switching ROMs saves where you are, launching Gooswan reopens the last game in the state it was quit in, and opening any other game again picks up from where you left it. Naming a ROM on the command line opens that ROM instead of the last one. **Reset** starts from the beginning, **Emu > Start Fresh** also deletes the resume data, and **Settings > ROM > Resume where you left off** turns the feature off. Resume is unavailable during link play, and damaged resume data is discarded so the game starts fresh. Ctrl+, opens settings, Ctrl+Q quits, and F11 toggles fullscreen. Command also works in place of Ctrl on macOS.

The status bar shows the ROM name, its state (paused / stopped), the model (Mono, Color, or Crystal when booted through the SwanCrystal BIOS), and FPS.

F12 (or File > Save Screenshot) saves the current frame as a PNG under a `gooswan` folder in your Pictures folder (resolved through SDL, so a relocated Pictures folder is honoured; if SDL cannot provide it, shots go to a `screenshots` folder in the configuration directory), named after the ROM and the local date and time. The shot is the raw frame in display orientation (vertical games are saved rotated) at the current integer window scale with nearest-neighbour pixels; the bilinear/smooth filters are not baked in.

### Appearance

**Settings > A/V > Theme** selects System, Light or Dark (default Dark) and one of five accent colors (blue, yellow, red, indigo, pink).

Vertical games are detected from the cartridge footer and rotate the screen automatically. By default, the pads rotate with the screen (`rotate_input_with_screen` in settings).

## Swan Revival Link Play

1. On each player's computer, sign in on the [Swan Revival account page](https://swanrevival.com/account/), set a player name and generate a one-time device code. In Gooswan, open **Emu > Link Play**. If it shows **Account not linked**, enter the code under **One-time device code** and select **Link account**. **Account linked** stays visible after you close and reopen the dialog. MesenCE players can link their account from **Settings > WonderSwan > WonderGate**.
2. Open the same game on both computers. Create a room for it in the [Swan Revival lobby](https://swanrevival.com/link-play/) and share the room code with the other player.
3. In Gooswan, enter the room code under **Emu > Link Play** and select **Join**. In MesenCE with RevivalGate release 7 or later, use **Tools > Link play (WonderSwan)**. Joining restarts the game with the cable attached.
4. Once both players have joined, select **Ready** in each emulator's link dialog. When the cable connects, return to the game and start its communication mode. For **GUNPEY**, connect the cable before advancing from the opening demo to the title screen so **2PLAYER** appears.

Use **Leave or cancel** to disconnect. Resetting or opening a recent game leaves the room. Leave the room before pausing or opening the ROM picker. Save states are unavailable while the cable is attached. On Windows, keep `gooswan-link.exe` beside `Gooswan.exe` when moving the application. The Swan Revival device token is stored separately from settings in the configuration directory.

## Save data

Cartridge and console data are written on ROM or BIOS switches, reset and normal exit. A crash or forced quit can lose changes made since the last write. Save data lives in the configuration directory (below), keyed by the ROM's full-path hash, so ROM folders stay clean and same-name ROMs in different folders do not collide.

| File in `saves/` | Contents |
| --- | --- |
| `<hash>.sav` | Cartridge SRAM |
| `<hash>.eep` | Cartridge EEPROM |
| `<hash>.iep` | Internal console EEPROM for direct boot, also written as a compatibility copy in BIOS mode |
| `<hash>.rtc` | Clock registers for cartridges with an RTC |

Files written next to the ROM by older versions (`<rom>.sav` and friends) are still read when `saves/` has none yet; the next write goes to `saves/` and the old file is left untouched.

Save states use ten slots per ROM path under `states/` in the configuration directory (**File > Save State...** / **Load State...**, or Ctrl+S / Ctrl+L, then pick a slot; each slot shows its save date and time; opening the picker pauses emulation like **Pause** does; saving, loading or closing it yourself resumes (unless emulation was already paused before it opened), **Resume** while it is open takes effect, and shrinking the window below x2 closes it without resuming). To skip the picker, **Ctrl+Shift+digit** saves directly to that slot and **Ctrl+Alt+digit** loads directly from it, with **0** meaning slot 10 (on macOS, Cmd counts as Ctrl and Alt is the Option key). Slot 1 keeps the original `<hash>.state` name; slots 2-10 are `<hash>.<slot>.state`. A state contains CPU, RAM, peripherals, timing, framebuffer and BIOS overlay data, with checks for version, ROM identity and integrity. The current format is version 2. Version 1 and Swanium states are incompatible. Ordinary cartridge saves remain compatible.

## Settings and BIOS

Settings are stored as **`settings.toml`** in the application configuration directory shown below.

- macOS: `~/Library/Application Support/gooswan/`
- Linux: `$XDG_CONFIG_HOME/gooswan/` (default `~/.config/gooswan/`)
- Windows: `%APPDATA%/gooswan/`

`GOOSWAN_CONFIG_DIR` overrides this directory for portable setups and tests. Changes are saved atomically. Missing settings use defaults. If the TOML syntax is invalid, the app preserves the file and disables settings writes until you repair it and restart. The app ignores unknown keys and uses the default binding for invalid key names. Settings are independent of Swanium.

```toml
scale = 3
volume = 100
fullscreen = false
rotation = 0 # 0=normal, 1=right, 2=left; opening a ROM follows its orientation flag
filter = 0 # 0=nearest, 1=bilinear, 2=smooth (Catmull-Rom); the old bilinear key is still read
enhanced_audio = true
theme = 2 # 0=system, 1=light, 2=dark
accent = 0 # 0=blue, 1=yellow, 2=red, 3=indigo, 4=pink
rotate_input_with_screen = true
bios = 0 # 0=direct, 1=WonderSwan, 2=WonderSwan Color, 3=SwanCrystal
recent_files = []

[keyboard]
A = "X"
B = "Z"

[gamepad]
A = 1 # SDL East
B = 0 # SDL South; -1 means unbound
```

Place user-supplied BIOS images in the configuration directory's `bios/` folder as `ws_irom.bin`, `wsc_irom.bin`, or `wc_irom.bin`. **Settings > ROM** selects the BIOS used on the next load or reset. A missing BIOS falls back to direct cartridge boot with a message. **Emu > BIOS Settings** boots the selected BIOS without a cartridge and briefly holds Start to open its setup screen. **Reset** while running without a cartridge boots the BIOS normally, without holding Start.

BIOS-mode internal EEPROM is saved atomically beside the BIOS as `bios/ws_irom.iep`, `bios/wsc_irom.iep`, or `bios/wc_irom.iep`. Personal data such as the name and birthday survives BIOS-only resets, ROM changes and application restarts. Each BIOS has its own console data, shared with cartridge sessions booted through that BIOS. Existing ROM-local `.iep` files are imported when the console save is absent. Direct boot uses the per-ROM copy under `saves/` (importing a ROM-local file once, as above). Unreadable or damaged console EEPROM files stop the requested boot without replacing the current machine.
