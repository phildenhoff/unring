use std::f64::consts::TAU;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum EarTarget {
    Both = 0,
    Left = 1,
    Right = 2,
}

/// Pure sine wave generator with smooth gain & frequency ramping for safe tinnitus pitch calibration.
pub struct CalibrationTone {
    sample_rate: f64,
    phase: f64,
    target_freq: f64,
    current_freq: f64,
    target_gain: f64,
    current_gain: f64,
    ear: EarTarget,
}

impl CalibrationTone {
    pub fn new(sample_rate: f64) -> Self {
        Self {
            sample_rate: sample_rate.max(8000.0),
            phase: 0.0,
            target_freq: 4000.0,
            current_freq: 4000.0,
            target_gain: 0.0,
            current_gain: 0.0,
            ear: EarTarget::Both,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: f64) {
        self.sample_rate = sample_rate.max(8000.0);
    }

    pub fn configure(&mut self, active: bool, freq_hz: f64, gain: f64, ear: EarTarget) {
        self.target_freq = freq_hz.clamp(100.0, (self.sample_rate * 0.45).min(18_000.0));
        // Hard safety ceiling at 0.35 linear (~-9 dBFS) so a pure sine tone can never blast ears
        let safe_gain = gain.clamp(0.0, 0.35);
        self.target_gain = if active { safe_gain } else { 0.0 };
        self.ear = ear;
    }

    #[inline(always)]
    pub fn next_frame(&mut self) -> (f32, f32) {
        // ~15ms smooth ramp for gain, ~8ms for frequency
        let gain_alpha = 1.0 - (-1.0 / (self.sample_rate * 0.015)).exp();
        let freq_alpha = 1.0 - (-1.0 / (self.sample_rate * 0.008)).exp();

        self.current_gain += (self.target_gain - self.current_gain) * gain_alpha;
        self.current_freq += (self.target_freq - self.current_freq) * freq_alpha;

        if self.current_gain < 1e-6 && self.target_gain == 0.0 {
            self.current_gain = 0.0;
            return (0.0, 0.0);
        }

        let sample = (self.phase.sin() * self.current_gain) as f32;
        self.phase += TAU * self.current_freq / self.sample_rate;
        if self.phase >= TAU {
            self.phase -= TAU;
        }

        match self.ear {
            EarTarget::Both => (sample, sample),
            EarTarget::Left => (sample, 0.0),
            EarTarget::Right => (0.0, sample),
        }
    }
}
