//! DeepFilterNet3 (`third_party/deep_filter`), the noise suppressor.
//!
//! RNNoise, which used to do the job alone, takes steady noise out (a fan,
//! a PC) but lets impulsive noise through: knocking on a wooden table came
//! out 6 dB down, and at full level while the user talked, because it also
//! opens the gate. DeepFilterNet3 is trained on those noises too.
//!
//! It works on the same 10 ms, 48 kHz frames as the rest of the crate, with
//! 20 ms more latency than RNNoise (two frames of lookahead). Its inference
//! (tract) allocates, unlike everything else on the audio thread.

use df::tract::ndarray::Array2;
use df::tract::{DfParams, DfTract, RuntimeParams, DEFAULT_MODEL};

use crate::{FRAME_SIZE, NATIVE_RATE};

const I16_SCALE: f32 = 32768.0;

/// DeepFilterNet's own post-filter: takes the frequencies it already holds
/// back further down. 0.02 is its authors' value. It is 5 to 13 dB more off
/// a crowd, applause, a keyboard or a piano, and costs speech in noise 0.1 dB
/// (SI-SDR), clean speech nothing.
const POST_FILTER_BETA: f32 = 0.02;
/// libDF skips its decoders on frames whose estimated SNR is above these
/// (35 dB by default): "clean speech, leave it". A knock in a quiet room is
/// exactly such a frame, so they always run.
const ALWAYS_PROCESS_DB: f32 = 100.0;
/// Below this estimated SNR a frame is taken as noise only and zeroed.
const NOISE_ONLY_DB: f32 = -15.0;

/// Blocks of room tone the model hears before its first real one.
const SETTLE_BLOCKS: usize = 50;
/// Scales the settling noise (low-passed white noise, RMS about 0.13) to
/// about -68 dBFS: a quiet room through a decent microphone.
const SETTLE_SCALE: f32 = 100.0;

/// Samples by which the output of [`DeepFilter::process`] trails its input:
/// the STFT's overlap plus the model's two frames of lookahead.
pub const LATENCY: usize = 3 * FRAME_SIZE;

/// Blocks a model that arrives mid-stream runs before its output is used:
/// until its lookahead and normalisation have heard the microphone, its
/// output is the settling noise.
pub const WARMUP_BLOCKS: u32 = 20;

/// What a block of inference may cost before it counts as a slow one. The
/// capture thread has 10 ms per block for everything; DeepFilterNet takes
/// about 1 ms on a 2017 laptop.
#[cfg(not(target_arch = "wasm32"))]
pub const BUDGET: std::time::Duration = std::time::Duration::from_millis(6);
/// Blocks a verdict spans, one second. The model is too slow when most of
/// them took over [`BUDGET`]: a thread that was held up (a screen share or
/// a camera starting, the machine hitching) has a few very long blocks, not
/// a majority of slow ones. An average over the last 64 blocks, which this
/// used to be, was over budget after one stall of a third of a second.
#[cfg(not(target_arch = "wasm32"))]
const COST_WINDOW_BLOCKS: u32 = 100;
/// Blocks the model sits out after a slow second, 5 s, doubling with each
/// slow second that follows up to [`BENCH_BLOCKS_MAX`], 30 s. It used to
/// climb to 5 min and never reset on a toggle or capture restart, so a
/// busy machine left knocks and claps coming through until the user left
/// and joined again.
#[cfg(not(target_arch = "wasm32"))]
pub const BENCH_BLOCKS: u32 = 500;
#[cfg(not(target_arch = "wasm32"))]
pub const BENCH_BLOCKS_MAX: u32 = 3_000;
/// Consecutive good seconds after which the next time out halves back
/// toward [`BENCH_BLOCKS`].
#[cfg(not(target_arch = "wasm32"))]
const BENCH_FORGIVEN_WINDOWS: u32 = 15;

/// Measures how much CPU time a block of inference actually used.
///
/// On Unix (Linux PulseAudio/PipeWire), WebRTC's capture thread runs at
/// normal `SCHED_OTHER` priority (unlike Windows WASAPI's real-time Pro
/// Audio thread), so wall-clock timing counted OS preemption by games or
/// the compositor against the model's budget. `CLOCK_THREAD_CPUTIME_ID`
/// still catches a genuinely slow or thermally throttled CPU without
/// blaming the model for scheduling jitter.
#[cfg(not(target_arch = "wasm32"))]
pub struct BlockTimer {
    #[cfg(unix)]
    cpu_start: Option<std::time::Duration>,
    wall_start: std::time::Instant,
}

#[cfg(not(target_arch = "wasm32"))]
impl BlockTimer {
    pub fn start() -> BlockTimer {
        BlockTimer {
            #[cfg(unix)]
            cpu_start: thread_cpu_time(),
            wall_start: std::time::Instant::now(),
        }
    }

    pub fn elapsed(&self) -> std::time::Duration {
        #[cfg(unix)]
        if let (Some(start), Some(now)) = (self.cpu_start, thread_cpu_time()) {
            return now.saturating_sub(start);
        }
        self.wall_start.elapsed()
    }
}

#[cfg(unix)]
fn thread_cpu_time() -> Option<std::time::Duration> {
    let mut ts = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: `ts` is a valid out-pointer to a `libc::timespec`.
    let rc = unsafe { libc::clock_gettime(libc::CLOCK_THREAD_CPUTIME_ID, &mut ts) };
    if rc == 0 && ts.tv_sec >= 0 && ts.tv_nsec >= 0 {
        Some(std::time::Duration::new(ts.tv_sec as u64, ts.tv_nsec as u32))
    } else {
        None
    }
}

