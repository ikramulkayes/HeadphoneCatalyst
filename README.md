# Headphone Catalyst

AirPods-style controls for non-Apple headphones on macOS: switch noise control, EQ and other
settings from the menu bar or an app window, without reaching for your phone.

Currently supports the **CMF Headphone Pro** (Nothing protocol). Soundcore Space One support is planned.

## Features

- **Menu bar panel + app window**: opens as a window from Finder / Launchpad / Spotlight, and lives in the menu bar after you close it.
- **Noise control**: Off, Transparency, Adaptive, Noise Cancellation (Low / Mid / High).
- **Equalizer**: the same presets as the Nothing X app (Dirac Opteo, Pop, Rock, Classical, Electronic, Enhance Vocals, Custom),
  with Bass / Mid / Treble sliders (-6 to +6 dB) for Custom.
- **Energy Slider**: choose whether the physical slider on the left ear cup tunes Bass or Treble
  (the CMF Headphone Pro has no separate Bluetooth bass-boost setting; bass is boosted with this slider).
- **Low Latency** mode.
- **Battery and firmware** shown live; changes made with the headphone's own buttons show up in the app.
- **Music / Call mode**: when macOS uses a Bluetooth headphone's mic, the headphone drops to low-quality
  "call" audio and music sounds muffled. *Music* mode (the default each time headphones connect) keeps the Mac on its
  built-in mic so audio stays high quality; *Call* mode switches to the headphone mic. This works with any Bluetooth headphone.
- **Open at Login** option.
- Reconnects automatically when the headphones turn back on.

## Build & install

Requires macOS 14+ and the Xcode command line tools (`xcode-select --install`).

```bash
./build.sh            # builds "Headphone Catalyst.app" in this folder
./build.sh --install  # builds and copies it to /Applications
```

On first launch macOS asks for Bluetooth permission. Click Allow.

## Project layout

| Path | What it is |
|---|---|
| `Sources/NothingProtocol.swift` | Packet format, CRC, command and mode codes for Nothing / CMF devices |
| `Sources/HeadphoneModel.swift` | Bluetooth RFCOMM connection, request queue, state parsing, auto-reconnect |
| `Sources/AudioRouter.swift` | Music / Call mode: switches the Mac's default input with CoreAudio |
| `Sources/App.swift` | SwiftUI menu bar panel |
| `Sources/AppDelegate.swift` | App window when opened from Finder; menu-bar-only when launched at login |
| `cli/` | `cmfctl`, a command-line test tool (`./cli/build.sh`, then `./cli/run.sh status`; `./cli/run.sh raw C050` sends any command) |
| `tools/make_icon.swift` | Generates the app icon |
| `tools/micnow.swift` | Prints the Mac's input devices and current default mic |

## Known issues

- On the CMF Headphone Pro, ANC **Low** has been reported back by the headphone as **Adaptive**.
- A call app set to a specific headphone mic (instead of "Same as System") can still pull the headphones into call quality.

## Roadmap

- [ ] Soundcore Space One support (protocol from OpenSCQ30)
- [ ] Multi-device support: detect the connected model and show only its features
- [ ] macOS widget (Notification Center / desktop)
- [ ] Windows tray app sharing the protocol logic

## Credits

The Nothing / CMF protocol details come from community reverse-engineering work:
[BudsLink](https://github.com/maniacx/BudsLink) and
[Bluetooth-Battery-Meter](https://github.com/maniacx/Bluetooth-Battery-Meter) by maniacx,
[ear-web](https://github.com/radiance-project/ear-web) by radiance-project, and
[earctl](https://github.com/DaanHessen/earctl) by DaanHessen.

Not affiliated with Nothing, CMF or Anker/Soundcore.

## License

GPL-3.0. See [LICENSE](LICENSE).
