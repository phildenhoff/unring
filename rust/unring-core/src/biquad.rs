use std::f64::consts::PI;

#[derive(Clone, Copy, Debug)]
struct Complex {
    re: f64,
    im: f64,
}

impl Complex {
    fn new(re: f64, im: f64) -> Self {
        Self { re, im }
    }

    fn add(self, rhs: Self) -> Self {
        Self::new(self.re + rhs.re, self.im + rhs.im)
    }

    fn sub(self, rhs: Self) -> Self {
        Self::new(self.re - rhs.re, self.im - rhs.im)
    }

    fn mul(self, rhs: Self) -> Self {
        Self::new(
            self.re * rhs.re - self.im * rhs.im,
            self.re * rhs.im + self.im * rhs.re,
        )
    }

    fn div(self, rhs: Self) -> Self {
        let d = rhs.re * rhs.re + rhs.im * rhs.im;
        Self::new(
            (self.re * rhs.re + self.im * rhs.im) / d,
            (self.im * rhs.re - self.re * rhs.im) / d,
        )
    }

    fn sqrt(self) -> Self {
        let r = (self.re * self.re + self.im * self.im).sqrt();
        let theta = self.im.atan2(self.re);
        let sr = r.sqrt();
        Self::new(sr * (theta * 0.5).cos(), sr * (theta * 0.5).sin())
    }

    fn norm_sq(self) -> f64 {
        self.re * self.re + self.im * self.im
    }
}

/// Direct Form II Transposed biquad section in f64 for high precision at all sample rates.
#[derive(Clone, Copy, Debug)]
pub struct Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1: f64,
    z2: f64,
}

impl Biquad {
    pub fn identity() -> Self {
        Self {
            b0: 1.0,
            b1: 0.0,
            b2: 0.0,
            a1: 0.0,
            a2: 0.0,
            z1: 0.0,
            z2: 0.0,
        }
    }

    /// Build a biquad from a complex-conjugate digital pole pair `p` and digital zeros on unit circle at `cos_w0`.
    /// Normalized so DC gain (z = 1) is 1.0.
    fn from_digital_pole_and_notch_zero(p: Complex, cos_w0: f64) -> Self {
        let a1 = -2.0 * p.re;
        let a2 = p.norm_sq();
        // Numerator: (1 - 2*cos(w0)*z^-1 + z^-2)
        // DC gain at z=1: (2 - 2*cos_w0) / (1 + a1 + a2)
        let num_dc = 2.0 - 2.0 * cos_w0;
        let den_dc = 1.0 + a1 + a2;
        let g = if num_dc.abs() > 1e-12 {
            den_dc / num_dc
        } else {
            1.0
        };
        Self {
            b0: g,
            b1: -2.0 * cos_w0 * g,
            b2: g,
            a1,
            a2,
            z1: 0.0,
            z2: 0.0,
        }
    }

    #[inline(always)]
    pub fn process(&mut self, x: f64) -> f64 {
        let y = self.b0 * x + self.z1;
        self.z1 = self.b1 * x - self.a1 * y + self.z2;
        self.z2 = self.b2 * x - self.a2 * y;
        y
    }

    pub fn reset(&mut self) {
        self.z1 = 0.0;
        self.z2 = 0.0;
    }

    pub fn copy_coeffs_from(&mut self, other: &Biquad) {
        self.b0 = other.b0;
        self.b1 = other.b1;
        self.b2 = other.b2;
        self.a1 = other.a1;
        self.a2 = other.a2;
    }

    /// Constant-0-dB-peak-gain bandpass filter (RBJ Audio EQ Cookbook) for tuning masking noise
    /// around the user's tinnitus frequency.
    pub fn configure_bandpass(&mut self, center_hz: f64, q: f64, sample_rate: f64) {
        let nyquist = sample_rate * 0.5;
        let f0 = center_hz.clamp(120.0, nyquist * 0.92);
        let w0 = 2.0 * PI * f0 / sample_rate;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q.max(0.25));

