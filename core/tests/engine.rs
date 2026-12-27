use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use vipi_core::bigram::BigramModel;
use vipi_core::convert::ChineseConverter;
use vipi_core::pinyin::{FuzzyRule, PinyinCandidate, PinyinDictionary, PinyinEngine};
use vipi_core::telex::{render, telex_keys, MacroTable, TelexEngine, TextEdit, VietnameseLexicon};
use vipi_core::userdict::PinyinUserDictionary;

fn resources() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../Resources")
}

struct Field(Vec<char>);

impl Field {
    fn apply(&mut self, edit: &TextEdit) {
        self.0.truncate(self.0.len() - edit.backspaces);
        self.0.extend(edit.insert.chars());
    }

    fn text(&self) -> String {
        self.0.iter().collect()
    }
}

fn type_keys(engine: &mut TelexEngine, keys: &str) -> Field {
    let mut field = Field(vec![]);
    for k in keys.chars() {
        field.apply(&engine.type_key(k));
    }
    assert_eq!(field.text(), engine.output(), "{keys}");
    field
}

fn check(cases: &[(&str, &str)], modern: bool) {
    for (keys, want) in cases {
        let mut e = TelexEngine::new();
        e.modern_tone_style = modern;
        assert_eq!(type_keys(&mut e, keys).text(), *want, "{keys}");
    }
}

#[test]
fn telex_marks() {
    check(
        &[
            ("aa", "â"),
            ("aw", "ă"),
            ("ee", "ê"),
            ("oo", "ô"),
            ("ow", "ơ"),
            ("uw", "ư"),
            ("dd", "đ"),
            ("w", "ư"),
            ("tw", "tư"),
            ("nhw", "như"),
        ],
        false,
    );
}

#[test]
fn telex_tones() {
    check(
        &[
            ("as", "á"),
            ("af", "à"),
            ("ar", "ả"),
            ("ax", "ã"),
            ("aj", "ạ"),
            ("viet", "viet"),
            ("vieejt", "việt"),
            ("vieetj", "việt"),
            ("tieengs", "tiếng"),
            ("nguwowif", "người"),
            ("nguoiwf", "người"),
            ("dduwowcj", "được"),
            ("dduowcj", "được"),
            ("hoaf", "hòa"),
            ("hoangf", "hoàng"),
            ("toans", "toán"),
            ("quas", "quá"),
            ("gif", "gì"),
            ("giaf", "già"),
            ("khuyeens", "khuyến"),
            ("cuar", "của"),
            ("muaw", "mưa"),
            ("mwa", "mưa"),
            ("ngoaif", "ngoài"),
            ("khuyur", "khuỷu"),
            ("cuwuf", "cừu"),
            ("gwir", "gửi"),
            ("xoawns", "xoắn"),
            ("quawn", "quăn"),
            ("thuyr", "thủy"),
            ("hoex", "hõe"),
        ],
        false,
    );
    check(&[("hoaf", "hoà"), ("khoer", "khoẻ"), ("thuys", "thuý"), ("hoangf", "hoàng")], true);
}

#[test]
fn telex_free_order_undo_and_case() {
    check(
        &[
            ("tosan", "toán"),
            ("vietej", "việt"),
            ("asf", "à"),
            ("asz", "a"),
            ("dongd", "đong"),
            ("duongwf", "dường"),
            ("aaa", "aa"),
            ("aww", "aw"),
            ("ass", "as"),
            ("dddd", "ddd"),
            ("ww", "w"),
            ("www", "ww"),
            ("bosss", "boss"),
            ("boss", "bos"),
            ("uww", "uw"),
            ("Vieejt", "Việt"),
            ("VIEEJT", "VIỆT"),
            ("DDaf", "Đà"),
            ("W", "Ư"),
            ("NGUWOWIF", "NGƯỜI"),
        ],
        false,
    );
}

#[test]
fn telex_leaves_other_words_as_typed() {
    for w in ["class", "text", "street", "hello", "took", "chrome", "window", "windows", "google"] {
        check(&[(w, w)], false);
    }
    let mut e = TelexEngine::new();
    e.spell_check = false;
    assert_eq!(type_keys(&mut e, "nguwowif").text(), "người");
    e.reset();
    assert_ne!(type_keys(&mut e, "windows").text(), "windows");
}

