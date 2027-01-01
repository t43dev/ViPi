//! Cầu nối NAPI từ lõi ViPi (Rust) sang bàn phím HarmonyOS: `import vipi from 'libvipi.so'`.
//! Mỗi tiến trình bàn phím có đúng một Composer (biến toàn cục có khoá). Mỗi phím là một lần gọi: kết quả trả về
//! gồm cả việc phải làm với ô nhập lẫn trạng thái để vẽ lại thanh gợi ý, nên ArkTS không phải gọi thêm.
//! Theo lưu ý của ohos-rs: không dùng tham số Option (ArkTS báo typeof sai), "không có" là -1 hoặc chuỗi rỗng.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::{AsyncTask, Uint8Array};
use napi_ohos::{Env, Result, Task};
use vipi_core::composer::{Composer, Key, KeyResult, Mode};
use vipi_core::pinyin::FuzzyRule;
use vipi_core::suggest::{Models, Suggester, TapKind, TouchKey};

mod voice;

static ENGINE: Mutex<Option<Composer>> = Mutex::new(None);

/// Ứng viên chữ Hán gửi sang ArkTS mỗi phím: đủ cho thanh ứng viên và lưới mở rộng.
const MAX_CANDIDATES: usize = 300;

fn engine() -> MutexGuard<'static, Option<Composer>> {
    ENGINE.lock().unwrap_or_else(|e| e.into_inner())
}

fn mode_code(m: Mode) -> i32 {
    match m {
        Mode::Vietnamese => 0,
        Mode::Chinese => 1,
        Mode::English => 2,
    }
}

fn mode_from(code: i32) -> Mode {
    match code {
        1 => Mode::Chinese,
        2 => Mode::English,
        _ => Mode::Vietnamese,
    }
}

/// Mã phím từ ArkTS (khớp `KeyKind` trong Engine.ets).
fn key_from(kind: i32, text: &str) -> Key {
    match kind {
        0 => {
            let mut cs = text.chars();
            match (cs.next(), cs.next()) {
                (Some(' '), None) => Key::Space,
                (Some(c), None) => Key::Char(c),
                _ => Key::Other,
            }
        }
        1 => Key::Space,
        2 => Key::Enter,
        3 => Key::Tab,
        4 => Key::Backspace,
        5 => Key::Escape,
        6 => Key::Left,
        7 => Key::Right,
        8 => Key::Up,
        9 => Key::Down,
        10 => Key::PageUp,
        11 => Key::PageDown,
        _ => Key::Other,
    }
}

/// Việc phải làm sau một phím, cùng trạng thái mới của lõi.
#[napi(object)]
pub struct Outcome {
    /// false: phím đi thẳng tới ô nhập như bàn phím thường.
    pub handled: bool,
    /// Có `edit`: xoá `backspaces` ký tự trước con trỏ rồi chèn `insert`.
    pub has_edit: bool,
    pub backspaces: i32,
    pub insert: String,
    pub whole_word: bool,
    /// Sau `edit`, gửi lại phím gốc.
    pub repost_key: bool,
    /// Tự đổi Anh/Việt vừa đổi chế độ: mã chế độ mới, -1 nếu không đổi.
    pub switched_to: i32,
    /// 0 Việt, 1 Trung, 2 Anh.
    pub mode: i32,
    /// Từ tiếng Việt đang gõ: chữ đang hiện và các phím đã gõ.
    pub word: String,
    pub keys: String,
    /// Pinyin đang gõ (chưa chọn chữ Hán).
    pub preedit: String,
    pub composing_chinese: bool,
    pub candidates: Vec<String>,
}

