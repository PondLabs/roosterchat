//! What the player makes of a download cut short (yt-dlp runs with
//! `--no-part`, so a killed or failed download leaves a truncated file under
//! the final name, which a later yt-dlp run reports as "already downloaded").

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use dj_audio::{Player, State};

fn fixture(name: &str) -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}

fn truncated(name: &str, keep: f64) -> PathBuf {
    let bytes = std::fs::read(fixture(name)).unwrap();
    let n = (bytes.len() as f64 * keep) as usize;
    let path = std::env::temp_dir().join(format!(
        "dj_review_trunc_{}_{}",
        std::process::id(),
        name
    ));
    std::fs::write(&path, &bytes[..n]).unwrap();
    path
}

/// Plays to the end; returns (open rc, duration_ms, ms of audio, final state, error).
fn play_out(path: &Path) -> (i32, u64, usize, State, i32) {
    let p = Player::new();
    let rc = p.open(path, 0, 1);
    if rc != 0 {
        let s = p.status();
        return (rc, 0, 0, s.state, s.error);
    }
    let dur = p.status().duration_ms;
    let mut buf = [0i16; 960];
    let mut audio = 0;
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        std::thread::sleep(Duration::from_micros(200));
        audio += p.pull(&mut buf, 2, 48_000);
        let s = p.status();
        if matches!(s.state, State::Ended | State::Error) || Instant::now() > deadline {
            return (rc, dur, audio * 1000 / 48_000, s.state, s.error);
        }
    }
}

#[test]
fn a_download_cut_in_half_plays_what_is_there_and_ends() {
    // How much of the four seconds is left to play. The plain m4a keeps its
    // samples in one table, and the half that is left decodes to nothing.
    for (name, left_ms) in [
        ("tone_gap_frag.m4a", 900..1100),
        ("tone_gap_frag_elst.m4a", 900..1100),
        ("tone_gap.m4a", 0..1),
        ("tone_gap.mp3", 1800..2100),
    ] {
        let full = play_out(&fixture(name));
        let path = truncated(name, 0.5);
        let cut = play_out(&path);
        std::fs::remove_file(path).ok();

        assert_eq!((full.0, full.3, full.4), (0, State::Ended, 0), "{name}");
        assert!((4000..4100).contains(&full.2), "{name}: {} ms", full.2);
        assert_eq!((cut.0, cut.3, cut.4), (0, State::Ended, 0), "{name} cut");
        assert!(left_ms.contains(&cut.2), "{name} cut: {} ms", cut.2);
    }
}