/// Times the model's blocks and sits it out while the machine is too busy
/// for it.
#[cfg(not(target_arch = "wasm32"))]
pub struct CostMeter {
    blocks: u32,
    slow: u32,
    /// Blocks the model still sits out.
    bench: u32,
    next_bench: u32,
    good_windows: u32,
}

#[cfg(not(target_arch = "wasm32"))]
impl CostMeter {
    pub fn new() -> CostMeter {
        CostMeter {
            blocks: 0,
            slow: 0,
            bench: 0,
            next_bench: BENCH_BLOCKS,
            good_windows: 0,
        }
    }

    /// Clears any active time out and resets backoff (e.g. when the user
    /// toggles noise suppression off and on, or the capture restarts).
    pub fn reset(&mut self) {
        *self = CostMeter::new();
    }

    /// Whether the model sits this block out.
    pub fn benched(&self) -> bool {
        self.bench > 0
    }

    /// One block sat out. True when it was the last one: the model runs
    /// again from the next block.
    pub fn sit_out(&mut self) -> bool {
        self.bench = self.bench.saturating_sub(1);
        self.bench == 0
    }

    /// Adds the time of a block the model ran. At the end of a second most
    /// of whose blocks were over [`BUDGET`], the model is benched.
    pub fn add(&mut self, took: std::time::Duration) {
        self.blocks += 1;
        if took > BUDGET {
            self.slow += 1;
        }
        if self.blocks < COST_WINDOW_BLOCKS {
            return;
        }
        let too_slow = self.slow * 2 > self.blocks;
        self.blocks = 0;
        self.slow = 0;
        if too_slow {
            self.bench = self.next_bench;
            self.next_bench = (self.next_bench * 2).min(BENCH_BLOCKS_MAX);
            self.good_windows = 0;
        } else {
            self.good_windows = self.good_windows.saturating_add(1);
            if self.good_windows >= BENCH_FORGIVEN_WINDOWS {
                self.good_windows = 0;
                self.next_bench = (self.next_bench / 2).max(BENCH_BLOCKS);
            }
        }
    }
}

pub struct DeepFilter {
    model: DfTract,
    input: Array2<f32>,
    output: Array2<f32>,
}

impl DeepFilter {
    /// Builds the model: decompresses and optimises it, and lets it settle,
    /// a few hundred milliseconds natively. Never on the audio thread.
    pub fn new() -> Result<DeepFilter, String> {
        let params = DfParams::from_bytes(DEFAULT_MODEL).map_err(|e| format!("{e:#}"))?;
        let runtime = RuntimeParams::default_with_ch(1).with_thresholds(
            NOISE_ONLY_DB,
            ALWAYS_PROCESS_DB,
            ALWAYS_PROCESS_DB,
        )
        .with_post_filter(POST_FILTER_BETA);
        let model = DfTract::new(params, &runtime).map_err(|e| format!("{e:#}"))?;
        if model.hop_size != FRAME_SIZE || model.sr != NATIVE_RATE {
            return Err(format!(
                "model runs {} samples at {} Hz, the DSP {} at {}",
                model.hop_size, model.sr, FRAME_SIZE, NATIVE_RATE
            ));
        }
        let mut filter = DeepFilter {
            model,
            input: Array2::zeros((1, FRAME_SIZE)),
            output: Array2::zeros((1, FRAME_SIZE)),
        };
        filter.settle();
        Ok(filter)
    }

    /// Runs [`SETTLE_BLOCKS`] of a quiet room through the model. Its input
    /// normalisation starts far from any real microphone and takes about a
    /// second to get there; until then a knock half a second into a call
    /// came through at 20 dB down and opened the gate.
    fn settle(&mut self) {
        let mut state = 0x5eed_u64;
        let mut low = 0.0f32;
        let mut frame = [0.0f32; FRAME_SIZE];
        let mut out = [0.0f32; FRAME_SIZE];
        for _ in 0..SETTLE_BLOCKS {
            for s in frame.iter_mut() {
                state = state
                    .wrapping_mul(6364136223846793005)
                    .wrapping_add(1442695040888963407);
                let white = ((state >> 33) as f32 / (1u64 << 31) as f32) * 2.0 - 1.0;
                low += (white - low) * 0.1;
                *s = low * SETTLE_SCALE;
            }
            self.process(&frame, &mut out);
        }
    }

    /// Suppresses noise in one 480-sample frame of int16-scale audio.
    /// Returns the model's estimate of the frame's speech-to-noise ratio in
    /// dB, or `None` when inference failed and `output` holds the input.
    pub fn process(&mut self, input: &[f32], output: &mut [f32]) -> Option<f32> {
        for (d, s) in self.input.iter_mut().zip(input) {
            *d = s / I16_SCALE;
        }
        match self
            .model
            .process(self.input.view(), self.output.view_mut())
        {
            Ok(lsnr) => {
                for (d, s) in output.iter_mut().zip(self.output.iter()) {
                    *d = s * I16_SCALE;
                }
                Some(lsnr)
            }
            Err(_) => {
                output.copy_from_slice(input);
                None
            }
        }
    }
}