fn outcome(c: &Composer, r: KeyResult) -> Outcome {
    let (has_edit, backspaces, insert) = match r.edit {
        Some(e) => (true, e.backspaces as i32, e.insert),
        None => (false, 0, String::new()),
    };
    let composing = c.is_composing_chinese();
    Outcome {
        handled: r.handled,
        has_edit,
        backspaces,
        insert,
        whole_word: r.whole_word,
        repost_key: r.repost_key,
        switched_to: r.switched_to.map(mode_code).unwrap_or(-1),
        mode: mode_code(c.mode()),
        word: c.current_word(),
        keys: c.current_keys(),
        preedit: c.preedit(),
        composing_chinese: composing,
        candidates: if composing {
            c.candidates().iter().take(MAX_CANDIDATES).map(|x| x.text.clone()).collect()
        } else {
            Vec::new()
        },
    }
}

fn empty() -> Outcome {
    Outcome {
        handled: false,
        has_edit: false,
        backspaces: 0,
        insert: String::new(),
        whole_word: false,
        repost_key: false,
        switched_to: -1,
        mode: 2,
        word: String::new(),
        keys: String::new(),
        preedit: String::new(),
        composing_chinese: false,
        candidates: Vec::new(),
    }
}

/// Nạp dữ liệu từ `dir` (thư mục chứa vietnamese-syllables.txt và các file .bin).
/// Trả về "" nếu được, hoặc lời báo lỗi. Gọi lại khi đã nạp thì không làm gì.
#[napi]
pub fn open(dir: String) -> String {
    let mut g = engine();
    if g.is_some() {
        return String::new();
    }
    match Composer::open(Path::new(&dir)) {
        Ok(mut c) => {
            // Việt và Anh là một bộ gõ, luôn tự nhận diện (như Android)
            c.set_auto_switch(true);
            *g = Some(c);
            String::new()
        }
        Err(e) => e.to_string(),
    }
}

#[napi]
pub fn is_open() -> bool {
    engine().is_some()
}

#[napi]
pub fn handle_key(kind: i32, text: String) -> Outcome {
    let mut g = engine();
    let Some(c) = g.as_mut() else { return empty() };
    let r = c.handle_key(key_from(kind, &text));
    outcome(c, r)
}

#[napi]
pub fn select_candidate(index: i32) -> Outcome {
    let mut g = engine();
    let Some(c) = g.as_mut() else { return empty() };
    let r = c.select_candidate(index.max(0) as usize);
    outcome(c, r)
}

/// Trạng thái hiện tại (không có việc gì với ô nhập).
#[napi]
pub fn state() -> Outcome {
    let g = engine();
    match g.as_ref() {
        Some(c) => outcome(c, KeyResult::default()),
        None => empty(),
    }
}

/// Bỏ phần đang gõ dở (đổi ô nhập, con trỏ bị dời, bàn phím ẩn).
#[napi]
pub fn cancel() {
    if let Some(c) = engine().as_mut() {
        c.cancel();
    }
}

#[napi]
pub fn set_mode(mode: i32) {
    if let Some(c) = engine().as_mut() {
        c.set_mode(mode_from(mode));
    }
}

/// Người dùng tự đổi chế độ: tự đổi Anh/Việt nghỉ một lúc.
#[napi]
pub fn pause_auto_switch() {
    if let Some(c) = engine().as_mut() {
        c.pause_auto_switch();
    }
}

/// Áp cài đặt. `learn_file`: nơi lưu từ đã học, "" = chỉ trong bộ nhớ.
#[napi]
#[allow(clippy::too_many_arguments)]
pub fn configure(
    modern_tone: bool,
    spell_check: bool,
    restore: bool,
    full_width: bool,
    traditional: bool,
    learn: bool,
    learn_file: String,
    fuzzy: Vec<String>,
) {
    let mut g = engine();
    let Some(c) = g.as_mut() else { return };
    c.set_vietnamese_options(modern_tone, spell_check, restore);
    c.full_width_punctuation = full_width;
    c.set_traditional(traditional);
    c.set_fuzzy_rules(fuzzy.into_iter().collect::<HashSet<String>>());
    c.set_learning(learn, (!learn_file.is_empty()).then(|| PathBuf::from(learn_file)));
}

#[napi]
pub fn clear_learned() {
    if let Some(c) = engine().as_mut() {
        c.clear_learned();
    }
}

#[napi]
pub fn learned_count() -> i32 {
    engine().as_ref().map(|c| c.learned_count() as i32).unwrap_or(0)
}

