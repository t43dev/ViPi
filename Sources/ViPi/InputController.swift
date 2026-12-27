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

    init(_ core: ViPiCore.InputMode) {
        switch core {
        case .vietnamese: self = .vietnamese
        case .chinese: self = .chinese
        case .english: self = .english
        }
    }

    var core: ViPiCore.InputMode {
        switch self {
        case .vietnamese: return .vietnamese
        case .chinese: return .chinese
        case .english: return .english
        }
    }
}

/// Bắt phím toàn hệ thống bằng CGEventTap và chuyển cho lõi Rust (`ViPiComposer`).
final class InputController {
    let composer: ViPiComposer
    var mode: InputMode = .vietnamese {
        didSet {
            if composer.mode() != mode.core { composer.setMode(mode: mode.core) }
            refreshPanel()
        }
    }
    var onCycleMode: (() -> Void)?
    var onAutoSwitch: ((InputMode) -> Void)?
    var shortcut = SwitchShortcut.default { didSet { chordArmed = false } }
    var isRecordingShortcut = false     // đang ghi phím tắt trong Settings: để mọi phím đi qua

    private let panel = CandidatePanel()
    private var tap: CFMachPort?
    private var clickTap: CFMachPort?
    private var proxy: CGEventTapProxy?
    private var chordArmed = false

    var isRunning: Bool { tap != nil }

    init(composer: ViPiComposer) { self.composer = composer }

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
            DebugLog.event(type, event, swallowed: result == nil, keys: composer.currentKeys(), out: composer.currentWord())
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
        let key = Self.key(keyCode, typed)
        // Enter ở thanh địa chỉ trình duyệt gửi đúng chữ đang thấy (Vikey D62): chữ trên màn hình còn y như phím đã gõ
        // thì không đổi nó nữa. Đổi lúc này làm mất phần trình duyệt đang gợi ý ("ver" + Enter mở vercel.com, không
        // phải đi tìm "vẻ"). Chữ đã thành tiếng Việt trên màn hình thì vẫn xử lý như mọi lần kết thúc từ.
        if key == .enter, !composer.isComposingChinese(),
           mode == .english || composer.currentWord() == composer.currentKeys(), KeySender.focus == .addressBar {
            cancelComposition()
            return false
        }
        let wasComposing = mode == .chinese && composer.isComposingChinese()
        let result = composer.handleKey(key: key)
        if let edit = result.edit {
            // Enter/Space/phím điều khiển: không mượn mã của chúng (app có thể hiểu là Enter thật); riêng Space kết thúc
            // từ thì mượn mã của chính nó (app chưa thấy nó): gõ nhanh thì phím chữ cuối có thể còn đang giữ
            let printable = typed.count == 1 && typed.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
            let borrowed = result.repostKey && key == .space ? kVK_Space : printable ? keyCode : 0
            KeySender.send(edit, wholeWord: result.wholeWord, keyCode: CGKeyCode(borrowed), proxy: proxy)
        }
        if result.repostKey { KeySender.repost(event, proxy: proxy) }
        if let switched = result.switchedTo { onAutoSwitch?(InputMode(switched)) }
        if result.panelChanged {
            refreshPanel()
            if !wasComposing { DispatchQueue.main.async { self.panel.anchor(to: CaretLocator.caretRect()) } }
        }
        return result.handled
    }

    private static func key(_ keyCode: Int, _ typed: String) -> KeyInput {
        switch keyCode {
        case kVK_Space: return .space
        case kVK_Return, kVK_ANSI_KeypadEnter: return .enter
        case kVK_Tab: return .tab
        case kVK_Delete: return .backspace
        case kVK_Escape: return .escape
        case kVK_LeftArrow: return .left
        case kVK_RightArrow: return .right
        case kVK_UpArrow: return .up
        case kVK_DownArrow: return .down
        case kVK_PageUp: return .pageUp
        case kVK_PageDown: return .pageDown
        default: return .text(text: typed)
        }
    }

    private func refreshPanel() {
        guard let p = composer.panel() else { panel.hide(); return }
        panel.update(preedit: p.preedit, items: p.items, highlight: Int(p.highlight), hasPrev: p.hasPrev, hasNext: p.hasNext)
    }

    func cancelComposition() {
        composer.cancel()
        panel.hide()
    }

    // MARK: - Helpers

    static func typedString(_ event: CGEvent) -> String {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &buffer)
        return String(utf16CodeUnits: buffer, count: length)
    }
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

    static func event(_ type: CGEventType, _ e: CGEvent, swallowed: Bool, keys: String, out: String) {
        let kind = type == .keyDown ? "DOWN" : type == .keyUp ? "UP  " : "FLAG"
        let own = e.getIntegerValueField(.eventSourceUserData) == KeySender.marker ? " own" : ""
        let rep = e.getIntegerValueField(.keyboardEventAutorepeat) == 1 ? " repeat" : ""
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        line("\(kind) code=\(e.getIntegerValueField(.keyboardEventKeycode)) char=\"\(InputController.typedString(e))\" flags=\(String(e.flags.rawValue, radix: 16))\(own)\(rep) src=\(e.getIntegerValueField(.eventSourceUnixProcessID)) \(swallowed ? "SWALLOWED" : "pass") keys=\"\(keys)\" out=\"\(out)\" app=\(app)")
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
    static func send(_ edit: Edit, wholeWord: Bool, keyCode: CGKeyCode, proxy: CGEventTapProxy?) {
        DebugLog.line("  SEND bs=\(edit.backspaces) insert=\"\(edit.insert)\" keyCode=\(keyCode) whole=\(wholeWord)")
        var backspaces = Int(edit.backspaces)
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
