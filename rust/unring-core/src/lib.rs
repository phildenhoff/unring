mod biquad;
mod noise;
mod rain_looper;
mod ringbuf;
mod spectrum;
mod tone;

use std::cell::UnsafeCell;
use std::slice;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use biquad::{Biquad, ButterworthNotchFilter};
use noise::StereoNoiseGenerator;
use rain_looper::RainLooper;
use ringbuf::StereoRingBuffer;
use spectrum::SpectrumAnalyzer;
use tone::{CalibrationTone, EarTarget};

#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum UnringNotchWidth {
    HalfOctave = 0,
    OneOctave = 1,
}

impl UnringNotchWidth {
    fn octaves(self) -> f64 {
        match self {
            UnringNotchWidth::HalfOctave => 0.5,
            UnringNotchWidth::OneOctave => 1.0,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum UnringNoiseMode {
    Off = 0,
    Pink = 1,
    Brown = 2,
    White = 3,
}

#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum UnringEarTarget {
    Both = 0,
    Left = 1,
    Right = 2,
}

impl From<UnringEarTarget> for EarTarget {
    fn from(value: UnringEarTarget) -> Self {
        match value {
            UnringEarTarget::Both => EarTarget::Both,
            UnringEarTarget::Left => EarTarget::Left,
            UnringEarTarget::Right => EarTarget::Right,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct UnringActivitySnapshot {
    pub total_frames: u64,
    pub active_system_frames: u64,
    pub active_ambient_frames: u64,
    pub peak_pre: f32,
    pub peak_post: f32,
}

#[derive(Clone, Copy)]
struct ControlParams {
    sample_rate: f64,
    master_enabled: bool,
    left_freq_hz: f64,
    left_enabled: bool,
    right_freq_hz: f64,
    right_enabled: bool,
    width: UnringNotchWidth,
    rain_gain: f32,
    noise_mode: UnringNoiseMode,
    noise_gain: f32,
    notch_ambient: bool,
    focus_at_pitch: bool,
    tone_active: bool,
    tone_freq_hz: f64,
    tone_gain: f64,
    tone_ear: UnringEarTarget,
}

impl ControlParams {
    fn new(sample_rate: f64) -> Self {
        Self {
            sample_rate: sample_rate.max(8_000.0),
            master_enabled: true,
            left_freq_hz: 6_000.0,
            left_enabled: true,
            right_freq_hz: 6_000.0,
            right_enabled: true,
            width: UnringNotchWidth::HalfOctave,
            rain_gain: 0.0,
            noise_mode: UnringNoiseMode::Off,
            noise_gain: 0.20,
            notch_ambient: true,
            focus_at_pitch: false,
            tone_active: false,
            tone_freq_hz: 6_000.0,
            tone_gain: 0.12,
            tone_ear: UnringEarTarget::Both,
        }
    }
}

struct AudioState {
    sample_rate: f64,
    ramp_alpha: f32,
    applied_version: u64,
    notch_l: ButterworthNotchFilter,
    notch_r: ButterworthNotchFilter,
    focus_l: Biquad,
    focus_r: Biquad,
    focus_at_pitch: bool,
    noise: StereoNoiseGenerator,
    rain: RainLooper,
    tone: CalibrationTone,
    wet_mix: f32,
    target_wet: f32,
    rain_gain: f32,
    target_rain_gain: f32,
    noise_mode: UnringNoiseMode,
    noise_gain: f32,
    target_noise_gain: f32,
    notch_ambient: bool,
}

impl AudioState {
    fn new(sample_rate: f64) -> Self {
        let sr = sample_rate.max(8_000.0);
        let mut notch_l = ButterworthNotchFilter::new();
        let mut notch_r = ButterworthNotchFilter::new();
        notch_l.configure(6_000.0, 0.5, sr, true);
        notch_r.configure(6_000.0, 0.5, sr, true);
        let mut focus_l = Biquad::identity();
        let mut focus_r = Biquad::identity();
        focus_l.configure_bandpass(6_000.0, 1.0, sr);
        focus_r.configure_bandpass(6_000.0, 1.0, sr);
        Self {
            sample_rate: sr,
            ramp_alpha: (1.0 - (-1.0 / (sr * 0.012)).exp()) as f32,
            applied_version: 0,
            notch_l,
            notch_r,
            focus_l,
            focus_r,
            focus_at_pitch: false,
            noise: StereoNoiseGenerator::new(),
            rain: RainLooper::new(sr),
            tone: CalibrationTone::new(sr),
            wet_mix: 1.0,
            target_wet: 1.0,
            rain_gain: 0.0,
            target_rain_gain: 0.0,
            noise_mode: UnringNoiseMode::Off,
            noise_gain: 0.0,
            target_noise_gain: 0.0,
            notch_ambient: true,
        }
    }

    fn apply_params(&mut self, p: &ControlParams) {
        let sr_changed = (p.sample_rate - self.sample_rate).abs() > 1.0;
        if sr_changed {
            self.sample_rate = p.sample_rate;
            self.ramp_alpha = (1.0 - (-1.0 / (p.sample_rate * 0.012)).exp()) as f32;
            self.notch_l.reset();
            self.notch_r.reset();
            self.focus_l.reset();
            self.focus_r.reset();
            self.rain.set_sample_rate(p.sample_rate);
            self.tone.set_sample_rate(p.sample_rate);
        }

        let octaves = p.width.octaves();
        self.notch_l
            .configure(p.left_freq_hz, octaves, self.sample_rate, p.left_enabled);
        self.notch_r
            .configure(p.right_freq_hz, octaves, self.sample_rate, p.right_enabled);

        // Smooth ~1.4-octave bandpass centered on each ear's tinnitus pitch for tuned masking noise
        self.focus_l.configure_bandpass(p.left_freq_hz, 1.0, self.sample_rate);
        self.focus_r.configure_bandpass(p.right_freq_hz, 1.0, self.sample_rate);
        self.focus_at_pitch = p.focus_at_pitch;

        self.target_wet = if p.master_enabled { 1.0 } else { 0.0 };
        self.target_rain_gain = p.rain_gain.clamp(0.0, 1.0);
        self.noise_mode = p.noise_mode;
        self.target_noise_gain = if p.noise_mode == UnringNoiseMode::Off {
            0.0
        } else {
            p.noise_gain.clamp(0.0, 1.0)
        };
        self.notch_ambient = p.notch_ambient;

        self.tone
            .configure(p.tone_active, p.tone_freq_hz, p.tone_gain, p.tone_ear.into());
    }
}

pub struct UnringEngine {
    params: Mutex<ControlParams>,
    params_version: AtomicU64,
    sample_rate_bits: AtomicU64,
    spectrum_enabled: AtomicBool,

    // Decoupled lock-free SPSC ring buffer (Tap IOProc -> Output IOProc)
    tap_ring: StereoRingBuffer,

    // Lock-free rain buffer handoff (i16 PCM = 50% RAM of f32; retired buffer dropped off-audio-thread)
    pending_rain: Mutex<Option<Option<Arc<Vec<i16>>>>>,
    retired_rain: Mutex<Option<Arc<Vec<i16>>>>,
    rain_dirty: AtomicBool,
    has_rain: AtomicBool,

    // Audio-thread exclusively accessed state (Output IOProc thread)
    audio: UnsafeCell<AudioState>,

    // Lock-free spectrum & activity telemetry
    spectrum: SpectrumAnalyzer,
    total_frames: AtomicU64,
    active_system_frames: AtomicU64,
    active_ambient_frames: AtomicU64,
    peak_pre_bits: AtomicU32,
    peak_post_bits: AtomicU32,
}

unsafe impl Sync for UnringEngine {}
unsafe impl Send for UnringEngine {}

impl UnringEngine {
    fn new(sample_rate: f64) -> Self {
        let sr = sample_rate.max(8_000.0);
        Self {
            params: Mutex::new(ControlParams::new(sr)),
            params_version: AtomicU64::new(1),
            sample_rate_bits: AtomicU64::new(sr.to_bits()),
            spectrum_enabled: AtomicBool::new(false),
            tap_ring: StereoRingBuffer::new(),
            pending_rain: Mutex::new(None),
            retired_rain: Mutex::new(None),
            rain_dirty: AtomicBool::new(false),
            has_rain: AtomicBool::new(false),
            audio: UnsafeCell::new(AudioState::new(sr)),
            spectrum: SpectrumAnalyzer::new(),
            total_frames: AtomicU64::new(0),
            active_system_frames: AtomicU64::new(0),
            active_ambient_frames: AtomicU64::new(0),
            peak_pre_bits: AtomicU32::new(0),
            peak_post_bits: AtomicU32::new(0),
        }
    }

    fn update_params<F: FnOnce(&mut ControlParams)>(&self, f: F) {
        if let Ok(mut guard) = self.params.lock() {
            f(&mut guard);
            self.sample_rate_bits
                .store(guard.sample_rate.to_bits(), Ordering::Release);
            self.params_version.fetch_add(1, Ordering::Release);
        }
    }

    #[inline(always)]
    fn sync_audio_state(&self, st: &mut AudioState) {
        let ver = self.params_version.load(Ordering::Acquire);
        if ver != st.applied_version {
            if let Ok(guard) = self.params.try_lock() {
                st.apply_params(&guard);
                st.applied_version = ver;
            }
        }
        if self.rain_dirty.load(Ordering::Acquire) {
            if let Ok(mut guard) = self.pending_rain.try_lock() {
                if let Some(next_buf) = guard.take() {
                    let old = st.rain.swap_buffer(next_buf);
                    if let Some(old_arc) = old {
                        if let Ok(mut retired) = self.retired_rain.try_lock() {
                            *retired = Some(old_arc);
                        }
                    }
                    self.has_rain
                        .store(st.rain.has_buffer(), Ordering::Release);
                }
                self.rain_dirty.store(false, Ordering::Release);
            }
        }
    }

    #[inline(always)]
    fn process_stereo_frame(
        &self,
        st: &mut AudioState,
        sys_l: f32,
        sys_r: f32,
        capture_spectrum: bool,
    ) -> (f32, f32, bool, bool) {
        let alpha = st.ramp_alpha;
        st.wet_mix += (st.target_wet - st.wet_mix) * alpha;
        st.rain_gain += (st.target_rain_gain - st.rain_gain) * alpha;
        st.noise_gain += (st.target_noise_gain - st.noise_gain) * alpha;

        let mut amb_l = 0.0_f32;
        let mut amb_r = 0.0_f32;

        // Independent Rain layer
        if st.rain_gain > 1e-5 || st.target_rain_gain > 0.0 {
            let (rl, rr) = st.rain.next_frame();
            amb_l += rl * st.rain_gain;
            amb_r += rr * st.rain_gain;
        }

        // Independent Noise layer (Pink / Brown / White) + optional pitch-focused bandpass
        if st.noise_gain > 1e-5 || st.target_noise_gain > 0.0 {
            let (mut nl, mut nr) = match st.noise_mode {
                UnringNoiseMode::Off => (0.0, 0.0),
                UnringNoiseMode::Pink => st.noise.next_pink(),
                UnringNoiseMode::Brown => st.noise.next_brown(),
                UnringNoiseMode::White => st.noise.next_white(),
            };
            if st.focus_at_pitch && st.noise_mode != UnringNoiseMode::Off {
                nl = (st.focus_l.process(nl as f64) * 2.2) as f32;
                nr = (st.focus_r.process(nr as f64) * 2.2) as f32;
            }
            amb_l += nl * st.noise_gain;
            amb_r += nr * st.noise_gain;
        }

        let sys_active = sys_l.abs() > 1e-4 || sys_r.abs() > 1e-4;
        let amb_active = amb_l.abs() > 1e-4 || amb_r.abs() > 1e-4;

        let pre_l = if st.notch_ambient { sys_l + amb_l } else { sys_l };
        let pre_r = if st.notch_ambient { sys_r + amb_r } else { sys_r };

        let (mut out_l, mut out_r) = if st.wet_mix > 1e-5 {
            let notched_l = st.notch_l.process(pre_l as f64) as f32;
            let notched_r = st.notch_r.process(pre_r as f64) as f32;
            let wet = st.wet_mix;
            let dry = 1.0 - wet;
            (pre_l * dry + notched_l * wet, pre_r * dry + notched_r * wet)
        } else {
            (pre_l, pre_r)
        };

        if !st.notch_ambient {
            out_l += amb_l;
            out_r += amb_r;
        }

        if capture_spectrum {
            let pre_mono = 0.5 * (pre_l + pre_r);
            let post_mono = 0.5 * (out_l + out_r);
            self.spectrum.push_sample(pre_mono, post_mono);
        }

        let (tone_l, tone_r) = st.tone.next_frame();
        out_l = (out_l + tone_l).clamp(-1.0, 1.0);
        out_r = (out_r + tone_r).clamp(-1.0, 1.0);

        (out_l, out_r, sys_active, amb_active)
    }

    fn record_telemetry(
        &self,
        frames: u64,
        sys_active: u64,
        amb_active: u64,
        peak_pre: f32,
        peak_post: f32,
    ) {
        self.total_frames.fetch_add(frames, Ordering::Relaxed);
        if sys_active > 0 {
            self.active_system_frames
                .fetch_add(sys_active, Ordering::Relaxed);
        }
        if amb_active > 0 {
            self.active_ambient_frames
                .fetch_add(amb_active, Ordering::Relaxed);
        }
        let prev_pre = f32::from_bits(self.peak_pre_bits.load(Ordering::Relaxed));
        if peak_pre > prev_pre {
            self.peak_pre_bits
                .store(peak_pre.to_bits(), Ordering::Relaxed);
        }
        let prev_post = f32::from_bits(self.peak_post_bits.load(Ordering::Relaxed));
        if peak_post > prev_post {
            self.peak_post_bits
                .store(peak_post.to_bits(), Ordering::Relaxed);
        }
    }
}

// MARK: - C FFI Exports

#[no_mangle]
pub extern "C" fn unring_engine_create(sample_rate: f64) -> *mut UnringEngine {
    Box::into_raw(Box::new(UnringEngine::new(sample_rate)))
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_destroy(engine: *mut UnringEngine) {
    if !engine.is_null() {
        drop(Box::from_raw(engine));
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_sample_rate(
    engine: *mut UnringEngine,
    sample_rate: f64,
) {
    if let Some(eng) = engine.as_ref() {
        eng.update_params(|p| p.sample_rate = sample_rate.max(8_000.0));
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_enabled(engine: *mut UnringEngine, enabled: bool) {
    if let Some(eng) = engine.as_ref() {
        eng.update_params(|p| p.master_enabled = enabled);
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_spectrum_enabled(
    engine: *mut UnringEngine,
    enabled: bool,
) {
    if let Some(eng) = engine.as_ref() {
        eng.spectrum_enabled.store(enabled, Ordering::Release);
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_notch(
    engine: *mut UnringEngine,
    left_freq_hz: f32,
    left_enabled: bool,
    right_freq_hz: f32,
    right_enabled: bool,
    width: UnringNotchWidth,
) {
    if let Some(eng) = engine.as_ref() {
        eng.update_params(|p| {
            p.left_freq_hz = (left_freq_hz as f64).clamp(100.0, 18_000.0);
            p.left_enabled = left_enabled;
            p.right_freq_hz = (right_freq_hz as f64).clamp(100.0, 18_000.0);
            p.right_enabled = right_enabled;
            p.width = width;
        });
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_ambient(
    engine: *mut UnringEngine,
    rain_gain: f32,
    noise_mode: UnringNoiseMode,
    noise_gain: f32,
    apply_notch_to_ambient: bool,
    focus_at_pitch: bool,
) {
    if let Some(eng) = engine.as_ref() {
        eng.update_params(|p| {
            p.rain_gain = rain_gain.clamp(0.0, 1.0);
            p.noise_mode = noise_mode;
            p.noise_gain = noise_gain.clamp(0.0, 1.0);
            p.notch_ambient = apply_notch_to_ambient;
            p.focus_at_pitch = focus_at_pitch;
        });
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_rain_buffer_i16(
    engine: *mut UnringEngine,
    interleaved_stereo: *const i16,
    frame_count: usize,
) {
    let Some(eng) = engine.as_ref() else {
        return;
    };
    if let Ok(mut retired) = eng.retired_rain.lock() {
        let _ = retired.take();
    }
    let next = if interleaved_stereo.is_null() || frame_count < 64 {
        None
    } else {
        let samples = slice::from_raw_parts(interleaved_stereo, frame_count * 2);
        Some(Arc::new(samples.to_vec()))
    };
    let has_buf = next.is_some();
    if let Ok(mut guard) = eng.pending_rain.lock() {
        *guard = Some(next);
        eng.has_rain.store(has_buf, Ordering::Release);
        eng.rain_dirty.store(true, Ordering::Release);
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_has_rain_buffer(engine: *const UnringEngine) -> bool {
    engine
        .as_ref()
        .map(|e| e.has_rain.load(Ordering::Acquire))
        .unwrap_or(false)
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_set_calibration_tone(
    engine: *mut UnringEngine,
    active: bool,
    freq_hz: f32,
    gain: f32,
    ear: UnringEarTarget,
) {
    if let Some(eng) = engine.as_ref() {
        eng.update_params(|p| {
            p.tone_active = active;
            p.tone_freq_hz = (freq_hz as f64).clamp(100.0, 18_000.0);
            p.tone_gain = (gain as f64).clamp(0.0, 0.35);
            p.tone_ear = ear;
        });
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_clear_tap_buffer(engine: *mut UnringEngine) {
    if let Some(eng) = engine.as_ref() {
        eng.tap_ring.clear();
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_push_tap_interleaved(
    engine: *mut UnringEngine,
    in_interleaved: *const f32,
    in_channels: u32,
    frame_count: u32,
) {
    let Some(eng) = engine.as_ref() else {
        return;
    };
    if in_interleaved.is_null() || in_channels == 0 || frame_count == 0 {
        return;
    }
    let ch = in_channels as usize;
    let frames = frame_count as usize;
    for i in 0..frames {
        let base = i * ch;
        let l = *in_interleaved.add(base);
        let r = if ch > 1 {
            *in_interleaved.add(base + 1)
        } else {
            l
        };
        eng.tap_ring.push(l, r);
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_push_tap_planar(
    engine: *mut UnringEngine,
    in_left: *const f32,
    in_right: *const f32,
    frame_count: u32,
) {
    let Some(eng) = engine.as_ref() else {
        return;
    };
    if in_left.is_null() || frame_count == 0 {
        return;
    }
    let frames = frame_count as usize;
    for i in 0..frames {
        let l = *in_left.add(i);
        let r = if !in_right.is_null() {
            *in_right.add(i)
        } else {
            l
        };
        eng.tap_ring.push(l, r);
    }
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_render_interleaved(
    engine: *mut UnringEngine,
    use_tap_buffer: bool,
    out_interleaved: *mut f32,
    out_channels: u32,
    frame_count: u32,
) {
    let Some(eng) = engine.as_ref() else {
        return;
    };
    if out_interleaved.is_null() || out_channels == 0 || frame_count == 0 {
        return;
    }

    let st = &mut *eng.audio.get();
    eng.sync_audio_state(st);
    let capture_spectrum = eng.spectrum_enabled.load(Ordering::Relaxed);

    let frames = frame_count as usize;
    let out_ch = out_channels as usize;

    if use_tap_buffer {
        // Keep latency bounded (~30-45ms) if tap clock drifts slightly ahead of output clock
        let max_buf = (st.sample_rate * 0.055) as usize;
        let target_buf = (st.sample_rate * 0.015) as usize;
        eng.tap_ring.trim_if_drifted(max_buf.max(frames * 3), target_buf.max(frames));
    }

    let mut sys_active_frames = 0u64;
    let mut amb_active_frames = 0u64;
    let mut peak_pre = 0.0_f32;
    let mut peak_post = 0.0_f32;

    for i in 0..frames {
        let (sys_l, sys_r) = if use_tap_buffer {
            let (l, r, _) = eng.tap_ring.pop();
            (l, r)
        } else {
            (0.0, 0.0)
        };

        let p_in = sys_l.abs().max(sys_r.abs());
        if p_in > peak_pre {
            peak_pre = p_in;
        }

        let (out_l, out_r, sa, aa) = eng.process_stereo_frame(st, sys_l, sys_r, capture_spectrum);
        if sa {
            sys_active_frames += 1;
        }
        if aa {
            amb_active_frames += 1;
        }

        let p_out = out_l.abs().max(out_r.abs());
        if p_out > peak_post {
            peak_post = p_out;
        }

        let out_base = i * out_ch;
        *out_interleaved.add(out_base) = out_l;
        if out_ch > 1 {
            *out_interleaved.add(out_base + 1) = out_r;
        }
        for c in 2..out_ch {
            *out_interleaved.add(out_base + c) = 0.0;
        }
    }

    eng.record_telemetry(
        frames as u64,
        sys_active_frames,
        amb_active_frames,
        peak_pre,
        peak_post,
    );
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_render_planar(
    engine: *mut UnringEngine,
    use_tap_buffer: bool,
    out_left: *mut f32,
    out_right: *mut f32,
    frame_count: u32,
) {
    let Some(eng) = engine.as_ref() else {
        return;
    };
    if out_left.is_null() || frame_count == 0 {
        return;
    }

    let st = &mut *eng.audio.get();
    eng.sync_audio_state(st);
    let capture_spectrum = eng.spectrum_enabled.load(Ordering::Relaxed);

    let frames = frame_count as usize;
    if use_tap_buffer {
        let max_buf = (st.sample_rate * 0.055) as usize;
        let target_buf = (st.sample_rate * 0.015) as usize;
        eng.tap_ring.trim_if_drifted(max_buf.max(frames * 3), target_buf.max(frames));
    }

    let mut sys_active_frames = 0u64;
    let mut amb_active_frames = 0u64;
    let mut peak_pre = 0.0_f32;
    let mut peak_post = 0.0_f32;

    for i in 0..frames {
        let (sys_l, sys_r) = if use_tap_buffer {
            let (l, r, _) = eng.tap_ring.pop();
            (l, r)
        } else {
            (0.0, 0.0)
        };

        let p_in = sys_l.abs().max(sys_r.abs());
        if p_in > peak_pre {
            peak_pre = p_in;
        }

        let (out_l, out_r, sa, aa) = eng.process_stereo_frame(st, sys_l, sys_r, capture_spectrum);
        if sa {
            sys_active_frames += 1;
        }
        if aa {
            amb_active_frames += 1;
        }

        let p_out = out_l.abs().max(out_r.abs());
        if p_out > peak_post {
            peak_post = p_out;
        }

        *out_left.add(i) = out_l;
        if !out_right.is_null() {
            *out_right.add(i) = out_r;
        }
    }

    eng.record_telemetry(
        frames as u64,
        sys_active_frames,
        amb_active_frames,
        peak_pre,
        peak_post,
    );
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_get_spectrum(
    engine: *mut UnringEngine,
    out_pre_db: *mut f32,
    out_post_db: *mut f32,
    num_bins: usize,
    min_hz: f32,
    max_hz: f32,
) -> bool {
    let Some(eng) = engine.as_ref() else {
        return false;
    };
    if out_pre_db.is_null() || out_post_db.is_null() || num_bins == 0 {
        return false;
    }
    let sr = f64::from_bits(eng.sample_rate_bits.load(Ordering::Acquire));
    let pre = slice::from_raw_parts_mut(out_pre_db, num_bins);
    let post = slice::from_raw_parts_mut(out_post_db, num_bins);
    eng.spectrum
        .compute_log_spectrum(sr, pre, post, min_hz, max_hz);
    true
}

#[no_mangle]
pub unsafe extern "C" fn unring_engine_poll_activity(
    engine: *mut UnringEngine,
) -> UnringActivitySnapshot {
    let Some(eng) = engine.as_ref() else {
        return UnringActivitySnapshot::default();
    };
    if let Ok(mut retired) = eng.retired_rain.try_lock() {
        let _ = retired.take();
    }
    UnringActivitySnapshot {
        total_frames: eng.total_frames.swap(0, Ordering::AcqRel),
        active_system_frames: eng.active_system_frames.swap(0, Ordering::AcqRel),
        active_ambient_frames: eng.active_ambient_frames.swap(0, Ordering::AcqRel),
        peak_pre: f32::from_bits(eng.peak_pre_bits.swap(0, Ordering::AcqRel)),
        peak_post: f32::from_bits(eng.peak_post_bits.swap(0, Ordering::AcqRel)),
    }
}