#[napi(object)]
pub struct FuzzyOption {
    pub id: String,
    pub label: String,
}

/// Các âm mờ có thể bật (id dùng cho `configure`).
#[napi]
pub fn fuzzy_options() -> Vec<FuzzyOption> {
    FuzzyRule::ALL.iter().map(|r| FuzzyOption { id: r.id(), label: r.label() }).collect()
}

struct Suggest {
    models: Arc<Models>,
    inner: Suggester,
}

static SUGGEST: Mutex<Option<Suggest>> = Mutex::new(None);

fn suggest<R>(none: R, f: impl FnOnce(&mut Suggester) -> R) -> R {
    match SUGGEST.lock().unwrap_or_else(|e| e.into_inner()).as_mut() {
        Some(s) => f(&mut s.inner),
        None => none,
    }
}

#[napi]
pub fn suggest_open(dir: String) {
    let mut g = SUGGEST.lock().unwrap_or_else(|e| e.into_inner());
    if g.is_some() {
        return;
    }
    let models = Models::new(PathBuf::from(dir));
    let knows = Box::new(|w: &str| engine().as_ref().is_some_and(|c| c.knows_word(w)));
    let inner = Suggester::new(Arc::clone(&models), knows);
    *g = Some(Suggest { models, inner });
}

fn suggest_models() -> Option<Arc<Models>> {
    SUGGEST.lock().unwrap_or_else(|e| e.into_inner()).as_ref().map(|s| Arc::clone(&s.models))
}

pub struct Warm(bool);

impl Task for Warm {
    type Output = bool;
    type JsValue = bool;

    fn compute(&mut self) -> Result<bool> {
        Ok(suggest_models().is_some_and(|m| m.warm_one(self.0)))
    }

    fn resolve(&mut self, _env: Env, ready: bool) -> Result<bool> {
        Ok(ready)
    }
}

#[napi]
pub fn suggest_warm(vietnamese: bool) -> AsyncTask<Warm> {
    AsyncTask::new(Warm(vietnamese))
}

#[napi]
pub fn suggest_ready(vietnamese: bool) -> bool {
    suggest_models().is_some_and(|m| m.ready(vietnamese))
}

#[napi]
pub fn suggest_hide() {
    if let Some(m) = suggest_models() {
        m.cool_down();
    }
    suggest((), |s| s.reset())
}

#[napi]
pub fn suggest_options(suggestions: bool, auto_correct: bool) {
    suggest((), |s| {
        s.suggestions_on = suggestions;
        s.auto_correct_on = auto_correct;
    })
}

