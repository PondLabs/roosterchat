//! Gives back the human sounds DeepFilterNet takes for noise.
//!
//! The model keeps speech and removes everything else, and a laugh, a
//! scream, a whistle, singing or a very quiet voice is "everything else" to
//! it: at the shipping settings laughter lost 29 dB and a scream was gone.
//! This stage looks for sounds the model is removing that have a pitch and
//! stand out from the room, and puts the microphone back for as long as they
//! last.
//!
//! Pitch is what tells them from the noises people complain about: a knock,
//! a key, a clap or a mouse click has none, or not for 30 ms; a fan or hum
//! that has one does not stand out from the room for long, because the
//! room's level follows it. RNNoise's speech probability does not tell them
//! apart (a third of a laugh, two thirds of a vacuum cleaner). What pitch
//! cannot tell is who made the sound: music, a dog and a crying child come
//! back too, which is why this can be turned off
//! (`Params::keep_vocal_sounds`).
//!
//! Nothing happens while the model keeps what the microphone hears, so
//! speech is still cleaned the way it was.

use crate::dfn;
use crate::highpass::{HighPass, CUTOFF_HZ};
use crate::{level_dbfs, FRAME_SIZE, NATIVE_RATE};

/// Pitch is looked for at a third of the rate: 16 kHz.
const DECIMATE: usize = 3;
const PITCH_BLOCK: usize = FRAME_SIZE / DECIMATE;
/// The window compared with itself, 20 ms, and the longest and shortest
/// period tried: 100 Hz (a male laugh) to 3.2 kHz (a whistle).
const WINDOW: usize = 2 * PITCH_BLOCK;
const MAX_LAG: usize = 160;
const MIN_LAG: usize = 5;
const HISTORY: usize = WINDOW + MAX_LAG;

/// How alike a sound has to be to itself one period earlier, 0 to 1. At 0.6
/// knuckles on a table and distant chatter passed for pitched.
const PITCHED: f32 = 0.7;
/// Blocks in a row that have to be pitched. At 3 (what the model's output
/// trails the microphone by, so nothing was cut off the start) a restaurant's
/// chatter and a song next door passed: something in them is always pitched
/// for 30 ms, and then the hold below kept all of it. At 8 they are removed,
/// and what the wait costs a laugh, a shout or a quiet voice is under 1 dB
/// (tests/vocal_sounds.rs).
const RUN_BLOCKS: u32 = 8;
/// How far above the room's level a sound has to be.
const ABOVE_ROOM_DB: f32 = 10.0;
/// The room's level follows a quieter block at this fraction of the
/// difference and a louder one by at most this many dB: 6 dB a second.
const ROOM_FALL: f32 = 0.05;
const ROOM_RISE_DB: f32 = 0.06;
/// A machine that was just switched on (a vacuum cleaner) holds its level as
/// nobody's voice does: once a sound has stayed within this many dB for this
/// many blocks, the room's level goes to meet it at this many dB a block.
const STEADY_DB: f32 = 2.0;
const STEADY_BLOCKS: u32 = 60;
const STEADY_RISE_DB: f32 = 0.4;
/// A block this far under the loudest of the last few is something ringing
/// out, like the table after a knock, not someone holding a note.
const RINGING_DB: f32 = 6.0;
/// The model has to have taken this much of a block for it to come back.
/// Under this it is cleaning a voice, not removing it.
const REMOVED_DB: f32 = 8.0;
/// Blocks the microphone stays back after the last such block: the breaths
/// between the bursts of a laugh.
const HOLD_BLOCKS: u32 = 40;

const DELAY_BLOCKS: usize = dfn::LATENCY / FRAME_SIZE;

pub struct VocalKeeper {
    highpass: HighPass,
    /// The microphone, high-passed like the model's output is, as far back
    /// as that output trails it; the oldest block at `pos`.
    dry: [[f32; FRAME_SIZE]; DELAY_BLOCKS + 1],
    /// Whether each of those blocks stood out from the room.
    loud: [bool; DELAY_BLOCKS + 1],
    pos: usize,
    /// The last [`HISTORY`] samples at 16 kHz, newest last.
    history: [f32; HISTORY],
    room_db: Option<f32>,
    /// The level a steady sound is holding, and for how many blocks.
    steady_db: f32,
    steady: u32,
    /// The levels of the last blocks at 16 kHz, the oldest at `pos`.
    levels: [f32; DELAY_BLOCKS + 1],
    /// Pitched, loud blocks in a row.
    run: u32,
    hold: u32,
    /// How much of the microphone is back in, 0 to 1.
    mix: f32,
    attack: f32,
    release: f32,
    /// Nothing was heard since it was made or reset.
    fresh: bool,
}

impl VocalKeeper {
    pub fn new() -> VocalKeeper {
        // Settled within 1 % after 5 ms and 80 ms.
        let coef = |seconds: f32| 1.0 - (-4.6 / (seconds * NATIVE_RATE as f32)).exp();
        VocalKeeper {
            highpass: HighPass::new(CUTOFF_HZ, NATIVE_RATE as f32),
            dry: [[0.0; FRAME_SIZE]; DELAY_BLOCKS + 1],
            loud: [false; DELAY_BLOCKS + 1],
            pos: 0,
            history: [0.0; HISTORY],
            room_db: None,
            steady_db: -120.0,
            steady: 0,
            levels: [-120.0; DELAY_BLOCKS + 1],
            run: 0,
            hold: 0,
            mix: 0.0,
            attack: coef(0.005),
            release: coef(0.08),
            fresh: true,
        }
    }

