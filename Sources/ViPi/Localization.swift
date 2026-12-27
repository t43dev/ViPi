import Foundation

/// Ngôn ngữ giao diện. Chuỗi gốc tiếng Anh là khoá tra bảng dịch; thiếu bản dịch thì hiện tiếng Anh.
enum UILanguage: String, CaseIterable, Identifiable {
    case vietnamese = "vi", english = "en", chinese = "zh-Hans"

    /// Nhãn chọn ngôn ngữ luôn đủ cả ba thứ tiếng: ai không đọc được ngôn ngữ đang chọn vẫn tìm ra.
    static let settingTitle = "Ngôn ngữ · Language · 语言"

    var id: String { rawValue }

    /// Tên hiển thị luôn bằng chính ngôn ngữ đó.
    var name: String {
        switch self {
        case .english: return "English"
        case .vietnamese: return "Tiếng Việt"
        case .chinese: return "简体中文"
        }
    }

    static var current: UILanguage = .vietnamese
}

/// Dịch chuỗi giao diện; `%@` lần lượt thay bằng `args`.
func tr(_ english: String, _ args: String...) -> String {
    let row = translations[english]
    let template: String
    switch UILanguage.current {
    case .english: template = english
    case .vietnamese: template = row?.vi ?? english
    case .chinese: template = row?.zh ?? english
    }
    return args.isEmpty ? template : String(format: template, arguments: args)
}

