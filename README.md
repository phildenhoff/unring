# Unring

Native macOS (14.2+) Tailor-Made Notched Music Training (TMNMT) and sound-enrichment app powered by a **Rust real-time DSP core** and **SwiftUI**.

## Features
- **Surgical 6th-Order Butterworth Notch Filter (Rust):** Independent Left/Right ear channels with flat `0 dB` passband outside the notch, exact `-3 dB` edges (`½ Octave` or `1 Octave`), and `> 60 dB` null at center frequency.
- **No Virtual Audio Driver Required:** Uses macOS 14.2+ Core Audio Process Taps (`CATapDescription`, `mutedWhenTapped`) decoupled from the physical output device via a lock-free SPSC ring buffer — rock-solid on AirPods Pro, built-in speakers, and USB DACs.
- **Layered Sound Mixer:** Mix a real 48 kHz lossless stereo **Rain & Thunder** recording (2.5s equal-power crossfade looper, swappable with any WAV/FLAC/CAF/M4A) simultaneously with **Pink / Brown / White** noise — including a **bandpass pitch-focus mode** to tune noise around your tinnitus frequency.
- **Guided 5-Step Calibration Wizard:** Safe volume check → ballpark range → logarithmic binary-search narrowing → fine-tune + `0.5× / 1× / 2×` octave-confusion check.
- **Live Pre/Post FFT Visualizer:** Real-time logarithmic spectrum (60 Hz – 18 kHz) with zero audio-thread overhead when closed.
- **Local SQLite Telemetry:** Zero-dependency SQLite3 database (`~/Library/Application Support/Unring/events.sqlite`) logging state changes, calibration traces, and active-audio listening time.

## Building Locally
Prerequisites: macOS 14.2+, Xcode, Rust (`cargo`), and `xcodegen` (`brew install xcodegen`).

```bash
xcodegen generate
open Unring.xcodeproj
```

Select your Apple Developer team in **Signing & Capabilities** and run (`⌘R`), or run tests directly:

```bash
cargo test --manifest-path rust/unring-core/Cargo.toml
```

## Signed & Notarized Releases (GitHub Actions)
The [Release workflow](.github/workflows/release.yml) builds a **Universal (`arm64` + `x86_64`)** signed & notarized `.dmg` and `.zip` and publishes them to GitHub Releases.

Required repository secrets:
- `APPLE_CERTIFICATE` — Base64-encoded `.p12` of your **Developer ID Application** certificate
- `APPLE_CERTIFICATE_PASSWORD` — Password for the `.p12`
- `APPLE_SIGNING_IDENTITY` — e.g. `Developer ID Application: Your Name (TEAMID)`
- `APPLE_API_KEY` — App Store Connect API Key `.p8` (raw or base64)
- `APPLE_API_KEY_ID` — Key ID for the `.p8`
- `APPLE_API_ISSUER` — Issuer UUID for the `.p8`

## License
MIT — see [LICENSE](LICENSE).
