# Unring Performance Benchmarks

* **Date:** 2026-12-02
* **Commit:** [`23b01b8`](https://github.com/phildenhoff/unring/commit/23b01b8) (Release `v0.1.0` codebase)
* **Hardware:** Apple M2 Max (64 GB unified memory)
* **OS:** macOS 27.2.1 (`arm64`)
* **Build:** Release (`opt-level = 3`, `lto = "fat"`, `codegen-units = 1`, `panic = "abort"`)

---

## Summary

| Metric | Measured Result | Notes |
|---|---|---|
| **DSP Throughput (48 kHz stereo)** | **19.03 µs / 512-frame buffer** | **561× real-time** (`0.18%` of 1 core while actively notching + generating Pink noise + capturing FFT) |
| **Long-Run Soak CPU (~127 hrs / 5 days)** | **0.0% instantaneous** (`2m 23s` cumulative) | **~0.03%** average of a single core across 5+ days of uptime |
| **Idle Core Audio Wakeups** | **0 wakeups / sec** | Physical output & system tap stop completely when all audio sources are off |
| **Physical Memory (`phys_footprint`)** | **~19 MB** (idle) / **50 MB** (active + rain) | Measured via Apple `footprint`; Rain `i16` PCM buffer auto-unloads 3s after volume hits 0% |
| **Background GPU / Window Memory** | **< 150 KB** (`CoreAnimation` + `IOAccelerator`) | Settings `NSWindow` & `NSHostingController` are torn down completely on close |

---

## Live 5-Day Soak Test (`ps` + `footprint`)

Measured on a live Release build of `/Applications/Unring.app` after ~127 hours of continuous uptime (including AirPods Pro connect/disconnect cycles):

```text
  PID  %CPU      TIME    RSS
77670   0.0   2:23.28 128576

Unring [77670]: 64-bit    Footprint: 50 MB (16384 bytes per page)
  32 MB   Malloc Small
3592 KB   __DATA
2662 KB   __DATA_DIRTY
1184 KB   Owned physical footprint (graphics)
 992 KB   CoreAnimation
```

## Rust DSP Core Microbenchmark

10,000 consecutive calls to `unring_engine_render_interleaved` (512 stereo frames per buffer = 106.7 seconds of 48 kHz audio) with 6th-order Butterworth stereo notch filtering, stereo Pink noise synthesis, and spectrum ring-buffer capture all enabled simultaneously:

```text
BENCHMARK: 19.03 us per 512-frame stereo buffer (561x real-time)
```

## Why It Stays Fast
1. **Pure-C Core Audio IOProcs:** Uses `AudioDeviceCreateIOProcID` with C-convention callbacks directly into Rust — zero Objective-C block captures, zero Swift ARC traffic, and zero heap allocations on the real-time audio thread.
2. **Isolated Visualizer State:** The 30 FPS FFT spectrum lives in a leaf `ObservableObject` and is completely gated off (`unring_engine_set_spectrum_enabled(false)`) whenever the Settings window is closed.
3. **On-Demand Window Teardown:** Closing the Settings window releases `NSHostingController` and its Metal backing textures immediately.
4. **Bluetooth-Aware Buffers & True Idle Sleep:** Uses 512-frame buffers on Bluetooth/AirPods (256-frame on wired/built-in) to minimize wakeups, and stops the audio device completely when no filter or ambient source is active.
5. **Bit-Exact `i16` Rain Storage:** Decodes lossless 16-bit rain directly into `Int16` PCM (50% RAM of `Float32`) and frees the buffer automatically when turned off.
