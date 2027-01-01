use std::path::PathBuf;
use std::sync::mpsc::{channel, sync_channel, Receiver, Sender, SyncSender};
use std::thread;
use std::time::Instant;

use tinyasr::{Event, Models, Options, Session, Word};

const LOAN_WORDS: &str = include_str!("speech-words.txt");
const LOAN_WORD_SCORE: f32 = 1.0;
const THREADS: usize = if cfg!(any(target_os = "android", target_env = "ohos")) { 4 } else { 2 };

const LEVEL: f32 = 0.9;
const FIRST_PEAK: f32 = 0.02;
const QUIETEST_PEAK: f32 = 0.002;
const PEAK_MEMORY: f32 = 3.0 * 16000.0;

struct Leveler {
    peak: f32,
}

impl Leveler {
    fn apply(&mut self, samples: &mut [f32]) {
        for block in samples.chunks_mut(640) {
            let loudest = block.iter().fold(0.0f32, |m, x| m.max(x.abs()));
            self.peak = (self.peak * (-(block.len() as f32) / PEAK_MEMORY).exp()).max(loudest).max(QUIETEST_PEAK);
            let gain = (LEVEL / self.peak).max(1.0);
            block.iter_mut().for_each(|x| *x *= gain);
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Heard {
    pub fixed: String,
    pub open: String,
}

enum Job {
    Push(Vec<f32>, SyncSender<Heard>),
    Finish(SyncSender<Heard>),
    Cancel,
}

pub struct Recognizer {
    jobs: Sender<Job>,
}

impl Recognizer {
    pub fn open(model: PathBuf, vad: PathBuf, language: &str) -> Result<Recognizer, String> {
        let (jobs, inbox) = channel();
        let (ready, opened) = sync_channel(1);
        let language = language.to_string();
        thread::Builder::new()
            .name("vipi.speech".into())
            .stack_size(8 << 20)
            .spawn(move || {
                let mut models = match Models::load_file(&model, &vad) {
                    Ok(m) => m,
                    Err(e) => return drop(ready.send(Err(e.to_string()))),
                };
                models.set_threads(THREADS);
                if let Err(e) = Session::new(&models, &language, options()) {
                    return drop(ready.send(Err(e)));
                }
                let _ = ready.send(Ok(()));
                while utterance(&models, &language, &inbox) {}
            })
            .map_err(|e| e.to_string())?;
        opened.recv().map_err(|e| e.to_string())??;
        Ok(Recognizer { jobs })
    }

    pub fn push(&self, samples: Vec<f32>) -> Heard {
        self.ask(|reply| Job::Push(samples, reply))
    }

    pub fn finish(&self) -> String {
        self.ask(Job::Finish).fixed
    }

    pub fn cancel(&self) {
        let _ = self.jobs.send(Job::Cancel);
    }

    fn ask(&self, job: impl FnOnce(SyncSender<Heard>) -> Job) -> Heard {
        let (reply, answer) = sync_channel(1);
        let _ = self.jobs.send(job(reply));
        answer.recv().unwrap_or_default()
    }
}

fn options() -> Options {
    let start = Instant::now();
    Options { clock: Some(Box::new(move || start.elapsed().as_secs_f64())), beam: 1, ..Default::default() }
}

fn utterance(models: &Models, language: &str, inbox: &Receiver<Job>) -> bool {
    let Ok(mut session) = Session::new(models, language, options()) else { return false };
    if language == "vi" {
        let words: Vec<&str> = LOAN_WORDS.lines().collect();
        session.set_context_phrases(&words, LOAN_WORD_SCORE);
    }
    let mut heard = Heard::default();
    let mut leveler = Leveler { peak: FIRST_PEAK };
    loop {
        match inbox.recv() {
            Ok(Job::Push(mut samples, reply)) => {
                leveler.apply(&mut samples);
                heard.take(session.push(&samples));
                let _ = reply.send(heard.clone());
            }
            Ok(Job::Finish(reply)) => {
                heard.take(session.finish());
                heard.open.clear();
                let _ = reply.send(heard);
                return true;
            }
            Ok(Job::Cancel) => return true,
            Err(_) => return false,
        }
    }
}

impl Heard {
    fn take(&mut self, events: Vec<Event>) {
        for event in events {
            match event {
                Event::Commit(words) => {
                    append(&mut self.fixed, &words);
                    self.open.clear();
                }
                Event::Replace(words) => {
                    self.fixed.clear();
                    append(&mut self.fixed, &words);
                }
                Event::Partial { open, tail } => {
                    self.open.clear();
                    if !self.fixed.is_empty() && open.iter().chain(&tail).next().is_some_and(|w| !w.join) {
                        self.open.push(' ');
                    }
                    let mut text = String::new();
                    append(&mut text, &open);
                    append(&mut text, &tail);
                    self.open.push_str(&text);
                }
                Event::Eou { .. } => {}
            }
        }
    }
}

fn append(text: &mut String, words: &[Word]) {
    for w in words {
        if !w.join && !text.is_empty() {
            text.push(' ');
        }
        text.push_str(&w.text);
    }
}