/// `kind`: "a"…"z", "space", "backspace", "shift".
#[napi(object)]
pub struct TouchRect {
    pub index: i32,
    pub kind: String,
    pub row: i32,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

#[napi]
pub fn suggest_keys(keys: Vec<TouchRect>) {
    let keys = keys
        .into_iter()
        .filter_map(|k| {
            let kind = match k.kind.as_str() {
                "space" => TapKind::Space,
                "backspace" => TapKind::Backspace,
                "shift" => TapKind::Shift,
                s => match s.as_bytes() {
                    [c @ b'a'..=b'z'] => TapKind::Letter(c - b'a'),
                    _ => return None,
                },
            };
            Some(TouchKey { index: k.index as usize, kind, row: k.row, x: k.x, y: k.y, w: k.w, h: k.h })
        })
        .collect();
    suggest((), |s| s.set_keys(keys))
}

#[napi]
pub fn suggest_pick(x: f64, y: f64, index: i32) -> i32 {
    suggest(index, |s| s.touch_pick(x, y, index.max(0) as usize) as i32)
}

#[napi]
pub fn suggest_letter(letter: String, x: f64, y: f64) {
    if let Some(c) = letter.chars().next() {
        suggest((), |s| s.letter(c, x as f32, y as f32))
    }
}

#[napi]
pub fn suggest_backspace() {
    suggest((), |s| s.backspace())
}

#[napi]
pub fn suggest_end_word() {
    suggest((), |s| s.end_word())
}

#[napi]
pub fn suggest_forget_correction() {
    suggest((), |s| s.forget_correction())
}

#[napi]
pub fn suggest_invalidate() {
    suggest((), |s| s.invalidate())
}

#[napi(object)]
pub struct Cell {
    pub text: String,
    pub quoted: bool,
    pub highlighted: bool,
    pub next: bool,
}

#[napi]
pub fn suggest_update(context: String, english: bool, keys: String, capitalize: bool) -> Vec<Cell> {
    suggest(Vec::new(), |s| {
        s.update(&context, english, &keys, capitalize)
            .into_iter()
            .map(|c| Cell { text: c.text, quoted: c.quoted, highlighted: c.highlighted, next: c.next })
            .collect()
    })
}

#[napi]
pub fn suggest_is_current(context: String) -> bool {
    suggest(false, |s| s.is_current(&context))
}

#[napi]
pub fn suggest_shown() -> String {
    suggest(String::new(), |s| s.shown_word().to_string())
}

/// "" = nothing to correct.
#[napi]
pub fn suggest_correction() -> String {
    suggest(String::new(), |s| s.correction().unwrap_or_default().to_string())
}

#[napi]
pub fn suggest_did_correct(typed: String, inserted: String) {
    suggest((), |s| s.did_correct(&typed, &inserted))
}

/// The typed word to put back, "" = nothing to undo.
#[napi]
pub fn suggest_undo(context: String) -> String {
    suggest(String::new(), |s| s.undo_correction(&context).map(|(_, insert)| insert).unwrap_or_default())
}

#[napi]
pub fn suggest_keep() {
    suggest((), |s| s.keep_shown())
}

pub struct Extract {
    fd: i32,
    offset: u64,
    length: u64,
    path: String,
}

impl Task for Extract {
    type Output = String;
    type JsValue = String;

    fn compute(&mut self) -> Result<String> {
        Ok(copy_range(self.fd, self.offset, self.length, Path::new(&self.path)).err().map(|e| e.to_string()).unwrap_or_default())
    }

    fn resolve(&mut self, _env: Env, error: String) -> Result<String> {
        Ok(error)
    }
}

fn copy_range(fd: i32, offset: u64, length: u64, path: &Path) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::fd::BorrowedFd;
    use std::os::unix::fs::FileExt;
    let source = std::fs::File::from(unsafe { BorrowedFd::borrow_raw(fd) }.try_clone_to_owned()?);
    let part = path.with_extension("part");
    let mut out = std::fs::File::create(&part)?;
    let mut block = vec![0u8; 1 << 20];
    let mut done = 0;
    while done < length {
        let n = block.len().min((length - done) as usize);
        source.read_exact_at(&mut block[..n], offset + done)?;
        out.write_all(&block[..n])?;
        done += n as u64;
    }
    drop(out);
    std::fs::rename(part, path)
}

/// Copies one file out of the app package (`getRawFdSync`) on a background thread; "" or the error.
#[napi]
pub fn extract(fd: i32, offset: i64, length: i64, path: String) -> AsyncTask<Extract> {
    AsyncTask::new(Extract { fd, offset: offset.max(0) as u64, length: length.max(0) as u64, path })
}

#[napi(object)]
pub struct Heard {
    /// 0 loading, 1 listening, 2 finished, 3 failed.
    pub state: i32,
    pub fixed: String,
    pub open: String,
}

#[napi]
pub fn voice_start(model: String, vad: String, language: String) {
    voice::start(model, vad, language)
}

/// 16 kHz mono, signed 16 bit, little endian.
#[napi]
pub fn voice_push(sound: Uint8Array) {
    voice::push(&sound)
}

#[napi]
pub fn voice_finish() {
    voice::finish()
}

#[napi]
pub fn voice_cancel() {
    voice::cancel()
}

#[napi]
pub fn voice_poll() -> Heard {
    let (state, fixed, open) = voice::poll();
    Heard { state, fixed, open }
}
