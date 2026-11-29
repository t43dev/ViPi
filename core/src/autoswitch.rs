//! Tự đổi tiếng Anh / tiếng Việt khi kết thúc một từ, theo độ phổ biến của hai cách đọc cùng một chuỗi phím.
//! Cách làm và bảng tần suất lấy từ Vikey (GPL-3.0, github.com/tonyminibot/Vikey, Engine/Engine.cpp
//! "Auto switch language from typing behavior"); tần suất gốc: FrequencyWords (Hermit Dave), OpenSubtitles 2018,
//! CC BY-SA 4.0. Cặp từ (Vikey D30, D34): từ đọc được cả hai cách (bus/bú, been/bên) theo từ đứng trước trong văn bản
//! thật (FineWeb-2 / FineWeb, ODC-By; HPLT 2, CC0; MADLAD-400, ODC-By; Reddit). Dạng từ tiếng Anh (D60): SCOWL en_US,
//! © Kevin Atkinson. Sửa ngược từ ngay trước khi đã chắc là tiếng Anh (D8, D13). Chưa có: bộ ba từ.

use std::path::Path;

use crate::table::SortedTable;
use crate::telex::{decompose, lower, render, telex_keys};
use crate::CoreError;

pub struct AutoSwitch {
    /// Điểm = 10·log10(số lần trên một triệu từ). Khoá tiếng Việt là phím Telex chuẩn hoá ("trên" → "treen").
    vietnamese_table: SortedTable,
    english_table: SortedTable,
    pairs_table: Option<SortedTable>, // "từ trước<TAB>từ sau" → 8·log2(số lần)
    previous: Option<Previous>,
    /// Từ mà tự đổi vừa đổi chế độ: đổi chế độ thì quên từ trước, riêng từ này còn giữ tới hết từ sau (Vikey D69).
    repeat: Option<Previous>,
}

/// Từ ngay trước (cách đúng một dấu cách).
struct Previous {
    keys: Vec<char>,
    vietnamese: bool,     // gõ ở chế độ tiếng Việt
    shown: Option<String>, // chữ đang hiện nếu bộ gõ không đụng tới lúc kết thúc từ
    switched: bool,        // tự đổi vừa đổi chế độ ở từ này (trả lại tiếng Anh, hoặc đổi sang tiếng Việt)
}

const PREFER: i32 = 10; // cách đọc kia phải phổ biến hơn ≥ 10 lần
const VIETNAMESE_FLOOR: i32 = 10; // từ Việt dùng ≥ ~10 lần/triệu từ thì không bao giờ bỏ
const TIE_AFTER_ENGLISH: i32 = 5; // ngay sau một từ rõ là tiếng Anh, nghiêng về tiếng Anh ≥ 3 lần là đủ
const ACRONYM_FLOOR: i32 = 5; // NAS, HDD: chỉ giữ tiếng Việt nếu âm tiết đủ phổ biến
const PAIR_OVERRIDES_TIE: i32 = 10; // cặp từ nghiêng tiếng Việt ≥ 10 lần thắng luật "ngay sau từ tiếng Anh" (D34)
const PAIR_WEIGHT: f64 = 2.0;
const PAIR_MIN_COUNT: i64 = 3;
const LOOK_BACK_LEAN: i32 = 10; // từ trước chỉ được sửa khi tiếng Anh phổ biến hơn ≥ 10 lần: "bên server", "cả server" giữ nguyên
const PLAIN_MARGIN: i32 = 15; // "thí create": từ trước phải nghiêng tiếng Anh ~30 lần mới đủ làm từ sau sang tiếng Anh
const CAPS_FLOOR: i32 = 15; // cả từ viết hoa chỉ đổi sang âm tiết phổ biến (IRS giữ nguyên, không thành Í)
const REPEAT: i64 = 10; // từ gõ hai lần: văn bản thật lặp cách đọc tiếng Việt ≥ 10 lần nhiều hơn tiếng Anh (Vikey D69)