        let a0 = 1.0 + alpha;
        self.b0 = alpha / a0;
        self.b1 = 0.0;
        self.b2 = -alpha / a0;
        self.a1 = (-2.0 * cos_w0) / a0;
        self.a2 = (1.0 - alpha) / a0;
    }

    /// Magnitude response |H(e^{jw})| at frequency `freq_hz` (used in unit tests).
    #[cfg(test)]
    pub fn magnitude_at(&self, freq_hz: f64, sample_rate: f64) -> f64 {
        let w = 2.0 * PI * freq_hz / sample_rate;
        let z1 = Complex::new(w.cos(), -w.sin());
        let z2 = Complex::new((2.0 * w).cos(), -(2.0 * w).sin());
        let num = Complex::new(self.b0, 0.0)
            .add(z1.mul(Complex::new(self.b1, 0.0)))
            .add(z2.mul(Complex::new(self.b2, 0.0)));
        let den = Complex::new(1.0, 0.0)
            .add(z1.mul(Complex::new(self.a1, 0.0)))
            .add(z2.mul(Complex::new(self.a2, 0.0)));
        let h = num.div(den);
        h.norm_sq().sqrt()
    }
}

/// 6th-order Butterworth Band-Stop (Notch) Filter (3 cascaded biquad sections).
/// Provides maximally flat 0 dB passband outside the notch, steep -36 dB/oct skirts,
/// exact -3 dB cutoffs at f0 * 2^(-width/2) and f0 * 2^(+width/2), and >70 dB null at f0.
#[derive(Clone, Copy, Debug)]
pub struct ButterworthNotchFilter {
    sections: [Biquad; 3],
    bypassed: bool,
}

impl ButterworthNotchFilter {
    pub fn new() -> Self {
        Self {
            sections: [Biquad::identity(); 3],
            bypassed: true,
        }
    }

    pub fn reset(&mut self) {
        for s in &mut self.sections {
            s.reset();
        }
    }

    /// Configure the 6th-order Butterworth band-stop filter for `center_hz`, `width_octaves` (0.5 or 1.0),
    /// and `sample_rate`. Keeps filter delay state intact for smooth updates unless bypassed changes.
    pub fn configure(&mut self, center_hz: f64, width_octaves: f64, sample_rate: f64, enabled: bool) {
        if !enabled || sample_rate <= 0.0 {
            self.bypassed = true;
            return;
        }

        let nyquist = sample_rate * 0.5;
        let half_pow = 2.0_f64.powf(width_octaves * 0.5);
        let f1 = (center_hz / half_pow).clamp(20.0, nyquist * 0.94);
        let f2 = (center_hz * half_pow).clamp(f1 + 5.0, nyquist * 0.96);

        if f2 <= f1 + 1.0 || f1 >= nyquist * 0.94 {
            self.bypassed = true;
            return;
        }

        self.bypassed = false;

        // Pre-warp digital band edges (with bilinear K = 1 -> s = (z-1)/(z+1))
        let w1 = (PI * f1 / sample_rate).tan();
        let w2 = (PI * f2 / sample_rate).tan();
        let w0_sq = w1 * w2;
        let bw = w2 - w1;

        // Exact digital center notch angle: cos(w0_digital) = (1 - w0_sq) / (1 + w0_sq)
        let cos_w0 = (1.0 - w0_sq) / (1.0 + w0_sq);

        // 3rd-order Butterworth normalized lowpass prototype poles:
        // p0 = -1
        // p1 = -0.5 + j * sqrt(3)/2
        // p2 = -0.5 - j * sqrt(3)/2  (conjugate of p1)
        // Band-stop transformation: s_lp = (bw * s) / (s^2 + w0_sq)
        // => s^2 - (bw / p_k) * s + w0_sq = 0
        let proto_poles = [
            Complex::new(-1.0, 0.0),
            Complex::new(-0.5, 3.0_f64.sqrt() * 0.5),
        ];

        let mut digital_poles = [Complex::new(0.0, 0.0); 3];
        let mut idx = 0;

        // Pole 0 (real prototype pole -> 1 conjugate pair of analog poles -> 1 biquad)
        {
            let p = proto_poles[0];
            let b_over_p = Complex::new(bw, 0.0).div(p);
            let half_b = Complex::new(b_over_p.re * 0.5, b_over_p.im * 0.5);
            let disc = half_b.mul(half_b).sub(Complex::new(w0_sq, 0.0)).sqrt();
            let s_plus = half_b.add(disc);
            // Bilinear map: z = (1 + s) / (1 - s)
            let z = Complex::new(1.0, 0.0).add(s_plus).div(Complex::new(1.0, 0.0).sub(s_plus));
            digital_poles[idx] = z;
            idx += 1;
        }

        // Pole 1 (complex prototype pole -> 2 distinct analog poles, whose conjugates come from p2 -> 2 biquads)
        {
            let p = proto_poles[1];
            let b_over_p = Complex::new(bw, 0.0).div(p);
            let half_b = Complex::new(b_over_p.re * 0.5, b_over_p.im * 0.5);
            let disc = half_b.mul(half_b).sub(Complex::new(w0_sq, 0.0)).sqrt();
            let s1 = half_b.add(disc);
            let s2 = half_b.sub(disc);

            let z1 = Complex::new(1.0, 0.0).add(s1).div(Complex::new(1.0, 0.0).sub(s1));
            let z2 = Complex::new(1.0, 0.0).add(s2).div(Complex::new(1.0, 0.0).sub(s2));
            digital_poles[idx] = z1;
            idx += 1;
            digital_poles[idx] = z2;
        }

        for i in 0..3 {
            let designed = Biquad::from_digital_pole_and_notch_zero(digital_poles[i], cos_w0);
            self.sections[i].copy_coeffs_from(&designed);
        }
    }

