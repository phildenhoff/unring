use std::f32::consts::FRAC_PI_2;
use std::sync::Arc;

const I16_TO_F32: f32 = 1.0 / 32768.0;

/// Seamless equal-power crossfade stereo i16 PCM looper for high-res user-supplied rain recordings.
/// Uses i16 storage (50% RAM of f32, bit-exact for 16-bit lossless FLAC) and never allocates on the audio thread.
pub struct RainLooper {
    buffer: Option<Arc<Vec<i16>>>,
    frame_count: usize,
    crossfade_frames: usize,
    playhead: usize,
    sample_rate: f64,
}

impl RainLooper {
    pub fn new(sample_rate: f64) -> Self {
        Self {
            buffer: None,
            frame_count: 0,
            crossfade_frames: 0,
            playhead: 0,
            sample_rate,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: f64) {
        self.sample_rate = sample_rate;
        self.recompute_crossfade();
    }

    /// Replaces the active rain buffer and returns the previous one so callers can drop it off the audio thread.
    pub fn swap_buffer(&mut self, data: Option<Arc<Vec<i16>>>) -> Option<Arc<Vec<i16>>> {
        let old = self.buffer.take();
        if let Some(buf) = data {
            let frames = buf.len() / 2;
            if frames >= 64 {
                self.buffer = Some(buf);
                self.frame_count = frames;
                self.playhead = 0;
                self.recompute_crossfade();
                return old;
            }
        }
        self.frame_count = 0;
        self.crossfade_frames = 0;
        self.playhead = 0;
        old
    }

    pub fn has_buffer(&self) -> bool {
        self.buffer.is_some() && self.frame_count > 0
    }

    fn recompute_crossfade(&mut self) {
        if self.frame_count == 0 {
            self.crossfade_frames = 0;
            return;
        }
        // Up to 2.5 seconds equal-power crossfade, capped at 1/4 of file length
        let target = (self.sample_rate * 2.5) as usize;
        self.crossfade_frames = target.min(self.frame_count / 4).max(1);
    }

    #[inline(always)]
    pub fn next_frame(&mut self) -> (f32, f32) {
        let Some(ref buf) = self.buffer else {
            return (0.0, 0.0);
        };
        let total = self.frame_count;
        let xfade = self.crossfade_frames;
        let loop_len = total - xfade;
        if loop_len == 0 {
            return (0.0, 0.0);
        }

        let pos = self.playhead;
        let out = if pos < xfade {
            let t = pos as f32 / xfade as f32;
            let fade_in = (t * FRAC_PI_2).sin() * I16_TO_F32;
            let fade_out = (t * FRAC_PI_2).cos() * I16_TO_F32;

            let head_idx = pos * 2;
            let tail_idx = (loop_len + pos) * 2;

            let l = buf[head_idx] as f32 * fade_in + buf[tail_idx] as f32 * fade_out;
            let r = buf[head_idx + 1] as f32 * fade_in + buf[tail_idx + 1] as f32 * fade_out;
            (l, r)
        } else {
            let idx = pos * 2;
            (buf[idx] as f32 * I16_TO_F32, buf[idx + 1] as f32 * I16_TO_F32)
        };

        self.playhead += 1;
        if self.playhead >= loop_len {
            self.playhead = 0;
        }

        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_equal_power_crossfade_constant_energy() {
        let mut looper = RainLooper::new(48_000.0);
        let frames = 4000;
        let data = vec![16384_i16; frames * 2]; // 0.5 linear
        looper.swap_buffer(Some(Arc::new(data)));
        assert!(looper.has_buffer());

        let mut prev = looper.next_frame().0;
        for _ in 0..10_000 {
            let cur = looper.next_frame().0;
            assert!((cur - prev).abs() < 0.02, "Discontinuity detected: {} -> {}", prev, cur);
            assert!(cur >= 0.49 && cur <= 0.72, "Unexpected amplitude: {}", cur);
            prev = cur;
        }
    }
}