    /// Costs nothing when there is nothing to forget: called for every block
    /// while the setting is off.
    pub fn reset(&mut self) {
        if !self.fresh {
            *self = VocalKeeper::new();
        }
    }

    /// Takes the block the model is given. Before [`VocalKeeper::keep`].
    pub fn listen(&mut self, input: &[f32]) {
        self.fresh = false;
        let block = &mut self.dry[self.pos];
        block.copy_from_slice(input);
        self.highpass.process(block);

        self.history.copy_within(PITCH_BLOCK.., 0);
        let tail = &mut self.history[HISTORY - PITCH_BLOCK..];
        for (d, s) in tail.iter_mut().zip(block.chunks_exact(DECIMATE)) {
            *d = s.iter().sum::<f32>() / DECIMATE as f32;
        }

        let level = level_dbfs(tail);
        let room = self.room_db.unwrap_or(level);
        let loud = level > room + ABOVE_ROOM_DB;
        if (level - self.steady_db).abs() < STEADY_DB {
            self.steady = self.steady.saturating_add(1);
        } else {
            self.steady = 0;
        }
        self.steady_db += (level - self.steady_db) * 0.1;
        let rise = if self.steady >= STEADY_BLOCKS { STEADY_RISE_DB } else { ROOM_RISE_DB };
        self.room_db = Some(if level < room {
            room + (level - room) * ROOM_FALL
        } else {
            room + (level - room).min(rise)
        });
        self.loud[self.pos] = loud;
        self.levels[self.pos] = level;
        let ringing = self.levels.iter().any(|&before| level < before - RINGING_DB);
        let pitched = loud && !ringing && pitch_strength(&self.history) > PITCHED;
        self.run = if pitched { self.run + 1 } else { 0 };
        self.pos = (self.pos + 1) % self.dry.len();
    }

    /// Takes the model's output (after the high-pass) for the block
    /// [`dfn::LATENCY`] ago and puts the microphone back into it where the
    /// model removed a pitched sound. True while it does.
    pub fn keep(&mut self, output: &mut [f32]) -> bool {
        // `pos` is where the next block goes: the oldest one is there.
        let dry = &self.dry[self.pos];
        let removed = level_dbfs(dry) - level_dbfs(output) > REMOVED_DB;
        if removed && self.loud[self.pos] && self.run >= RUN_BLOCKS {
            self.hold = HOLD_BLOCKS;
        } else {
            self.hold = self.hold.saturating_sub(1);
        }
        let keeping = self.hold > 0;
        let (target, coef) = if keeping { (1.0, self.attack) } else { (0.0, self.release) };
        if !keeping && self.mix < 1e-4 {
            self.mix = 0.0;
            return false;
        }
        for (o, d) in output.iter_mut().zip(dry) {
            self.mix += (target - self.mix) * coef;
            *o += (d - *o) * self.mix;
        }
        keeping
    }
}

/// How alike the last [`WINDOW`] samples are to those one period earlier,
/// for the best period: the highest normalised autocorrelation after it
/// first falls away from the trivial match at no lag.
fn pitch_strength(history: &[f32; HISTORY]) -> f32 {
    let now = &history[MAX_LAG..];
    let energy: f32 = now.iter().map(|x| x * x).sum();
    let mut earlier: f32 = history[MAX_LAG - MIN_LAG..][..WINDOW].iter().map(|x| x * x).sum();
    let (mut best, mut fell) = (0.0f32, false);
    for lag in MIN_LAG..=MAX_LAG {
        let start = MAX_LAG - lag;
        let then = &history[start..start + WINDOW];
        if lag > MIN_LAG {
            earlier += then[0] * then[0] - history[start + WINDOW] * history[start + WINDOW];
        }
        let dot: f32 = now.iter().zip(then).map(|(a, b)| a * b).sum();
        // The 1 keeps digital silence from dividing by nothing.
        let r = dot / ((energy * earlier.max(0.0)).sqrt() + 1.0);
        if r < 0.3 {
            fell = true;
        } else if fell && r > best {
            best = r;
        }
    }
    best
}

#[cfg(test)]
mod tests {
    use super::*;

    fn strength(f: impl Fn(usize) -> f32) -> f32 {
        let mut h = [0.0; HISTORY];
        for (i, s) in h.iter_mut().enumerate() {
            *s = f(i);
        }
        pitch_strength(&h)
    }

    #[test]
    fn a_tone_has_a_pitch_from_a_low_laugh_to_a_whistle() {
        for hz in [110.0f32, 220.0, 600.0, 1500.0, 2800.0] {
            let s = strength(|i| 5000.0 * (2.0 * std::f32::consts::PI * hz * i as f32 / 16_000.0).sin());
            assert!(s > 0.9, "{hz} Hz: {s}");
        }
    }

    #[test]
    fn noise_and_silence_have_none() {
        let mut state = 7u64;
        let noise: Vec<f32> = (0..HISTORY)
            .map(|_| {
                state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                ((state >> 33) as f32 / (1u64 << 31) as f32 - 0.5) * 10_000.0
            })
            .collect();
        assert!(strength(|i| noise[i]) < 0.5);
        assert_eq!(strength(|_| 0.0), 0.0);
    }
}