impl AutoSwitch {
    /// `dir` chứa autoswitch-vi.bin, autoswitch-en.bin và autoswitch-pairs.bin (scripts/build-tables.py).
    pub fn open(dir: &Path) -> Result<AutoSwitch, CoreError> {
        Ok(Self::new(
            SortedTable::open(&dir.join("autoswitch-vi.bin"))?,
            SortedTable::open(&dir.join("autoswitch-en.bin"))?,
            SortedTable::open(&dir.join("autoswitch-pairs.bin")).ok(),
        ))
    }

    pub fn new(
        vietnamese_table: SortedTable,
        english_table: SortedTable,
        pairs_table: Option<SortedTable>,
    ) -> AutoSwitch {
        AutoSwitch { vietnamese_table, english_table, pairs_table, previous: None, repeat: None }
    }

    fn vietnamese(&self, key: &str) -> Option<i32> {
        self.vietnamese_table.get(key).map(|v| v[0] as i8 as i32)
    }

    fn english(&self, word: &str) -> Option<i32> {
        self.english_table.get(word).map(|v| v[0] as i8 as i32)
    }

    /// Điểm của `shown` nếu đó đúng là một chữ có thật: "rêts" cùng khoá với "rết" nhưng không phải chữ nào (D60).
    fn word_score(&self, shown: &str) -> Option<i32> {
        let k = key(shown);
        let keys: Vec<char> = k.chars().collect();
        let low = shown.to_lowercase();
        (render(&keys, false, true) == low || render(&keys, true, true) == low).then(|| self.vietnamese(&k))?
    }

    /// Từ vừa kết thúc bằng một dấu cách: nhớ làm ngữ cảnh cho từ sau (`vietnamese`: gõ ở chế độ tiếng Việt;
    /// `shown`: chữ đang hiện nếu bộ gõ không sửa gì lúc kết thúc từ). Ranh giới khác (Enter, dấu câu, click): quên.
    /// `switched`: tự đổi vừa đổi chế độ ở từ này.
    pub fn remember(&mut self, keys: Option<Vec<char>>, vietnamese: bool, shown: Option<String>, switched: bool) {
        self.previous = keys.map(|keys| Previous { keys, vietnamese, shown, switched });
        self.repeat = None;
    }

    /// Ngay trước khi tự đổi đổi chế độ (đổi chế độ thì quên từ trước): giữ lại từ vừa đổi cho từ sau.
    pub fn take_switched(&mut self) -> Option<Vec<char>> {
        self.previous.as_ref().filter(|p| p.switched).map(|p| p.keys.clone())
    }

    /// Sau khi đổi chế độ: `keys` là từ vừa đổi, `vietnamese` là chế độ nó được gõ.
    pub fn keep_switched(&mut self, keys: Option<Vec<char>>, vietnamese: bool) {
        self.repeat = keys.map(|keys| Previous { keys, vietnamese, shown: None, switched: true });
    }

    /// Có cùng các chữ cái (không kể hoa thường: "His his").
    fn same(p: &Previous, keys: &[char]) -> bool {
        letters_of(keys).is_some_and(|raw| letters_of(&p.keys).is_some_and(|r| r == raw))
    }

    /// Đang gõ tiếng Anh, `keys` đúng là từ mà tự đổi vừa trả lại tiếng Anh, gõ lần nữa ("his his"): tiếng Việt cả hai
    /// từ khi văn bản thật lặp cách đọc tiếng Việt nhiều hơn hẳn ("hí hí" 117 lần, "his his" 10; "yes yes" giữ). Vikey D69.
    pub fn repeats_previous(&self, keys: &[char]) -> bool {
        let Some(p) = self.repeat.as_ref().filter(|p| Self::same(p, keys)) else { return false };
        if !p.vietnamese || self.pairs_table.is_none() {
            return false;
        }
        let Some(raw) = letters_of(keys) else { return false };
        let Some(vn) = self.surface(&raw, true) else { return false };
        let cv = self.pair_count(&format!("{vn}\t{vn}"));
        let ce = self.pair_count(&format!("{raw}\t{raw}"));
        cv + ce >= PAIR_MIN_COUNT && cv >= REPEAT * ce
    }

