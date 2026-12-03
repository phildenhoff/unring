use std::f32::consts::TAU;
use std::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
use std::sync::Mutex;

pub const FFT_SIZE: usize = 2048;

/// Lock-free, data-race-free ring buffer for audio-thread capture + UI-thread radix-2 FFT.
pub struct SpectrumAnalyzer {
    pre_ring: Box<[AtomicU32; FFT_SIZE]>,
    post_ring: Box<[AtomicU32; FFT_SIZE]>,
    write_pos: AtomicUsize,
    window: [f32; FFT_SIZE],
    smoothing: Mutex<(Vec<f32>, Vec<f32>)>,
}

impl SpectrumAnalyzer {
    pub fn new() -> Self {
        let mut window = [0.0_f32; FFT_SIZE];
        for i in 0..FFT_SIZE {
            window[i] = 0.5 * (1.0 - (TAU * i as f32 / (FFT_SIZE - 1) as f32).cos());
        }
        let pre_vec: Vec<AtomicU32> = (0..FFT_SIZE).map(|_| AtomicU32::new(0)).collect();
        let post_vec: Vec<AtomicU32> = (0..FFT_SIZE).map(|_| AtomicU32::new(0)).collect();
        Self {
            pre_ring: pre_vec.into_boxed_slice().try_into().ok().unwrap(),
            post_ring: post_vec.into_boxed_slice().try_into().ok().unwrap(),
            write_pos: AtomicUsize::new(0),
            window,
            smoothing: Mutex::new((Vec::new(), Vec::new())),
        }
    }

    /// Push one mono-summed pre/post sample pair on the audio thread (zero locks, zero allocations).
    #[inline(always)]
    pub fn push_sample(&self, pre: f32, post: f32) {
        let pos = self.write_pos.load(Ordering::Relaxed);
        self.pre_ring[pos].store(pre.to_bits(), Ordering::Relaxed);
        self.post_ring[pos].store(post.to_bits(), Ordering::Relaxed);
        self.write_pos
            .store((pos + 1) & (FFT_SIZE - 1), Ordering::Release);
    }

    /// Compute logarithmically spaced dB spectrum on the UI thread.
    pub fn compute_log_spectrum(
        &self,
        sample_rate: f64,
        out_pre_db: &mut [f32],
        out_post_db: &mut [f32],
        min_hz: f32,
        max_hz: f32,
    ) {
        let num_bins = out_pre_db.len().min(out_post_db.len());
        if num_bins == 0 || sample_rate <= 0.0 {
            return;
        }

        let pos = self.write_pos.load(Ordering::Acquire);

        let mut pre_re = [0.0_f32; FFT_SIZE];
        let mut pre_im = [0.0_f32; FFT_SIZE];
        let mut post_re = [0.0_f32; FFT_SIZE];
        let mut post_im = [0.0_f32; FFT_SIZE];

        for i in 0..FFT_SIZE {
            let idx = (pos + i) & (FFT_SIZE - 1);
            let w = self.window[i];
            pre_re[i] = f32::from_bits(self.pre_ring[idx].load(Ordering::Relaxed)) * w;
            post_re[i] = f32::from_bits(self.post_ring[idx].load(Ordering::Relaxed)) * w;
        }

        fft_radix2(&mut pre_re, &mut pre_im);
        fft_radix2(&mut post_re, &mut post_im);

        let nyquist = (sample_rate * 0.5) as f32;
        let lo = min_hz.max(20.0);
        let hi = max_hz.min(nyquist);
        let log_lo = lo.ln();
        let log_hi = hi.ln();
        let bin_hz = sample_rate as f32 / FFT_SIZE as f32;
        let norm = 2.0 / (FFT_SIZE as f32 * 0.5);

        let mut guard = self.smoothing.lock().unwrap();
        let (ref mut smoothed_pre, ref mut smoothed_post) = *guard;
        if smoothed_pre.len() != num_bins {
            *smoothed_pre = vec![-100.0; num_bins];
            *smoothed_post = vec![-100.0; num_bins];
        }

        for b in 0..num_bins {
            let t0 = b as f32 / num_bins as f32;
            let t1 = (b + 1) as f32 / num_bins as f32;
            let f0 = (log_lo + (log_hi - log_lo) * t0).exp();
            let f1 = (log_lo + (log_hi - log_lo) * t1).exp();

            let k0 = ((f0 / bin_hz).floor() as usize).clamp(1, FFT_SIZE / 2 - 1);
            let k1 = ((f1 / bin_hz).ceil() as usize).clamp(k0 + 1, FFT_SIZE / 2);

            let mut max_pre = 0.0_f32;
            let mut max_post = 0.0_f32;
            for k in k0..k1 {
                let mp = (pre_re[k] * pre_re[k] + pre_im[k] * pre_im[k]).sqrt() * norm;
                let mq = (post_re[k] * post_re[k] + post_im[k] * post_im[k]).sqrt() * norm;
                if mp > max_pre {
                    max_pre = mp;
                }
                if mq > max_post {
                    max_post = mq;
                }
            }

            let db_pre = (20.0 * max_pre.max(1e-5).log10()).clamp(-100.0, 0.0);
            let db_post = (20.0 * max_post.max(1e-5).log10()).clamp(-100.0, 0.0);

            let sp = smoothed_pre[b];
            smoothed_pre[b] = if db_pre > sp {
                sp * 0.35 + db_pre * 0.65
            } else {
                sp * 0.78 + db_pre * 0.22
            };

            let sq = smoothed_post[b];
            smoothed_post[b] = if db_post > sq {
                sq * 0.35 + db_post * 0.65
            } else {
                sq * 0.78 + db_post * 0.22
            };

            out_pre_db[b] = smoothed_pre[b];
            out_post_db[b] = smoothed_post[b];
        }
    }
}

fn fft_radix2(re: &mut [f32; FFT_SIZE], im: &mut [f32; FFT_SIZE]) {
    let n = FFT_SIZE;
    let mut j = 0usize;
    for i in 1..n {
        let mut bit = n >> 1;
        while (j & bit) != 0 {
            j ^= bit;
            bit >>= 1;
        }
        j ^= bit;
        if i < j {
            re.swap(i, j);
            im.swap(i, j);
        }
    }

    let mut len = 2usize;
    while len <= n {
        let half = len >> 1;
        let angle = -TAU / len as f32;
        let wlen_re = angle.cos();
        let wlen_im = angle.sin();
        let mut i = 0usize;
        while i < n {
            let mut w_re = 1.0_f32;
            let mut w_im = 0.0_f32;
            for k in 0..half {
                let u_re = re[i + k];
                let u_im = im[i + k];
                let t_re = re[i + k + half] * w_re - im[i + k + half] * w_im;
                let t_im = re[i + k + half] * w_im + im[i + k + half] * w_re;
                re[i + k] = u_re + t_re;
                im[i + k] = u_im + t_im;
                re[i + k + half] = u_re - t_re;
                im[i + k + half] = u_im - t_im;

                let next_w_re = w_re * wlen_re - w_im * wlen_im;
                w_im = w_re * wlen_im + w_im * wlen_re;
                w_re = next_w_re;
            }
            i += len;
        }
        len <<= 1;
    }
}