#[test]
fn telex_backspace_rebuilds_the_word() {
    let mut e = TelexEngine::new();
    type_keys(&mut e, "vieejt");
    e.backspace();
    assert_eq!(e.output(), "việ");
    assert_eq!(e.type_key('n'), TextEdit::new(0, "n"));
    assert_eq!(e.output(), "viện");
    e.backspace();
    e.backspace();
    assert_eq!(e.output(), "vi");
    e.type_key('s');
    assert_eq!(e.output(), "ví");
}

#[test]
fn telex_edits_are_minimal() {
    let mut e = TelexEngine::new();
    for (k, backspaces, insert) in
        [('v', 0, "v"), ('i', 0, "i"), ('e', 0, "e"), ('e', 1, "ê"), ('j', 1, "ệ"), ('t', 0, "t")]
    {
        assert_eq!(e.type_key(k), TextEdit::new(backspaces, insert));
    }
}

#[test]
fn telex_keys_round_trip() {
    let text = "người được việt Nguyễn khuỷu hòa quốc giữa đường ĐẠI gì xoắn \
        Tiếng Việt là ngôn ngữ của người Việt và là ngôn ngữ chính thức tại Việt Nam. Đây là tiếng mẹ đẻ \
        của khoảng tám mươi lăm phần trăm dân cư Việt Nam cùng với hơn bốn triệu người Việt hải ngoại. \
        Chữ Quốc ngữ dùng bảng chữ cái Latinh, thêm các dấu thanh và dấu phụ để thể hiện nguyên âm. \
        Khuya rồi, gió thổi nhè nhẹ qua khung cửa sổ, ánh trăng soi xuống dòng sông quê hương thuở ấy. \
        Huỳnh Thúc Kháng, Nguyễn Trãi, Hồ Xuân Hương, Trịnh Công Sơn, khuỷu tay, ngoẹo đầu, hoẵng, quyết định, \
        giữa đường, gì cũng được, uống rượu, cưỡi ngựa, chuyện trò, nghiêng ngả, thuyền buồm, khuyên bảo.";
    for w in text.split(|c: char| !c.is_alphabetic()).filter(|w| !w.is_empty()) {
        assert_eq!(render(&telex_keys(w), false, true), w);
    }
}

#[test]
fn telex_restores_words_that_are_not_vietnamese() {
    let lexicon = Arc::new(VietnameseLexicon::new(
        &std::fs::read_to_string(resources().join("vietnamese-syllables.txt")).unwrap(),
    ));
    let finished = |keys: &str, modern: bool| {
        let mut e = TelexEngine::new();
        e.modern_tone_style = modern;
        e.lexicon = Some(lexicon.clone());
        let mut field = type_keys(&mut e, keys);
        if let Some(edit) = e.finish_word() {
            field.apply(&edit);
        }
        assert!(e.is_empty());
        field.text()
    };
    for w in ["user", "User", "USER", "sure", "cure", "pure", "more", "data", "use", "case"] {
        assert_eq!(finished(w, false), w);
    }
    for (keys, want) in [
        ("nguwowif", "người"),
        ("hoaf", "hòa"),
        ("Vieejt", "Việt"),
        ("tree", "trê"),
        ("reset", "rết"),
        ("uwf", "ừ"),
        ("aj", "ạ"),
        ("quys", "quý"),
        ("gif", "gì"),
        ("ass", "as"),
        ("dd", "đ"),
        ("Dd", "Đ"),
        ("tessting", "testing"),
        ("exxternal", "external"),
        ("isssue", "issue"),
    ] {
        assert_eq!(finished(keys, false), want, "{keys}");
    }
    assert_eq!(finished("hoaf", true), "hoà");
    let mut e = TelexEngine::new();
    type_keys(&mut e, "user");
    assert_eq!(e.finish_word(), None);
}

#[test]
fn shortcuts_follow_the_case_typed() {
    let macros = MacroTable::new(&[("vn", "Việt Nam"), ("đc", "được"), ("ko", "không"), ("", "x")]);
    for (keys, want) in [
        ("vn", "Việt Nam"),
        ("VN", "VIỆT NAM"),
        ("Ko", "Không"),
        ("ddc", "được"),
        ("vns", "vns"),
        ("nguwowif", "người"),
    ] {
        let mut e = TelexEngine::new();
        let mut field = type_keys(&mut e, keys);
        if let Some(edit) = e.expand_macro(&macros) {
            field.apply(&edit);
            assert!(e.is_empty());
        }
        assert_eq!(field.text(), want, "{keys}");
    }
}

