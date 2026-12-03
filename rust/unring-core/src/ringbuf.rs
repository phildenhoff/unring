use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicUsize, Ordering};

/// Power-of-two capacity in stereo frames (~340ms at 48 kHz, plenty for Core Audio jitter).
const RING_FRAMES: usize = 16384;
const RING_MASK: usize = RING_FRAMES - 1;

/// Lock-free single-producer single-consumer (SPSC) stereo audio ring buffer.
/// Producer: Core Audio Process Tap IOProc thread.
/// Consumer: Core Audio Physical Output IOProc thread.
pub struct StereoRingBuffer {
    left: Box<[UnsafeCell<f32>; RING_FRAMES]>,
    right: Box<[UnsafeCell<f32>; RING_FRAMES]>,
    write_idx: AtomicUsize,
    read_idx: AtomicUsize,
}

unsafe impl Sync for StereoRingBuffer {}
unsafe impl Send for StereoRingBuffer {}

impl StereoRingBuffer {
    pub fn new() -> Self {
        let l: Vec<UnsafeCell<f32>> = (0..RING_FRAMES).map(|_| UnsafeCell::new(0.0)).collect();
        let r: Vec<UnsafeCell<f32>> = (0..RING_FRAMES).map(|_| UnsafeCell::new(0.0)).collect();
        Self {
            left: l.into_boxed_slice().try_into().ok().unwrap(),
            right: r.into_boxed_slice().try_into().ok().unwrap(),
            write_idx: AtomicUsize::new(0),
            read_idx: AtomicUsize::new(0),
        }
    }

    pub fn clear(&self) {
        let w = self.write_idx.load(Ordering::Acquire);
        self.read_idx.store(w, Ordering::Release);
    }

    /// Number of stereo frames currently buffered.
    #[cfg(test)]
    #[inline(always)]
    pub fn available(&self) -> usize {
        let w = self.write_idx.load(Ordering::Acquire);
        let r = self.read_idx.load(Ordering::Acquire);
        w.wrapping_sub(r)
    }

    /// Push one stereo frame from the Tap producer thread. Drops oldest frame if full.
    #[inline(always)]
    pub fn push(&self, l: f32, r: f32) {
        let w = self.write_idx.load(Ordering::Relaxed);
        let rd = self.read_idx.load(Ordering::Acquire);
        if w.wrapping_sub(rd) >= RING_FRAMES - 1 {
            // Buffer full: advance read pointer to keep latency bounded
            self.read_idx.store(rd.wrapping_add(1), Ordering::Release);
        }
        let slot = w & RING_MASK;
        unsafe {
            *self.left[slot].get() = l;
            *self.right[slot].get() = r;
        }
        self.write_idx.store(w.wrapping_add(1), Ordering::Release);
    }

    /// Trim excess buffered frames if drift exceeds ~45ms so latency stays ultra-low.
    #[inline(always)]
    pub fn trim_if_drifted(&self, max_frames: usize, target_frames: usize) {
        let w = self.write_idx.load(Ordering::Acquire);
        let r = self.read_idx.load(Ordering::Relaxed);
        let avail = w.wrapping_sub(r);
        if avail > max_frames {
            let skip = avail - target_frames;
            self.read_idx.store(r.wrapping_add(skip), Ordering::Release);
        }
    }

    /// Pop one stereo frame on the Output consumer thread. Returns (0, 0) on underrun.
    #[inline(always)]
    pub fn pop(&self) -> (f32, f32, bool) {
        let r = self.read_idx.load(Ordering::Relaxed);
        let w = self.write_idx.load(Ordering::Acquire);
        if r == w {
            return (0.0, 0.0, false);
        }
        let slot = r & RING_MASK;
        let (l, rv) = unsafe { (*self.left[slot].get(), *self.right[slot].get()) };
        self.read_idx.store(r.wrapping_add(1), Ordering::Release);
        (l, rv, true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_ring_buffer_fifo() {
        let rb = StereoRingBuffer::new();
        for i in 0..500 {
            rb.push(i as f32, -(i as f32));
        }
        assert_eq!(rb.available(), 500);
        for i in 0..500 {
            let (l, r, ok) = rb.pop();
            assert!(ok);
            assert_eq!(l, i as f32);
            assert_eq!(r, -(i as f32));
        }
        let (_, _, ok) = rb.pop();
        assert!(!ok);
    }
}
