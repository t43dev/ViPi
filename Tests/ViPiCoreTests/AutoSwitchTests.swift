import Foundation
import XCTest
@testable import ViPiCore

/// Ca thử lấy từ Tools/autoswitch/rules/rules.tsv của Vikey (GPL-3.0), giữ những luật bản thử nghiệm đã có.
final class AutoSwitchTests: XCTestCase {
    private static let resources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources")
    private static func text(_ name: String) -> String {
        (try? String(contentsOf: resources.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }
    private static let lexicon = VietnameseLexicon(text: text("vietnamese-syllables.txt"))

    /// Gõ cả chuỗi như InputController: Telex khi đang ở tiếng Việt, ghi phím khi ở tiếng Anh; ký tự không phải
    /// chữ cái kết thúc từ. Trả về chữ trên màn hình và chế độ cuối (true = tiếng Việt).
    private func type(_ keys: String, vietnamese start: Bool) -> (String, Bool) {
        let auto = try! AutoSwitch(directory: Self.resources)
        let telex = TelexEngine()
        telex.modernToneStyle = true
        telex.lexicon = Self.lexicon
        var text: [Character] = [], vi = start, english: [Character] = [], atWordStart = true
        func apply(_ edit: TextEdit) { text.removeLast(edit.backspaces); text.append(contentsOf: edit.insert) }
        for ch in keys {
            if ch.isASCII, ch.isLetter {
                if vi { apply(telex.type(ch)) } else { english.append(ch); text.append(ch) }
                continue
            }
            let word = vi ? telex.keys : english
            let wasVi = vi
            var kept: String?
            if vi {
                let shown = telex.output
                kept = shown
                if atWordStart, let s = auto.shorthand(keys: word) {
                    if s != shown { apply(TextEdit(backspaces: shown.count, insert: s)) }
                    telex.reset()
                    if s != shown { kept = nil }
                } else if atWordStart, auto.prefersEnglish(keys: word, shown: shown) {
                    if let back = auto.lookBack(keys: word) {
                        apply(TextEdit(backspaces: back.shown.count + 1 + shown.count, insert: back.keys + " " + String(word)))
                    } else {
                        apply(TextEdit(backspaces: shown.count, insert: String(word)))
                    }
                    telex.reset()
                    vi = false
                    kept = nil
                } else if let edit = telex.finishWord() {
                    apply(edit)
                    kept = nil
                    if atWordStart, auto.isForeign(keys: word, shown: shown) { vi = false }
                }
            } else {
                if atWordStart, let v = auto.vietnamese(for: english, modern: true) {
                    if auto.repeatsPrevious(keys: english), let b = auto.repeatedWord(modern: true) {
                        apply(TextEdit(backspaces: b.typed + 1 + english.count, insert: b.text + " " + v))
                    } else {
                        apply(TextEdit(backspaces: english.count, insert: v))
                    }
                    vi = true
                } else if atWordStart, let e = auto.english(for: english) {
                    apply(TextEdit(backspaces: english.count, insert: e))
                }
                english = []
            }
            // như InputController: nhớ từ vừa gõ; đổi chế độ thì bắt đầu lại từ đầu (quên từ trước)
            auto.remember(ch == " " && !word.isEmpty ? word : nil, vietnamese: wasVi, shown: kept, switched: vi != wasVi)
            if vi != wasVi {
                let switched = auto.takeSwitched()
                auto.remember(nil)
                auto.keepSwitched(switched, vietnamese: wasVi)
            }
            atWordStart = ch == " " || ch == "(" || ch == "\""
            text.append(ch)
        }
        return (String(text), vi)
    }

    private func check(_ cases: [(String, String, Bool)], vietnamese: Bool, file: StaticString = #filePath, line: UInt = #line) {
        for (keys, want, wantVi) in cases {
            let (got, vi) = type(keys, vietnamese: vietnamese)
            XCTAssertEqual(got, want, "keys: \(keys)", file: file, line: line)
            XCTAssertEqual(vi, wantVi, "final mode, keys: \(keys)", file: file, line: line)
        }
    }

    func testVietnameseMode() {
        check([
            ("as ", "á ", true),
            ("boss ", "boss ", false),
            ("more ", "more ", false),
            ("server ", "server ", false),
            ("car ", "cả ", true),
            ("too ", "tô ", true),
            ("this ", "thí ", true),
            ("the best test must pass ", "the best test must pass ", false),
            ("tooi ddi hocj owr truwowngf ddaij hocj ", "tôi đi học ở trường đại học ", true),
            ("khoer khoong ", "khoẻ không ", true),
            ("var x ", "vả x ", true),
            ("tooi nghix gif ddos ", "tôi nghĩ gì đó ", true),
            ("cais testflight build ", "cái testflight build ", false),
            ("analytics dashboard ", "analytics dashboard ", false),
            ("tooi thicsh lanwm ", "tôi thích lanwm ", true),
            ("video call this ", "video call this ", false),
            ("deploy leen server nhes ", "deploy lên server nhé ", true),
            // cặp từ (Vikey D30): cách đọc nào hay đứng sau từ trước hơn trong văn bản thật
            ("cho con bus ", "cho con bú ", true),
            ("ddi xe bus ", "đi xe bus ", false),
            ("owr been ", "ở bên ", true),
            ("sang mix ", "sang mĩ ", true),
            ("cachs mix ddoof ", "cách mix đồ ", true),
            // sửa ngược từ ngay trước (Vikey D8, D13, D20, D42)
            ("this makes sense ", "this makes sense ", false),
            ("(this create ", "(this create ", false),
            ("tooi thaays bee app bij loix ", "tôi thấy bê app bị lõi ", true),
            ("been USA ", "bên USA ", false),
            ("been server ", "bên server ", false),
            ("car server ", "cả server ", false),
            ("queen deploy ", "quên deploy ", true),
            // Telex nuốt phím, dạng từ tiếng Anh, tên riêng, đ viết tắt (D18, D19, D23, D27, D60)
            ("currentState ", "currentState ", false),
            ("currentWindow ", "currentWindow ", false),
            // gõ đôi để bỏ dấu trong từ ghép tiếng Anh không có trong danh sách: giữ chữ đang hiện
            ("tesstflight ", "testflight ", true),
            ("posstgres ", "postgres ", true),
            // phím thanh gõ đôi để bỏ dấu ở âm tiết cuối: giữ chữ đang hiện (gõ USD, ESP mà không ra Ú, ÉP)
            ("ussd ", "usd ", true),
            ("USSD ESSP IRRS ", "USD ESP IRS ", true),
            ("USSR lessons ", "USSR lessons ", false),
            ("quaffs chirrs ", "quaffs chirrs ", false),
            // muốn chữ đôi thật thì gõ ba lần, như Telex vẫn thế
            ("USSSD ISSSN ", "USSD ISSN ", true),
            // chữ chat: viết tắt có đ, teencode có dấu (Resources/autoswitch-vi-chat.tsv)
            ("bdds gdd sddt vndd ", "bđs gđ sđt vnđ ", true),
            ("BDDS HDDQT ", "BĐS HĐQT ", true),
            ("goif gofi zaayj dzoo ", "gòi gòi zậy dzô ", true),
            ("hiur chowif rufi ", "hỉu chời rùi ", true),
            ("gets fair zoo ", "gets fair zoo ", false),
            ("Ussd ", "Usd ", true),
            // chữ đôi thật trước nguyên âm, kể cả từ không có trong danh sách: giữ như đã gõ
            ("correlate assail ", "correlate assail ", false),
            ("mirrorless ", "mirrorless ", false),
            ("cheese, ", "cheese, ", false),
            ("ASUS ", "ASUS ", false),
            ("Momo ", "Momo ", false),
            ("resets ", "resets ", false),
            ("quests ", "quests ", false),
            ("phis ", "phí ", true),
            ("ddc ", "đc ", true),
        ], vietnamese: true)
    }

    /// Vikey D69: văn bản thật lặp "hí" nhiều hơn hẳn "his", nên gõ hai lần thì cả hai từ là tiếng Việt.
    func testWordTypedTwice() {
        check([
            ("his his ", "hí hí ", true),
            ("his his his ", "hí hí hí ", true),
            ("hes hes ", "hé hé ", true),
            ("His his ", "Hí hí ", true),
            ("em his his nhes ", "em hí hí nhé ", true),
            ("his name ", "his name ", false),
            ("yes yes ", "yes yes ", false),
            ("test test ", "test test ", false),
        ], vietnamese: true)
        check([("his his ", "his his ", false)], vietnamese: false)
    }

    func testEnglishMode() {
        check([
            ("treen ", "trên ", true),
            ("truowfng ", "trường ", true),
            ("truongwf ", "trường ", true),
            ("Truowfng Sa ", "Trường Sa ", true),
            // gõ đôi phím thanh theo thói quen Telex trong từ tiếng Anh: chữ tiếng Anh, ở lại tiếng Anh
            ("tesstflight ", "testflight ", false),
            ("posstgres ", "postgres ", false),
            ("tesst1 ", "test1 ", false),
            ("currentState ", "currentState ", false),
            ("boss pass ", "boss pass ", false),
            ("ok bdds goif ", "ok bđs gòi ", true),
            ("NAS HDD DDR ", "NAS HDD DDR ", false),
            ("USS USSD ", "USS USSD ", false),
            // chữ đôi thật trước nguyên âm, kể cả từ không có trong danh sách: giữ như đã gõ
            ("correlate assail ", "correlate assail ", false),
            ("con ban an ", "con ban an ", false),
            ("the theme of rust and axis ", "the theme of rust and axis ", false),
            ("i must trust the rest of the list ", "i must trust the rest of the list ", false),
            ("car been ", "car been ", false),
            ("USA EST IRS ", "USA EST IRS ", false),
            ("var x ", "var x ", false),
            ("const deps refs uri ", "const deps refs uri ", false),
            ("git push origin main ", "git push origin main ", false),
            ("obj.dir my_dir ", "obj.dir my_dir ", false),
            ("deploy leen server nhes ", "deploy lên server nhé ", true),
            ("Hey guys, cos ai ddi khoong ", "Hey guys, có ai đi không ", true),
            ("video call cos ", "video call cos ", false),
            ("ok vaayj thi mai gaawpj nhes ", "ok vậy thi mai gặp nhé ", true),
            ("the bus ", "the bus ", false),
            // cặp từ rõ là tiếng Việt thắng luật "ngay sau từ tiếng Anh" (D34)
            ("test cos work ", "test có work ", false),
            ("this get resets ", "this get resets ", false),
            ("ddc ", "đc ", true),
            // Caps Lock gõ tiếng Việt (D23, D41); viết tắt thì giữ
            ("THOONG ", "THÔNG ", true),
            ("TOOI DDI HOCJ ", "TÔI ĐI HỌC ", true),
            ("DDaf Nawngx ", "Đà Nẵng ", true),
            ("HDD DDR ", "HDD DDR ", false),
        ], vietnamese: false)
    }
}
