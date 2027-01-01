package dev.t43.vipi

import android.content.BroadcastReceiver
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.IntentFilter
import android.content.Intent
import android.inputmethodservice.InputMethodService
import android.inputmethodservice.InputMethodService.Insets
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.InputType
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import dev.t43.vipi.core.InputMode
import dev.t43.vipi.core.KeyInput
import dev.t43.vipi.core.KeyOutcome
import dev.t43.vipi.core.SpeechText
import dev.t43.vipi.core.SuggestCell
import dev.t43.vipi.core.TouchKeyRect
import dev.t43.vipi.core.ViPiComposer
import dev.t43.vipi.core.ViPiSuggest

/**
 * Bàn phím ViPi cho Android. Lõi Rust (Composer) quyết định chữ; ở đây chỉ đổi kết quả thành thao tác trên ô nhập:
 * - Tiếng Việt: từ đang gõ là "composing text" (có thể gạch chân), thay bằng chữ của lõi sau mỗi phím.
 * - Tiếng Anh: chữ đi thẳng vào ô nhập; gõ tắt / tự đổi thì xoá lùi rồi chèn.
 * - Tiếng Trung: pinyin đang gõ là composing text (gạch chân trong ô nhập), ứng viên ở thanh gợi ý, chọn thì
 *   commit chữ Hán đè lên pinyin.
 * - Gợi ý từ, tự sửa lỗi gõ, vùng chạm theo câu (Việt · Anh): ViPiSuggest của lõi, như KeyboardViewController.swift.
 *   Mọi lời gọi ở luồng chính, trừ chép dữ liệu và làm nóng mô hình (SuggestData.worker).
 */
class ViPiInputMethod : InputMethodService(), KeyboardView.Listener, Dictation.Listener {
    private lateinit var prefs: Prefs
    private var composer: ViPiComposer? = null
    private var keyboard: KeyboardView? = null
    private var passthrough = false        // ô mật khẩu / số: không qua bộ gõ
    private var enterAction = EditorInfo.IME_ACTION_NONE
    /** Enter của ô này mở địa chỉ hoặc tìm kiếm (hành động Go / Search, ô URL): xem onKey */
    private var enterSubmitsSearch = false
    private var lastOwnEdit = 0L
    private var lastSpaceAt = 0L
    private val hardwareConsumed = HashSet<Int>()
    private var switcherRequested = false
    private lateinit var clipHistory: ClipHistory
    private val clipboard by lazy { getSystemService(CLIPBOARD_SERVICE) as ClipboardManager }
    private val clipListener = ClipboardManager.OnPrimaryClipChangedListener { captureClip() }
    private var debugReceiver: BroadcastReceiver? = null
    private var debug = false
    private var player: android.media.MediaPlayer? = null
    private val main = Handler(Looper.getMainLooper())

