# Jabra Evolve Mute Button Remapper for macOS

[![License: AGPL v3](https://img.shields.io/badge/License-AGPL_v3-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/saiftheboss7/jabra-evolve-mute-button-remapper-macos)](https://github.com/saiftheboss7/jabra-evolve-mute-button-remapper-macos/releases/latest)
![Platform](https://img.shields.io/badge/macOS-13%2B%20universal-black)
![Language](https://img.shields.io/badge/Swift-native-orange)

**Remap the mute button on your Jabra Evolve / Evolve2 headset to mute your Mac's microphone system-wide, and control Apple Music with the multifunction button.** A tiny, native, open-source macOS menu bar app (the app itself is called "Jabra Mic Mute"); no drivers, no Jabra Direct, no Electron.

If you've searched for "Jabra mute button not working on Mac", "mute microphone from headset macOS", "Jabra Evolve2 mute sync", or "remap Jabra headset buttons on Mac", this is the fix. Outside of softphones like Microsoft Teams or Zoom, the mute button on Jabra USB headsets does nothing on macOS. This app makes it work everywhere: Google Meet, Slack huddles, FaceTime, Discord, OBS, or any app using the microphone.

![Mute overlay shown on every toggle](assets/mute-hud.png)

## Features

- **System-wide microphone mute/unmute** from the headset's mute button, applied to the Mac's default audio input device via CoreAudio (works for any headset or mic selected as input)
- **On-screen mute indicator**: a volume-bezel-style overlay (HUD) appears on every toggle, plus a menu bar icon that turns into a red badge with a slashed mic while muted
- **Headset LED sync**: the headset's own busy/mute light matches the real microphone state
- **Music control**: the middle (multifunction) button launches Apple Music, and toggles play/pause when Music is already running (controls the Apple Music app specifically, not Spotify or browser audio)
- **Menu bar control**: mute/unmute by click, current input device, headset connection status, "Start at Login"
- Native Swift, a single universal binary well under 1 MB, negligible CPU while idle, sleep/wake safe

## Requirements

- macOS 13 Ventura or later
- Apple Silicon or Intel (the release binary is universal)
- A Jabra headset connected over USB

## Supported Jabra headsets

Tested on the **Jabra Evolve2 30 SE** (USB-C). The app matches any device with Jabra's USB vendor ID (0x0B0E) and speaks the standard HID telephony protocol Jabra uses across its lineup, so it is expected to work with most Jabra headsets and speakerphones that connect over USB, either wired or through the Jabra Link USB dongle, including:

- Jabra Evolve2 series: Evolve2 30, Evolve2 40, Evolve2 50, Evolve2 65 (USB dongle), Evolve2 75, Evolve2 85
- Jabra Evolve series: Evolve 20, Evolve 30 II, Evolve 40, Evolve 65, Evolve 75
- Jabra Engage series and Jabra Speak / Speak2 speakerphones

If a button on your model sends a different HID code, run the app with `--debug` (see Troubleshooting) and every press is logged with its HID page/usage so it can be remapped in `Sources/main.swift`. Issues and PRs for other models are welcome.

## How it works (the off-hook trick)

Jabra headsets only transmit the mute button over USB while they believe a call is active ("off-hook" in HID telephony terms); when idle, the button just mutes the headset locally and plays a voice prompt, and macOS never hears about it. This app holds the headset in call mode by sending the same HID off-hook signal that Microsoft Teams and other softphones use, and performs the correct hang-up/re-arm handshake when the state changes, including across system sleep and wake. Actual muting is done through CoreAudio on the current default input device, so the button keeps working even if you switch to the built-in mic.

## Install

1. Download `Jabra-Mic-Mute.zip` from the [latest release](https://github.com/saiftheboss7/jabra-evolve-mute-button-remapper-macos/releases/latest) and unzip.
2. Move **Jabra Mic Mute.app** to `/Applications`.
3. First open: right-click the app and choose **Open** (it is open source and self-signed, not notarized).
4. Grant **Input Monitoring** when prompted (System Settings, Privacy & Security, Input Monitoring). macOS relaunches the app; it reconnects to the headset automatically.
5. Optional: press the middle button once with Music open and allow the "control Music" Automation prompt for play/pause support.
6. Optional: enable **Start at Login** from the menu bar icon.

## Build from source

Requires Xcode Command Line Tools.

```
./build.sh
```

This compiles `Sources/main.swift`, generates the app icon, signs the bundle, and produces both `build/Jabra Mic Mute.app` and a distributable `build/Jabra-Mic-Mute.zip`.

Rebuild note: unless a "JabraMicMute Signing" certificate exists in your keychain, builds are ad-hoc signed and each rebuild invalidates the Input Monitoring grant. Reset it cleanly with `tccutil reset ListenEvent com.saifhassan.jabramicmute`, relaunch, and re-grant.

## Troubleshooting

The menu bar menu shows the live permission and connection state, plus an "Open Log File" shortcut. Normal logging (`~/Library/Logs/JabraMicMute.log`, rotated at 256 KB) covers launches, permissions, device connects, and errors only.

For full HID event tracing (needed to remap buttons on other Jabra models):

```
"/Applications/Jabra Mic Mute.app/Contents/MacOS/JabraMicMute" --debug
```

Flags: `--no-consumer-mute` disables the Consumer/Mute fallback if your unit double-triggers speaker mute.

Common fixes:

- Buttons silent and menu says "NO PERMISSION": re-grant Input Monitoring, the app reconnects by itself within seconds.
- Mute works but play/pause does not: approve the Automation prompt for Music (System Settings, Privacy & Security, Automation).

## Project layout

- `Sources/main.swift`: the entire app (CoreAudio mic control, IOKit HID listener with the Jabra call-mode handshake, menu bar UI, overlay HUD)
- `Info.plist`: bundle metadata (`LSUIElement` keeps it out of the Dock)
- `build.sh`: compile, icon generation, signing, zip packaging
- `tools/makeicon.swift`: renders `assets/AppIcon.icns`

## Keywords

Jabra mute button macOS, mute microphone Mac menu bar, Jabra Evolve2 30 SE Mac, Jabra call control without Teams, macOS HID telephony, mute sync headset LED, system-wide mic mute toggle, Jabra headset button remap Mac.

## License

[GNU Affero General Public License v3.0](LICENSE) (AGPL-3.0). You are free to use, study, modify, and redistribute this software; derivative works and network services built on it must remain open source under the same license.