    /// Đang gõ tiếng Việt, cùng các chữ cái với từ ngay trước mà từ đó vẫn là tiếng Việt, hoặc tự đổi vừa đổi nó sang
    /// tiếng Việt: đọc giống từ đó ("hí hí hí"). Vikey D69.
    fn repeats_vietnamese(&self, keys: &[char]) -> bool {
        let stayed = self.previous.as_ref().is_some_and(|p| {
            p.vietnamese
                && !p.switched
                && Self::same(p, keys)
                && p.shown.as_ref().is_some_and(|s| s.chars().ne(p.keys.iter().copied()) && self.word_score(s).is_some())
        });
        stayed || self.repeat.as_ref().is_some_and(|p| !p.vietnamese && Self::same(p, keys))
    }

    /// Từ trước đang hiện chữ Việt mà đọc tiếng Anh phổ biến hơn hẳn ("thí" = this): (điểm Anh, điểm Việt).
    fn ambiguous_previous(&self) -> Option<(i32, i32)> {
        let p = self.previous.as_ref().filter(|p| p.vietnamese)?;
        let shown = p.shown.as_ref().filter(|s| s.chars().ne(p.keys.iter().copied()))?;
        let (en, vn) = (self.english(&letters_of(&p.keys)?)?, self.word_score(shown)?);
        (en >= vn + LOOK_BACK_LEAN).then_some((en, vn))
    }

    /// `keys` vừa sang tiếng Anh: từ ngay trước cũng trả lại phím đã gõ ("thí makes" → "this makes", D8).
    /// Trả (chữ đang hiện, các phím). Từ viết tắt không nói gì về từ trước ("bên USA", D42).
    pub fn look_back(&self, keys: &[char]) -> Option<(String, String)> {
        if capitals(keys) >= 2 || self.english(&letters_of(keys)?).is_none() {
            return None;
        }
        self.ambiguous_previous()?;
        let p = self.previous.as_ref()?;
        Some((p.shown.clone()?, p.keys.iter().collect()))
    }

    /// Chuỗi chữ cái này là một từ đã biết: từ tiếng Anh trong danh sách, hoặc phím Telex của một từ tiếng Việt
    /// (kể cả chữ chat). Bàn phím hỏi trước khi tự sửa lỗi gõ: từ đã biết thì không bao giờ sửa.
    pub fn knows(&self, letters: &str) -> bool {
        let low = letters.to_lowercase();
        self.english(&low).is_some() || self.vietnamese(&low).is_some() || self.chat_form(&low).is_some()
    }

    /// "ddc" → "đc": viết tắt chỉ có đ và phụ âm mà tin nhắn hay dùng (D27). Và chữ chat trong
    /// `autoswitch-vi-chat.tsv` (viết tắt có đ như "bđs", teencode có dấu như "gòi", "zậy"): kiểm tra chính tả
    /// không coi chúng là tiếng Việt, nên lúc kết thúc từ các phím được đổi thành chữ đó.
    pub fn shorthand(&self, keys: &[char]) -> Option<String> {
        let raw = letters_of(keys)?;
        if self.english(&raw).is_some() {
            return None;
        }
        if let Some(form) = self.chat_form(&raw) {
            // giữ kiểu chữ hoa của phím đã gõ: "BDDS" → "BĐS", "Gofi" → "Gòi"
            return Some(if keys.len() >= 2 && keys.iter().all(|c| c.is_uppercase()) {
                form.to_uppercase()
            } else if keys[0].is_uppercase() {
                let mut c = form.chars();
                c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
            } else {
                form
            });
        }
        if !raw.starts_with("dd") || raw.chars().any(|c| "aeiouy".contains(c)) {
            return None;
        }
        self.vietnamese(&raw)?;
        Some(render(keys, false, false))
    }

    /// Chữ chat có khoá là `raw`: giá trị trong bảng là điểm, cờ, rồi chính chữ đó. Phím thanh gõ ngay sau nguyên âm
    /// hay cuối từ đều được ("gofi", "goif"): thử đưa từng phím thanh về cuối như khoá chuẩn hoá.
    fn chat_form(&self, raw: &str) -> Option<String> {
        let lookup = |k: &str| {
            let v = self.vietnamese_table.get(k).filter(|v| v.len() > 2)?;
            String::from_utf8(v[2..].to_vec()).ok()
        };
        lookup(raw).or_else(|| {
            raw.char_indices().skip(1).filter(|&(i, c)| "sfrxj".contains(c) && i + 1 < raw.len()).find_map(|(i, c)| {
                lookup(&format!("{}{}{c}", &raw[..i], &raw[i + 1..]))
            })
        })
    }

