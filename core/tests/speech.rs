#![cfg(feature = "speech")]

use std::path::{Path, PathBuf};
use std::time::Instant;

use vipi_core::speech::Recognizer;

const LANGUAGES: [(&str, &str); 2] = [("vi", "vi.tzf"), ("zh-Hans", "zh.tzf")];

fn models_dir() -> Option<PathBuf> {
    let dir = std::env::var_os("VIPI_SPEECH_MODELS")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../build/speech"));
    let all = ["vi.tzf", "zh.tzf", "silero_vad.onnx"].iter().all(|f| dir.join(f).is_file());
    if !all {
        println!("speech: no model files in {} (scripts/speech-models.sh): skipped", dir.display());
    }
    all.then_some(dir)
}

fn open(dir: &Path, model: &str, language: &str) -> Recognizer {
    Recognizer::open(dir.join(model), dir.join("silero_vad.onnx"), language).unwrap()
}

#[test]
fn silence_gives_no_text_and_sessions_restart() {
    let Some(dir) = models_dir() else { return };
    for (language, model) in LANGUAGES {
        let r = open(&dir, model, language);
        for _ in 0..3 {
            let mut heard = Default::default();
            for _ in 0..10 {
                heard = r.push(vec![0.0; 1600]);
            }
            assert_eq!(heard, Default::default());
            assert_eq!(r.finish(), "");
            r.push(vec![0.01; 1600]);
            r.cancel();
        }
    }
}

#[test]
fn room_noise_gives_no_text() {
    let Some(dir) = models_dir() else { return };
    for (language, model) in LANGUAGES {
        let r = open(&dir, model, language);
        for loudness in [0.0003, 0.003, 0.03] {
            let mut seed = 1u32;
            for _ in 0..100 {
                let noise = (0..1600)
                    .map(|_| {
                        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                        (seed as f32 / u32::MAX as f32 - 0.5) * 2.0 * loudness
                    })
                    .collect();
                r.push(noise);
            }
            assert_eq!(r.finish(), "", "{language} {loudness}");
        }
    }
}

#[test]
fn a_bad_model_or_language_is_an_error() {
    let Some(dir) = models_dir() else { return };
    assert!(Recognizer::open(dir.join("missing.tzf"), dir.join("silero_vad.onnx"), "vi").is_err());
    assert!(Recognizer::open(dir.join("silero_vad.onnx"), dir.join("silero_vad.onnx"), "vi").is_err());
    assert!(Recognizer::open(dir.join("vi.tzf"), dir.join("silero_vad.onnx"), "zh").is_err());
}

fn wav(path: &Path) -> Vec<f32> {
    let b = std::fs::read(path).unwrap();
    let (mut i, mut float) = (12, false);
    loop {
        let n = u32::from_le_bytes(b[i + 4..i + 8].try_into().unwrap()) as usize;
        let d = &b[i + 8..(i + 8 + n).min(b.len())];
        match &b[i..i + 4] {
            b"fmt " => float = d[0] == 3,
            b"data" if float => return d.chunks_exact(4).map(|c| f32::from_le_bytes(c.try_into().unwrap())).collect(),
            b"data" => {
                return d.chunks_exact(2).map(|c| i16::from_le_bytes(c.try_into().unwrap()) as f32 / 32768.0).collect()
            }
            _ => {}
        }
        i += 8 + n + (n & 1);
    }
}

fn distance(a: &[String], b: &[String]) -> usize {
    let mut row: Vec<usize> = (0..=b.len()).collect();
    for (i, x) in a.iter().enumerate() {
        let mut last = std::mem::replace(&mut row[0], i + 1);
        for (j, y) in b.iter().enumerate() {
            let next = (row[j + 1] + 1).min(row[j] + 1).min(last + (x != y) as usize);
            last = std::mem::replace(&mut row[j + 1], next);
        }
    }
    row[b.len()]
}

fn units(text: &str, characters: bool) -> Vec<String> {
    let clean: String = text.to_lowercase().chars().map(|c| if c.is_alphanumeric() { c } else { ' ' }).collect();
    if characters {
        clean.chars().filter(|c| *c != ' ').map(String::from).collect()
    } else {
        clean.split_whitespace().map(String::from).collect()
    }
}

#[test]
#[ignore = "VIPI_SPEECH_CLIPS=<dir>: folders vi and zh-Hans with *.wav (16 kHz mono) and ref.tsv (file<TAB>text)"]
fn accuracy() {
    let clips = PathBuf::from(std::env::var_os("VIPI_SPEECH_CLIPS").expect("VIPI_SPEECH_CLIPS"));
    let dir = models_dir().expect("models");
    std::thread::scope(|scope| {
        for (language, model) in LANGUAGES {
            let (clips, dir) = (clips.join(language), &dir);
            scope.spawn(move || {
                let r = open(dir, model, language);
                let (mut wrong, mut all, mut audio, mut slowest) = (0, 0, 0.0, 0.0f64);
                let started = Instant::now();
                for line in std::fs::read_to_string(clips.join("ref.tsv")).unwrap().lines() {
                    let (file, text) = line.split_once('\t').unwrap();
                    let samples = wav(&clips.join(file));
                    audio += samples.len() as f64 / 16000.0;
                    for block in samples.chunks(1600) {
                        let at = Instant::now();
                        r.push(block.to_vec());
                        slowest = slowest.max(at.elapsed().as_secs_f64());
                    }
                    let heard = r.finish();
                    if std::env::var_os("VIPI_SPEECH_SHOW").is_some() {
                        println!("{language}\t{file}\t{heard}");
                    }
                    let want = units(text, language != "vi");
                    wrong += distance(&want, &units(&heard, language != "vi"));
                    all += want.len();
                }
                println!(
                    "{language}: {:.1}% wrong of {all}, {:.0}x real time, slowest 0.1 s block {:.0} ms",
                    100.0 * wrong as f64 / all as f64,
                    audio / started.elapsed().as_secs_f64(),
                    slowest * 1000.0
                );
            });
        }
    });
}
