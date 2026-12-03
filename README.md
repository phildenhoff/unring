# Unring

**Quiet your tinnitus without muddying your audio.**

Unring is a lightweight, native macOS menu bar app that surgically carves out your exact tinnitus frequency from your Mac's audio in real time — and layers real rain, thunder, and pitch-tunable noise whenever you want relief.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/unring-hero-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/unring-hero-light.png">
  <img alt="Unring Monitor Window and Menu Bar Popover" src="docs/assets/unring-hero-light.png">
</picture>

## Download

Grab the latest signed & notarized **`Unring-*-arm64.dmg`** from [**GitHub Releases**](https://github.com/phildenhoff/unring/releases) (macOS 14.2+, Apple Silicon), drag **Unring** to Applications, and approve the **System Audio Recording** prompt on first launch.

---

## Why Unring?

- **Backed by clinical research:** Built around *Tailor-Made Notched Music Training (TMNMT)* — a non-invasive acoustic therapy shown in foundational studies ([Okamoto et al., *PNAS* 2010](https://doi.org/10.1073/pnas.0911268107); [Teismann et al., *PLOS ONE* 2011](https://doi.org/10.1371/journal.pone.0024685)) to suppress hyperactive tinnitus neurons via lateral inhibition. *(Results vary by individual and pitch; TMNMT is most studied for tonal tinnitus ≤ 8 kHz, while sound enrichment helps across all frequencies.)*
- **Surgical cut — no muffled audio:** Uses a steep 6th-order Butterworth notch (`½ Octave` or `1 Octave`) so surrounding music and voices stay crisp, with a live Pre/Post spectrum to see exactly what's being removed.
- **Independent Left & Right ears:** Match a different tinnitus frequency in each ear, or enable notching for one ear only.
- **Guided 5-step pitch calibration:** Safe volume check → ballpark range → binary-search narrowing → fine-tune with a built-in `0.5× / 1× / 2×` octave-confusion check.
- **Real rain & thunder + pitch-tunable noise:** Mix a 48 kHz lossless stereo rain & thunder loop (or drop in your own WAV/FLAC/M4A) simultaneously with Pink, Brown, or White noise — including a **bandpass focus mode** to tune noise right near your tinnitus pitch.
- **Whisper-quiet system impact:** **`0.0%` idle CPU**, **561× real-time Rust DSP**, **~19–50 MB RAM**, and **0 Core Audio wakeups** when idle — see the full [**Performance Report**](docs/BENCHMARKS.md).
- **Zero virtual audio drivers:** Works natively on AirPods Pro, speakers, and USB DACs using macOS Core Audio Process Taps — no BlackHole, no kernel extensions.

---

<details>
<summary><strong>Technical Details &amp; Building Locally</strong></summary>

### Architecture
- **Rust DSP Core (`rust/unring-core`):** Zero-dependency static library (`libunring_core.a`) implementing 3-stage cascaded `f64` Butterworth band-stop filters, a lock-free SPSC stereo ring buffer, an `i16` 2.5s equal-power crossfade rain looper, stereo decorrelated noise generators + RBJ bandpass shaper, and a UI-thread 2048-point radix-2 FFT.
- **Core Audio Engine (`Unring/Audio/CoreAudioTapEngine.swift`):** Decouples a private Tap-only Aggregate Device (`CATapDescription`, `mutedWhenTapped`, excluding Unring's own PID) from the physical output device using pure-C `AudioDeviceCreateIOProcID` callbacks and pure-C property listeners.
- **Local Telemetry (`~/Library/Application Support/Unring/events.sqlite`):** Zero-dependency SQLite3 database (WAL mode) logging active non-silent listening time, device changes, and calibration history locally on your Mac.

### Build from Source
Prerequisites: macOS 14.2+ (Apple Silicon), Xcode, Rust (`cargo`), and `xcodegen` (`brew install xcodegen`).

```bash
xcodegen generate
open Unring.xcodeproj
```

Run Rust DSP unit tests:

```bash
cargo test --manifest-path rust/unring-core/Cargo.toml
```

</details>

## License

MIT — see [LICENSE](LICENSE).