    /// Chữ hiện ra của các chữ cái: chính nó, hoặc cách đọc tiếng Việt (phải là từ có thật).
    fn surface(&self, letters: &str, vietnamese: bool) -> Option<String> {
        if !vietnamese {
            return Some(letters.to_string());
        }
        let chars: Vec<char> = letters.chars().collect();
        let shown = render(&chars, false, true);
        (shown != letters && self.vietnamese(&key(&shown)).is_some()).then_some(shown)
    }

    fn pair_count(&self, key: &str) -> i64 {
        match self.pairs_table.as_ref().and_then(|t| t.get(key)) {
            Some(v) => 2f64.powf(v[0] as f64 / 8.0).round() as i64,
            None => 0,
        }
    }

    /// Cặp từ (D30): > 0 khi cách đọc tiếng Việt của `letters` đứng sau từ trước nhiều hơn cách đọc tiếng Anh
    /// (10 = gấp 10 lần, nhân trọng số 2), < 0 thì ngược lại, 0 khi không đủ dữ liệu.
    fn pair_vote(&self, previous: Option<(&[char], bool)>, letters: &str) -> i32 {
        let Some((pkeys, pvietnamese)) = previous else { return 0 };
        if self.pairs_table.is_none() {
            return 0;
        }
        let Some(praw) = letters_of(pkeys) else { return 0 };
        let pchars: Vec<char> = praw.chars().collect();
        let prev_vietnamese = pvietnamese && render(&pchars, false, true) != praw;
        let (Some(before), Some(vn)) = (self.surface(&praw, prev_vietnamese), self.surface(letters, true)) else {
            return 0;
        };
        let cv = self.pair_count(&format!("{before}\t{vn}"));
        let ce = self.pair_count(&format!("{before}\t{letters}"));
        if cv + ce < PAIR_MIN_COUNT {
            return 0;
        }
        let v = (10.0 * ((cv as f64 + 0.5) / (ce as f64 + 0.5)).log10()).clamp(-30.0, 30.0);
        (v * PAIR_WEIGHT).round() as i32
    }

    /// Các phím của từ mà tự đổi vừa trả lại tiếng Anh.
    pub fn repeat_keys(&self) -> Option<&[char]> {
        self.repeat.as_ref().map(|p| p.keys.as_slice())
    }

    fn previous_ref(&self) -> Option<(&[char], bool)> {
        self.previous.as_ref().map(|p| (p.keys.as_slice(), p.vietnamese))
    }