    // gợi ý từ, tự sửa lỗi gõ, vùng chạm theo câu: null tới khi dữ liệu đã chép xong (SuggestData)
    private var suggest: ViPiSuggest? = null
    private var suggestRequested = false
    private var suggestOn = true
    private var autoCorrectOn = true
    /** Ô nhập này có nhận gợi ý và tự sửa không (như bàn phím hệ thống: không ở ô địa chỉ, email, số, ô tắt gợi ý). */
    private var suggestsHere = false
    /** Các ô đang hiện, và cờ "đã hẹn tính lại" (gộp các phím gõ nhanh hơn một vòng của luồng chính). */
    private var words: List<SuggestCell> = emptyList()
    private var wordsDirty = false
    private var touchKeys: List<TouchKeyRect> = emptyList()
    private var windowShown = false
    private var hasSelection = false
    private val dictation by lazy { Dictation(applicationContext, this) }
    private var voiceFixed = ""
    private var voiceNeedsSpace = false
    private var voiceMidSentence = false
    private var voiceMessage: String? = null
    private val clearVoiceMessage = Runnable { voiceMessage = null; refreshUi() }
    /** Chữ vừa chèn bởi lần tự sửa gần nhất (từ sửa + dấu cách / dấu câu): Backspace ngay sau đó trả lại từ đã gõ. */
    private var correctedText: String? = null
    // cài đặt đổi khi bàn phím đang mở (màn hình cài đặt cùng tiến trình): áp ngay
    private val prefsListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
        if (key != "mode" && key != "latin" && key?.startsWith("float_") != true) {
            applyPrefs(); applyKeyboardPrefs(); refreshUi()
            if (windowShown) warmSuggest()
            scheduleSuggestions()
        }
    }

    override fun onCreate() {
        super.onCreate()
        prefs = Prefs(this)
        composer = Core.composer(this)
        prefs.sp.registerOnSharedPreferenceChangeListener(prefsListener)
        clipHistory = ClipHistory(this)
        clipboard.addPrimaryClipChangedListener(clipListener)
        debug = BuildConfigCompat.debuggable(this)
        if (debug) registerDebugDump()
    }

    override fun onDestroy() {
        dictation.cancel()
        prefs.sp.unregisterOnSharedPreferenceChangeListener(prefsListener)
        main.removeCallbacksAndMessages(null)
        suggest = null   // không destroy(): một lượt làm nóng ở luồng nền có thể còn đang dùng nó
        clipboard.removePrimaryClipChangedListener(clipListener)
        debugReceiver?.let { unregisterReceiver(it) }
        super.onDestroy()
    }

    override fun onCreateInputView(): View =
        KeyboardView(this, this).also { keyboard = it; it.showSystemSwitcher = switcherRequested; applyKeyboardPrefs() }

    private fun applyKeyboardPrefs() {
        val kb = keyboard ?: return
        kb.hapticsEnabled = prefs.haptics
        kb.keyPopup = prefs.keyPopup
        kb.fullWidth = prefs.fullWidth
        kb.traditional = prefs.traditional
        kb.setAppearance(prefs.theme, prefs.materialYou)
        kb.largeLayout = prefs.largeLayout
    }

    /** Bàn phím nổi: gắn lại xuống đáy (kiểu tách đôi). */
    override fun onDock() {
        prefs.largeLayout = KeyboardView.LargeLayout.SPLIT
    }

    /**
     * Phía trên bàn phím là khoảng trong suốt để vẽ menu quả địa cầu: app không bị đẩy lên vì nó, và chạm vào đó
     * đi xuống app, trừ khi menu đang mở.
     */
    override fun onComputeInsets(outInsets: Insets) {
        super.onComputeInsets(outInsets)
        val kb = keyboard ?: return
        if (!kb.isShown) return
        val loc = IntArray(2)
        kb.getLocationInWindow(loc)
        val top = loc[1] + kb.contentTop
        outInsets.contentTopInsets = top
        outInsets.visibleTopInsets = top
        outInsets.touchableInsets = Insets.TOUCHABLE_INSETS_REGION
        val r = android.graphics.Rect()
        kb.touchRect(r)
        r.offset(loc[0], loc[1])
        outInsets.touchableRegion.set(r)
    }

    /**
     * Thanh điều hướng của bàn phím (mũi tên ẩn bàn phím ở góc trái, nút đổi bàn phím ở góc phải) do hệ thống vẽ
     * dưới bàn phím khi dùng cử chỉ. Android 16+ cho bộ gõ ẩn nó; nút đổi bàn phím chuyển vào menu quả địa cầu.
     */
    private fun hideImeNavigationBar() {
        if (android.os.Build.VERSION.SDK_INT >= 36) {
            window.window?.insetsController?.hide(android.view.WindowInsets.Type.captionBar())
        }
    }

    override fun onEvaluateFullscreenMode() = false

    override fun onStartInput(info: EditorInfo, restarting: Boolean) {
        super.onStartInput(info, restarting)
        applyPrefs()
        val cls = info.inputType and InputType.TYPE_MASK_CLASS
        val variation = info.inputType and InputType.TYPE_MASK_VARIATION
        val password = cls == InputType.TYPE_CLASS_TEXT && variation in setOf(
            InputType.TYPE_TEXT_VARIATION_PASSWORD, InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD,
            InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
        ) || cls == InputType.TYPE_CLASS_NUMBER && variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
        val numeric = cls == InputType.TYPE_CLASS_NUMBER || cls == InputType.TYPE_CLASS_PHONE || cls == InputType.TYPE_CLASS_DATETIME
        passthrough = password || numeric || composer == null
        val multiLine = info.inputType and InputType.TYPE_TEXT_FLAG_MULTI_LINE != 0
        val action = info.imeOptions and EditorInfo.IME_MASK_ACTION
        enterAction = if (multiLine || info.imeOptions and EditorInfo.IME_FLAG_NO_ENTER_ACTION != 0) EditorInfo.IME_ACTION_NONE else action
        enterSubmitsSearch = enterAction == EditorInfo.IME_ACTION_GO || enterAction == EditorInfo.IME_ACTION_SEARCH ||
            cls == InputType.TYPE_CLASS_TEXT && variation == InputType.TYPE_TEXT_VARIATION_URI
        // như bàn phím hệ thống: không gợi ý, không tự sửa ở ô địa chỉ, email, ô app tắt gợi ý (và ô mật khẩu / số)
        suggestsHere = !passthrough && cls == InputType.TYPE_CLASS_TEXT &&
            info.inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS == 0 && variation !in setOf(
                InputType.TYPE_TEXT_VARIATION_URI, InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
                InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS,
            )
        hasSelection = info.initialSelStart != info.initialSelEnd
        if (!restarting) { stopVoice(); composer?.cancel(); dropSuggestions() }
        scheduleSuggestions()
    }

    override fun onStartInputView(info: EditorInfo, restarting: Boolean) {
        super.onStartInputView(info, restarting)
        applyPrefs()
        val kb = keyboard ?: return
        val cls = info.inputType and InputType.TYPE_MASK_CLASS
        // ô số / điện thoại / ngày giờ: bàn số lớn, kiểu theo loại ô (đặt trước layout: cùng DIGITS thì vẫn dựng lại)
        kb.pad = when (cls) {
            InputType.TYPE_CLASS_PHONE -> KeyboardView.Pad.PHONE
            InputType.TYPE_CLASS_DATETIME -> KeyboardView.Pad.DATETIME
            else -> KeyboardView.Pad.NUMBER
        }
        kb.baseLayout = if (cls == InputType.TYPE_CLASS_NUMBER || cls == InputType.TYPE_CLASS_PHONE || cls == InputType.TYPE_CLASS_DATETIME)
            KeyboardView.Layout.DIGITS else KeyboardView.Layout.LETTERS
        kb.layout = kb.baseLayout
        kb.action = when (enterAction) {
            EditorInfo.IME_ACTION_GO -> KeyboardView.Action.GO
            EditorInfo.IME_ACTION_SEARCH -> KeyboardView.Action.SEARCH
            EditorInfo.IME_ACTION_SEND -> KeyboardView.Action.SEND
            EditorInfo.IME_ACTION_NEXT -> KeyboardView.Action.NEXT
            EditorInfo.IME_ACTION_DONE -> KeyboardView.Action.DONE
            else -> KeyboardView.Action.RETURN
        }
        kb.modeLocked = passthrough
        applyKeyboardPrefs()
        kb.shift = KeyboardView.Shift.OFF
        refreshUi()
        updateShift()
        hideImeNavigationBar()
        scheduleSuggestions()
    }

    override fun onFinishInputView(finishingInput: Boolean) {
        stopVoice()
        keyboard?.reset()
        endComposition()
        super.onFinishInputView(finishingInput)
    }

    override fun onFinishInput() {
        composer?.cancel()
        super.onFinishInput()
    }

    private fun applyPrefs() {
        val c = composer ?: return
        c.setVietnameseOptions(prefs.modernTone, prefs.spellCheck, prefs.restore)
        c.setFullWidthPunctuation(prefs.fullWidth)
        c.setFuzzyRules(prefs.fuzzy.toList())
        c.setTraditional(prefs.traditional)
        c.setLearning(prefs.learn, Core.learnedWordsFile(this).absolutePath)
        // Android: Việt và Anh là một bộ gõ, luôn tự nhận diện; phím quả địa cầu chỉ đổi giữa Việt·Anh và Trung
        c.setAutoSwitch(true)
        if (c.mode() != prefs.mode) c.setMode(prefs.mode)
        suggestOn = prefs.suggestions
        autoCorrectOn = prefs.autoCorrect
        suggest?.setOptions(suggestOn, autoCorrectOn)
    }

    // MARK: - Phím

    /**
     * App xoá ô nhập (nút gửi của Telegram) mà thông báo tới lúc bàn phím còn bỏ qua (300 ms sau phím vừa gõ, xem
     * onUpdateSelection): ô đã trống thì bỏ chữ đang soạn, không thì phím sau tính lại cả chữ cũ và chèn nó vào ô
     * trống ("đúngđúng"). Chỉ xét ô trống (chữ đang soạn nằm trong ô nên ô còn soạn thì không trống).
     */
    private fun syncWithField(ic: InputConnection) {
        val c = composer ?: return
        if (passthrough || (c.currentWord().isEmpty() && !c.isComposingChinese())) return
        if (ic.getTextBeforeCursor(1, 0)?.isEmpty() != true || ic.getTextAfterCursor(1, 0)?.isEmpty() != true) return
        c.cancel()
        dropSuggestions()
        refreshUi()
    }

    override fun onKey(key: KeyInput) {
        val kb = keyboard
        handleKey(key, kb?.lastTapX ?: Float.NaN, kb?.lastTapY ?: Float.NaN)
    }

    /** `x`, `y`: chỗ chạm của phím chữ trên bàn phím ảo (NaN với bàn phím thật), cho tự sửa lỗi gõ. */
    private fun handleKey(key: KeyInput, x: Float, y: Float) {
        val ic = currentInputConnection ?: return
        stopVoice()
        syncWithField(ic)
        val c = composer
        lastOwnEdit = SystemClock.uptimeMillis()
        if (c == null || passthrough) {
            deliver(ic, key)
            updateShift()
            return
        }
        val s = suggest
        // Backspace ngay sau một lần tự sửa lỗi gõ: trả lại từ đã gõ và giữ nó (trước cả lõi: lõi không biết lần sửa này)
        val corrected = correctedText
        correctedText = null
        if (s != null && corrected != null) {
            if (key is KeyInput.Backspace) {
                val undo = s.undoCorrection(readContext(ic))
                if (undo != null) {
                    ic.beginBatchEdit()
                    ic.deleteSurroundingText(corrected.length, 0)
                    ic.commitText(undo.insert, 1)
                    ic.endBatchEdit()
                    c.cancel()
                    refreshUi()
                    updateShift()
                    scheduleSuggestions()
                    return
                }
            } else s.forgetCorrection()
        }
        // mỗi lần hỏi lõi là vài lượt gọi qua JNA: đọc một lần rồi dùng lại. Chữ Telex chỉ có ở chế độ tiếng Việt,
        // pinyin chỉ có ở tiếng Trung (đổi chế độ là bỏ phần đang gõ)
        val before = c.mode()
        // Enter mở địa chỉ / tìm kiếm gửi đúng chữ đang thấy (Vikey D62): chữ trên màn hình còn y như phím đã gõ thì
        // không đổi nó nữa ("ver" + Enter mở trang đang được gợi ý, không đi tìm "vẻ"). Chữ đã thành tiếng Việt trên
        // màn hình thì vẫn xử lý như mọi lần kết thúc từ.
        if (key is KeyInput.Enter && enterSubmitsSearch && !c.isComposingChinese() &&
            (before == InputMode.ENGLISH || c.currentWord() == c.currentKeys())) {
            endComposition()
            deliver(ic, key)
            updateShift()
            return
        }
        // tiếng Anh, phím kết thúc từ: chữ sẽ thay cho từ gõ lệch phím, quyết định trên cả từ. Thanh gợi ý tính sau mỗi
        // phím; gõ nhanh hơn thế, hay chữ trước con trỏ không còn là chữ bộ gợi ý đã thấy (con trỏ vừa dời), thì tính ngay
        var fix: Pair<String, String>? = null
        val end = breakText(key)
        if (s != null && end != null && before == InputMode.ENGLISH && suggestsHere) {
            if (wordsDirty) updateSuggestions()
            else if (s.correction() != null) readContext(ic).let { if (!s.isCurrent(it)) updateSuggestions(it) }
            s.correction()?.let { fix = s.shownWord() to it }
        }
        val wordLength = if (before == InputMode.VIETNAMESE) c.currentWord().length else 0
        val hadWord = wordLength > 0
        val wasComposingChinese = before == InputMode.CHINESE && c.isComposingChinese()
        val r = c.handleKey(key)
        trackWord(key, x, y)
        val mode = r.switchedTo ?: before
        val word = if (mode == InputMode.VIETNAMESE) c.currentWord() else ""
        ic.beginBatchEdit()
        val undo = r.edit
        val f = fix
        if (key is KeyInput.Backspace && undo != null) {
            // Backspace ngay sau một lần tự đổi: trả lại chữ trước đó (lõi đã về chế độ cũ)
            ic.finishComposingText()
            ic.deleteSurroundingText(undo.backspaces.toInt(), 0)
            ic.commitText(undo.insert, 1)
        } else if (before == InputMode.ENGLISH && f != null && r.edit == null && s != null && end != null) {
            // lõi có sửa gì (tự đổi sang tiếng Việt, gõ tắt) thì lõi thắng; không thì mới tới lượt sửa lỗi gõ
            ic.deleteSurroundingText(f.first.length, 0)
            ic.commitText(f.second, 1)
            deliver(ic, key)
            s.didCorrect(f.first, f.second + end)
            correctedText = f.second + end
        } else when (before) {
            InputMode.VIETNAMESE -> applyVietnamese(ic, key, r, hadWord, wordLength, word)
            InputMode.ENGLISH -> applyEnglish(ic, key, r)
            InputMode.CHINESE -> applyChinese(ic, key, r, wasComposingChinese)
        }
        ic.endBatchEdit()
        r.switchedTo?.let { prefs.mode = it }
        refreshUi(mode, word)
        updateShift(mode, word)
        scheduleSuggestions()
    }

    /** Chữ của một phím kết thúc từ mà tự sửa lỗi gõ nhận (dấu cách và dấu câu), null nếu không phải. */
    private fun breakText(key: KeyInput): String? = when {
        key is KeyInput.Space -> " "
        key is KeyInput.Text && key.text in setOf(".", ",", "?", "!", ";", ":") -> key.text
        else -> null
    }

    /** Báo cho bộ gợi ý phím vừa gõ: chữ cái (kèm chỗ chạm) vào từ đang gõ, Backspace bỏ chữ cuối, phím khác kết thúc từ. */
    private fun trackWord(key: KeyInput, x: Float, y: Float) {
        val s = suggest ?: return
        when {
            key is KeyInput.Text && key.text.length == 1 && key.text[0].let { it in 'a'..'z' || it in 'A'..'Z' } -> s.letter(key.text, x, y)
            key is KeyInput.Backspace -> s.backspace()
            else -> s.endWord()
        }
    }

    /** `word`: chữ đang soạn sau phím này. */
    private fun applyVietnamese(ic: InputConnection, key: KeyInput, r: KeyOutcome, hadWord: Boolean, wordLength: Int, word: String) {
        val isLetter = key is KeyInput.Text && key.text.length == 1 && key.text[0].let { it in 'a'..'z' || it in 'A'..'Z' }
        when {
            // chữ dính sau số ("abc1def", "65w") lõi cho đi thẳng, không vào từ đang soạn: gửi nguyên phím
            isLetter -> if (word.isEmpty()) deliver(ic, key) else {
                // gõ tiếp vào chữ vừa tự sửa ("vây" ⌫ "j"): chữ đó đã nằm trong ô, đưa nó trở lại vùng soạn
                if (r.reopened > 0u) ic.deleteSurroundingText(r.reopened.toInt(), 0)
                ic.setComposingText(word, 1)
            }
            key is KeyInput.Backspace -> if (hadWord) {
                ic.setComposingText(word, 1)
                if (word.isEmpty()) ic.finishComposingText()
            } else deliver(ic, key)
            else -> {
                val edit = r.edit
                if (edit != null) {
                    if (edit.backspaces.toInt() > wordLength) {
                        // tự đổi sửa cả từ trước ("thí makes" → "this makes"): vùng soạn chỉ chứa từ đang gõ
                        ic.finishComposingText()
                        ic.deleteSurroundingText(edit.backspaces.toInt(), 0)
                        ic.commitText(edit.insert, 1)
                    } else {
                        ic.setComposingText(edit.insert, 1)
                        ic.finishComposingText()
                    }
                    if (r.repostKey) deliver(ic, key)
                } else {
                    ic.finishComposingText()
                    deliver(ic, key)
                }
            }
        }
    }

    private fun applyEnglish(ic: InputConnection, key: KeyInput, r: KeyOutcome) {
        val edit = r.edit
        if (edit == null) { deliver(ic, key); return }
        ic.deleteSurroundingText(edit.backspaces.toInt(), 0)
        ic.commitText(edit.insert, 1)
        if (r.repostKey) deliver(ic, key)
    }

    private fun applyChinese(ic: InputConnection, key: KeyInput?, r: KeyOutcome, wasComposing: Boolean) {
        val c = composer ?: return
        if (!r.handled) { if (key != null) deliver(ic, key); return }
        // chữ Hán đã chọn thay chỗ pinyin đang gạch chân; còn pinyin chưa chọn (chọn từng phần) thì gạch chân tiếp
        r.edit?.let { ic.commitText(it.insert, 1) }
        if (c.isComposingChinese()) ic.setComposingText(c.preedit(), 1)
        else if (wasComposing && r.edit == null) { ic.setComposingText("", 1); ic.finishComposingText() }
        if (r.repostKey && key != null) deliver(ic, key)
    }

    /** Phím đi thẳng tới ô nhập như một bàn phím thường. */
    private fun deliver(ic: InputConnection, key: KeyInput) {
        when (key) {
            is KeyInput.Text -> ic.commitText(key.text, 1)
            KeyInput.Space -> space(ic)
            KeyInput.Enter -> if (enterAction != EditorInfo.IME_ACTION_NONE) ic.performEditorAction(enterAction) else sendKeyChar('\n')
            KeyInput.Backspace -> {
                val selected = ic.getSelectedText(0)
                if (!selected.isNullOrEmpty()) ic.commitText("", 1) else sendDownUpKeyEvents(KeyEvent.KEYCODE_DEL)
            }
            KeyInput.Tab -> sendKeyChar('\t')
            KeyInput.Left -> sendDownUpKeyEvents(KeyEvent.KEYCODE_DPAD_LEFT)
            KeyInput.Right -> sendDownUpKeyEvents(KeyEvent.KEYCODE_DPAD_RIGHT)
            KeyInput.Up -> sendDownUpKeyEvents(KeyEvent.KEYCODE_DPAD_UP)
            KeyInput.Down -> sendDownUpKeyEvents(KeyEvent.KEYCODE_DPAD_DOWN)
            else -> {}
        }
        if (key !is KeyInput.Space) lastSpaceAt = 0
    }

    /** Hai lần cách liền nhau sau một chữ: ". " (như iOS). */
    private fun space(ic: InputConnection) {
        val now = SystemClock.uptimeMillis()
        if (!passthrough && prefs.doubleSpacePeriod && now - lastSpaceAt < 600) {
            val before = ic.getTextBeforeCursor(2, 0)
            if (before != null && before.length == 2 && before[1] == ' ' && before[0].isLetterOrDigit()) {
                ic.deleteSurroundingText(1, 0)
                ic.commitText(". ", 1)
                lastSpaceAt = 0
                return
            }
        }
        ic.commitText(" ", 1)
        lastSpaceAt = now
    }

    override fun onCandidate(index: Int) {
        val c = composer ?: return
        val ic = currentInputConnection ?: return
        syncWithField(ic)
        if (!c.isComposingChinese()) return
        lastOwnEdit = SystemClock.uptimeMillis()
        val r = c.selectCandidate(index.toUInt())
        ic.beginBatchEdit()
        applyChinese(ic, null, r, true)
        ic.endBatchEdit()
        refreshUi()
    }

    /** Thanh gợi ý tiếng Việt: giữ đúng các phím đã gõ (0) hoặc chữ đang hiện (1), rồi một dấu cách. */
    override fun onSuggestion(index: Int) {
        val c = composer ?: return
        val ic = currentInputConnection ?: return
        syncWithField(ic)
        if (c.currentWord().isEmpty()) return
        lastOwnEdit = SystemClock.uptimeMillis()
        val text = if (index == 0) c.currentKeys() else c.currentWord()
        ic.beginBatchEdit()
        ic.setComposingText(text, 1)
        ic.finishComposingText()
        ic.commitText(" ", 1)
        ic.endBatchEdit()
        c.cancel()
        dropSuggestions()
        refreshUi()
        updateShift()
        scheduleSuggestions()
    }

    // MARK: - Gợi ý từ (ViPiSuggest)

    /**
     * Chạm một ô gợi ý từ. Các ô đang hiện phải đúng với chữ trước con trỏ lúc này; không thì tính lại và bỏ lần chạm
     * (ô đã đổi). Từ tiếp theo: chèn nó và một dấu cách; từ trong ngoặc kép: giữ nguyên từ đã gõ rồi gõ dấu cách như
     * thường; còn lại: thay từ đang gõ.
     */
    override fun onWord(index: Int) {
        val c = composer ?: return
        val s = suggest ?: return
        val ic = currentInputConnection ?: return
        stopVoice()
        if (index >= words.size) return
        val ctx = readContext(ic)
        if (wordsDirty || !s.isCurrent(ctx)) {
            updateSuggestions(ctx)
            refreshUi()
            return
        }
        val cell = words[index]
        lastOwnEdit = SystemClock.uptimeMillis()
        if (correctedText != null) { s.forgetCorrection(); correctedText = null }
        if (cell.quoted) {
            s.keepShown()
            handleKey(KeyInput.Space, Float.NaN, Float.NaN)
            return
        }
        ic.beginBatchEdit()
        ic.finishComposingText()
        if (!cell.next) ic.deleteSurroundingText(s.shownWord().length, 0)
        ic.commitText(cell.text + " ", 1)
        ic.endBatchEdit()
        lastSpaceAt = SystemClock.uptimeMillis()
        c.cancel()
        dropSuggestions()
        refreshUi()
        updateShift()
        scheduleSuggestions()
    }

    /** Lúc chạm xuống (KeyboardView.pickKey): chỉ so điểm với xác suất đã tính sau phím trước, vài µs. */
    override fun onTouchPick(x: Float, y: Float, index: Int): Int {
        val s = suggest ?: return index
        if (wordsDirty || !suggestsHere || passthrough) return index
        val t = System.nanoTime()
        val picked = s.touchPick(x, y, index.toUInt()).toInt()
        if (debug) Log.d(TIMING, "touch_pick ${(System.nanoTime() - t) / 1000} us")
        return picked
    }

    override fun onTouchKeys(keys: List<TouchKeyRect>) {
        touchKeys = keys
        suggest?.setKeys(keys)
    }

    /**
     * Thanh gợi ý được tính sau khi chữ của phím đã vào ô nhập (đăng lên luồng chính), nên không làm chậm phím; gõ
     * nhanh hơn thế thì bỏ qua các bước ở giữa.
     */
    private fun scheduleSuggestions() {
        if (wordsDirty) return
        wordsDirty = true
        suggest?.invalidate()
        main.post {
            if (!wordsDirty) return@post
            updateSuggestions()
            refreshUi()
        }
    }

    /** `known`: chữ trước con trỏ nếu nơi gọi vừa đọc (mỗi lần tính chỉ một lượt hỏi ô nhập). */
    private fun updateSuggestions(known: String? = null) {
        wordsDirty = false
        val s = suggest ?: return
        val c = composer
        val ic = currentInputConnection
        val mode = c?.mode()
        if (c == null || ic == null || passthrough || !suggestsHere || hasSelection || !suggestOn && !autoCorrectOn ||
            mode == InputMode.CHINESE) {
            words = emptyList()
            s.endWord()
            return
        }
        val ctx = known ?: readContext(ic)
        val english = mode == InputMode.ENGLISH
        val t = System.nanoTime()
        words = s.update(ctx, english, if (english) "" else c.currentKeys(), keyboard?.shift != KeyboardView.Shift.OFF)
        if (debug) Log.d(TIMING, "update ${(System.nanoTime() - t) / 1000} us, ${ctx.length} chars")
    }

    /**
     * Chữ trước con trỏ cho ViPiSuggest: một lượt getTextBeforeCursor (gọi sang app). Từ đang gõ tiếng Việt nằm trong
     * vùng soạn, cũng là chữ trước con trỏ, nên từ lõi thấy là đúng chữ ô đang hiện.
     *
     * Mạng trong lõi chỉ đọc tiếp phần mới khi chữ lần này nối dài chữ lần trước; khác đi thì nó đọc lại cả đoạn (vài
     * ms). Một cửa sổ trượt (N ký tự cuối) mất đầu sau mỗi phím, nên ở ô dài lần nào cũng phải đọc lại. Vì vậy: ô ngắn
     * hơn [CONTEXT_CHARS] thì lấy cả, đầu là đầu ô, không đổi; ô dài hơn thì bắt đầu ở đầu câu (sau . ! ? hay xuống
     * dòng) đầu tiên trong [CONTEXT_KEEP] ký tự cuối, chỗ đó chỉ dời khi gõ qua hết một câu nữa (không có thì ở đầu từ).
     */
    private fun readContext(ic: InputConnection): String {
        val t = ic.getTextBeforeCursor(CONTEXT_CHARS, 0)?.toString() ?: return ""
        if (t.length < CONTEXT_CHARS) return t
        val from = t.length - CONTEXT_KEEP
        for (i in from until t.length) if (t[i - 1] == '\n' || t[i - 1] == ' ' && t[i - 2] in ".!?") return t.substring(i)
        for (i in from until t.length) if (t[i - 1] == ' ') return t.substring(i)
        return t.substring(from)
    }

    /** Từ đang theo dõi không còn đúng nữa (con trỏ dời, ô bị xoá, đổi chế độ): bỏ các ô, chữ định sửa, xác suất phím. */
    private fun dropSuggestions() {
        suggest?.endWord()
        words = emptyList()
    }

    /** Bắt đầu chép dữ liệu (lần đầu) rồi dựng ViPiSuggest, ở luồng nền; bàn phím chạy bình thường trong lúc đó. */
    private fun startSuggest() {
        val c = composer ?: return
        if (suggestRequested) return
        suggestRequested = true
        val app = applicationContext
        SuggestData.worker.execute {
            val dir = runCatching { SuggestData.prepare(app) }.getOrNull()
            val s = dir?.let { runCatching { ViPiSuggest(it.absolutePath, c) }.getOrNull() }
            main.post {
                if (s == null) { suggestRequested = false; return@post }   // thử lại lần hiện sau
                suggest = s
                s.setOptions(suggestOn, autoCorrectOn)
                s.setKeys(touchKeys)
                if (windowShown) warmSuggest()
                scheduleSuggestions()
            }
        }
    }

    /**
     * Mô hình (65 MB, ánh xạ vào bộ nhớ) chỉ được đọc sau khi bàn phím đã hiện, ở luồng nền (Vikey D64); chưa sẵn thì
     * thanh để trống. Thứ tiếng đang gõ trước, mỗi thứ tiếng xong thì tính lại thanh.
     */
    private fun warmSuggest() {
        val s = suggest ?: return
        if (!suggestOn && !autoCorrectOn) return
        val viFirst = composer?.mode() == InputMode.VIETNAMESE
        SuggestData.worker.execute {
            // lỗi ở luồng nền làm chết cả tiến trình bàn phím: thà không có gợi ý
            runCatching {
                for (vi in listOf(viFirst, !viFirst)) {
                    val t = System.nanoTime()
                    val wasReady = if (vi) s.readyVi() else s.readyEn()
                    if (s.warmOne(vi)) {
                        if (debug && !wasReady) Log.d(TIMING, "warm ${if (vi) "vi" else "en"} ${(System.nanoTime() - t) / 1_000_000} ms")
                        main.post { scheduleSuggestions() }
                    }
                }
            }
        }
    }

    // MARK: - Bảng tạm (beta): 6 mục chép gần nhất, mỗi mục giữ 1 giờ, chỉ trên máy

    /**
     * Đọc mục vừa chép. Android 10+ chỉ cho bộ gõ mặc định đọc bảng tạm, nên chép khi ViPi không phải bàn phím
     * đang dùng thì không vào lịch sử. Mục được app đánh dấu nhạy cảm (mật khẩu) thì bỏ qua.
     */
    private fun captureClip() {
        val clip = runCatching { clipboard.primaryClip }.getOrNull() ?: return
        if (clip.itemCount == 0) return
        // trình quản lý mật khẩu đặt cờ này cả trên Android cũ hơn 13 (hằng số chỉ là một chuỗi)
        val sensitive = clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true
        if (sensitive) return
        // chỉ lấy chữ: ảnh/tệp được chép (content://…) không phải thứ để dán lại bằng bàn phím
        val text = clip.getItemAt(0).text?.toString() ?: return
        if (clipHistory.add(text)) showClips()
    }

    private fun showClips() {
        keyboard?.clips = clipHistory.recent().map { KeyboardView.Clip(it.text, it.at) }
    }

    override fun onClipboardOpen() {
        captureClip()
        showClips()
    }

    override fun onClipPaste(text: String) {
        val ic = currentInputConnection ?: return
        stopVoice()
        endComposition()
        lastOwnEdit = SystemClock.uptimeMillis()
        ic.commitText(text, 1)
        updateShift()
        scheduleSuggestions()
    }

    override fun onClipDelete(text: String) {
        clipHistory.remove(text)
        showClips()
    }

    override fun onClipClear() {
        clipHistory.clear()
        showClips()
    }

    override fun onVoice() {
        if (dictation.state != Dictation.State.IDLE) { dictation.stop(); return }
        val c = composer ?: return
        val ic = currentInputConnection ?: return
        if (passthrough) return
        if (!Dictation.allowed(this)) {
            startActivity(Intent(this, MicrophoneActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return
        }
        main.removeCallbacks(clearVoiceMessage)
        voiceMessage = null
        endComposition()
        val chinese = c.mode() == InputMode.CHINESE
        val before = ic.getTextBeforeCursor(200, 0)?.toString() ?: ""
        voiceFixed = ""
        voiceNeedsSpace = !chinese && before.isNotEmpty() && !before.last().isWhitespace() && before.last() !in "([{\"'“‘/@#"
        voiceMidSentence = !chinese && !atSentenceStart(if (voiceNeedsSpace) "$before " else before)
        dictation.start(if (!chinese) "vi" else if (prefs.traditional) "zh-Hant" else "zh-Hans")
    }

    private fun stopVoice() {
        if (dictation.state == Dictation.State.IDLE) return
        lastOwnEdit = SystemClock.uptimeMillis()
        currentInputConnection?.finishComposingText()
        dictation.cancel()
    }

    override fun onDictationState(state: Dictation.State) {
        refreshUi()
        if (state == Dictation.State.IDLE) { updateShift(); scheduleSuggestions() }
    }

    override fun onDictationProblem(problem: Dictation.Problem) {
        voiceMessage = problem.message
        refreshUi()
        main.postDelayed(clearVoiceMessage, 4000)
    }

    override fun onDictationText(text: SpeechText) {
        val ic = currentInputConnection ?: return
        var fixed = text.fixed
        var open = text.open
        if (fixed.isEmpty()) open = lead(open) else fixed = lead(fixed)
        if (enterSubmitsSearch) {
            if (fixed.isNotEmpty() && fixed.last() in FULL_STOPS) { open = fixed.last() + open; fixed = fixed.dropLast(1) }
            if (open.isNotEmpty() && open.last() in FULL_STOPS) open = open.dropLast(1)
        }
        if (!fixed.startsWith(voiceFixed)) return
        lastOwnEdit = SystemClock.uptimeMillis()
        ic.beginBatchEdit()
        val more = fixed.substring(voiceFixed.length)
        if (more.isNotEmpty()) ic.commitText(more, 1)
        ic.setComposingText(open, 1)
        if (open.isEmpty() || dictation.state == Dictation.State.FINISHING && text.open.isEmpty()) ic.finishComposingText()
        ic.endBatchEdit()
        voiceFixed = fixed
    }

    private fun lead(text: String): String {
        if (text.isEmpty()) return text
        val start = if (voiceMidSentence) text[0].lowercase() + text.substring(1) else text
        return if (voiceNeedsSpace) " $start" else start
    }

    private fun atSentenceStart(before: String): Boolean {
        if (before.isEmpty() || before.last() == '\n') return true
        if (before.last() != ' ') return false
        return before.trimEnd().lastOrNull()?.let { it in ".!?。！？" } ?: true
    }

    override fun onCursor(delta: Int) {
        stopVoice()
        endComposition()
        sendDownUpKeyEvents(if (delta > 0) KeyEvent.KEYCODE_DPAD_RIGHT else KeyEvent.KEYCODE_DPAD_LEFT)
        scheduleSuggestions()
    }

    private fun openSettings() {
        startActivity(Intent(this, SettingsActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    // MARK: - Chế độ

    /** Phím quả địa cầu: chạm đổi Việt·Anh ↔ Trung; giữ lâu: menu (hai bộ gõ, bàn phím khác, cài đặt). */
    override fun onPickInput(choice: Int) {
        when (choice) {
            KeyboardView.PICK_VIEN -> if (composer?.mode() == InputMode.CHINESE) setMode(prefs.latin, manual = false)
            KeyboardView.PICK_CHINESE -> if (composer?.mode() != InputMode.CHINESE) setMode(InputMode.CHINESE, manual = false)
            KeyboardView.PICK_TOGGLE -> if (!passthrough) {
                if (composer?.mode() == InputMode.CHINESE) setMode(prefs.latin, manual = false) else setMode(InputMode.CHINESE, manual = false)
            }
            KeyboardView.PICK_SETTINGS -> openSettings()
            KeyboardView.PICK_TRADITIONAL -> prefs.set(Prefs.TRADITIONAL, !prefs.traditional)
            KeyboardView.PICK_OTHER_KEYBOARD ->
                (getSystemService(INPUT_METHOD_SERVICE) as android.view.inputmethod.InputMethodManager).showInputMethodPicker()
        }
    }

    /** Android 16+: hệ thống nhờ bàn phím tự hiện nút đổi bàn phím (vì đã ẩn thanh điều hướng của bàn phím). */
    override fun onCustomImeSwitcherButtonRequestedVisible(visible: Boolean) {
        switcherRequested = visible
        keyboard?.showSystemSwitcher = visible
    }

    private fun setMode(mode: InputMode, manual: Boolean) {
        val c = composer ?: return
        stopVoice()
        endComposition()
        c.setMode(mode)
        if (manual) c.pauseAutoSwitch()
        prefs.mode = mode
        refreshUi()
        updateShift()
        scheduleSuggestions()
    }

    /** Bỏ phần đang gõ: chữ Việt đang gõ giữ lại, pinyin chưa chọn thì xoá. */
    private fun endComposition() {
        val c = composer ?: return
        val ic = currentInputConnection
        if (c.isComposingChinese() && !passthrough) ic?.setComposingText("", 1)
        ic?.finishComposingText()
        c.cancel()
        dropSuggestions()
        refreshUi()
    }

    /** `knownMode`, `knownWord`: chế độ và chữ đang soạn nếu nơi gọi vừa đọc từ lõi (đỡ hỏi lại). */
    private fun refreshUi(knownMode: InputMode? = null, knownWord: String? = null) {
        val kb = keyboard ?: return
        val c = composer
        if (c == null || passthrough) {
            kb.mode = InputMode.ENGLISH
            kb.setCandidates(emptyList())
            kb.setSuggestions("", "")
            kb.setWords(emptyList())
            kb.voice = KeyboardView.Voice.HIDDEN
            kb.barMessage = null
            return
        }
        kb.voice = if (!prefs.voice) KeyboardView.Voice.HIDDEN else if (dictation.state == Dictation.State.IDLE) KeyboardView.Voice.READY else KeyboardView.Voice.ON
        kb.barMessage = when (dictation.state) {
            Dictation.State.IDLE -> voiceMessage
            Dictation.State.STARTING -> "Starting…"
            Dictation.State.LISTENING -> "Listening…"
            Dictation.State.FINISHING -> "Finishing…"
        }
        val mode = knownMode ?: c.mode()
        kb.mode = mode
        kb.setCandidates(if (mode == InputMode.CHINESE && c.isComposingChinese()) c.candidates().map { it.text } else emptyList())
        val word = if (mode == InputMode.VIETNAMESE) knownWord ?: c.currentWord() else ""
        kb.setSuggestions(if (word.isEmpty()) "" else c.currentKeys(), word)
        // chữ Việt đang gõ thì thanh là hai lựa chọn phím đã gõ / chữ có dấu (KeyboardView), không thì các ô gợi ý từ
        kb.setWords(if (mode == InputMode.CHINESE || !suggestsHere) emptyList() else words)
    }

    private fun updateShift(knownMode: InputMode? = null, knownWord: String? = null) {
        val kb = keyboard ?: return
        if (kb.shift == KeyboardView.Shift.LOCK || kb.layout != KeyboardView.Layout.LETTERS) return
        // tiếng Trung: không tự viết hoa (chữ hoa không phải pinyin, sẽ đi thẳng vào ô nhập)
        val chinese = !passthrough && (knownMode ?: composer?.mode()) == InputMode.CHINESE
        if (!prefs.autoCap || chinese) {
            if (chinese && kb.shift == KeyboardView.Shift.ONCE) kb.shift = KeyboardView.Shift.OFF
            return
        }
        val info = currentInputEditorInfo ?: return
        // hỏi ô nhập là một lượt chờ app trả lời: bỏ qua khi ô không bật viết hoa, hoặc đang giữa một từ
        val capFlags = InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS or InputType.TYPE_TEXT_FLAG_CAP_WORDS or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        val midWord = !(knownWord ?: composer?.currentWord()).isNullOrEmpty()
        val caps = if (info.inputType and capFlags == 0 || midWord) 0 else currentInputConnection?.getCursorCapsMode(info.inputType) ?: 0
        kb.shift = if (caps != 0) KeyboardView.Shift.ONCE else KeyboardView.Shift.OFF
    }

    // MARK: - Con trỏ bị di chuyển ngoài bàn phím: bỏ phần đang gõ

    override fun onUpdateSelection(oldSelStart: Int, oldSelEnd: Int, newSelStart: Int, newSelEnd: Int,
                                   candidatesStart: Int, candidatesEnd: Int) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        if (composer == null) return
        val selected = newSelStart != newSelEnd
        if (selected != hasSelection) { hasSelection = selected; scheduleSuggestions() }
        val ours = SystemClock.uptimeMillis() - lastOwnEdit < 300
        // con trỏ rời khỏi chữ đang gõ, hoặc người dùng tự chạm chỗ khác trong ô nhập
        val leftComposing = candidatesStart >= 0 && (newSelStart != candidatesEnd || newSelEnd != candidatesEnd)
        val movedByUser = !ours && candidatesStart < 0 && (newSelStart != oldSelStart || newSelEnd != oldSelEnd)
        // con trỏ về đầu ô ngay sau phím vừa gõ: app đã xoá ô (nút gửi của Telegram). Từ tiếng Anh đang gõ lõi còn
        // nhớ cũng phải bỏ, không thì từ sau bị tính dính vào nó. Tự xoá lùi về đầu ô thì lõi đã trống sẵn, bỏ cũng vậy.
        val emptied = ours && candidatesStart < 0 && oldSelStart > 0 && newSelStart == 0 && newSelEnd == 0
        if (leftComposing || movedByUser || emptied) {
            stopVoice()
            endComposition()
            updateShift()
            scheduleSuggestions()
        }
    }

    // MARK: - Bàn phím thật (Bluetooth / USB): cùng đường đi qua lõi

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val c = composer
        if (c == null || passthrough || currentInputConnection == null) return super.onKeyDown(keyCode, event)
        if (event.isCtrlPressed || event.isAltPressed || event.isMetaPressed) {
            endComposition()
            return super.onKeyDown(keyCode, event)
        }
        val chinese = c.isComposingChinese()
        val key: KeyInput = when (keyCode) {
            KeyEvent.KEYCODE_DEL -> KeyInput.Backspace
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> KeyInput.Enter
            KeyEvent.KEYCODE_SPACE -> KeyInput.Space
            KeyEvent.KEYCODE_TAB -> if (chinese) KeyInput.Tab else return passKey(keyCode, event)
            KeyEvent.KEYCODE_ESCAPE -> if (chinese) KeyInput.Escape else return passKey(keyCode, event)
            KeyEvent.KEYCODE_DPAD_LEFT -> if (chinese) KeyInput.Left else return passKey(keyCode, event)
            KeyEvent.KEYCODE_DPAD_RIGHT -> if (chinese) KeyInput.Right else return passKey(keyCode, event)
            KeyEvent.KEYCODE_DPAD_UP -> if (chinese) KeyInput.Up else return passKey(keyCode, event)
            KeyEvent.KEYCODE_DPAD_DOWN -> if (chinese) KeyInput.Down else return passKey(keyCode, event)
            KeyEvent.KEYCODE_PAGE_UP -> if (chinese) KeyInput.PageUp else return passKey(keyCode, event)
            KeyEvent.KEYCODE_PAGE_DOWN -> if (chinese) KeyInput.PageDown else return passKey(keyCode, event)
            else -> {
                val u = event.unicodeChar
                if (u <= 0 || Character.isISOControl(u)) return passKey(keyCode, event)   // u < 0: phím chết (^ ´ ` ~)
                KeyInput.Text(String(Character.toChars(u)))
            }
        }
        hardwareConsumed.add(keyCode)
        handleKey(key, Float.NaN, Float.NaN)
        return true
    }

    private fun passKey(keyCode: Int, event: KeyEvent): Boolean {
        endComposition()
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if (hardwareConsumed.remove(keyCode)) return true
        return super.onKeyUp(keyCode, event)
    }

    // MARK: - Kiểm thử tự động (chỉ bản debug): vị trí các phím ghi vào logcat, thẻ ViPiKeys

    /** Bản debug: `adb shell am broadcast -a dev.t43.vipi.DUMP` ghi vị trí phím và chữ trong ô nhập vào logcat. */
    private fun registerDebugDump() {
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                // "--es set <khoá>=true|false": đổi một cài đặt bật/tắt (kiểm thử gợi ý từ, tự sửa)
                i.getStringExtra("set")?.split("=")?.takeIf { it.size == 2 }?.let { (k, v) -> prefs.set(k, v == "true") }
                i.getStringExtra("voiceClip")?.let { dictation.testClip = it.takeIf(String::isNotEmpty)?.let { path -> java.io.File(path) } }
                i.getStringExtra("play")?.let { player?.release(); player = android.media.MediaPlayer().apply { setDataSource(it); prepare(); start() } }
                val ic = currentInputConnection
                val text = (ic?.getTextBeforeCursor(2000, 0)?.toString() ?: "") + "|" + (ic?.getTextAfterCursor(2000, 0)?.toString() ?: "")
                val wi = keyboard?.rootWindowInsets
                val ins = if (wi != null && android.os.Build.VERSION.SDK_INT >= 30) listOf(
                    "nav=" + wi.getInsets(android.view.WindowInsets.Type.navigationBars()),
                    "gest=" + wi.getInsets(android.view.WindowInsets.Type.mandatorySystemGestures()),
                    "tap=" + wi.getInsets(android.view.WindowInsets.Type.tappableElement()),
                ).joinToString(" ") else ""
                // ba mục logcat (mỗi mục tối đa ~4 KB), dòng "mode" luôn cuối cùng
                Log.i("ViPiKeys", "begin " + i.getStringExtra("id") + "\ninsets " + ins + "\n" + (keyboard?.describeKeys() ?: ""))
                keyboard?.describeRects()?.takeIf { it.isNotEmpty() }?.let { Log.i("ViPiKeys", it) }
                Log.i("ViPiKeys", "field " + text.replace("\n", "⏎") +
                    "\nsuggest en=${suggest?.readyEn()} vi=${suggest?.readyVi()} here=$suggestsHere" + "\nvoice " + dictation.state + "\nmode " + composer?.mode())
            }
        }
        val filter = IntentFilter("dev.t43.vipi.DUMP")
        if (android.os.Build.VERSION.SDK_INT >= 33) registerReceiver(r, filter, Context.RECEIVER_EXPORTED) else registerReceiver(r, filter)
        debugReceiver = r
    }

    override fun onWindowShown() {
        super.onWindowShown()
        windowShown = true
        if (suggest == null) startSuggest() else warmSuggest()
        if (debug) keyboard?.post { Log.i("ViPiKeys", keyboard?.describeKeys() ?: "") }
    }

    /** Bàn phím ẩn đi: hệ điều hành có thể bỏ các trang của mô hình, lần hiện sau làm nóng lại. */
    override fun onWindowHidden() {
        windowShown = false
        stopVoice()
        suggest?.let { it.coolDown(); it.reset() }
        words = emptyList()
        wordsDirty = false
        correctedText = null
        super.onWindowHidden()
    }

    private companion object {
        const val TIMING = "ViPiSuggest"
        /** Chữ trước con trỏ đọc mỗi lần tính gợi ý, và phần cuối của nó mà đầu ngữ cảnh phải nằm trong (readContext). */
        const val CONTEXT_CHARS = 600
        const val CONTEXT_KEEP = 400
        const val FULL_STOPS = ".。"
    }
}

internal object BuildConfigCompat {
    fun debuggable(context: android.content.Context) =
        context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
}
