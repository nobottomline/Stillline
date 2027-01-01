<div align="center">

# Stillline

Local microphone and camera effects for Zoom Workplace.

[![Release](https://img.shields.io/github/v/release/nobottomline/Stillline?style=flat-square&color=4f46e5)](https://github.com/nobottomline/Stillline/releases)
[![Checks](https://img.shields.io/github/actions/workflow/status/nobottomline/Stillline/checks.yml?branch=main&style=flat-square&label=checks)](https://github.com/nobottomline/Stillline/actions/workflows/checks.yml)
![Jailbreak](https://img.shields.io/badge/jailbreak-Rootless%20%26%20Rootful-1f2937?style=flat-square)
[![License: MIT](https://img.shields.io/badge/license-MIT-1f2937?style=flat-square)](LICENSE)

[Releases](https://github.com/nobottomline/Stillline/releases) · [Installation](#installation) · [Controls](#controls) · [Build](#building-and-testing) · [Issues](https://github.com/nobottomline/Stillline/issues) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

</div>

Stillline adds a small floating bar inside Zoom (`us.zoom.videomeetings`) to
freeze or delay your camera, simulate mic dropouts, or mute the microphone
locally. Both **rootless** and **rootful** jailbreaks are supported and work.
Everything runs in-process with no recordings, network traffic, or changes to
Zoom's own mute and camera indicators.

## Use case

Say you are in a Zoom class, test, or meeting where both your camera and
microphone must stay on:

- **Silent mic, active icon:** tap the mic in Stillline to silence your audio
  locally. Zoom still shows your mic as unmuted, while other participants hear
  nothing.
- **Frozen or laggy camera:** hold a single frame with **Freeze**, or use
  **Random Freeze**, **Low FPS**, or **Delay** to make your video stutter and
  lag.
- **Poor connection when speaking:** when you need to answer, turn on a mic
  dropout preset (**Light**, **Choppy**, or **Extreme**) alongside a laggy
  camera so both audio and video break up like a weak connection.

## Controls

![Tap the mic for silence, hold for audio effects, or tap the camera for video and Mic FX](docs/controls.svg)

Drag the bar to either edge. Tap outside a menu to close it.

### Microphone

Tap the mic to toggle local silence. Hold the mic — or open **Camera → Mic FX** —
for effects. Opening settings or changing an effect never unmutes a silenced mic.

| Mode | Effect |
| --- | --- |
| Off | Original audio |
| Light | Short stretches and occasional missing syllables |
| Choppy | Frequent broken words and short fade-outs |
| Extreme | Brief speech fragments between longer gaps |
| Custom | Alternating Sound and Silence (`0.1`–`3 s` each) |

### Camera

| Mode | Effect |
| --- | --- |
| Live | Pass camera through unchanged |
| Freeze | Hold one frame until you switch modes |
| Random Freeze | Alternate live video with short pauses (`0.5`–`4 s`) |
| Delay (Smooth / Classic) | `1`, `2`, or `3 s` video delay (`30 fps` smooth or `4 fps` stepped); audio stays real-time |
| Low FPS | `1`, `3`, `5`, or `10 fps` without a delay queue |
| Custom | Independent `0`–`3 s` delay (`0.5 s` steps) and `1`–`30 fps` |

**Camera → Reset both** clears active effects (with a **Keep mic muted** option
if silence is on). Modes persist across meetings until reset or Zoom exits.

**Indicators:** plain = passthrough, red = mic silenced, indigo = effect active,
amber = waiting for buffers or unsupported format. Stillline is not a privacy
tool — use Zoom's own mute and stop-video buttons when you need guarantees.

## Installation

1. Download the `.deb` for your jailbreak from
   [Releases](https://github.com/nobottomline/Stillline/releases) and verify its
   checksum against `SHA256SUMS`.
2. Quit Zoom, install the `.deb` in your package manager (Sileo, Zebra, Cydia,
   etc.), and respring if prompted.
3. Open Zoom. To uninstall, quit Zoom and remove Stillline in the package manager.

| Target | Architecture | Loader |
| --- | --- | --- |
| Rootless | `iphoneos-arm64` | ElleKit |
| Rootful | `iphoneos-arm` | MobileSubstrate-compatible |

## Building and testing

Requires macOS with Xcode. Simulator tests also need `xcodegen` and Python 3;
packaging needs Theos (`THEOS` set), iPhoneOS 15.6 & 14.5 SDKs, `gmake`, and
`dpkg`.

```sh
Tests/run.sh       # Audio and video unit tests
Tests/controls.sh  # UI and gesture tests on a disposable simulator
Tests/build.sh     # Build and verify rootless and rootful .deb packages
```

## Tested on & notes

- Tested on rootless and rootful jailbreaks (including iPadOS 14.4 rootful).
- Targets Zoom Workplace (`us.zoom.videomeetings`); RootHide, sideloading, and
  conflicts with other audio/camera tweaks are untested.
- Local audio presets use pitch-based packet-loss concealment in memory; video
  delay keeps independent copies within a 40 MiB pixel budget.