    /// Đang gõ tiếng Việt, từ `keys` hiện thành `shown`: true = trả lại các phím đã gõ và sang tiếng Anh.
    pub fn prefers_english(&self, keys: &[char], shown: &str) -> bool {
        if keys.len() < 2 || self.repeats_vietnamese(keys) {
            return false;
        }
        let Some(raw) = letters_of(keys) else { return false };
        let en = self.english(&raw);
        if shown.is_ascii() {
            // Telex đã nuốt một phím ("less" → "les", "currentState" → "curentState"): trả lại từ tiếng Anh, viết tắt
            // ("ASUS") hay từ không thể là một âm tiết, trừ khi chữ còn lại đã là tiếng Anh ("tessting" → "testing")
            if shown.chars().ne(keys.iter().copied()) {
                // một âm tiết, phím thanh gõ đôi ngay trước phụ âm ("USSD" → "USD", "ESSP" → "ESP"): người gõ thấy dấu
                // hiện ra ("Ú") rồi gõ lại phím đó để bỏ, chữ đang hiện là chữ họ muốn
                if en.is_none() && undone_in_last_syllable(keys, &raw, &shown.to_lowercase()) {
                    return false;
                }
                return en.is_some()
                    || capitals(keys) >= 2
                    || (self.english(&shown.to_lowercase()).is_none()
                        && (literal_shape(keys, false) || !typing_telex(keys))
                        && !self.undo_was_meant(keys, shown));
            }
            // kiểm tra chính tả đã giữ nguyên phím ngay khi gõ ("server", "testflight"): Telex lẽ ra đã thêm dấu,
            // nên đây là từ nước ngoài → sang tiếng Anh. Từ viết giống nhau ở hai chế độ ("deploy", "ban"): ở lại.
            // Từ tiếng Anh có trong danh sách ("work" → ưởk) thì sang luôn, như Vikey.
            let marked = render(keys, false, false);
            if marked == shown || self.vietnamese(&raw).is_some() {
                // "this create": từ chỉ có tiếng Anh ngay sau một từ gần như chắc là tiếng Anh (D13)
                return en.is_some()
                    && self.vietnamese(&raw).is_none()
                    && self.ambiguous_previous().is_some_and(|(pen, pvn)| pen >= pvn + PLAIN_MARGIN);
            }
            return en.is_some() || self.is_foreign(keys, &marked);
        }
        let vn = self.word_score(shown);
        // 2 chữ hoa trở lên (NAS, HDD) mà Telex biến thành âm tiết hiếm hoặc không có: viết tắt
        if capitals(keys) >= 2
            && vn.unwrap_or(i32::MIN) < ACRONYM_FLOOR
            && shown.chars().any(|c| !c.is_ascii() && is_vowel(c))
        {
            return true; // VĐV, HĐND chỉ có đ: giữ
        }
        // không phải từ tiếng Anh: để kiểm tra chính tả lo, trừ tên riêng không thể là một âm tiết ("Momo" → Môm)
        let Some(en) = en else { return vn.is_none() && literal_shape(keys, true) && self.is_foreign(keys, shown) };
        let Some(vn) = vn else { return true };
        // cặp từ: "cho con bus" → bú, "đi xe bus" → bus
        let vote = self.pair_vote(self.previous_ref(), &raw);
        if vote != 0 {
            return en - vn - vote >= PREFER && (vn < VIETNAMESE_FLOOR || vote <= -PREFER);
        }
        // "video call thí": ngay sau một từ tiếng Anh viết giống nhau ở hai chế độ
        if en - vn >= TIE_AFTER_ENGLISH {
            if let Some(p) = self.previous.as_ref().map(|p| &p.keys) {
                if let Some(praw) = letters_of(p) {
                    if self.english(&praw).is_some()
                        && render(p, false, true).chars().eq(p.iter().copied())
                        && self.vietnamese(&praw).is_none()
                    {
                        return true;
                    }
                }
            }
        }
        vn < VIETNAMESE_FLOOR && en - vn >= PREFER
    }

    /// Phím gõ đôi để bỏ dấu ("tesst" → "test"): chữ đang hiện ghép trọn từ hai từ tiếng Anh ("testflight" = test +
    /// flight) mà các phím đã gõ thì không, nên người gõ cố ý bỏ dấu: giữ chữ đang hiện. Một tiền tố tiếng Anh
    /// thôi thì chưa đủ ("africate" đọc được "africa" nhưng từ đã gõ là "affricate").
    fn undo_was_meant(&self, keys: &[char], shown: &str) -> bool {
        let k: String = keys.iter().map(|&c| lower(c)).collect();
        let s = shown.to_lowercase();
        doubled_before_consonant(&k, &s) && self.compound(&s) && !self.compound(&k)
    }

    /// Ghép từ hai từ tiếng Anh, mỗi từ ít nhất MIN chữ.
    fn compound(&self, word: &str) -> bool {
        const MIN: usize = 4;
        word.is_ascii()
            && (MIN..=word.len().saturating_sub(MIN))
                .any(|n| self.english(&word[..n]).is_some() && self.english(&word[n..]).is_some())
    }

    /// Đang gõ tiếng Việt, kiểm tra chính tả đã trả lại các phím của một từ không có thật: từ nước ngoài
    /// (TestFlight, analytics) thì sang tiếng Anh; gõ nhầm tiếng Việt (có â ê ô ă ơ ư đ, một cụm nguyên âm) thì ở lại.
    pub fn is_foreign(&self, keys: &[char], shown: &str) -> bool {
        if keys.len() < 3 {
            return false;
        }
        let mut groups = 0;
        let mut in_vowel = false;
        for &k in keys {
            let v = "aeiouy".contains(lower(k));
            if v && !in_vowel {
                groups += 1;
            }
            in_vowel = v;
        }
        groups > 1 || !shown.chars().any(|c| decompose(c).is_some_and(|(l, _)| "âêôăơưđ".contains(l)))
    }