fn pinyin() -> PinyinEngine {
    let mut e = PinyinEngine::new(Arc::new(PinyinDictionary::open(&resources()).unwrap()));
    e.user_dictionary = Some(PinyinUserDictionary::in_memory());
    e
}

fn typed(e: &mut PinyinEngine, input: &str) -> Vec<String> {
    e.reset();
    input.chars().for_each(|c| e.type_char(c));
    e.candidates().iter().map(|c| c.text.clone()).collect()
}

fn pick(e: &mut PinyinEngine, text: &str) -> Option<String> {
    let i = e.candidates().iter().position(|c| c.text == text).expect(text);
    e.select(i)
}

fn learned(e: &PinyinEngine, key: &str) -> Vec<String> {
    e.user_dictionary.as_ref().unwrap().words(key)
}

fn fuzzy(ids: &[&str]) -> HashSet<String> {
    ids.iter().map(|s| s.to_string()).collect()
}

fn has(list: &[String], n: usize, word: &str) -> bool {
    list.iter().take(n).any(|w| w == word)
}

#[test]
fn pinyin_words_and_sentences() {
    let dict = PinyinDictionary::open(&resources()).unwrap();
    assert!(dict.syllables().len() > 400 && dict.syllables().contains("zhuang"));
    let mut e = pinyin();
    for (keys, want) in [
        ("nihao", "你好"),
        ("zhongguo", "中国"),
        ("xiexie", "谢谢"),
        ("woshizhongguoren", "我是中国人"),
        ("wolaiziyuenan", "我来自越南"),
    ] {
        assert_eq!(typed(&mut e, keys)[0], want);
    }
    assert!(has(&typed(&mut e, "xian"), 5, "先"));
    assert!(has(&typed(&mut e, "xi'an"), 5, "西安"));
    assert!(has(&typed(&mut e, "nih"), 10, "你好"));
    assert!(has(&typed(&mut e, "nh"), 10, "你好"));
    typed(&mut e, "zhongguoren");
    assert_eq!(e.preedit(), "zhong guo ren");
}

#[test]
fn pinyin_partial_selection_and_backspace() {
    let mut e = pinyin();
    typed(&mut e, "nihaoma");
    assert_eq!(pick(&mut e, "你好"), None);
    assert_eq!((e.input().as_str(), e.preedit().as_str()), ("ma", "你好ma"));
    assert_eq!(pick(&mut e, "吗").as_deref(), Some("你好吗"));
    assert!(!e.is_composing());
    typed(&mut e, "nihaoma");
    pick(&mut e, "你好");
    e.backspace();
    e.backspace();
    assert_eq!(e.input(), "");
    e.backspace();
    assert_eq!(e.input(), "nihao");
    assert_eq!(e.commit_raw(), "nihao");
}

#[test]
fn pinyin_learns_what_is_picked() {
    let mut e = pinyin();
    let before = typed(&mut e, "nihao");
    let other = before.iter().find(|w| *w != "你好" && w.chars().count() == 2).unwrap().clone();
    assert_eq!(pick(&mut e, &other), Some(other.clone()));
    let after = typed(&mut e, "nihao");
    assert_eq!(after[0], other);
    assert_eq!(after.iter().filter(|w| **w == other).count(), 1);
    assert_eq!(learned(&e, "nihao"), [other]);

    assert!(!typed(&mut e, "longxiao").contains(&"笼笑".to_string()));
    assert_eq!(pick(&mut e, "笼"), None);
    assert_eq!(pick(&mut e, "笑").as_deref(), Some("笼笑"));
    assert_eq!(typed(&mut e, "longxiao")[0], "笼笑");
    assert_eq!(learned(&e, "longxiao"), ["笼笑"]);

    e.user_dictionary.as_mut().unwrap().record("xian", "西安");
    typed(&mut e, "xi'an");
    assert_eq!(e.candidates()[0], PinyinCandidate { text: "西安".into(), length: 5 });
    assert_eq!(e.select(0).as_deref(), Some("西安"));
    assert!(!e.is_composing());
}

