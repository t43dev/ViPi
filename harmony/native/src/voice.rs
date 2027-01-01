use std::path::PathBuf;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;

use vipi_core::speech::{Heard, Recognizer};

pub const LOADING: i32 = 0;
pub const LISTENING: i32 = 1;
pub const FINISHED: i32 = 2;
pub const FAILED: i32 = 3;

enum Job {
    Sound(Vec<f32>),
    Finish,
}

type Shared = Arc<Mutex<(i32, Heard)>>;

struct Session {
    jobs: Sender<Job>,
    shared: Shared,
}

static SESSION: Mutex<Option<Session>> = Mutex::new(None);

fn session() -> MutexGuard<'static, Option<Session>> {
    SESSION.lock().unwrap_or_else(|e| e.into_inner())
}

fn set(shared: &Shared, state: i32, heard: Heard) {
    *shared.lock().unwrap_or_else(|e| e.into_inner()) = (state, heard);
}

pub fn start(model: String, vad: String, language: String) {
    let (jobs, inbox) = channel();
    let shared: Shared = Arc::new(Mutex::new((LOADING, Heard::default())));
    let mine = Arc::clone(&shared);
    *session() = Some(Session { jobs, shared });
    let spawned = thread::Builder::new()
        .name("vipi.voice".into())
        .spawn(move || listen(model.into(), vad.into(), &language, &inbox, &mine));
    if spawned.is_err() {
        if let Some(s) = session().as_ref() {
            set(&s.shared, FAILED, Heard::default());
        }
    }
}

fn listen(model: PathBuf, vad: PathBuf, language: &str, inbox: &Receiver<Job>, shared: &Shared) {
    let Ok(recognizer) = Recognizer::open(model, vad, language) else { return set(shared, FAILED, Heard::default()) };
    set(shared, LISTENING, Heard::default());
    while let Ok(first) = inbox.recv() {
        let (mut sound, mut finish) = (Vec::new(), false);
        for job in std::iter::once(first).chain(inbox.try_iter()) {
            match job {
                Job::Sound(s) => sound.extend(s),
                Job::Finish => finish = true,
            }
        }
        if !sound.is_empty() {
            let heard = recognizer.push(sound);
            set(shared, LISTENING, heard);
        }
        if finish {
            return set(shared, FINISHED, Heard { fixed: recognizer.finish(), open: String::new() });
        }
    }
}

pub fn push(bytes: &[u8]) {
    if let Some(s) = session().as_ref() {
        let sound = bytes.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.0).collect();
        let _ = s.jobs.send(Job::Sound(sound));
    }
}

pub fn finish() {
    if let Some(s) = session().as_ref() {
        let _ = s.jobs.send(Job::Finish);
    }
}

pub fn cancel() {
    *session() = None;
}

pub fn poll() -> (i32, String, String) {
    match session().as_ref() {
        Some(s) => {
            let g = s.shared.lock().unwrap_or_else(|e| e.into_inner());
            (g.0, g.1.fixed.clone(), g.1.open.clone())
        }
        None => (FAILED, String::new(), String::new()),
    }
}
