# Unring

Native macOS (14.2+, Apple Silicon) Tailor-Made Notched Music Training (TMNMT) and sound-enrichment app powered by a **Rust real-time DSP core** and **SwiftUI**.

## Download
Grab the latest signed & notarized `Unring-*-arm64.dmg` from [GitHub Releases](https://github.com/phildenhoff/unring/releases), drag **Unring** to Applications, and approve the macOS **System Audio Recording** prompt on first launch.

## Features
- **Surgical 6th-Order Butterworth Notch Filter (Rust):** Independent Left/Right ear channels with flat `0 dB` passband outside the notch, exact `-3 dB` edges (`½ Octave` or `1 Octave`), and `> 60 dB` null at center frequency.
- **No Virtual Audio Driver Required:** Uses macOS 14.2+ Core Audio Process Taps (`CATapDescription`, `mutedWhenTapped`) decoupled from the physical output device via a lock-free SPSC ring buffer — rock-solid on AirPods Pro, built-in speakers, and USB DACs.
- **Layered Sound Mixer:** Mix a real 48 kHz lossless stereo **Rain & Thunder** recording (2.5s equal-power crossfade looper, swappable with any WAV/FLAC/CAF/M4A) simultaneously with **Pink / Brown / White** noise — including a **bandpass pitch-focus mode** to tune noise around your tinnitus frequency.
- **Guided 5-Step Calibration Wizard:** Safe volume check → ballpark range → logarithmic binary-search narrowing → fine-tune + `0.5× / 1× / 2×` octave-confusion check.
- **Live Pre/Post FFT Visualizer:** Real-time logarithmic spectrum (60 Hz – 18 kHz) with zero audio-thread overhead when closed.
- **Local SQLite Telemetry:** Zero-dependency SQLite3 database (`~/Library/Application Support/Unring/events.sqlite`) logging state changes, calibration traces, and active-audio listening time.

## Building Locally
Prerequisites: macOS 14.2+ (Apple Silicon), Xcode, Rust (`cargo`), and `xcodegen` (`brew install xcodegen`).

```bash
xcodegen generate
open Unring.xcodeproj
```

Select your team in **Signing & Capabilities** (or build unsigned via `xcodebuild`) and run (`⌘R`). To run the Rust DSP unit tests:

```bash
cargo test --manifest-path rust/unring-core/Cargo.toml
```

## License
MIT — see [LICENSE](LICENSE).
