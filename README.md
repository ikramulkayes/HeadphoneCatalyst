# Headphone Catalyst

AirPods-style controls for non-Apple headphones on **macOS and Windows**: switch noise control, EQ and other
settings from the menu bar or an app window, without reaching for your phone.

## Supported headphones

| Brand | Models | Status |
|---|---|---|
| CMF | Headphone Pro | ✅ Tested on a real device |
| Nothing / CMF | Headphone (1), Headphone (a), Ear, Ear (3), Ear (3a), Ear (a), Ear (2), ear (1), Ear (open), Ear (Stick), Neckband Pro, Buds Pro, CMF Buds, Buds 2, Buds 2a, Buds 2 Plus, Buds Pro 2, Buds Neo | ⚠️ From community docs, untested |
| Soundcore | Space One (A3035) | ✅ Connects and reads state; noise modes and EQ presets confirmed on a real device |
| realme | Buds T300 | ⚠️ Battery, firmware and current settings confirmed; changing noise mode / EQ untested |
| realme | Buds Air 7, Air 7 Pro, Air 8, Wireless 3, Wireless 5 ANC | ⚠️ From BudsLink, untested |
| Any other Bluetooth headphone | – | Music / Call mode only |

The app picks a driver from the connected device's name and shows only the controls that model has.
Other `Nothing …` / `CMF …` devices get a generic Nothing profile.

## Features

- **Headphones list**: every paired headphone with its status and battery, most recently used first.
  Connect switches to it (disconnecting the current one), Disconnect, and Control picks which connected headphone
  the settings apply to.
- **Menu bar panel + app window**: opens as a window from Finder / Launchpad / Spotlight, and lives in the menu bar after you close it.
- **Noise control**: Off, Transparency, Adaptive, Noise Cancellation with the model's strength levels.
- **Equalizer**: each model's own presets (as in Nothing X / the Soundcore app) and a Custom EQ with sliders
  (Bass / Mid / Treble on Nothing, 8 bands on Soundcore).
- **Bass Enhance** on Nothing models that support it.
- **Energy Slider**: choose whether the physical slider on the left ear cup tunes Bass or Treble
  (the CMF Headphone Pro has no separate Bluetooth bass-boost setting; bass is boosted with this slider).
- **Low Latency** mode.
- **Battery and firmware** shown live (battery uses macOS's finer reading when available); changes made with the headphone's own buttons show up in the app.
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

## Windows

A native Windows tray app lives in [`windows/`](windows/) (C# / .NET 9, WPF with the Windows 11 look).
It shares the protocol drivers' logic and test packets with the Mac app.

- **Download:** the latest build is attached to each run of the
  [Build workflow](../../actions/workflows/build.yml) as `HeadphoneCatalyst-Windows-x64`
  (a single `HeadphoneCatalyst.exe`, no .NET install needed).
- **Use:** click the tray icon to open the panel; "Start with Windows" keeps it in the tray.
- **Music / Call mode:** Windows shows a Bluetooth headset as "Headphones" (stereo) and "Headset"
  (hands-free, call quality). Music mode keeps both the default mic and the default speaker off the
  "Headset" device; Call mode makes the headset's mic the default.
- **Differences from the Mac app:** connecting / disconnecting headphones is done in Windows'
  Bluetooth settings (the panel links there); the list shows status, battery and lets you pick which
  connected headphone to control.
- **Status:** builds and protocol tests run on Windows in CI; the app has not yet been tried on a real
  Windows PC with headphones.

Build it yourself (Windows, .NET 9 SDK):

```powershell
dotnet test windows/Core.Tests
dotnet publish windows/App -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -o out
```

## Project layout

| Path | What it is |
|---|---|
| `Sources/Driver.swift` | Driver interface, capabilities and state shared by all brands |
| `Sources/NothingDriver.swift` | Nothing / CMF protocol and per-model feature table |
| `Sources/RealmeDriver.swift` | realme (OPPO/OnePlus) protocol: noise mode, EQ presets, battery |
| `Sources/SoundcoreDriver.swift` | Soundcore protocol (Space One), incl. the EQ "DRC" transform |
| `Sources/DeviceList.swift` | Paired headphones list: connect / disconnect / switch, last-used order |
| `Sources/HeadphoneModel.swift` | Picks a driver, Bluetooth RFCOMM connection, request queue, auto-reconnect |
| `Sources/AudioRouter.swift` | Music / Call mode: switches the Mac's default input with CoreAudio |
| `Sources/App.swift` | SwiftUI menu bar panel |
| `Sources/AppDelegate.swift` | App window when opened from Finder; menu-bar-only when launched at login |
| `cli/` | `cmfctl`, a command-line test tool (`./cli/build.sh`, then `./cli/run.sh status`; `./cli/run.sh raw C050` sends any command) |
| `windows/Core/` | C# port of the drivers (Nothing/CMF, Soundcore, realme) |
| `windows/Core.Tests/` | C# protocol tests (same packets as `tests/`) |
| `windows/App/` | Windows tray app: Bluetooth (WinRT RFCOMM), panel, Music/Call mode |
| `tests/` | Protocol tests against known-good packets (`./tests/run.sh`) |
| `tools/make_icon.swift` | Generates the app icon |
| `tools/micnow.swift` | Prints the Mac's input devices and current default mic |

## Known issues

- On the CMF Headphone Pro, ANC **Low** has been reported back by the headphone as **Adaptive**.
- A call app set to a specific headphone mic (instead of "Same as System") can still pull the headphones into call quality.

## Roadmap

- [x] Multi-device support: detect the connected model and show only its features
- [ ] Test Soundcore Space One on a real device; add Space One Pro and other Soundcore models
- [ ] macOS widget (Notification Center / desktop)
- [x] Windows tray app (C#) — needs testing on a real PC
- [ ] Windows: connect / disconnect from the app

## Credits

The Nothing / CMF protocol details come from community reverse-engineering work:
[BudsLink](https://github.com/maniacx/BudsLink) and
[Bluetooth-Battery-Meter](https://github.com/maniacx/Bluetooth-Battery-Meter) by maniacx,
[ear-web](https://github.com/radiance-project/ear-web) by radiance-project, and
[earctl](https://github.com/DaanHessen/earctl) by DaanHessen.
The Soundcore protocol comes from [OpenSCQ30](https://github.com/Oppzippy/OpenSCQ30) by Oppzippy.

Not affiliated with Nothing, CMF or Anker/Soundcore.

## License

GPL-3.0. See [LICENSE](LICENSE).