    /// Đang gõ tiếng Anh mà vẫn gõ đôi phím thanh theo thói quen Telex ("tesstflight", "posstgres"): bỏ phím đôi
    /// thì thành chữ tiếng Anh → dùng chữ đó, ở lại tiếng Anh. Tên biến có chữ gõ đôi thật ("currentState") giữ nguyên.
    pub fn english_for(&self, keys: &[char]) -> Option<String> {
        let raw = letters_of(keys)?;
        // viết tắt (USS, USSD, CSS): giữ như đã gõ
        if keys.len() < 3 || capitals(keys) >= 2 || self.english(&raw).is_some() || typing_telex(keys) {
            return None;
        }
        let shown = render(keys, false, true);
        let low = shown.to_lowercase();
        if !shown.is_ascii() || !doubled_before_consonant(&raw, &low) {
            return None;
        }
        (self.english(&low).is_some() || self.undo_was_meant(keys, &shown)).then_some(shown)
    }

    /// Đang gõ tiếng Anh: chữ tiếng Việt thay cho các phím đã gõ ("treen" → "trên"), None = giữ tiếng Anh.
    pub fn vietnamese_for(&self, keys: &[char], modern: bool) -> Option<String> {
        if keys.len() < 2 {
            return None;
        }
        let raw = letters_of(keys)?;
        if let Some(s) = self.shorthand(keys) {
            return Some(s);
        }
        let shown = render(keys, modern, true);
        if shown.chars().eq(keys.iter().copied()) {
            return None;
        }
        let vn = self.word_score(&shown)?;
        let en = self.english(&raw);
        // viết tắt, tên biến; riêng Caps Lock gõ tiếng Việt thì đổi: dấu Telex rõ ràng (THOONG) hoặc ngay sau từ viết hoa (D41)
        if capitals(keys) >= 2 {
            let all_caps = |k: &[char]| k.len() >= 2 && k.iter().all(|c| c.is_uppercase());
            let after_caps = self.previous.as_ref().is_some_and(|p| all_caps(&p.keys));
            if !all_caps(keys) || en.is_some() || vn < CAPS_FLOOR || !((keys.len() >= 4 && telex_marked(&raw)) || after_caps) {
                return None;
            }
        }
        if let Some(en) = en.filter(|_| !self.repeats_previous(keys)) {
            // cặp từ: "cho con bus" → bú; từ trước gõ ở chế độ tiếng Anh nên đọc như chữ đã gõ
            let vote = self.pair_vote(self.previous.as_ref().map(|p| (p.keys.as_slice(), false)), &raw);
            if vn - en + vote < PREFER {
                return None;
            }
            // "the theme", "video call cos": ngay sau một từ rõ là tiếng Anh thì giữ tiếng Anh,
            // trừ khi cặp từ nói rõ là tiếng Việt ("test có work", D34)
            if let Some(p) = self.previous.as_ref().map(|p| &p.keys).filter(|_| vote < PAIR_OVERRIDES_TIE) {
                if let Some(praw) = letters_of(p) {
                    if let Some(pen) = self.english(&praw) {
                        let pshown = render(p, modern, true);
                        let pvn =
                            if pshown.chars().eq(p.iter().copied()) { None } else { self.word_score(&pshown) };
                        match pvn {
                            None => return None,
                            Some(pvn) if pen - pvn >= PREFER => return None,
                            _ => {}
                        }
                    }
                }
            }
        }
        Some(shown)
    }
}

/// Chữ thường a-z của các phím, None nếu có phím không phải chữ cái.
fn letters_of(keys: &[char]) -> Option<String> {
    let s: String = keys.iter().collect::<String>().to_lowercase();
    s.chars().all(|c| c.is_ascii_alphabetic()).then_some(s)
}

/// Số chữ hoa; DD tính là một (Đ): "DDaf Nawngx" là Đà Nẵng, còn DDR, DDoS vẫn là hai (D39).
fn capitals(keys: &[char]) -> usize {
    keys.iter().enumerate().filter(|(i, c)| c.is_uppercase() && !(**c == 'D' && *i > 0 && keys[*i - 1] == 'D')).count()
}

