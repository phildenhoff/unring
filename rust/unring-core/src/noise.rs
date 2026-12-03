/// Fast decorrelated stereo noise generators (White, Pink via Paul Kellet filter, Brown via leaky integrator).

struct XorShift64 {
    state: u64,
}

impl XorShift64 {
    fn new(seed: u64) -> Self {
        Self {
            state: if seed == 0 { 0x9E37_79B9_7F4A_7C15 } else { seed },
        }
    }

    #[inline(always)]
    fn next_f32(&mut self) -> f32 {
        let mut x = self.state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.state = x;
        // Convert top 24 bits to [-1.0, 1.0]
        let u = (x >> 40) as u32;
        (u as f32 / 8_388_608.0) - 1.0
    }
}

struct PinkChannel {
    b0: f32,
    b1: f32,
    b2: f32,
    b3: f32,
    b4: f32,
    b5: f32,
    b6: f32,
}

impl PinkChannel {
    fn new() -> Self {
        Self {
            b0: 0.0,
            b1: 0.0,
            b2: 0.0,
            b3: 0.0,
            b4: 0.0,
            b5: 0.0,
            b6: 0.0,
        }
    }

    #[inline(always)]
    fn next(&mut self, white: f32) -> f32 {
        self.b0 = 0.99886 * self.b0 + white * 0.0555179;
        self.b1 = 0.99332 * self.b1 + white * 0.0750759;
        self.b2 = 0.96900 * self.b2 + white * 0.1538520;
        self.b3 = 0.86650 * self.b3 + white * 0.3104856;
        self.b4 = 0.55000 * self.b4 + white * 0.5329522;
        self.b5 = -0.7616 * self.b5 - white * 0.0168980;
        let pink = self.b0 + self.b1 + self.b2 + self.b3 + self.b4 + self.b5 + self.b6 + white * 0.5362;
        self.b6 = white * 0.115926;
        pink * 0.08
    }
}

struct BrownChannel {
    last: f32,
}

impl BrownChannel {
    fn new() -> Self {
        Self { last: 0.0 }
    }

    #[inline(always)]
    fn next(&mut self, white: f32) -> f32 {
        self.last = (self.last + 0.02 * white) * 0.996;
        self.last = self.last.clamp(-1.0, 1.0);
        self.last * 1.8
    }
}

pub struct StereoNoiseGenerator {
    rng_l: XorShift64,
    rng_r: XorShift64,
    pink_l: PinkChannel,
    pink_r: PinkChannel,
    brown_l: BrownChannel,
    brown_r: BrownChannel,
}

impl StereoNoiseGenerator {
    pub fn new() -> Self {
        Self {
            rng_l: XorShift64::new(0xA5A5_1234_5678_9ABC),
            rng_r: XorShift64::new(0x5A5A_FEDC_BA98_7654),
            pink_l: PinkChannel::new(),
            pink_r: PinkChannel::new(),
            brown_l: BrownChannel::new(),
            brown_r: BrownChannel::new(),
        }
    }

    #[inline(always)]
    pub fn next_white(&mut self) -> (f32, f32) {
        (self.rng_l.next_f32() * 0.22, self.rng_r.next_f32() * 0.22)
    }

    #[inline(always)]
    pub fn next_pink(&mut self) -> (f32, f32) {
        let wl = self.rng_l.next_f32();
        let wr = self.rng_r.next_f32();
        (self.pink_l.next(wl), self.pink_r.next(wr))
    }

    #[inline(always)]
    pub fn next_brown(&mut self) -> (f32, f32) {
        let wl = self.rng_l.next_f32();
        let wr = self.rng_r.next_f32();
        (self.brown_l.next(wl), self.brown_r.next(wr))
    }
}
