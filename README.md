<div align="center">

# Stillline

**Local microphone and camera effects for Zoom Workplace on jailbroken iPads.**

Hold a camera frame, delay video, simulate audio dropouts, or silence your
microphone from a compact floating bar inside Zoom — with no recordings, no
external server, and no changes to Zoom's own controls.

[![Release](https://img.shields.io/github/v/release/nobottomline/Stillline?style=flat-square&color=4f46e5)](https://github.com/nobottomline/Stillline/releases)
[![Checks](https://img.shields.io/github/actions/workflow/status/nobottomline/Stillline/checks.yml?branch=main&style=flat-square&label=checks)](https://github.com/nobottomline/Stillline/actions/workflows/checks.yml)
![Jailbreak](https://img.shields.io/badge/jailbreak-Rootless%20%26%20Rootful-1f2937?style=flat-square)
![Platform](https://img.shields.io/badge/iPadOS-14%2B-1f2937?style=flat-square)
[![License: MIT](https://img.shields.io/badge/license-MIT-1f2937?style=flat-square)](LICENSE)

[Releases](https://github.com/nobottomline/Stillline/releases) · [Installation](#installation) · [Controls](#controls) · [Build](#building-and-testing) · [Issues](https://github.com/nobottomline/Stillline/issues) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)

</div>

Both **rootless** (iPadOS 15+, ElleKit) and **rootful** (iPadOS 14+,
MobileSubstrate-compatible) jailbreaks are supported and work out of the box.
Stillline runs locally inside Zoom (`us.zoom.videomeetings`), writes nothing
to disk, and keeps its state separate from Zoom's own mute and camera toggles.

## Controls

![Tap the mic for silence, hold for audio effects, or tap the camera for video and Mic FX](docs/controls.svg)

Drag the bar to either edge. Tap outside a picker to dismiss it.
Both buttons stay within reach while you browse effects.

### Microphone

**Tap the mic** to toggle continuous silence. **Hold the mic** for
effects, or tap **Camera → Mic FX** for the same settings without a
long press. Use that route if you want to avoid touching the mute
button.

Opening settings or choosing an effect, including Off, keeps a muted
mic muted. Tap the mic again to resume the selected effect. There is no voice activation.

| Effect | What you hear |
| --- | --- |
| Off | Original audio |
| Light | Short stretches and missing parts of syllables |
| Choppy | Frequent broken words and brief gaps as the last sound fades |
| Extreme | Short fragments of speech between longer dropouts |
| Custom | Alternating Sound and Silence, each adjustable from 0.1 to 3 seconds |

Each preset simulates bursts of lost audio packets locally.
**Assume every word can be heard**, even on Extreme. For timed
cuts, adjust Sound and Silence in Custom and tap Apply. The waveform icon
indicates an effect. A slashed mic means continuous silence was requested.
The effect uses a short in-memory waveform history. No audio is saved to disk.

### Camera

Tap the camera to choose a mode, even before joining a call.

| Camera setting | What it does |
| --- | --- |
| Live | Return to the camera immediately. Leave the microphone alone. |
| Freeze | Hold one frame until you choose another mode. |
| Random Freeze | Alternate live video with brief pauses. Resume at the current frame. |
| Delay → Smooth Delay | Delay video by 1, 2 or 3 seconds at up to 30 fps. Fine details may soften. |
| Delay → Classic Delay | Use the same delays with stepped motion, up to 4 fps. |
| Low FPS | Update the picture 1, 3, 5 or 10 times per second without a delay queue. |
| Custom | Choose 0–3 seconds in half-second steps and 1–30 fps independently. Tap Apply. |

Delayed video holds its first frame until enough history is available.
The selected frame rate is a target. Camera cadence, available buffer space
and Zoom's encoder affect what another participant sees. Audio stays in
real time. Random Freeze starts live for 3–7 seconds, then holds a frame
for 0.5–4 seconds. Most pauses last at most 1.5 seconds. Live intervals
between pauses last 8–22 seconds. The shuffle icon changes to pause during
a hold.

Use **Camera → Reset both** between meetings. If the microphone is
silenced, choose **Keep mic muted** to clear effects without restoring
sound. **Restore both** also cancels local silence. A camera interruption
is not a reliable meeting boundary, so modes stay selected across calls
until reset or the Zoom process exits.

If switching cameras or backgrounding discards a frozen frame, choose
**Freeze again** for a new frame or **Live** to resume. Stillline will
not silently select a replacement frame.

- Plain icons leave Zoom's streams alone.
- Amber means the requested effect has no recent matching buffers. The mic
  may be audible or the camera live. Open Mic FX for details. Waiting
  means there is no recent audio to process. Unavailable means Stillline
  could not process the input. Check the audio route and use Zoom mute.
- A red microphone means Stillline recently zeroed samples. An indigo
  waveform or camera indicates recent matching input, including live
  intervals between cuts. Neither confirms what a peer received. Zoom's own controls, indicators and local preview are independent.

Do not rely on Stillline for privacy. Use Zoom's mute and stop-video controls
when you need them. A route or app update can change which buffers Zoom sends.
The floating bar can appear in a screen share.

## Installation

1. Download the package for your bootstrap from
   [Releases](https://github.com/nobottomline/Stillline/releases) (or
   [build from source](#building-and-testing)). When transferring it, compare
   the SHA-256 with `SHA256SUMS` or the build output. Keep the previous working
   package for rollback.
2. Quit Zoom completely. Open the matching `.deb` in your package manager
   (such as Sileo) on the iPad, review the package and dependencies, then
   confirm installation. A file manager such as Filza can pass the package
   to the installer.
3. Follow the package manager's restart prompt, then open Zoom. Test with
   a consenting participant before relying on an effect.

To uninstall, quit Zoom and remove Stillline in the package manager.
To roll back, quit Zoom and reinstall the previous package for the same
bootstrap (removing the current build first if needed), then follow the
restart prompt. No separate service or app is installed.

| Target | Package architecture | Loader | Minimum OS |
| --- | --- | --- | --- |
| Rootless | `iphoneos-arm64` | ElleKit | iPadOS 15 |
| Rootful | `iphoneos-arm` | MobileSubstrate-compatible | iPadOS 14 |

Both packages contain arm64 and arm64e. Minimum OS is a build target. It does
not establish availability of a working Zoom version for that OS. The filter
targets the standard Zoom app (`us.zoom.videomeetings`), and Stillline only
activates on iPad. Other variants, RootHide, sideloading on stock iOS, and
simultaneous use with other audio or camera tweaks are untested.

## Building and testing

Use macOS with Xcode. Simulator checks also need XcodeGen, Python 3, and an
installed iOS 17+ iPad simulator runtime. Packaging needs Theos (`THEOS` set),
the iPhoneOS 15.6 and 14.5 SDKs, Homebrew GNU make (`gmake`), `dpkg`, and
Python 3. Run the commands from the repository root. Packages containing
ad-hoc-signed binaries land in `packages/`.

```sh
Tests/run.sh       # Synthetic audio and video, no device
Tests/controls.sh  # UI and touch-gesture tests on a disposable iPad simulator
Tests/build.sh     # Clean-build rootless and rootful in order, inspect both, print SHA-256
```

The first two checks also run on pushes and pull requests to `main`. The
controls harness uses a disposable simulator and never launches Zoom or opens
a microphone or camera. To target an existing disposable test simulator, set
`SIMULATOR_UDID`. The build script does not install packages, upload artifacts
or publish releases.

## Device qualification

Before relying on a new build, place a private test call between two consenting
participants. Use a clock and a test tone. Check the **receiving** device.

1. Verify normal audio in both directions and live video. Check the bar in
   portrait, landscape and Split View. Drag it and tap through the rest of the window.
2. Toggle local silence while Zoom's mic is on. Check the remote mic icon,
   received sound and incoming playback separately. Toggle back. Repeat with
   a headset, a route change and Zoom's own mute. While silenced, tap
   Camera → Mic FX, select Extreme and confirm the mic stays silent. Repeat with
   a long press on the mic. Tap the mic to resume. Compare the same spoken sentence
   across presets. Listen for short stretches and missing syllables.
   Check that Custom still follows its fixed rhythm. Test the camera with an effect active and return to
   clean audio with Off.
3. Freeze the clock, return to Live, then check each delay after warm-up.
   Compare both delay styles with baseline latency. Watch Random Freeze
   through two pauses. Check that it resumes live without replaying the gap.
   Try Low FPS and Custom with the mic silenced. Cancel Reset both and check
   silence is retained. Try Keep mic muted and Restore both separately.
   Drag the bar to the other edge. Check that mute and camera mode stay
   unchanged and the mic still responds to one tap with the picker open.
4. Switch cameras, stop and restart video, background the app, reconnect
   and start another meeting. Verify the indicator and first new frame.
   Check memory under sustained delay and after stopping capture.
5. Relaunch Zoom to check the default state. Remove the package and confirm
   Zoom starts and the controls disappear. Repeat on each target separately.

## Design decisions

Stillline runs in Zoom's process. It creates no system input device, capture
session, network connection, recording or preference store. This isolates
the effects to one app and keeps the package self-contained, with no
companion daemon or external controller. It also means alternate capture
paths can pass through unaffected.

Hooks are installed at launch before capture starts. At Audio Unit start,
identify RemoteIO and VoiceProcessingIO inputs and cache the bus 1 format.
A failed restart restores the prior confirmed registration. A successful stop
or disposal retires it once no start is in flight. Slots are reused, with
allocation only on the start path when peak simultaneous input count grows.
Their addresses stay valid for concurrent render callbacks. The render
callback works in place without locks, allocations or format queries, and
returns immediately when Off and unmuted. AVFoundation delegates use a
separate buffer with the original timestamp for interleaved PCM. Manual
silence takes priority over all other processing.

The presets model missing 20 ms packets on a sample clock. Light loses
3–9 consecutive packets per 700 ms, Choppy loses 6–15 per 480 ms and
Extreme loses 12–20 per 520 ms. The start and length vary within each
window. These are effect settings, not measurements of Zoom calls.

Inspired by [Opus packet loss concealment](https://datatracker.ietf.org/doc/html/rfc6716#section-4.4),
the effect estimates pitch from a short waveform history. It extends the
last cycle with a decaying envelope, fades noise faster than voiced speech
and blends back into the current signal over 4 ms. Lost speech is discarded.
The predictor uses 256 samples per channel at up to 9, 8 or 6 kHz, with
independent histories per input. Changing modes, toggling silence, restarting
input or pausing capture invalidates history before reuse. AVFoundation
also checks the input port and sample timestamps for discontinuities. This keeps work
bounded and adds no packet queue or codec dependency. Zoom processes the
result again. The tweak never touches network traffic.

Presets handle native 16-bit and 32-bit signed integers and 32-bit float
at 8–192 kHz with up to eight channels. Other signed or float layouts
that pass the capture checks keep their original sound and show amber.
Manual silence and Custom still work on those buffers. Both audio paths
read one atomic effect snapshot and use the same monotonic clock. Only
Custom alternates whole buffers of sound and silence.

For AVFoundation video, preserve the callback queue and timestamp. One camera
history holds independent copies of BGRA or bi-planar 8-bit YUV pixels. It
never retains capture-pool frames. The history and cached full-size output
share a 40 MiB pixel budget. Smooth and Custom prioritize cadence by storing
smaller snapshots when necessary. Accelerate scales luma and interleaved
chroma separately, then restores the original dimensions for delivery.
Classic reduces cadence at full resolution when possible. If two full
frames cannot fit, it scales the history and keeps the stepped cadence. A late frame
can skip a capture deadline rather than discard the history. No timer sleeps
on the capture queue. The next deadline follows input timestamps, so stalls
never cause a burst of queued work. Random Freeze stores at most one frame.
Live spans between holds pass the original samples through. Mode, input, output, format and timestamp
changes (including a new clock epoch) invalidate the history. Session
stop and interruption match either endpoint. An idle timeout releases
frames if both were disconnected before the notification.
Random Freeze passes unsupported pixel formats through with an amber indicator.
For intercepted camera and audio delegates, failed transformations drop the
sample while an effect is selected. Audio Units outside the supported formats
and routes that bypass these callbacks are unaffected. There is no outgoing
packet inspection and no claim that an observed callback is the network feed.