#[test]
fn learned_words_are_saved_and_cleared() {
    let dir = std::env::temp_dir().join(format!("vipi-test-{}", std::process::id()));
    let file = dir.join("learned.json");
    let wait = |done: &dyn Fn() -> bool| {
        let end = Instant::now() + Duration::from_secs(5);
        while !done() && Instant::now() < end {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(done());
    };
    let mut a = PinyinUserDictionary::with_file(file.clone());
    for w in ["泥嚎", "泥嚎", "你好"] {
        a.record("nihao", w);
    }
    wait(&|| PinyinUserDictionary::with_file(file.clone()).words("nihao") == ["泥嚎", "你好"]);
    a.clear();
    assert_eq!(a.count(), 0);
    wait(&|| !file.exists());
    std::fs::remove_dir_all(&dir).unwrap();
}

#[test]
fn pinyin_fuzzy_sounds() {
    let mut e = pinyin();
    assert!(!has(&typed(&mut e, "zongguo"), 5, "中国"));
    assert!(!has(&typed(&mut e, "xingqin"), 5, "心情"));
    e.set_fuzzy_rules(fuzzy(&["z=zh"]));
    assert!(has(&typed(&mut e, "zongguo"), 5, "中国"));
    assert_eq!(e.preedit(), "zong guo");
    assert_eq!(typed(&mut e, "zhongguo")[0], "中国");
    assert_eq!(e.preedit(), "zhong guo");
    e.set_fuzzy_rules(fuzzy(&["in=ing"]));
    assert!(has(&typed(&mut e, "xingqin"), 5, "心情"));
    e.set_fuzzy_rules(fuzzy(&["an=ang"]));
    assert!(has(&typed(&mut e, "zhuan"), 10, "装"));

    let a = FuzzyRule::aliases(&fuzzy(&["z=zh", "in=ing"]), &fuzzy(&["zhi", "zi", "xin", "xing", "ma"]));
    assert_eq!((&a["zi"], &a["zhi"], &a["xin"]), (&vec!["zhi".into()], &vec!["zi".into()], &vec!["xing".into()]));
    assert!(!a.contains_key("ma"));
}

#[test]
fn traditional_output() {
    let s2t = Arc::new(ChineseConverter::open(&resources().join("s2t.bin")).unwrap());
    for (from, to) in [("头发", "頭髮"), ("后天", "後天"), ("皇后", "皇后"), ("发", "發"), ("hello 中国", "hello 中國")]
    {
        assert_eq!(s2t.convert(from), to);
    }
    let mut e = pinyin();
    e.set_converter(Some(s2t));
    assert_eq!(typed(&mut e, "zhongguo")[0], "中國");
    assert_eq!(e.select(0).as_deref(), Some("中國"));
    assert_eq!(learned(&e, "zhongguo"), ["中国"]);
    typed(&mut e, "nihaoma");
    pick(&mut e, "你好");
    assert_eq!(e.preedit(), "你好ma");
    assert_eq!(e.commit_raw(), "你好ma");
    e.set_converter(None);
    assert_eq!(typed(&mut e, "zhongguo")[0], "中国");
}

#[test]
fn bigram_picks_words_by_context() {
    assert!(BigramModel::from_bytes(b"nope".to_vec()).is_err());
    let model = Arc::new(BigramModel::open(&resources().join("bigram.bin")).unwrap());
    let p = 1e-6;
    assert!(model.log_prob("我", "是", p) > model.log_prob("我", "时", p));
    assert!((model.log_prob("㑇", "是", p) - (0.3 * p).ln()).abs() < 1e-9);
    let mut e = pinyin();
    e.set_bigram(Some(model));
    for (keys, want) in [
        ("wozaixuexizhongwen", "我在学习中文"),
        ("qingnizaishuoyibian", "请你再说一遍"),
        ("tadezhongwenshuodehenhao", "他的中文说得很好"),
        ("woshizhongguoren", "我是中国人"),
        ("jintiantianqihenhao", "今天天气很好"),
    ] {
        assert_eq!(typed(&mut e, keys)[0], want);
    }
}