private let translations: [String: (vi: String, zh: String)] = [
    // Menu, biểu tượng, HUD
    "Vietnamese (Telex)": ("Tiếng Việt (Telex)", "越南语 (Telex)"),
    "Chinese (Pinyin)": ("Tiếng Trung (Pinyin)", "中文 (拼音)"),
    "English": ("Tiếng Anh", "英文"),
    "Vietnamese + English": ("Tiếng Việt + Tiếng Anh", "越南语 + 英文"),
    "%@: previous · twice: next": ("%@: bộ gõ trước · hai lần: bộ gõ tiếp", "%@：上一个 · 按两次：下一个"),
    "Secure Input held by %@ — typing blocked": ("Secure Input đang bị %@ giữ — không gõ được", "安全输入被 %@ 占用 — 无法输入"),
    "Waiting for Accessibility permission": ("Đang chờ quyền Trợ năng (Accessibility)", "正在等待辅助功能权限"),
    "unknown": ("không rõ", "未知"),
    "unknown app": ("ứng dụng không rõ", "未知应用"),
    "Grant Accessibility Permission…": ("Cấp quyền Trợ năng (Accessibility)…", "授予辅助功能权限…"),
    "Update to ViPi %@…": ("Cập nhật lên ViPi %@…", "更新到 ViPi %@…"),
    "Relaunch to Finish Updating to %@": ("Mở lại để hoàn tất cập nhật lên %@", "重新启动以完成更新到 %@"),
    "Secure Input held by %@": ("Secure Input đang bị %@ giữ", "安全输入被 %@ 占用"),
    "Settings…": ("Cài đặt…", "设置…"),
    "Secure Input Monitor…": ("Theo dõi Secure Input…", "安全输入监视器…"),
    "Check for Updates…": ("Kiểm tra cập nhật…", "检查更新…"),
    "About ViPi": ("Giới thiệu ViPi", "关于 ViPi"),
    "Quit ViPi": ("Thoát ViPi", "退出 ViPi"),

    // Cài đặt
    "ViPi Settings": ("Cài đặt ViPi", "ViPi 设置"),
    "General": ("Cài đặt", "设置"),
    "Vietnamese": ("Tiếng Việt", "越南语"),
    "Chinese": ("Tiếng Trung", "中文"),
    "Appearance": ("Giao diện", "外观"),
    "System": ("Theo hệ thống", "跟随系统"),
    "Light": ("Sáng", "浅色"),
    "Dark": ("Tối", "深色"),
    "Switch input": ("Chuyển bộ gõ", "切换输入法"),
    "Press once to go back to the previous input, twice quickly for the next one. Use two or more modifier keys (pressed together, then released), or modifiers plus a key such as Control+Space.":
        ("Bấm một lần để quay về bộ gõ trước, bấm nhanh hai lần để sang bộ gõ tiếp theo. Dùng từ hai phím bổ trợ trở lên (nhấn cùng lúc rồi nhả), hoặc phím bổ trợ cộng một phím, ví dụ Control+Space.",
         "按一次切回上一个输入法，快速按两次切到下一个。可使用两个或以上修饰键（同时按下后松开），或修饰键加一个键，例如 Control+Space。"),
    "Reset to Control+Shift": ("Đặt lại Control+Shift", "恢复为 Control+Shift"),
    "Reset": ("Đặt lại", "恢复"),
    "EXPERIMENTAL": ("THỬ NGHIỆM", "实验性"),
    "Add": ("Thêm", "添加"),
    "Remove": ("Xoá", "移除"),
    "Press the new shortcut…": ("Bấm phím tắt mới…", "请按新的快捷键…"),
    "Launch at login": ("Mở cùng macOS khi đăng nhập", "登录时启动"),
    "Automatically install updates": ("Tự động cài bản cập nhật", "自动安装更新"),
    "Secure Input": ("Secure Input", "安全输入"),
    "Open Monitor…": ("Mở trình theo dõi…", "打开监视器…"),
    "Check spelling": ("Kiểm tra chính tả", "拼写检查"),
    "Only add tone and vowel marks where they make a valid Vietnamese syllable, so English words such as “class” or “window” stay as typed. Turn off to apply every Telex key, like UniKey without spell check.":
        ("Chỉ thêm dấu thanh và dấu mũ khi tạo thành âm tiết tiếng Việt hợp lệ, nhờ vậy từ tiếng Anh như “class” hay “window” được giữ nguyên. Tắt đi thì mọi phím Telex đều có tác dụng, giống UniKey khi tắt kiểm tra chính tả.",
         "仅在能构成有效越南语音节时才加声调和元音符号，因此 “class”、“window” 等英文单词会保持原样。关闭后每个 Telex 键都会生效，与关闭拼写检查的 UniKey 相同。"),
    "Restore non-Vietnamese words": ("Khôi phục từ không phải tiếng Việt", "还原非越南语单词"),
    "Switch between Vietnamese and English automatically": ("Tự động chuyển tiếng Việt và tiếng Anh", "自动切换越南语和英语"),
    "Type Telex in English and treen becomes trên, then ViPi switches to Vietnamese. English words typed in Vietnamese, such as server or this makes, come back as typed and ViPi switches to English. The menu bar shows VE while this is on. Word lists from Vikey.":
        ("Gõ Telex khi đang ở tiếng Anh thì treen thành trên và ViPi chuyển sang tiếng Việt. Từ tiếng Anh gõ khi đang ở tiếng Việt, như server hay this makes, được trả lại như đã gõ và ViPi chuyển sang tiếng Anh. Thanh menu hiện VE khi tính năng này bật. Danh sách từ lấy từ Vikey.",
         "在英语模式下输入 Telex，treen 会变成 trên，ViPi 随即切换到越南语。在越南语模式下输入的英语单词（如 server、this makes）会恢复原样，ViPi 随即切换到英语。开启后菜单栏显示 VE。词表来自 Vikey。"),
    "When a word ends and the result is not a real Vietnamese syllable, retype the keys you pressed: user, data, more.":
        ("Khi gõ xong một từ mà kết quả không phải âm tiết tiếng Việt có thật, ViPi gõ lại đúng các phím đã bấm: user, data, more.",
         "单词结束时，如果结果不是真实的越南语音节，就还原为实际按下的键：user、data、more。"),
    "Tone placement": ("Vị trí dấu thanh", "声调位置"),
    "Classic (hòa, khỏe, thúy)": ("Kiểu cũ (hòa, khỏe, thúy)", "传统 (hòa, khỏe, thúy)"),
    "Modern (hoà, khoẻ, thuý)": ("Kiểu mới (hoà, khoẻ, thuý)", "新式 (hoà, khoẻ, thuý)"),
    "Text Shortcuts": ("Gõ tắt", "快捷短语"),
    "Use in Vietnamese": ("Dùng khi gõ tiếng Việt", "越南语输入时使用"),
    "Use in English": ("Dùng khi gõ tiếng Anh", "英文输入时使用"),
    "Type a shortcut as its own word, then Space, Return or Tab, to replace it with the full text (call2vn@ stays as typed). Letter case follows what you type: vn → Việt Nam, VN → VIỆT NAM. Not used in Chinese mode, where Space picks a candidate. While VE is on, either switch turns shortcuts on for both languages.":
        ("Gõ từ tắt đứng riêng rồi bấm Space, Return hoặc Tab để thay bằng cụm từ đầy đủ (call2vn@ vẫn giữ nguyên). Chữ hoa/thường theo cách gõ: vn → Việt Nam, VN → VIỆT NAM. Không dùng khi gõ tiếng Trung, vì Space dùng để chọn chữ. Khi VE bật, chỉ cần một trong hai công tắc là từ tắt dùng được cho cả hai thứ tiếng.",
         "将缩写作为独立单词输入，再按空格、回车或 Tab，即替换为完整文本（call2vn@ 保持不变）。大小写跟随输入：vn → Việt Nam，VN → VIỆT NAM。中文输入时不使用，因为空格用于选字。VE 开启时，打开任一开关即可在两种语言中使用。"),
    "Shortcut": ("Từ tắt", "缩写"),
    "Replace with": ("Thay bằng", "替换为"),
    "e.g. vn": ("vd: vn", "例如 vn"),
    "e.g. Việt Nam": ("vd: Việt Nam", "例如 Việt Nam"),
    "%@ shortcuts": ("%@ từ tắt", "%@ 条快捷短语"),
    "Full-width punctuation (，。？！)": ("Dấu câu toàn khổ (，。？！)", "全角标点（，。？！）"),
    "Characters": ("Chữ Hán", "字形"),
    "Simplified (中国)": ("Giản thể (中国)", "简体（中国）"),
    "Traditional (中國)": ("Phồn thể (中國)", "繁体（中國）"),
    "Learn the words I pick": ("Học từ tôi chọn", "记住我选择的词"),
    "Words and phrases you choose come first next time. They are stored only on this Mac.":
        ("Từ và cụm bạn chọn sẽ hiện lên đầu ở lần sau. Chỉ lưu trên máy Mac này.",
         "你选过的词和短语下次优先显示。仅保存在这台 Mac 上。"),
    "%@ learned words": ("%@ từ đã học", "已记住 %@ 个词"),
    "Clear": ("Xoá", "清除"),
    "Fuzzy pinyin": ("Âm mờ (模糊音)", "模糊音"),
    "Treat these sounds as the same, so zong also finds zhong.":
        ("Coi các âm này là một, vd gõ zong vẫn ra zhong.", "将这些读音视为相同，例如输入 zong 也能找到 zhong。"),

    "ViPi cannot read its dictionaries": ("ViPi không đọc được từ điển", "ViPi 无法读取词典"),
    "The app is damaged. Download ViPi again and replace this copy.":
        ("Ứng dụng bị hỏng. Hãy tải lại ViPi và thay bản này.", "应用已损坏。请重新下载 ViPi 并替换此副本。"),

    // Giới thiệu, cập nhật
    "Version %@ (%@)": ("Phiên bản %@ (%@)", "版本 %@ (%@)"),
    "Vietnamese Telex + Chinese Pinyin in one input tool.\nMade because macOS had no sensible way to type both.":
        ("Telex tiếng Việt + Pinyin tiếng Trung trong một bộ gõ.\nRa đời vì macOS chưa có cách nào gõ cả hai cho tiện.",
         "越南语 Telex + 中文拼音，一个输入工具全搞定。\n因为 macOS 没有顺手的方式同时输入这两种语言。"),
    "Releases": ("Các bản phát hành", "发布版本"),
    "Report an Issue": ("Báo lỗi", "报告问题"),
    "previous input": ("bộ gõ trước", "上一个输入法"),
    "next input": ("bộ gõ tiếp theo", "下一个输入法"),
    "aa â · aw ă · ee ê · oo ô · ow ơ · uw ư · dd đ · s f r x j tones · z clears":
        ("aa â · aw ă · ee ê · oo ô · ow ơ · uw ư · dd đ · s f r x j dấu thanh · z xoá dấu",
         "aa â · aw ă · ee ê · oo ô · ow ơ · uw ư · dd đ · s f r x j 声调 · z 清除"),
    "1–9 pick · Space highlighted · −/= page · Enter raw · Esc cancel":
        ("1–9 chọn · Space chọn từ đang sáng · −/= lật trang · Enter giữ chữ gõ · Esc huỷ",
         "1–9 选词 · 空格 选高亮项 · −/= 翻页 · 回车 输入原文 · Esc 取消"),
    "Updates install automatically · change in Settings › General": ("Bản cập nhật tự cài · đổi trong tab Cài đặt", "自动安装更新 · 可在“设置”中更改"),
    "Automatic updates are off · change in Settings › General": ("Đang tắt tự cập nhật · đổi trong tab Cài đặt", "自动更新已关闭 · 可在“设置”中更改"),
    "Development build: automatic updates are off.": ("Bản phát triển: tự động cập nhật đang tắt.", "开发版：自动更新已关闭。"),
    "Telex rules:": ("Quy tắc Telex:", "Telex 规则："),
    "· Pinyin dictionary:": ("· Từ điển Pinyin:", "· 拼音词库："),
    "© 2026 ViPi contributors · Free software under the": ("© 2026 các tác giả ViPi · Phần mềm tự do theo giấy phép", "© 2026 ViPi 贡献者 · 自由软件，许可证为"),
    "Updates come from GitHub Releases.": ("Bản cập nhật lấy từ GitHub Releases.", "更新来自 GitHub Releases。"),
    "Checking for updates…": ("Đang kiểm tra bản cập nhật…", "正在检查更新…"),
    "ViPi is up to date.": ("ViPi đã là bản mới nhất.", "ViPi 已是最新版本。"),
    "ViPi %@ is available.": ("Đã có ViPi %@.", "ViPi %@ 已可更新。"),
    "Installing ViPi %@…": ("Đang cài ViPi %@…", "正在安装 ViPi %@…"),
    "ViPi %@ is installed.": ("Đã cài ViPi %@.", "ViPi %@ 已安装。"),
    "Install and Relaunch": ("Cài và mở lại", "安装并重新启动"),
    "Relaunch Now": ("Mở lại ngay", "立即重新启动"),
    "Check for Updates": ("Kiểm tra cập nhật", "检查更新"),
    "Could not reach GitHub: %@": ("Không kết nối được GitHub: %@", "无法连接 GitHub：%@"),
    "Download failed (HTTP %@)": ("Tải về thất bại (HTTP %@)", "下载失败（HTTP %@）"),
    "Cannot replace %@. Open the DMG from GitHub and drag ViPi to Applications.":
        ("Không thay được %@. Hãy mở file DMG tải từ GitHub rồi kéo ViPi vào Applications.",
         "无法替换 %@。请打开从 GitHub 下载的 DMG，把 ViPi 拖到“应用程序”文件夹。"),
    "The update is not signed by the ViPi developer": ("Bản cập nhật không được ký bởi nhà phát triển ViPi", "此更新未经 ViPi 开发者签名"),
    "%@ failed": ("%@ bị lỗi", "%@ 执行失败"),

    // Màn chào
    "Welcome to ViPi": ("Chào mừng đến với ViPi", "欢迎使用 ViPi"),
    "Three steps and you can type Vietnamese and Chinese anywhere.": ("Ba bước là gõ được tiếng Việt và tiếng Trung ở mọi nơi.", "三步之后，随处都能输入越南语和中文。"),
    "Allow Accessibility": ("Cho phép Trợ năng", "允许辅助功能"),
    "ViPi needs it to read keys and type for you. It never records what you write.": ("ViPi cần quyền này để đọc phím và gõ giúp bạn. ViPi không bao giờ ghi lại những gì bạn viết.", "ViPi 需要此权限来读取按键并替你输入。它绝不会记录你写的内容。"),
    "Granted": ("Đã cấp", "已授予"),
    "Not granted": ("Chưa cấp", "未授予"),
    "Open System Settings…": ("Mở Cài đặt hệ thống…", "打开系统设置…"),
    "Pick your input": ("Chọn bộ gõ", "选择输入法"),
    "You can change this any time from the menu bar.": ("Đổi lúc nào cũng được trên thanh menu.", "随时可在菜单栏更改。"),
    "Telex + English": ("Telex + Anh", "Telex + 英文"),
    "Switch input with a shortcut": ("Đổi bộ gõ bằng phím tắt", "用快捷键切换输入法"),
    "Press once for the previous input, twice quickly for the next.": ("Bấm một lần về bộ gõ trước, bấm nhanh hai lần sang bộ gõ tiếp.", "按一次切回上一个，快速按两次切到下一个。"),
    "Runs in the menu bar · nothing you type leaves this Mac": ("Chạy trên thanh menu · chữ bạn gõ không rời khỏi máy Mac này", "在菜单栏运行 · 你输入的内容不会离开这台 Mac"),
    "Later": ("Để sau", "稍后"),
    "Done": ("Xong", "完成"),

    // Theo dõi Secure Input
    "Secure Input Monitor": ("Theo dõi Secure Input", "安全输入监视器"),
    "While any app holds Secure Input, macOS hides keystrokes from every input tool, so ViPi cannot type. Usual holders: a focused password field, Terminal/iTerm “Secure Keyboard Entry”, password managers, or loginwindow after the screen was locked. Quitting or switching away from the holder releases it.":
        ("Khi có ứng dụng giữ Secure Input, macOS giấu phím gõ khỏi mọi bộ gõ nên ViPi không gõ được. Thường gặp: ô mật khẩu đang được chọn, “Secure Keyboard Entry” của Terminal/iTerm, trình quản lý mật khẩu, hoặc loginwindow sau khi khoá màn hình. Thoát hoặc chuyển khỏi ứng dụng đó là Secure Input được nhả.",
         "只要有应用占用安全输入，macOS 就会对所有输入法隐藏按键，ViPi 因此无法输入。常见占用者：获得焦点的密码框、终端/iTerm 的“安全键盘输入”、密码管理器，或锁屏后的 loginwindow。退出或切换离开该应用即可释放。"),
    "History": ("Lịch sử", "历史记录"),
    "Time": ("Thời gian", "时间"),
    "Event": ("Sự kiện", "事件"),
    "App": ("Ứng dụng", "应用"),
    "Path": ("Đường dẫn", "路径"),
    "Enabled": ("Bật", "开启"),
    "Released": ("Nhả", "释放"),
    "Secure Input is ON — typing is blocked": ("Secure Input đang BẬT — không gõ được", "安全输入已开启 — 无法输入"),
    "Held by %@ · PID %@": ("Đang bị %@ giữ · PID %@", "被 %@ 占用 · PID %@"),
    "Holder unknown": ("Không rõ ứng dụng nào giữ", "占用者未知"),
    "since %@": ("từ %@", "开始于 %@"),
    "Secure Input is off — ViPi can type": ("Secure Input đang tắt — ViPi gõ bình thường", "安全输入已关闭 — ViPi 可正常输入"),
    "Show App": ("Hiện ứng dụng", "显示应用"),
    "Reveal in Finder": ("Mở trong Finder", "在访达中显示"),
    "Quit %@": ("Thoát %@", "退出 %@"),
]
