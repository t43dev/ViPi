import AppKit
import Carbon.HIToolbox
import ViPiCore

enum InputMode: String, CaseIterable {
    case vietnamese, chinese, english

    var title: String {
        switch self {
        case .vietnamese: return tr("Vietnamese (Telex)")
        case .chinese: return tr("Chinese (Pinyin)")
        case .english: return tr("English")
        }
    }

    var badge: String {
        switch self {
        case .vietnamese: return "VI"
        case .chinese: return "拼"
        case .english: return "EN"
        }
    }

    /// Tự đổi Anh/Việt đang bật: tiếng Việt và tiếng Anh là một bộ gõ, người dùng thấy "VE".
    func badge(autoSwitch: Bool) -> String { autoSwitch && self != .chinese ? "VE" : badge }
    func title(autoSwitch: Bool) -> String { autoSwitch && self != .chinese ? tr("Vietnamese + English") : title }
}

/// Bắt phím toàn hệ thống bằng CGEventTap và chuyển cho bộ gõ Telex / Pinyin.
final class InputController {
    var mode: InputMode = .vietnamese {
        didSet { cancelComposition() }
    }
    var onCycleMode: (() -> Void)?
    var fullWidthPunctuation = true
    var shortcut = SwitchShortcut.default { didSet { chordArmed = false } }
    var macros: MacroTable?            // gõ tắt khi gõ tiếng Việt, nil: tắt
    var englishMacros: MacroTable?     // gõ tắt khi gõ tiếng Anh, nil: tắt
    var autoSwitch: AutoSwitch?        // tự đổi Anh/Việt khi kết thúc từ (thử nghiệm), nil: tắt
    var onAutoSwitch: ((InputMode) -> Void)?
    /// Ngay sau một lần tự đổi (Vikey D61): Backspace đầu chỉ xoá phím kết thúc từ, chữ đã sửa giữ nguyên
    /// ("được " ⌫ "," → "được,"); Backspace thứ hai liền sau xoá chữ đã sửa (`remove`), trả lại đúng chữ trước
    /// đó và chế độ cũ. Phím nào khác thì quên.
    /// `fixed`: chữ đã sửa đang nằm trên màn hình.
    private var undo: (breakGone: Bool, fixed: String, remove: Int, text: String, keys: [Character], mode: InputMode)?
    private var undoneKeys: [Character]?   // từ vừa được trả lại bằng Backspace: kết thúc lại nó thì không tự đổi nữa
    private var englishWord = ""       // chữ cái của từ đang gõ ở chế độ tiếng Anh
    private var atWordStart = true      // từ đang gõ đứng sau dấu cách/đầu dòng/mở ngoặc (không dính sau số, @, ...)
    private var afterDigit = false      // phím vừa rồi là số: w ngay sau số là đơn vị (65w), không phải ư
    private var inCode = 0              // số dính sau chữ (abc1def, md5sum): các chữ tiếp theo giữ nguyên; đếm ký tự của phần mã để Backspace xoá hết thì thôi
    var isRecordingShortcut = false     // đang ghi phím tắt trong Settings: để mọi phím đi qua

    let telex = TelexEngine()
    var pinyin: PinyinEngine?          // nil khi từ điển còn đang nạp
    private let panel = CandidatePanel()
    private var page = 0
    private var highlight = 0
    private let pageSize = 9

    private var tap: CFMachPort?
    private var clickTap: CFMachPort?
    private var proxy: CGEventTapProxy?
    private var chordArmed = false
    private var keyCode: CGKeyCode = 0   // phím đang xử lý; phím giả mang lại mã này

    var isRunning: Bool { tap != nil }

    // MARK: - Event tap