    #[inline(always)]
    pub fn process(&mut self, x: f64) -> f64 {
        if self.bypassed {
            return x;
        }
        let y0 = self.sections[0].process(x);
        let y1 = self.sections[1].process(y0);
        self.sections[2].process(y1)
    }

    #[cfg(test)]
    pub fn magnitude_db(&self, freq_hz: f64, sample_rate: f64) -> f64 {
        if self.bypassed {
            return 0.0;
        }
        let mag = self.sections[0].magnitude_at(freq_hz, sample_rate)
            * self.sections[1].magnitude_at(freq_hz, sample_rate)
            * self.sections[2].magnitude_at(freq_hz, sample_rate);
        20.0 * mag.max(1e-12).log10()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_half_octave_notch_response_is_surgical() {
        let sr = 48_000.0;
        let f0 = 6_000.0;
        let width = 0.5; // half octave: ~5045 Hz to ~7135 Hz
        let mut filter = ButterworthNotchFilter::new();
        filter.configure(f0, width, sr, true);

        let f_low = f0 / 2.0_f64.powf(width * 0.5);
        let f_high = f0 * 2.0_f64.powf(width * 0.5);

        // Passband far outside notch must be flat (~0 dB)
        assert!(filter.magnitude_db(500.0, sr).abs() < 0.05);
        assert!(filter.magnitude_db(2_000.0, sr).abs() < 0.05);
        assert!(filter.magnitude_db(3_500.0, sr).abs() < 0.25);
        assert!(filter.magnitude_db(12_000.0, sr).abs() < 0.1);

        // Exact -3 dB band edges
        let db_low = filter.magnitude_db(f_low, sr);
        let db_high = filter.magnitude_db(f_high, sr);
        assert!((db_low - (-3.01)).abs() < 0.15, "db_low was {}", db_low);
        assert!((db_high - (-3.01)).abs() < 0.15, "db_high was {}", db_high);

        // Deep null at center frequency
        let db_center = filter.magnitude_db(f0, sr);
        assert!(db_center < -60.0, "db_center was {}", db_center);
    }

    #[test]
    fn test_one_octave_notch_response_is_surgical() {
        let sr = 48_000.0;
        let f0 = 4_000.0;
        let width = 1.0; // one octave: ~2828 Hz to ~5657 Hz
        let mut filter = ButterworthNotchFilter::new();
        filter.configure(f0, width, sr, true);

        let f_low = f0 / 2.0_f64.powf(0.5);
        let f_high = f0 * 2.0_f64.powf(0.5);

        assert!(filter.magnitude_db(1_000.0, sr).abs() < 0.05);
        assert!(filter.magnitude_db(12_000.0, sr).abs() < 0.05);
        assert!((filter.magnitude_db(f_low, sr) - (-3.01)).abs() < 0.15);
        assert!((filter.magnitude_db(f_high, sr) - (-3.01)).abs() < 0.15);
        assert!(filter.magnitude_db(f0, sr) < -60.0);
    }
}
