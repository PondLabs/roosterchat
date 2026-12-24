//! Human sounds that are not speech, through the DSP at its shipping
//! settings. "Noise suppression kills too much sound" (2026-12-22): to
//! DeepFilterNet a laugh, a scream or a very quiet voice is noise, and it
//! removed them whole. `vocal` puts them back.
//!
//! What it must not bring back (knocks, keys, claps, applause, fans) is held
//! by `background_noise.rs` and `impulsive_noise.rs`, which run with it on.

mod common;

use audio_dsp::{Dsp, Params, FRAME_SIZE};
use common::*;

fn strict() -> Params {
    Params { keep_vocal_sounds: 0, ..Params::default() }
}

/// `sound` in a quiet room, after a second of nothing else.
fn in_a_room(sound: &[f32], level: f32) -> Vec<f32> {
    let mut capture = vec![0.0; RATE];
    capture.extend(scale_to(sound, level));
    capture.extend(vec![0.0; RATE / 2]);
    let room = room_tone(capture.len(), -65.0, 5);
    let mut capture = mix(&capture, &room);
    capture.truncate(capture.len() / FRAME_SIZE * FRAME_SIZE);
    capture
}

/// How much quieter the sound leaves than it came in, dB, from the second it
/// starts at.
fn lost_db(params: Params, capture: &[f32]) -> f32 {
    let mut dsp = Dsp::new(params);
    let r = run(&mut dsp, capture, Feeds::default());
    let lag = dsp.latency();
    rms_dbfs(&capture[RATE..r.out.len() - lag]) - rms_dbfs(&r.out[RATE + lag..])
}

/// Measured: 0.3 dB lost of the giggle and 3.2 dB of the scream (its hoarse
/// end); without `vocal` both are gone, 95 dB down and more.
#[test]
fn laughing_and_screaming_get_through() {
    for (name, most) in [("giggle", 1.5), ("scream", 4.0)] {
        for level in [-20.0, -32.0] {
            let capture = in_a_room(&vocal(name), level);
            let kept = lost_db(Params::default(), &capture);
            let removed = lost_db(strict(), &capture);
            println!("{name} at {level} dBFS: {kept:.1} dB lost, {removed:.1} dB when turned off");
            assert!(kept < most, "{name} at {level} dBFS lost {kept:.1} dB");
            assert!(removed > 40.0, "{name}: only {removed:.1} dB down with it off");
        }
    }
}

/// The model takes a voice this quiet for noise and removes all of it.
/// Measured: at most 1.2 dB lost, 69 to 91 dB without `vocal`.
#[test]
fn a_very_quiet_voice_gets_through() {
    for (name, voice) in [("bdl", local_speech()), ("slt", media_dialogue()), ("clb", far_end_voice())] {
        let capture = in_a_room(&voice, -50.0);
        let kept = lost_db(Params::default(), &capture);
        let removed = lost_db(strict(), &capture);
        println!("{name} at -50 dBFS: {kept:.1} dB lost, {removed:.1} dB when turned off");
        assert!(kept < 1.5, "{name} lost {kept:.1} dB");
        assert!(removed > 40.0, "{name}: only {removed:.1} dB down with it off");
    }
}

/// A machine with a pitch (a motor's hum) that is switched on stands out
/// from the room at first, and nobody holds a note as steadily as it does.
#[test]
fn a_machine_that_starts_humming_is_removed_after_a_moment() {
    let capture = in_a_room(&mains_hum(RATE * 6), -30.0);
    let mut dsp = Dsp::new(Params::default());
    let r = run(&mut dsp, &capture, Feeds::default());
    let later = 4 * RATE..7 * RATE;
    let down = rms_dbfs(&capture[later.clone()]) - rms_dbfs(&r.out[later]);
    println!("three seconds in: {down:.1} dB down");
    assert!(down > 40.0, "{down:.1} dB down");
}

/// Other people and their music are full of short pitched moments. Kept from
/// the first 30 ms of one, they came back nearly whole: 8 dB down, against 76
/// to 78 with `vocal` off. Measured with it on now: 85 dB and more.
#[test]
fn a_busy_room_and_a_song_stay_removed() {
    for name in ["restaurant", "pop_song"] {
        let capture = in_a_room(&fit(&background(name), RATE * 4), -38.0);
        let removed = lost_db(Params::default(), &capture);
        println!("{name} at -38 dBFS: {removed:.1} dB down");
        assert!(removed > 60.0, "{name}: only {removed:.1} dB down");
    }
}