    func start() -> Bool {
        if tap != nil { return true }
        let clicks = [CGEventType.leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        let clickCallback: CGEventTapCallBack = { _, type, event, refcon in
            Unmanaged<InputController>.fromOpaque(refcon!).takeUnretainedValue().clicked(type)
            return Unmanaged.passUnretained(event)
        }
        var clickSource: CFRunLoopSource?
        if let clickTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: clicks, callback: clickCallback, userInfo: me
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, clickTap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, Self.clickMode)
            CGEvent.tapEnable(tap: clickTap, enable: true)
            self.clickTap = clickTap
            clickSource = source
        }
        var types: [CGEventType] = [.keyDown, .flagsChanged]
        if DebugLog.enabled { types.append(.keyUp) }
        let mask = types.reduce(clickTap == nil ? clicks : 0) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, refcon in
            let me = Unmanaged<InputController>.fromOpaque(refcon!).takeUnretainedValue()
            return me.handle(proxy: proxy, type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: me
        ) else {
            if let clickTap, let clickSource {
                CFRunLoopSourceInvalidate(clickSource)
                CGEvent.tapEnable(tap: clickTap, enable: false)
                CFMachPortInvalidate(clickTap)
            }
            clickTap = nil
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private static let clickMode = CFRunLoopMode("dev.t43.vipi.clicks" as CFString)

    private func clicked(_ type: CGEventType) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let clickTap { CGEvent.tapEnable(tap: clickTap, enable: true) }
        default:
            chordArmed = false
            cancelComposition()
        }
    }

    private func handle(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if clickTap != nil, type == .keyDown || type == .keyUp || type == .flagsChanged {
            while CFRunLoopRunInMode(Self.clickMode, 0, true) == .handledSource {}
        }
        let result = route(proxy: proxy, type: type, event: event)
        if DebugLog.enabled, type == .keyDown || type == .keyUp || type == .flagsChanged {
            DebugLog.event(type, event, swallowed: result == nil, telex: telex)
        }
        return result
    }

    private func route(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // các phím gõ lúc tap bị tắt không qua bộ gõ: bỏ từ đang gõ dở, không thì phím dấu kế tiếp sửa nhầm chữ
            chordArmed = false
            cancelComposition()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if let clickTap { CGEvent.tapEnable(tap: clickTap, enable: true) }
            return pass
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            chordArmed = false
            cancelComposition()
            return pass
        case .flagsChanged:
            if !isRecordingShortcut { handleChord(event.flags) }
            return pass
        case .keyDown:
            if event.getIntegerValueField(.eventSourceUserData) == KeySender.marker || isRecordingShortcut { return pass }
            chordArmed = false
            self.proxy = proxy
            // phím đổi bộ gõ dạng phím bổ trợ + phím (vd Control+Space): nuốt, kể cả khi giữ lặp
            if let code = shortcut.keyCode, code == event.getIntegerValueField(.keyboardEventKeycode),
               event.flags.intersection(SwitchShortcut.relevant) == shortcut.flags {
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    DispatchQueue.main.async { self.onCycleMode?() }
                }
                return nil
            }
            return handleKey(event) ? nil : pass
        default:
            return pass
        }
    }

    /// Phím đổi bộ gõ chỉ gồm phím bổ trợ (mặc định Ctrl+Shift): nhấn đủ rồi nhả hết mà không gõ
    /// phím nào khác → đổi bộ gõ.
    private func handleChord(_ flags: CGEventFlags) {
        guard shortcut.keyCode == nil else { return }
        let f = flags.intersection(SwitchShortcut.relevant)
        if f == shortcut.flags {
            chordArmed = true
        } else if f.isEmpty {
            if chordArmed {
                chordArmed = false
                DispatchQueue.main.async { self.onCycleMode?() }
            }
        } else if !f.isSubset(of: shortcut.flags) {
            chordArmed = false
        }
    }

    // MARK: - Keys

    private func handleKey(_ event: CGEvent) -> Bool {
        if !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty {
            cancelComposition()   // phím tắt: không đụng vào
            return false
        }
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let typed = Self.typedString(event)
        // Enter/Space/phím điều khiển: không mượn mã của chúng (app có thể hiểu là Enter thật)
        let printable = typed.count == 1 && typed.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
        self.keyCode = printable ? CGKeyCode(keyCode) : 0
        // Backspace đầu sau một lần tự đổi đi qua như phím xoá thường và giữ lại cơ hội hoàn tác; Backspace thứ hai
        // hoàn tác; chữ cái gõ tiếp sau Backspace đầu thì chữ vừa sửa lại là từ đang gõ
        let pending = undo
        var kept = keyCode == kVK_Delete ? undo : nil
        undo = nil
        if let u = kept {
            if u.breakGone {
                undoAutoSwitch(u)
                return true
            }
            kept?.breakGone = true
            kept?.remove -= 1
        } else if let u = pending, u.breakGone, typed.count == 1, let ch = typed.first, ch.isASCII, ch.isLetter {
            reopen(u)
        }
        // Enter ở thanh địa chỉ trình duyệt gửi đúng chữ đang thấy (Vikey D62): chữ trên màn hình còn y như phím đã gõ
        // thì không đổi nó nữa. Đổi lúc này làm mất phần trình duyệt đang gợi ý ("ver" + Enter mở vercel.com, không
        // phải đi tìm "vẻ"). Chữ đã thành tiếng Việt trên màn hình thì vẫn xử lý như mọi lần kết thúc từ.
        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter, pinyin?.isComposing != true,
           mode == .english || telex.output == String(telex.keys), KeySender.focus == .addressBar {
            cancelComposition()
            return false
        }
        let handled: Bool
        switch mode {
        case .english: handled = handleEnglish(keyCode, typed, event)
        case .vietnamese: handled = handleVietnamese(keyCode, typed, event)
        case .chinese: handled = handleChinese(keyCode, typed)
        }
        if kept != nil { undo = kept }
        return handled
    }

    private func handleVietnamese(_ keyCode: Int, _ typed: String, _ event: CGEvent) -> Bool {
        if keyCode == kVK_Delete {
            // xoá ra ngoài từ đang gõ: từ đã nhớ làm ngữ cảnh không còn chắc đứng ngay trước con trỏ, quên nó đi
            // (không thì sửa ngược "thí makes" sẽ xoá lùi vào chữ khác)
            if telex.keys.isEmpty {
                autoSwitch?.remember(nil)
                afterDigit = false
                inCode = max(0, inCode - 1)   // xoá dần phần mã ("a1" ⌫): hết số thì chữ gõ tiếp lại là tiếng Việt
            }
            telex.backspace()
            return false
        }
        guard typed.count == 1, let ch = typed.first, ch.isASCII, ch.isLetter else {
            // Space/Enter/Tab/dấu câu/số kết thúc từ: gõ tắt ("vn" → "Việt Nam"), hoặc chữ không phải
            // tiếng Việt thì gõ lại như đã gõ ("ủe" → "user"), rồi mới cho phím kết thúc từ đi qua
            let ascii = typed.count == 1 ? typed.first?.asciiValue : nil
            let isSpace = ascii == 0x20 || ascii == 0x0D || ascii == 0x09
            let word = telex.keys, shown = telex.output
            // gõ tắt chỉ khi từ đứng riêng và kết thúc bằng Space/Enter/Tab: "call2vn@" giữ nguyên
            let macro = isSpace && atWordStart ? macros.flatMap(telex.expandMacro) : nil
            let auto = atWordStart ? activeAutoSwitch(typed) : nil
            // số và các dấu khác cũng kết thúc từ: từ tiếng Anh Telex gõ sai vẫn được trả lại ("pass1" không thành
            // "pas1", "affair-" không thành "afair-"); gõ tắt và đổi chế độ khi chữ không phải tiếng Việt thì không
            let englishEnd = atWordStart && typed.count == 1 && typed.first.map { $0.isASCII && ($0.isNumber || $0.isPunctuation || $0.isSymbol) } == true
                ? autoSwitch : nil
            atWordStart = isSpace || ascii == 0x28 || ascii == 0x22   // ( "
            let digit = ascii.map { (0x30...0x39).contains($0) } ?? false
            inCode = digit && (inCode > 0 || !word.isEmpty) ? inCode + 1 : 0
            afterDigit = digit
            if let ascii, (0x20...0x7E).contains(ascii) || isSpace {
                var edit = macro, switchTo: InputMode?, undoable = true
                // tự đổi: từ tiếng Anh gõ ở chế độ tiếng Việt ("server", "more") → trả lại phím đã gõ, sang tiếng Anh
                // chữ chat (đc, bđs, gòi, zậy): xét trước, không thì bị coi là từ nước ngoài hoặc sai chính tả
                let chat = edit == nil ? auto?.shorthand(keys: word) : nil
                if let chat {
                    // đang hiện đúng chữ đó rồi ("gòi") thì để yên, không xoá gõ lại
                    if chat != shown { edit = TextEdit(backspaces: shown.count, insert: chat) }
                } else if edit == nil, let auto = auto ?? englishEnd, auto.prefersEnglish(keys: word, shown: shown) {
                    // từ ngay trước cũng là tiếng Anh ("thí makes"): sửa luôn; sửa hai từ thì Backspace không hoàn tác (D20)
                    if let back = auto.lookBack(keys: word) {
                        edit = TextEdit(backspaces: back.shown.count + 1 + shown.count, insert: back.keys + " " + String(word))
                        undoable = false
                    } else {
                        edit = TextEdit(backspaces: shown.count, insert: String(word))
                    }
                    switchTo = .english
                } else if edit == nil, let restored = telex.finishWord() {
                    edit = restored
                    if auto?.isForeign(keys: word, shown: shown) == true { switchTo = .english }
                }
                autoSwitch?.remember(ascii == 0x20 && !word.isEmpty ? word : nil, vietnamese: true, shown: edit == nil ? shown : nil,
                                     switched: switchTo != nil)
                if let edit {
                    // gõ nhanh thì phím chữ cuối có thể còn đang giữ: mượn mã của chính phím Space (app chưa thấy nó)
                    KeySender.send(edit, wholeWord: true, keyCode: ascii == 0x20 ? CGKeyCode(kVK_Space) : self.keyCode, proxy: proxy)
                    KeySender.repost(event, proxy: proxy)
                    telex.reset()
                    if let switchTo {
                        autoSwitched(to: switchTo)
                        if ascii != 0x0D, undoable { undo = (false, edit.insert, edit.insert.count + 1, shown, word, .vietnamese) }
                    }
                    return true
                }
            }
            telex.reset()
            return false
        }
        if inCode > 0 { inCode += 1; return false }
        let wasAfterDigit = afterDigit
        afterDigit = false
        if wasAfterDigit, telex.output.isEmpty, ch == "w" || ch == "W" { return false }
        let shown = telex.output.count
        let edit = telex.type(ch)
        if edit.backspaces == 0, edit.insert == typed { return false }   // để phím gốc đi qua
        KeySender.send(edit, wholeWord: edit.backspaces == shown, keyCode: self.keyCode, proxy: proxy)
        return true
    }

    /// Tiếng Anh: mọi phím đi qua, chỉ nhớ từ đang gõ để thay gõ tắt khi kết thúc bằng Space/Enter/Tab.
    private func handleEnglish(_ keyCode: Int, _ typed: String, _ event: CGEvent) -> Bool {
        guard englishMacros != nil || autoSwitch != nil else { return false }
        if keyCode == kVK_Delete {
            if englishWord.isEmpty { autoSwitch?.remember(nil) }
            englishWord = String(englishWord.dropLast())
            return false
        }
        if typed.count == 1, let ch = typed.first, ch.isASCII, ch.isLetter {
            englishWord.append(ch)
            return false
        }
        // cùng quy tắc với tiếng Việt: từ đứng riêng, kết thúc bằng Space/Enter/Tab
        let ascii = typed.count == 1 ? typed.first?.asciiValue : nil
        let isSpace = ascii == 0x20 || ascii == 0x0D || ascii == 0x09
        let word = englishWord
        let started = atWordStart
        englishWord = ""
        atWordStart = isSpace || ascii == 0x28 || ascii == 0x22   // ( "
        var text = isSpace && started ? englishMacros?.expansion(for: word) : nil
        var switchTo: InputMode?
        var before: (typed: Int, text: String)?
        // tự đổi: chữ Telex gõ ở chế độ tiếng Anh ("treen") → chữ tiếng Việt, sang tiếng Việt
        // từ vừa được trả lại bằng Backspace thì giữ như đã gõ
        let undone = undoneKeys == Array(word)
        undoneKeys = nil
        if text == nil, started, !undone, let auto = activeAutoSwitch(typed),
           let vietnamese = auto.vietnamese(for: Array(word), modern: telex.modernToneStyle) {
            // từ vừa được trả lại tiếng Anh, gõ lần nữa ("his his"): đổi cả từ trước ("hí hí", Vikey D69)
            if auto.repeatsPrevious(keys: Array(word)) { before = auto.repeatedWord(modern: telex.modernToneStyle) }
            text = vietnamese
            switchTo = .vietnamese
        }
        // gõ đôi phím thanh theo thói quen Telex trong từ tiếng Anh ("tesstflight" → "testflight"): ở lại tiếng Anh
        if text == nil, started, !undone, let auto = autoSwitch, let ascii,
           isSpace || (0x21...0x7E).contains(ascii) && !Character(UnicodeScalar(ascii)).isLetter {
            text = auto.english(for: Array(word))
        }
        autoSwitch?.remember(ascii == 0x20 && !word.isEmpty ? Array(word) : nil, vietnamese: false, switched: switchTo != nil)
        guard let text else { return false }
        let edit = before.map { TextEdit(backspaces: $0.typed + 1 + word.count, insert: $0.text + " " + text) }
            ?? TextEdit(backspaces: word.count, insert: text)
        KeySender.send(edit, wholeWord: true, keyCode: ascii == 0x20 ? CGKeyCode(kVK_Space) : self.keyCode, proxy: proxy)
        KeySender.repost(event, proxy: proxy)
        if let switchTo {
            autoSwitched(to: switchTo)
            // sửa hai từ thì Backspace không hoàn tác (D20)
            if ascii != 0x0D, before == nil { undo = (false, text, text.count + 1, word, Array(word), .english) }
        }
        return true
    }

    /// Tự đổi đổi chế độ: đổi chế độ thì quên từ trước, riêng từ vừa đổi được giữ cho từ sau (Vikey D69).
    private func autoSwitched(to m: InputMode) {
        let switched = autoSwitch?.takeSwitched(), fromVietnamese = mode == .vietnamese
        onAutoSwitch?(m)
        autoSwitch?.keepSwitched(switched, vietnamese: fromVietnamese)
    }

    /// Dấu cách sau chữ vừa tự sửa đã bị xoá và người dùng gõ tiếp chữ cái: chữ đó lại là từ đang gõ, để thêm
    /// được dấu ("vaay " → "vây ", ⌫ rồi "j" → "vậy", như Vikey).
    private func reopen(_ u: (breakGone: Bool, fixed: String, remove: Int, text: String, keys: [Character], mode: InputMode)) {
        switch mode {
        case .vietnamese:
            telex.reset()
            for k in u.keys { _ = telex.type(k) }
            if telex.output != u.fixed { telex.reset() }
        case .english: englishWord = String(u.keys)
        case .chinese: break
        }
    }

    /// Backspace thứ hai ngay sau một lần tự đổi: bỏ chữ đã sửa, gõ lại chữ trước đó, về chế độ cũ.
    /// Về tiếng Anh thì các phím đó lại là từ đang gõ ("vaay" ⌫ rồi "j" → "vậy"); kết thúc lại y nguyên thì giữ.
    private func undoAutoSwitch(_ u: (breakGone: Bool, fixed: String, remove: Int, text: String, keys: [Character], mode: InputMode)) {
        undo = nil
        KeySender.send(TextEdit(backspaces: u.remove, insert: u.text), wholeWord: false, keyCode: keyCode, proxy: proxy)
        onAutoSwitch?(u.mode)
        if u.mode == .english {
            englishWord = String(u.keys)
            atWordStart = true
            undoneKeys = u.keys
        }
    }

    /// Tự đổi đang bật và phím kết thúc từ là Space/Enter/Tab
    /// hoặc dấu câu sau một từ ("nhes." → "nhé.").
    private func activeAutoSwitch(_ typed: String) -> AutoSwitch? {
        guard let autoSwitch, typed.count == 1,
              let c = typed.first, " \r\t,.;!?)'\"".contains(c) else { return nil }
        return autoSwitch
    }

    private func handleChinese(_ keyCode: Int, _ typed: String) -> Bool {
        guard let py = pinyin else { return false }
        let ch = typed.count == 1 ? typed.first : nil

        if py.isComposing {
            switch keyCode {
            case kVK_Delete: py.backspace(); page = 0; highlight = 0; refreshPanel(); return true
            case kVK_Escape: cancelComposition(); return true
            case kVK_Return, kVK_ANSI_KeypadEnter: commit(py.commitRaw()); return true
            case kVK_Space:
                let i = page * pageSize + highlight
                if py.candidates.indices.contains(i) { choose(i) } else { commitBest() }
                return true
            case kVK_LeftArrow: moveHighlight(-1); return true
            case kVK_RightArrow, kVK_Tab: moveHighlight(1); return true
            case kVK_UpArrow, kVK_PageUp: turnPage(-1); return true
            case kVK_DownArrow, kVK_PageDown: turnPage(1); return true
            default: break
            }
            if let ch {
                if ("a"..."z").contains(ch) || ch == "'" { py.type(ch); page = 0; highlight = 0; refreshPanel(); return true }
                // chưa có ứng viên nào ("java"): số không chọn được gì, gửi pinyin như đã gõ rồi cho số đi qua
                if let d = ch.wholeNumberValue, (1...9).contains(d), !py.candidates.isEmpty { choose(page * pageSize + d - 1); return true }
                if ch == "-" || ch == "[" { turnPage(-1); return true }
                if ch == "=" || ch == "]" { turnPage(1); return true }
            }
            // phím khác (dấu câu, chữ hoa...): chọn ứng viên đầu cho hết rồi xử lý tiếp như bình thường
            commitBest()
        }

        guard let ch else { return false }
        if ("a"..."z").contains(ch) {
            py.type(ch)
            page = 0; highlight = 0
            refreshPanel()
            DispatchQueue.main.async { self.panel.anchor(to: CaretLocator.caretRect()) }
            return true
        }
        if fullWidthPunctuation, let p = Self.punctuation[ch] {
            KeySender.insert(p, keyCode: self.keyCode, proxy: proxy)
            return true
        }
        return false
    }

    private func choose(_ index: Int) {
        guard let py = pinyin, py.candidates.indices.contains(index) else { return }
        if let text = py.select(index) { commit(text) } else { page = 0; highlight = 0; refreshPanel() }
    }

    private func commitBest() {
        guard let py = pinyin else { return }
        while py.isComposing {
            if py.candidates.isEmpty { commit(py.commitRaw()); return }
            if let text = py.select(0) { commit(text); return }
        }
    }

    private func commit(_ text: String) {
        panel.hide()
        if !text.isEmpty { KeySender.insert(text, keyCode: keyCode, proxy: proxy) }
    }

    private func moveHighlight(_ delta: Int) {
        guard let py = pinyin else { return }
        let count = min(pageSize, py.candidates.count - page * pageSize)
        let h = highlight + delta
        if h < 0 { if page > 0 { page -= 1; highlight = pageSize - 1 } }
        else if h >= count { turnPage(1); return }
        else { highlight = h }
        refreshPanel()
    }

    private func turnPage(_ delta: Int) {
        guard let py = pinyin else { return }
        let pages = max(1, (py.candidates.count + pageSize - 1) / pageSize)
        let p = page + delta
        if p >= 0, p < pages { page = p; highlight = 0 }
        refreshPanel()
    }

    private func refreshPanel() {
        guard let py = pinyin, py.isComposing else { panel.hide(); return }
        let start = page * pageSize
        let items = Array(py.candidates.dropFirst(start).prefix(pageSize)).map(\.text)
        panel.update(preedit: py.preedit, items: items, highlight: highlight,
                     hasPrev: page > 0, hasNext: start + pageSize < py.candidates.count)
    }

    func cancelComposition() {
        undo = nil
        undoneKeys = nil
        atWordStart = true
        afterDigit = false
        inCode = 0
        autoSwitch?.remember(nil)
        englishWord = ""
        telex.reset()
        pinyin?.reset()
        page = 0
        highlight = 0
        panel.hide()
    }

    // MARK: - Helpers

    static func typedString(_ event: CGEvent) -> String {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &buffer)
        return String(utf16CodeUnits: buffer, count: length)
    }

    static let punctuation: [Character: String] = [
        ",": "，", ".": "。", "?": "？", "!": "！", ";": "；", ":": "：",
        "(": "（", ")": "）", "[": "【", "]": "】", "<": "《", ">": "》",
        "\\": "、", "~": "～", "^": "……", "$": "￥",
    ]
}