/// Có dấu Telex rõ ràng: nguyên âm hoặc d gõ đôi, w sau nguyên âm.
fn telex_marked(raw: &str) -> bool {
    raw.as_bytes().windows(2).any(|w| (w[0] == w[1] && b"aeod".contains(&w[0])) || (w[1] == b'w' && b"aou".contains(&w[0])))
}

/// Dáng không thể là một âm tiết tiếng Việt: chữ hoa giữa từ, hoặc hai cụm nguyên âm cách nhau bởi phụ âm thật
/// (phím thanh và w không tính; `z_is_tone`: z đang là phím bỏ dấu). Có w hay aa/ee/oo/dd thì vẫn là người đang gõ Telex.
/// `shown` là `keys` bỏ đi một phím thanh gõ đôi (ss ff rr xx jj) đứng ngay trước một phụ âm ("tesstflight" →
/// "testflight"). Chữ đôi thật trong tiếng Anh gần như luôn đứng trước nguyên âm hoặc cuối từ ("correlate",
/// "assail", "riffle", "boss"), nên chỉ dạng này mới là thói quen gõ Telex.
fn doubled_before_consonant(keys: &str, shown: &str) -> bool {
    let (k, s) = (keys.as_bytes(), shown.as_bytes());
    let Some(i) = k.iter().zip(s).position(|(a, b)| a != b) else { return false };
    i > 0 && k[i] == k[i - 1] && b"sfrxj".contains(&k[i]) && k.get(i + 1).is_some_and(|c| !b"aeiouylr".contains(c))
}

/// Phím thanh gõ đôi ngay trước phụ âm, sau nó không còn nguyên âm nào ("ussd", "essp"): bỏ dấu của âm tiết cuối.
/// Chữ thường chỉ còn một chữ s phía sau là số nhiều của từ có chữ đôi thật ("quaffs", "chirrs"); viết tắt thì không ("IRRS").
fn undone_in_last_syllable(keys: &[char], raw: &str, shown: &str) -> bool {
    let i = raw.bytes().zip(shown.bytes()).position(|(a, b)| a != b).unwrap_or(0);
    let tail = &raw[i + 1..];
    doubled_before_consonant(raw, shown)
        && !tail.bytes().any(|c| b"aeiouy".contains(&c))
        && (tail != "s" || keys.iter().all(|c| c.is_uppercase()))
}

/// Có aa/ee/oo/dd hay w: người gõ đang gõ Telex ("aaaaa", "choooong"), phím gõ đôi là để bỏ dấu.
/// Không có ("correlate", "riffle") thì đó là chữ gõ đôi thật.
fn typing_telex(keys: &[char]) -> bool {
    let low: Vec<char> = keys.iter().map(|&c| lower(c)).collect();
    low.windows(2).any(|w| w[1] == 'w' || (w[0] == w[1] && "aeod".contains(w[0])))
}

fn literal_shape(keys: &[char], z_is_tone: bool) -> bool {
    let low: Vec<char> = keys.iter().map(|&c| lower(c)).collect();
    let capital = keys.windows(2).any(|w| w[1].is_uppercase() && !w[0].is_uppercase());
    if capital && !z_is_tone {
        return true; // Telex đã nuốt phím: currentWindow vẫn là tên biến dù có w
    }
    if low.windows(2).any(|w| w[1] == 'w' || (w[0] == w[1] && "aeod".contains(w[0]))) {
        return false;
    }
    if capital {
        return true;
    }
    let (mut saw_vowel, mut after_consonant) = (false, false);
    for &c in &low {
        if "aeiouy".contains(c) {
            if after_consonant {
                return true;
            }
            saw_vowel = true;
        } else if saw_vowel && !"sfrxjw".contains(c) && !(z_is_tone && c == 'z') {
            after_consonant = true;
        }
    }
    false
}

fn key(word: &str) -> String {
    telex_keys(&word.to_lowercase()).into_iter().collect()
}

fn is_vowel(c: char) -> bool {
    decompose(c).is_some_and(|(l, _)| "aăâeêioôơuưy".contains(l))
}