/// Nhật ký chẩn đoán (chỉ khi `defaults write dev.t43.vipi debugLog -bool true`):
/// ghi từng phím và từng sửa đổi vào ~/Library/Logs/ViPi-debug.log. Tắt mặc định — nó ghi lại phím gõ.
enum DebugLog {
    static let enabled = UserDefaults.standard.bool(forKey: "debugLog")
    private static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ViPi-debug.log")
    private static let start = Date()

    static func line(_ s: String) {
        guard enabled else { return }
        let t = String(format: "%8.3f ", Date().timeIntervalSince(start))
        let data = Data((t + s + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { try? data.write(to: url) }
    }

    static func event(_ type: CGEventType, _ e: CGEvent, swallowed: Bool, telex: TelexEngine) {
        let kind = type == .keyDown ? "DOWN" : type == .keyUp ? "UP  " : "FLAG"
        let own = e.getIntegerValueField(.eventSourceUserData) == KeySender.marker ? " own" : ""
        let rep = e.getIntegerValueField(.keyboardEventAutorepeat) == 1 ? " repeat" : ""
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        line("\(kind) code=\(e.getIntegerValueField(.keyboardEventKeycode)) char=\"\(InputController.typedString(e))\" flags=\(String(e.flags.rawValue, radix: 16))\(own)\(rep) src=\(e.getIntegerValueField(.eventSourceUnixProcessID)) \(swallowed ? "SWALLOWED" : "pass") keys=\"\(String(telex.keys))\" out=\"\(telex.output)\" app=\(app)")
    }
}

/// Gửi phím giả: backspace + chuỗi Unicode, đánh dấu để tap của mình bỏ qua.
/// Chữ được gửi kèm mã của chính phím vừa bị chặn (ứng dụng chưa thấy phím đó). Không dùng mã 0:
/// đó là phím A thật — gõ nhanh khi A còn đang giữ thì ứng dụng bỏ mất chữ thay thế ("sawcs" → "ắc").
enum KeySender {
    static let marker: Int64 = 0x5669_5069   // "ViPi"
    private static let source = CGEventSource(stateID: .privateState)

    /// Thanh địa chỉ trình duyệt tự điền phần gợi ý (bôi chọn) ngay sau chữ đang gõ; Backspace đầu tiên
    /// chỉ xoá phần gợi ý đó chứ không xoá chữ ("noojp" → "noộp"). Ở thanh địa chỉ, gửi trước một ký tự
    /// rỗng để ghi đè phần gợi ý rồi xoá thêm một lần; không có gợi ý thì ký tự đó bị xoá ngay, không để lại gì.
    /// Trong trang web, vài ô soạn thảo (chat.b.ai) tự xoá dấu cách cuối khi Backspace làm chữ kết thúc bằng
    /// khoảng trắng: thay cả từ bằng Backspace ăn mất dấu cách trước từ ("code được" → "codeđược"). Ở đó thay
    /// cả từ bằng cách bôi chọn (Shift+←) rồi gõ đè. Chỉ làm khi thay cả từ: terminal web (xterm.js) không bôi
    /// chọn được bằng Shift+←, còn sửa giữa từ thì Backspace không bao giờ để lại khoảng trắng cuối.
    static let browsers = ["com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac", "com.brave.Browser",
                           "com.vivaldi.Vivaldi", "company.thebrowser.Browser", "com.operasoftware.Opera",
                           "com.apple.Safari", "org.mozilla.firefox", "com.kagi.kagimacOS"]

    enum Focus { case addressBar, webPage, other }
    private static var lastFocus: AXUIElement?
    private static var lastKind = Focus.other

    /// Ô đang focus trong trình duyệt: trong trang web (có tổ tiên AXWebArea), thanh địa chỉ (ô nhập một dòng
    /// ngoài trang), hay không rõ (không phải trình duyệt / Accessibility không trả lời): gõ như app thường.
    static var focus: Focus {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              browsers.contains(where: { id.hasPrefix($0) }) else { return .other }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        guard let focused = axElement(system, kAXFocusedUIElementAttribute) else { return .other }
        if let lastFocus, CFEqual(lastFocus, focused) { return lastKind }
        let role = axString(focused, kAXRoleAttribute)
        var kind = role == "AXTextField" || role == "AXComboBox" ? Focus.addressBar : .other
        var node = axElement(focused, kAXParentAttribute)
        for _ in 0..<64 {
            guard let n = node else { break }
            if axString(n, kAXRoleAttribute) == "AXWebArea" { kind = .webPage; break }
            node = axElement(n, kAXParentAttribute)
        }
        lastFocus = focused
        lastKind = kind
        DebugLog.line("  focus role=\(role ?? "?") kind=\(kind)")
        return kind
    }

    private static func axElement(_ e: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success, let ref,
              CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func axString(_ e: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    /// `wholeWord`: `edit` xoá hết từ đang gõ (xoá lùi tới tận đầu từ).
    static func send(_ edit: TextEdit, wholeWord: Bool, keyCode: CGKeyCode, proxy: CGEventTapProxy?) {
        DebugLog.line("  SEND bs=\(edit.backspaces) insert=\"\(edit.insert)\" keyCode=\(keyCode) whole=\(wholeWord)")
        var backspaces = edit.backspaces
        if backspaces > 0 {
            switch focus {
            case .addressBar:
                insert("\u{200C}", keyCode: keyCode, proxy: proxy)
                backspaces += 1
            case .webPage where wholeWord:
                for _ in 0..<backspaces { post(key: CGKeyCode(kVK_LeftArrow), text: nil, flags: .maskShift, proxy: proxy) }
                backspaces = edit.insert.isEmpty ? 1 : 0   // không còn chữ để gõ đè: xoá phần đã bôi chọn
            default: break
            }
        }
        for _ in 0..<backspaces { post(key: CGKeyCode(kVK_Delete), text: nil, proxy: proxy) }
        insert(edit.insert, keyCode: keyCode, proxy: proxy)
    }

    /// Gửi lại nguyên phím gốc (sau phần chữ vừa gửi), đánh dấu để tap của mình bỏ qua.
    static func repost(_ event: CGEvent, proxy: CGEventTapProxy?) {
        guard let e = event.copy() else { return }
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        if let proxy { e.tapPostEvent(proxy) } else { e.post(tap: .cgSessionEventTap) }
    }

    static func insert(_ text: String, keyCode: CGKeyCode, proxy: CGEventTapProxy?) {
        for ch in text { post(key: keyCode, text: String(ch), proxy: proxy) }
    }

    private static func post(key: CGKeyCode, text: String?, flags: CGEventFlags = [], proxy: CGEventTapProxy?) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            e.flags = flags
            if let text {
                let units = Array(text.utf16)
                e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            e.setIntegerValueField(.eventSourceUserData, value: marker)
            if let proxy { e.tapPostEvent(proxy) } else { e.post(tap: .cgSessionEventTap) }
        }
    }
}
