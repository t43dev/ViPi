import { inputMethod, inputMethodEngine, InputMethodExtensionContext } from '@kit.IMEKit';
import { display } from '@kit.ArkUI';
import { abilityAccessCtrl, bundleManager, ConfigurationConstant, Configuration, EnvironmentCallback, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { KeyCode, KeyEvent, Action as KeyAction } from '@kit.InputKit';
import { vibrator } from '@kit.SensorServiceKit';
import {
  Cell, KeyInput, KeyKind, Mode, Outcome, TouchRect, vipi, openEngine, dataFile, learnedWordsFile, logError
} from '../common/Engine';
import { Settings, loadSettings, saveBool, saveMode, saveString, saveStrings, FUZZY, LARGE_LAYOUT, THEME, TRADITIONAL
} from '../common/Prefs';
import { Dictation, DictationListener, VoiceState } from './Dictation';
import {
  Action, Board, BoardListener, Layout, Mic, Shift, PICK_CHINESE, PICK_OTHER_KEYBOARD, PICK_SETTINGS, PICK_TOGGLE,
  PICK_TRADITIONAL, PICK_VIEN
} from './Board';

/** Lớp Canvas của trang bàn phím; trang đăng ký khi đã sẵn sàng. */
export interface KeyboardView {
  draw: (staticLayer: boolean, dynamicLayer: boolean) => void;
  showSettings: (show: boolean) => void;
}

const PREVIEW_ALL: inputMethodEngine.Range = { start: -1, end: -1 };
const HAPTIC = 'haptic.clock.timer';
const SUGGEST_FILES: string[] = [
  'SuggestEN.bin', 'SuggestNN.bin', 'SuggestVI.bin', 'SuggestVINN.bin', 'keep-words.txt', 'keep-words-chat.txt'
];
/** Chữ trước con trỏ giữ cho bộ gợi ý, và phần cuối của nó mà đầu ngữ cảnh phải nằm trong (như bản Android). */
const CONTEXT_CHARS = 600;
const CONTEXT_KEEP = 400;
const FULL_STOPS = '.。';

/**
 * Bàn phím ViPi cho HarmonyOS. Lõi Rust quyết định chữ; ở đây chỉ đổi kết quả thành thao tác trên ô nhập:
 * - Tiếng Việt và tiếng Anh: chữ đi thẳng vào ô nhập; dấu thanh, gõ tắt, tự đổi thì xoá lùi rồi chèn (như macOS).
 * - Tiếng Trung: pinyin đang gõ là chữ tạm (gạch chân) trong ô nhập nếu ô hỗ trợ, nếu không thì hiện ở đầu
 *   thanh ứng viên; chọn chữ Hán thì thay chỗ pinyin.
 */
class KeyboardController implements BoardListener, DictationListener {
  private ctx: InputMethodExtensionContext | undefined = undefined;
  private panel: inputMethodEngine.Panel | undefined = undefined;
  private client: inputMethodEngine.InputClient | undefined = undefined;
  private keyboard: inputMethodEngine.KeyboardController | undefined = undefined;
  private view: KeyboardView | undefined = undefined;
  readonly board: Board;
  private settings: Settings = new Settings();
  private engineOk: boolean = false;
  /** Ô mật khẩu / số: không qua bộ gõ. */
  private passthrough: boolean = false;
  private autoCapAllowed: boolean = true;
  private enterType: number = 0;
  private previewSupported: boolean = false;
  private previewActive: boolean = false;
  private last: Outcome = vipi.state();
  private lastOwnEdit: number = 0;
  /** Loại ô nhập đang gõ (inputPattern), để biết thuộc tính đổi giữa chừng có phải là đổi sang ô khác không. */
  private pattern: number = -1;
  /** Con trỏ về đầu ô ngay sau phím vừa gõ: có thể app đã xoá ô, phím sau kiểm tra lại (syncWithField). */
  private maybeEmptied: boolean = false;
  private hapticFailed: boolean = false;   // tiến trình bàn phím không gọi được dịch vụ rung: thôi hỏi mỗi phím
  private fieldReadable: boolean = false;  // ô nhập này đã từng trả lại chữ quanh con trỏ
  private lastSpaceAt: number = 0;
  private systemDark: boolean = false;
  private hapticPreset: boolean = false;
  private hardwareConsumed: Set<number> = new Set<number>();
  private largeSplit: boolean = true;
  private envCallback: number = -1;
  private redrawStatic: boolean = false;
  private redrawDynamic: boolean = false;
  private redrawQueued: boolean = false;

  /** Chữ trước con trỏ theo các lần sửa của chính bàn phím; đọc lại từ ô khi con trỏ dời hoặc đã ngừng gõ. */
  private before: string = '';
  private checkTimer: number = -1;
  private suggestOk: boolean = false;
  private suggestAsked: boolean = false;
  private suggestsHere: boolean = false;
  private shown: boolean = false;
  private words: Cell[] = [];
  private wordsDirty: boolean = false;
  /** Chữ vừa chèn bởi lần tự sửa gần nhất: Backspace ngay sau đó trả lại từ đã gõ. */
  private corrected: string = '';
  private touchKeys: TouchRect[] = [];

  private readonly dictation: Dictation = new Dictation(this);
  private voiceFixed: string = '';
  private voiceOpen: string = '';
  private voiceNeedsSpace: boolean = false;
  private voiceMidSentence: boolean = false;
  private voiceMessage: string = '';
  private voiceMessageTimer: number = -1;

  constructor() {
    this.board = new Board(this);
  }

  // MARK: - Vòng đời

  onCreate(ctx: InputMethodExtensionContext): void {
    this.ctx = ctx;
    this.engineOk = openEngine(ctx);
    this.systemDark = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    try {
      this.hapticPreset = vibrator.isSupportEffectSync(HAPTIC);
    } catch (e) {
      this.hapticPreset = false;
    }
    this.reloadSettings();
    this.createPanel();
    this.register();
  }

  onDestroy(): void {
    this.dictation.cancel();
    const ima = inputMethodEngine.getInputMethodAbility();
    ima.off('inputStart');
    ima.off('inputStop', this.onInputStop);
    ima.off('keyboardShow');
    ima.off('keyboardHide');
    ima.off('discardTypingText');
    ima.off('securityModeChange');
    const delegate = inputMethodEngine.getKeyboardDelegate();
    delegate.off('selectionChange');
    delegate.off('editorAttributeChanged');
    delegate.off('keyEvent');
    try {
      display.off('change');
      display.off('foldStatusChange');
    } catch (e) {
      // không sao
    }
    if (this.ctx !== undefined && this.envCallback >= 0) {
      this.ctx.getApplicationContext().off('environment', this.envCallback);
    }
    if (this.panel !== undefined) {
      ima.destroyPanel(this.panel);
      this.panel = undefined;
    }
    this.client = undefined;
  }

  attachView(view: KeyboardView | undefined): void {
    this.view = view;
    if (view !== undefined) {
      view.draw(true, true);
    }
  }

  private async createPanel(): Promise<void> {
    if (this.ctx === undefined) {
      return;
    }
    try {
      const info: inputMethodEngine.PanelInfo = {
        type: inputMethodEngine.PanelType.SOFT_KEYBOARD,
        flag: inputMethodEngine.PanelFlag.FLG_FIXED
      };
      this.panel = await inputMethodEngine.getInputMethodAbility().createPanel(this.ctx, info);
      await this.resizePanel();
      await this.panel.setUiContent('ime/KeyboardPage');
    } catch (e) {
      logError(`cannot create the keyboard panel: ${JSON.stringify(e)}`);
    }
  }

  /** Chiều cao theo màn hình hiện tại (xoay ngang thì gọn hơn); bề ngang bằng màn hình. */
  private async resizePanel(): Promise<void> {
    if (this.panel === undefined) {
      return;
    }
    const d = display.getDefaultDisplaySync();
    const density = d.densityPixels > 0 ? d.densityPixels : 1;
    const vp = Board.heightFor(d.width / density, d.height / density, this.settings.largeLayout !== 'WIDE');
    await this.panel.resize(d.width, Math.round(vp * density));
  }

  private relayout(): void {
    this.board.reset();
    this.resizePanel().catch((e: BusinessError) => logError(`resize: ${e.code} ${e.message}`));
  }

  /** Chiều cao màn hình (vp), để trang bàn phím chọn cỡ phím. */
  screenHeight(): number {
    const d = display.getDefaultDisplaySync();
    return d.height / (d.densityPixels > 0 ? d.densityPixels : 1);
  }

  // ô nhập rời bộ gõ: giữ bàn phím và lõi (nạp lại tốn thời gian), chỉ bỏ phần đang gõ dở
  private readonly onInputStop = (): void => {
    this.stopVoice();
    this.previewActive = false;
    this.pattern = -1;
    vipi.cancel();
    this.client = undefined;
    this.board.reset();
    this.refresh(vipi.state());
  };

  private register(): void {
    const ima = inputMethodEngine.getInputMethodAbility();
    ima.on('inputStart', (kb: inputMethodEngine.KeyboardController, client: inputMethodEngine.InputClient) => {
      this.keyboard = kb;
      this.stopVoice();
      this.client = client;
      try {
        this.startInput(client.getEditorAttributeSync());
      } catch (e) {
        logError(`inputStart: ${JSON.stringify(e)}`);
      }
    });
    ima.on('inputStop', this.onInputStop);
    ima.on('keyboardShow', () => {
      this.hapticFailed = false;   // thử lại một lần mỗi lần hiện bàn phím
      this.shown = true;
      this.redraw(true);
      this.warmSuggest();
    });
    ima.on('keyboardHide', () => {
      this.shown = false;
      this.stopVoice();
      this.view?.showSettings(false);
      this.board.reset();
      this.endComposition();
      vipi.suggestHide();
      this.corrected = '';
    });
    ima.on('securityModeChange', () => {
      this.hapticFailed = false;
    });
    ima.on('discardTypingText', () => this.endComposition());

    const delegate = inputMethodEngine.getKeyboardDelegate();
    delegate.on('selectionChange', (oldBegin: number, oldEnd: number, newBegin: number, newEnd: number) => {
      // con trỏ bị dời ngoài bàn phím (chạm chỗ khác trong ô nhập): bỏ phần đang gõ
      if (Date.now() - this.lastOwnEdit < 300) {
        // không bỏ từ ngay: sửa chữ Việt là xoá rồi chèn, con trỏ cũng lướt qua đầu ô. Phím sau sẽ đọc lại ô
        if (newBegin === 0 && newEnd === 0) {
          this.maybeEmptied = true;
        }
        // ô nhập vừa báo đã nhận phím: lúc này chữ quanh con trỏ mới đúng (đọc ngay sau khi chèn còn là chữ cũ)
        this.updateShift();
        return;
      }
      if (oldBegin === newBegin && oldEnd === newEnd || this.dictation.state !== VoiceState.IDLE && this.atOwnText()) {
        return;
      }
      this.stopVoice();
      this.endComposition();
      this.updateShift();
      this.readField();
    });
    delegate.on('editorAttributeChanged', (attr: inputMethodEngine.EditorAttribute) => {
      if (attr.inputPattern !== this.pattern) {
        this.stopVoice();
        this.startInput(attr);
        return;
      }
      // vẫn ô đó, app chỉ đổi nút Enter (ô chat bật nút gửi khi có chữ): giữ từ đang gõ và trang phím,
      // không thì dấu gõ tiếp không còn bỏ được vào chữ ("vie" rồi "ejt")
      this.enterType = attr.enterKeyType;
      const action = this.actionFor(attr.enterKeyType);
      if (this.board.action !== action) {
        this.board.action = action;
        this.redraw(true);
      }
    });
    delegate.on('keyEvent', (e: KeyEvent): boolean => this.onHardwareKey(e));

    // xoay màn, gập/mở máy (Pura X Max: màn ngoài ~389 vp ↔ màn trong ~795 vp): đổi cỡ bảng bàn phím, trang
    // bàn phím nhận cỡ mới (onAreaChange) rồi chọn bố cục; chữ đang gõ trong lõi giữ nguyên
    display.on('change', () => this.relayout());
    try {
      if (display.isFoldable()) {
        display.on('foldStatusChange', () => this.relayout());
      }
    } catch (e) {
      // máy không gập
    }
    if (this.ctx !== undefined) {
      const env: EnvironmentCallback = {
        onConfigurationUpdated: (config: Configuration): void => {
          this.systemDark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
          this.applyTheme();
        },
        onMemoryLevel: (): void => {
        }
      };
      this.envCallback = this.ctx.getApplicationContext().on('environment', env);
    }
  }

  // MARK: - Ô nhập

  private startInput(attr: inputMethodEngine.EditorAttribute): void {
    this.fieldReadable = false;
    this.maybeEmptied = false;
    const p = attr.inputPattern;
    this.pattern = p;
    const password = p === inputMethodEngine.PATTERN_PASSWORD || p === inputMethodEngine.PATTERN_PASSWORD_NUMBER ||
      p === inputMethodEngine.PATTERN_PASSWORD_SCREEN_LOCK || p === inputMethodEngine.PATTERN_NEW_PASSWORD;
    const numeric = p === inputMethodEngine.PATTERN_NUMBER || p === inputMethodEngine.PATTERN_PHONE ||
      p === inputMethodEngine.PATTERN_DATETIME || p === inputMethodEngine.PATTERN_PASSWORD_NUMBER ||
      p === inputMethodEngine.PATTERN_NUMBER_DECIMAL || p === inputMethodEngine.PATTERN_ONE_TIME_CODE;
    this.passthrough = password || numeric || !this.engineOk;
    this.suggestsHere = !this.passthrough && p !== inputMethodEngine.PATTERN_EMAIL && p !== inputMethodEngine.PATTERN_URI &&
      p !== inputMethodEngine.PATTERN_USER_NAME;
    this.corrected = '';
    this.autoCapAllowed = !password && !numeric && p !== inputMethodEngine.PATTERN_EMAIL &&
      p !== inputMethodEngine.PATTERN_URI && p !== inputMethodEngine.PATTERN_USER_NAME;
    this.enterType = attr.enterKeyType;
    this.previewSupported = attr.isTextPreviewSupported === true && !this.passthrough;
    this.previewActive = false;
    vipi.cancel();
    this.board.baseLayout = numeric ? Layout.NUMBERS : Layout.LETTERS;
    this.board.layout = this.board.baseLayout;
    this.board.action = this.actionFor(attr.enterKeyType);
    this.board.modeLocked = this.passthrough;
    this.board.shift = Shift.OFF;
    this.refresh(vipi.state());
    this.updateShift();
    this.readField();
  }

  private actionFor(type: number): Action {
    switch (type) {
      case 2:
        return Action.GO;
      case 3:
        return Action.SEARCH;
      case 4:
        return Action.SEND;
      case 5:
      case 7:
        return Action.NEXT;
      case 6:
        return Action.DONE;
      default:
        return Action.RETURN;
    }
  }

  // MARK: - Cài đặt

  /** Cài đặt nằm trong sandbox của bàn phím và chỉ bàn phím sửa (SettingsPanel), nên đọc lúc khởi động và sau mỗi lần sửa. */
  private reloadSettings(): void {
    if (this.ctx === undefined) {
      return;
    }
    try {
      this.settings = loadSettings(this.ctx);
    } catch (e) {
      logError(`cannot read settings: ${JSON.stringify(e)}`);
    }
    const s = this.settings;
    if (this.engineOk) {
      vipi.configure(s.modernTone, s.spellCheck, s.restore, s.fullWidth, s.traditional, s.learn,
        learnedWordsFile(this.ctx), s.fuzzy);
      if (vipi.state().mode !== s.mode) {
        vipi.setMode(s.mode);
      }
    }
    vipi.suggestOptions(s.suggestions, s.autoCorrect);
    this.board.keyPopup = s.keyPopup;
    this.board.fullWidth = s.fullWidth;
    this.board.traditional = s.traditional;
    const split = s.largeLayout !== 'WIDE';
    if (this.largeSplit !== split) {
      this.largeSplit = split;
      this.board.largeSplit = split;
      this.resizePanel().catch((e: BusinessError) => logError(`resize: ${e.code} ${e.message}`));
    }
    this.applyTheme();
    this.refresh(vipi.state());
    this.scheduleWords();
  }

  get currentSettings(): Settings {
    return this.settings;
  }

  changeBool(key: string, on: boolean): void {
    if (this.ctx !== undefined) {
      saveBool(this.ctx, key, on);
      this.reloadSettings();
    }
  }

  changeTheme(value: string): void {
    if (this.ctx !== undefined) {
      saveString(this.ctx, THEME, value);
      this.reloadSettings();
    }
  }

  changeLargeLayout(value: string): void {
    if (this.ctx !== undefined) {
      saveString(this.ctx, LARGE_LAYOUT, value);
      this.reloadSettings();
    }
  }

  changeFuzzy(id: string, on: boolean): void {
    if (this.ctx !== undefined) {
      const list = this.settings.fuzzy.filter((x: string) => x !== id);
      if (on) {
        list.push(id);
      }
      saveStrings(this.ctx, FUZZY, list);
      this.reloadSettings();
    }
  }

  clearLearned(): void {
    vipi.clearLearned();
  }

  closeSettings(): void {
    this.view?.showSettings(false);
  }

  /** Chế độ cơ bản (mặc định của HarmonyOS): không rung, không micro. */
  get basicMode(): boolean {
    try {
      return inputMethodEngine.getInputMethodAbility().getSecurityMode() === inputMethodEngine.SecurityMode.BASIC;
    } catch (e) {
      return true;
    }
  }

  private applyTheme(): void {
    const t = this.settings.theme;
    this.board.setDark(t === 'DARK' || (t !== 'LIGHT' && this.systemDark));
  }

  // MARK: - Phím

  /**
   * App xoá ô nhập (nút gửi của Telegram) mà thông báo tới lúc bàn phím còn bỏ qua (300 ms sau phím vừa gõ, xem
   * selectionChange): ô đã trống thì bỏ chữ đang soạn, không thì phím sau tính lại cả chữ cũ và chèn nó vào ô
   * trống ("đúngđúng"). Chỉ xét ô trống, và chỉ chữ Việt/Anh (pinyin là chữ tạm, có ô không tính nó là chữ).
   * Ô nào chưa từng trả lại chữ quanh con trỏ (ô tự vẽ không cho đọc) thì không coi "rỗng" là đã bị xoá.
   */
  private syncWithField(client: inputMethodEngine.InputClient): void {
    // từ tiếng Anh đang gõ lõi cũng nhớ nhưng không hiện trong `last.word`: chỉ đọc ô khi vừa thấy con trỏ về đầu ô
    const check = this.last.word.length > 0 || this.maybeEmptied;
    this.maybeEmptied = false;
    if (!this.engineOk || this.passthrough || !check || this.last.composingChinese) {
      return;
    }
    try {
      if (client.getForwardSync(1).length > 0 || client.getBackwardSync(1).length > 0) {
        this.fieldReadable = true;
        return;
      }
    } catch (e) {
      return;
    }
    if (!this.fieldReadable) {
      return;
    }
    vipi.cancel();
    this.before = '';
    this.dropWords();
    this.refresh(vipi.state());
  }

  onKey(key: KeyInput): void {
    const client = this.client;
    if (client === undefined) {
      return;
    }
    this.stopVoice();
    this.syncWithField(client);
    this.lastOwnEdit = Date.now();
    try {
      if (!this.engineOk || this.passthrough) {
        this.deliver(client, key);
        this.updateShift();
        return;
      }
      // Backspace ngay sau một lần tự sửa lỗi gõ: trả lại từ đã gõ và giữ nó (lõi không biết lần sửa này)
      const corrected = this.corrected;
      this.corrected = '';
      if (corrected.length > 0) {
        const typed = key.kind === KeyKind.BACKSPACE ? vipi.suggestUndo(this.context()) : '';
        if (typed.length > 0) {
          this.replace(client, corrected.length, typed);
          vipi.cancel();
          this.refresh(vipi.state());
          this.updateShift();
          this.scheduleWords();
          return;
        }
        vipi.suggestForgetCorrection();
      }
      const before = this.last.mode;
      const wasComposing = this.last.composingChinese;
      // Enter mở địa chỉ / tìm kiếm gửi đúng chữ đang thấy (Vikey D62): chữ trên màn hình còn y như phím đã gõ thì
      // không đổi nó nữa ("ver" + Enter mở trang đang được gợi ý, không đi tìm "vẻ"). Chữ đã thành tiếng Việt trên
      // màn hình thì vẫn xử lý như mọi lần kết thúc từ.
      if (key.kind === KeyKind.ENTER && this.enterSubmitsSearch() && !wasComposing &&
        (before === Mode.ENGLISH || this.last.word === this.last.keys)) {
        this.endComposition();
        this.deliver(client, key);
        this.updateShift(key);
        return;
      }
      // tiếng Anh, phím kết thúc từ: chữ sẽ thay cho từ gõ lệch phím, quyết định trên cả từ
      const end = this.breakText(key);
      let fix = '';
      let typed = '';
      if (this.suggestOk && end.length > 0 && before === Mode.ENGLISH && this.suggestsHere) {
        if (this.wordsDirty || (vipi.suggestCorrection().length > 0 && !vipi.suggestIsCurrent(this.context()))) {
          this.updateWords();
        }
        fix = vipi.suggestCorrection();
        typed = vipi.suggestShown();
      }
      const r = vipi.handleKey(key.kind, key.text);
      this.trackWord(key);
      if (key.kind === KeyKind.BACKSPACE && r.hasEdit) {
        // Backspace ngay sau một lần tự đổi: trả lại chữ trước đó (lõi đã về chế độ cũ)
        this.replace(client, r.backspaces, r.insert);
      } else if (before === Mode.ENGLISH && fix.length > 0 && !r.hasEdit) {
        // lõi có sửa gì (tự đổi sang tiếng Việt, gõ tắt) thì lõi thắng; không thì mới tới lượt sửa lỗi gõ
        this.replace(client, typed.length, fix);
        this.deliver(client, key);
        vipi.suggestDidCorrect(typed, fix + end);
        this.corrected = fix + end;
      } else if (before === Mode.CHINESE) {
        this.applyChinese(client, key, r, wasComposing);
      } else {
        this.applyLatin(client, key, r);
      }
      if (r.switchedTo >= 0) {
        this.rememberMode(r.switchedTo as Mode);
      }
      this.refresh(r);
    } catch (e) {
      logError(`key: ${JSON.stringify(e)}`);
    }
    this.updateShift(key);
    this.scheduleWords();
  }

  /** Chữ của một phím kết thúc từ mà tự sửa lỗi gõ nhận (dấu cách và dấu câu), rỗng nếu không phải. */
  private breakText(key: KeyInput): string {
    if (key.kind === KeyKind.SPACE) {
      return ' ';
    }
    return key.kind === KeyKind.TEXT && key.text.length === 1 && '.,?!;:'.includes(key.text) ? key.text : '';
  }

  private trackWord(key: KeyInput): void {
    if (!this.suggestOk) {
      return;
    }
    if (key.kind === KeyKind.TEXT && /^[A-Za-z]$/.test(key.text)) {
      vipi.suggestLetter(key.text, key.x, key.y);
    } else if (key.kind === KeyKind.BACKSPACE) {
      vipi.suggestBackspace();
    } else {
      vipi.suggestEndWord();
    }
  }

  /** Enter của ô này mở địa chỉ hoặc tìm kiếm (nút Go / Search, ô URL). */
  private enterSubmitsSearch(): boolean {
    return this.enterType === inputMethodEngine.ENTER_KEY_TYPE_GO || this.enterType === inputMethodEngine.ENTER_KEY_TYPE_SEARCH ||
      this.pattern === inputMethodEngine.PATTERN_URI;
  }

  /** Việt / Anh: phím đi qua, hoặc xoá lùi rồi chèn chữ của lõi, rồi gửi lại phím gốc nếu cần. */
  private applyLatin(client: inputMethodEngine.InputClient, key: KeyInput, r: Outcome): void {
    if (!r.handled) {
      this.deliver(client, key);
      return;
    }
    if (r.hasEdit) {
      this.replace(client, r.backspaces, r.insert);
    }
    if (r.repostKey) {
      this.deliver(client, key);
    }
  }

  private applyChinese(client: inputMethodEngine.InputClient, key: KeyInput | null, r: Outcome, wasComposing: boolean): void {
    if (!r.handled) {
      if (key !== null) {
        this.deliver(client, key);
      }
      return;
    }
    // chữ Hán đã chọn thay chỗ pinyin đang gạch chân; còn pinyin chưa chọn (chọn từng phần) thì gạch chân tiếp
    if (r.hasEdit) {
      this.commitChinese(client, r.insert);
    }
    if (r.composingChinese) {
      this.showPreedit(client, r.preedit);
    } else if (this.previewActive) {
      this.clearPreview(client);
    }
    if (r.repostKey && key !== null) {
      this.deliver(client, key);
    }
  }

  private replace(client: inputMethodEngine.InputClient, backspaces: number, insert: string): void {
    if (backspaces > 0) {
      client.deleteForwardSync(backspaces);
      this.before = this.before.slice(0, Math.max(0, this.before.length - backspaces));
    }
    if (insert.length > 0) {
      this.insert(client, insert);
    }
  }

  private insert(client: inputMethodEngine.InputClient, text: string): void {
    client.insertTextSync(text);
    this.before += text;
  }

  private commitChinese(client: inputMethodEngine.InputClient, text: string): void {
    if (this.previewActive) {
      try {
        client.setPreviewTextSync(text, PREVIEW_ALL);
        client.finishTextPreviewSync();
        this.previewActive = false;
        return;
      } catch (e) {
        this.dropPreview(client, e as BusinessError);
      }
    }
    this.insert(client, text);
  }

  private showPreedit(client: inputMethodEngine.InputClient, preedit: string): void {
    if (!this.previewSupported) {
      return;
    }
    try {
      client.setPreviewTextSync(preedit, PREVIEW_ALL);
      this.previewActive = true;
    } catch (e) {
      this.dropPreview(client, e as BusinessError);
    }
  }

  private clearPreview(client: inputMethodEngine.InputClient): void {
    try {
      client.setPreviewTextSync('', PREVIEW_ALL);
      client.finishTextPreviewSync();
    } catch (e) {
      this.dropPreview(client, e as BusinessError);
    }
    this.previewActive = false;
  }

  /** Ô nhập không nhận chữ tạm: từ đây pinyin hiện ở thanh ứng viên. */
  private dropPreview(client: inputMethodEngine.InputClient, e: BusinessError): void {
    logError(`preview text: ${e.code} ${e.message}`);
    if (this.previewActive) {
      try {
        client.finishTextPreviewSync();
      } catch (ignored) {
        // ô nhập đã bỏ chữ tạm
      }
    }
    this.previewActive = false;
    this.previewSupported = false;
  }

  /** Phím đi thẳng tới ô nhập như một bàn phím thường. */
  private deliver(client: inputMethodEngine.InputClient, key: KeyInput): void {
    switch (key.kind) {
      case KeyKind.TEXT:
        this.insert(client, key.text);
        break;
      case KeyKind.SPACE:
        this.space(client);
        break;
      case KeyKind.ENTER:
        if (this.enterType >= 2 && this.enterType <= 7) {
          client.sendKeyFunction(this.enterType).catch((e: BusinessError) => logError(`enter: ${e.code}`));
        } else {
          this.insert(client, '\n');
        }
        break;
      case KeyKind.BACKSPACE:
        this.replace(client, 1, '');
        break;
      case KeyKind.TAB:
        this.insert(client, '\t');
        break;
      case KeyKind.LEFT:
        client.moveCursorSync(inputMethodEngine.Direction.CURSOR_LEFT);
        break;
      case KeyKind.RIGHT:
        client.moveCursorSync(inputMethodEngine.Direction.CURSOR_RIGHT);
        break;
      case KeyKind.UP:
        client.moveCursorSync(inputMethodEngine.Direction.CURSOR_UP);
        break;
      case KeyKind.DOWN:
        client.moveCursorSync(inputMethodEngine.Direction.CURSOR_DOWN);
        break;
      default:
        break;
    }
    if (key.kind !== KeyKind.SPACE) {
      this.lastSpaceAt = 0;
    }
  }

  /** Hai lần cách liền nhau sau một chữ: ". " (như iOS). */
  private space(client: inputMethodEngine.InputClient): void {
    const now = Date.now();
    if (this.settings.doubleSpace && now - this.lastSpaceAt < 600) {
      const before = client.getForwardSync(2);
      if (before.length === 2 && before[1] === ' ' && /[\p{L}\p{N}]/u.test(before[0])) {
        this.replace(client, 1, '. ');
        this.lastSpaceAt = 0;
        return;
      }
    }
    this.insert(client, ' ');
    this.lastSpaceAt = now;
  }

  onCandidate(index: number): void {
    const client = this.client;
    if (client === undefined || !this.engineOk) {
      return;
    }
    this.stopVoice();
    this.lastOwnEdit = Date.now();
    try {
      const r = vipi.selectCandidate(index);
      this.applyChinese(client, null, r, true);
      this.refresh(r);
    } catch (e) {
      logError(`candidate: ${JSON.stringify(e)}`);
    }
  }

  /** Thanh gợi ý tiếng Việt: giữ đúng các phím đã gõ (0) hoặc chữ đang hiện (1), rồi một dấu cách. */
  onSuggestion(index: number): void {
    const client = this.client;
    if (client === undefined || !this.engineOk) {
      return;
    }
    this.syncWithField(client);
    if (this.last.word.length === 0) {
      return;
    }
    this.lastOwnEdit = Date.now();
    try {
      const word = this.last.word;
      const text = index === 0 ? this.last.keys : word;
      this.replace(client, word.length, text + ' ');
      vipi.cancel();
      this.dropWords();
      this.refresh(vipi.state());
    } catch (e) {
      logError(`suggestion: ${JSON.stringify(e)}`);
    }
    this.updateShift();
    this.scheduleWords();
  }

  // MARK: - Gợi ý từ, tự sửa lỗi gõ, vùng chạm theo câu (như ViPiInputMethod.kt)

  /** Ngữ cảnh cho bộ gợi ý: ô dài thì bắt đầu ở đầu một câu, để đầu ngữ cảnh không trượt sau mỗi phím. */
  private context(): string {
    const t = this.before;
    if (t.length < CONTEXT_CHARS) {
      return t;
    }
    const from = t.length - CONTEXT_KEEP;
    for (let i = from; i < t.length; i++) {
      if (t[i - 1] === '\n' || (t[i - 1] === ' ' && '.!?'.includes(t[i - 2]))) {
        return t.substring(i);
      }
    }
    for (let i = from; i < t.length; i++) {
      if (t[i - 1] === ' ') {
        return t.substring(i);
      }
    }
    return t.substring(from);
  }

  /** Ô nhận phím không đồng bộ: chỉ đọc nó khi con trỏ vừa dời hay đã ngừng gõ một lúc. */
  private readField(): void {
    const client = this.client;
    if (client === undefined || this.passthrough || this.previewActive) {
      return;
    }
    try {
      const now = client.getForwardSync(CONTEXT_CHARS);
      const same = this.before.length >= CONTEXT_CHARS ? this.before.endsWith(now) : this.before === now;
      if (!same) {
        this.before = now;
        this.scheduleWords();
      }
    } catch (e) {
      // ô tự vẽ không cho đọc: dùng chữ bàn phím tự nhớ
    }
  }

  private scheduleWords(): void {
    if (this.checkTimer >= 0) {
      clearTimeout(this.checkTimer);
    }
    this.checkTimer = setTimeout(() => {
      this.checkTimer = -1;
      if (this.dictation.state === VoiceState.IDLE) {
        this.readField();
      }
    }, 350);
    if (this.wordsDirty) {
      return;
    }
    this.wordsDirty = true;
    vipi.suggestInvalidate();
    setTimeout(() => {
      if (this.wordsDirty) {
        this.updateWords();
        this.showWords();
      }
    }, 0);
  }

  private updateWords(): void {
    this.wordsDirty = false;
    const mode = this.last.mode;
    if (!this.suggestOk || this.client === undefined || !this.suggestsHere || mode === Mode.CHINESE ||
      this.dictation.state !== VoiceState.IDLE || (!this.settings.suggestions && !this.settings.autoCorrect)) {
      this.words = [];
      vipi.suggestEndWord();
      return;
    }
    const english = mode === Mode.ENGLISH;
    this.words = vipi.suggestUpdate(this.context(), english, english ? '' : this.last.keys, this.board.shift !== Shift.OFF);
  }

  private showWords(): void {
    this.board.setWords(this.last.mode === Mode.CHINESE || !this.suggestsHere ? [] : this.words);
  }

  private dropWords(): void {
    vipi.suggestEndWord();
    this.words = [];
    this.showWords();
  }

  onWord(index: number): void {
    const client = this.client;
    if (client === undefined || !this.suggestOk || index >= this.words.length) {
      return;
    }
    if (this.wordsDirty || !vipi.suggestIsCurrent(this.context())) {
      this.updateWords();
      this.showWords();
      return;
    }
    const cell = this.words[index];
    this.lastOwnEdit = Date.now();
    this.corrected = '';
    vipi.suggestForgetCorrection();
    if (cell.quoted) {
      vipi.suggestKeep();
      this.onKey(new KeyInput(KeyKind.SPACE));
      return;
    }
    this.replace(client, cell.next ? 0 : vipi.suggestShown().length, cell.text + ' ');
    this.lastSpaceAt = Date.now();
    vipi.cancel();
    this.dropWords();
    this.refresh(vipi.state());
    this.updateShift();
    this.scheduleWords();
  }

  onTouchPick(x: number, y: number, index: number): number {
    return !this.suggestOk || this.wordsDirty || !this.suggestsHere ? index : vipi.suggestPick(x, y, index);
  }

  onTouchKeys(keys: TouchRect[]): void {
    this.touchKeys = keys;
    vipi.suggestKeys(keys);
  }

  /** Mô hình (65 MB, ánh xạ vào bộ nhớ) chỉ được chép và đọc sau khi bàn phím đã hiện, ở luồng nền. */
  private async openSuggest(): Promise<void> {
    if (this.ctx === undefined || this.suggestAsked) {
      return;
    }
    this.suggestAsked = true;
    try {
      let dir = '';
      for (const name of SUGGEST_FILES) {
        const path = await dataFile(this.ctx, 'suggest', name);
        dir = path.substring(0, path.lastIndexOf('/'));
      }
      vipi.suggestOpen(dir);
      vipi.suggestOptions(this.settings.suggestions, this.settings.autoCorrect);
      vipi.suggestKeys(this.touchKeys);
      this.suggestOk = true;
    } catch (e) {
      this.suggestAsked = false;
      logError(`suggestions: ${(e as Error).message}`);
    }
  }

  private async warm(): Promise<void> {
    await this.openSuggest();
    if (!this.suggestOk || !this.shown || (!this.settings.suggestions && !this.settings.autoCorrect)) {
      return;
    }
    const first = this.last.mode === Mode.VIETNAMESE;
    for (const vietnamese of [first, !first]) {
      if (await vipi.suggestWarm(vietnamese)) {
        this.scheduleWords();
      }
    }
  }

  private warmSuggest(): void {
    this.warm().catch((e: Error) => logError(`suggestions: ${e.message}`));
  }

  // MARK: - Gõ bằng giọng nói

  onVoice(): void {
    if (this.dictation.state !== VoiceState.IDLE) {
      this.dictation.stop();
      return;
    }
    if (this.ctx === undefined || this.client === undefined || this.passthrough) {
      return;
    }
    if (this.basicMode) {
      this.tell('Turn on full experience mode for ViPi in Settings');
      return;
    }
    if (!this.microphoneAllowed()) {
      const want: Want = {
        bundleName: this.ctx.applicationInfo.name, abilityName: 'EntryAbility', parameters: { microphone: true }
      };
      this.ctx.startAbility(want).catch((e: BusinessError) => {
        logError(`microphone: ${e.code} ${e.message}`);
        this.tell('Open ViPi and allow the microphone');
      });
      return;
    }
    this.endComposition();
    const chinese = this.last.mode === Mode.CHINESE;
    this.readField();
    const before = this.before;
    const end = before.length > 0 ? before[before.length - 1] : '';
    this.voiceFixed = '';
    this.voiceOpen = '';
    this.voiceNeedsSpace = !chinese && end.length > 0 && end.trim().length > 0 && !'([{"\'“‘/@#'.includes(end);
    this.voiceMidSentence = !chinese && !this.atSentenceStart(this.voiceNeedsSpace ? before + ' ' : before);
    this.tell('');
    this.dictation.start(this.ctx, chinese ? (this.settings.traditional ? 'zh-Hant' : 'zh-Hans') : 'vi');
  }

  private microphoneAllowed(): boolean {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(info.appInfo.accessTokenId, 'ohos.permission.MICROPHONE') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (e) {
      logError(`microphone: ${JSON.stringify(e)}`);
      return false;
    }
  }

  private atSentenceStart(before: string): boolean {
    if (before.length === 0 || before.endsWith('\n')) {
      return true;
    }
    if (!before.endsWith(' ')) {
      return false;
    }
    const t = before.trimEnd();
    return t.length === 0 || '.!?。！？'.includes(t[t.length - 1]);
  }

  private lead(text: string): string {
    if (text.length === 0) {
      return text;
    }
    const start = this.voiceMidSentence ? text[0].toLowerCase() + text.substring(1) : text;
    return this.voiceNeedsSpace ? ' ' + start : start;
  }

  onVoiceText(fixedText: string, openText: string): void {
    const client = this.client;
    if (client === undefined) {
      return;
    }
    let fixed = fixedText;
    let open = openText;
    if (fixed.length === 0) {
      open = this.lead(open);
    } else {
      fixed = this.lead(fixed);
    }
    if (this.enterSubmitsSearch()) {
      if (fixed.length > 0 && FULL_STOPS.includes(fixed[fixed.length - 1])) {
        open = fixed[fixed.length - 1] + open;
        fixed = fixed.substring(0, fixed.length - 1);
      }
      if (open.length > 0 && FULL_STOPS.includes(open[open.length - 1])) {
        open = open.substring(0, open.length - 1);
      }
    }
    if (!fixed.startsWith(this.voiceFixed)) {
      return;
    }
    const next = fixed.substring(this.voiceFixed.length) + open;
    const old = this.voiceOpen;
    let same = 0;
    while (same < old.length && same < next.length && old[same] === next[same]) {
      same++;
    }
    this.lastOwnEdit = Date.now();
    try {
      this.replace(client, old.length - same, next.substring(same));
    } catch (e) {
      logError(`voice: ${JSON.stringify(e)}`);
    }
    this.voiceFixed = fixed;
    this.voiceOpen = open;
  }

  onVoiceState(state: VoiceState): void {
    this.showVoice();
    if (state === VoiceState.IDLE) {
      this.updateShift();
      this.scheduleWords();
    } else if (state === VoiceState.STARTING) {
      this.dropWords();
    }
  }

  onVoiceProblem(message: string): void {
    this.tell(message);
  }

  private tell(message: string): void {
    if (this.voiceMessageTimer >= 0) {
      clearTimeout(this.voiceMessageTimer);
      this.voiceMessageTimer = -1;
    }
    this.voiceMessage = message;
    this.showVoice();
    if (message.length > 0) {
      this.voiceMessageTimer = setTimeout(() => {
        this.voiceMessageTimer = -1;
        this.voiceMessage = '';
        this.showVoice();
      }, 5000);
    }
  }

  private showVoice(): void {
    const state = this.dictation.state;
    const on = this.engineOk && !this.passthrough && this.settings.voice;
    this.board.mic = !on ? Mic.HIDDEN : state === VoiceState.IDLE ? Mic.READY : Mic.ON;
    this.board.message = !on ? '' : state === VoiceState.IDLE ? this.voiceMessage :
      state === VoiceState.STARTING ? 'Starting…' : state === VoiceState.LISTENING ? 'Listening…' : 'Finishing…';
  }

  /** Con trỏ vẫn ngay sau chữ vừa nói: thông báo tới trễ của chính lần chèn đó. */
  private atOwnText(): boolean {
    const tail = this.before.slice(-20);
    try {
      return this.client !== undefined && this.client.getForwardSync(20) === tail;
    } catch (e) {
      return true;
    }
  }

  private stopVoice(): void {
    this.dictation.cancel();
  }

  onCursor(delta: number): void {
    const client = this.client;
    if (client === undefined) {
      return;
    }
    this.stopVoice();
    this.endComposition();
    this.lastOwnEdit = Date.now();
    try {
      client.moveCursorSync(delta > 0 ? inputMethodEngine.Direction.CURSOR_RIGHT : inputMethodEngine.Direction.CURSOR_LEFT);
    } catch (e) {
      logError(`cursor: ${JSON.stringify(e)}`);
    }
    this.scheduleWords();
  }

  /** Nút bảng tạm: dán (không cần quyền đọc bảng tạm). */
  onPaste(): void {
    const client = this.client;
    if (client === undefined) {
      return;
    }
    this.stopVoice();
    this.endComposition();
    client.sendExtendAction(inputMethodEngine.ExtendAction.PASTE)
      .catch((e: BusinessError) => logError(`paste: ${e.code} ${e.message}`));
  }

  feedback(): void {
    if (!this.settings.haptics || this.hapticFailed) {
      return;
    }
    try {
      const effect: vibrator.VibrateEffect = this.hapticPreset ?
        { type: 'preset', effectId: HAPTIC, count: 1 } as vibrator.VibratePreset :
        { type: 'time', duration: 8 } as vibrator.VibrateTime;
      const attribute: vibrator.VibrateAttribute = { id: 0, usage: 'touch' };
      vibrator.startVibration(effect, attribute).catch(() => {
        this.hapticFailed = true;
      });
    } catch (e) {
      this.hapticFailed = true;
    }
  }

  // MARK: - Chế độ

  /** Phím quả địa cầu: chạm đổi Việt·Anh ↔ Trung; giữ lâu: menu. */
  onPickInput(choice: number): void {
    const chinese = this.last.mode === Mode.CHINESE;
    switch (choice) {
      case PICK_VIEN:
        if (chinese) {
          this.setMode(this.settings.latin);
        }
        break;
      case PICK_CHINESE:
        if (!chinese) {
          this.setMode(Mode.CHINESE);
        }
        break;
      case PICK_TOGGLE:
        if (!this.passthrough) {
          this.setMode(chinese ? this.settings.latin : Mode.CHINESE);
        }
        break;
      case PICK_SETTINGS:
        this.stopVoice();
        this.view?.showSettings(true);
        break;
      case PICK_TRADITIONAL:
        if (this.ctx !== undefined) {
          saveBool(this.ctx, TRADITIONAL, !this.settings.traditional);
          this.reloadSettings();
        }
        break;
      case PICK_OTHER_KEYBOARD:
        this.nextKeyboard();
        break;
      default:
        break;
    }
  }

  private setMode(mode: Mode): void {
    if (!this.engineOk) {
      return;
    }
    this.stopVoice();
    this.endComposition();
    vipi.setMode(mode);
    this.rememberMode(mode);
    this.refresh(vipi.state());
    this.updateShift();
    this.scheduleWords();
  }

  private rememberMode(mode: Mode): void {
    this.settings.mode = mode;
    if (mode !== Mode.CHINESE) {
      this.settings.latin = mode;
    }
    if (this.ctx !== undefined) {
      saveMode(this.ctx, mode);
    }
  }

  /** Sang bàn phím đang bật tiếp theo (HarmonyOS không cho bộ gõ bên thứ ba mở bảng chọn bàn phím). */
  private nextKeyboard(): void {
    try {
      const list = inputMethod.getSetting().getInputMethodsSync(true);
      const current = inputMethod.getCurrentInputMethod();
      const i = list.findIndex((m: inputMethod.InputMethodProperty) => m.name === current.name);
      for (let step = 1; step < list.length; step++) {
        const next = list[(Math.max(i, 0) + step) % list.length];
        if (next.name !== current.name) {
          inputMethod.switchInputMethod(next).catch((e: BusinessError) => logError(`switch: ${e.code} ${e.message}`));
          return;
        }
      }
    } catch (e) {
      logError(`next keyboard: ${JSON.stringify(e)}`);
    }
  }

  /** Bỏ phần đang gõ: chữ Việt đã nằm trong ô nhập, pinyin chưa chọn thì xoá. */
  private endComposition(): void {
    const client = this.client;
    if (client !== undefined && this.previewActive) {
      this.clearPreview(client);
    }
    this.previewActive = false;
    vipi.cancel();
    this.dropWords();
    this.refresh(vipi.state());
  }

  private refresh(r: Outcome): void {
    this.last = r;
    const engine = this.engineOk && !this.passthrough;
    const chinese = engine && r.mode === Mode.CHINESE;
    this.board.chinese = chinese;
    const composing = chinese && r.composingChinese;
    this.board.setCandidates(composing ? r.candidates : [], composing && !this.previewActive ? r.preedit : '');
    const viet = engine && r.mode === Mode.VIETNAMESE;
    this.board.setSuggestions(viet ? r.keys : '', viet ? r.word : '');
    this.showWords();
    this.showVoice();
  }

  /** Tự viết hoa đầu câu: đầu ô nhập, sau ". ", "? ", "! " hoặc xuống dòng. */
  /** `typed`: phím vừa gõ, nếu gọi ngay sau một phím. */
  private updateShift(typed?: KeyInput): void {
    const board = this.board;
    if (board.shift === Shift.LOCK || board.layout !== Layout.LETTERS) {
      return;
    }
    // vừa gõ một chữ: chắc chắn không còn ở đầu câu. Không đọc ô nhập ở đây: ô nhận phím không đồng bộ, đọc ngay
    // còn thấy ô như trước phím đó và chữ thứ hai lại bị viết hoa ("HEllo")
    if (typed !== undefined && typed.kind === KeyKind.TEXT && typed.text.trim().length > 0) {
      board.shift = Shift.OFF;
      return;
    }
    // tiếng Trung: không tự viết hoa (chữ hoa không phải pinyin, sẽ đi thẳng vào ô nhập)
    const chinese = !this.passthrough && this.last.mode === Mode.CHINESE;
    if (!this.settings.autoCap || chinese) {
      if (chinese && board.shift === Shift.ONCE) {
        board.shift = Shift.OFF;
      }
      return;
    }
    if (!this.autoCapAllowed || this.last.word.length > 0 || this.client === undefined) {
      board.shift = Shift.OFF;
      return;
    }
    let before = '';
    try {
      before = this.client.getForwardSync(3);
    } catch (e) {
      return;
    }
    const caps = before.length === 0 || /(^|[.!?])\s+$/.test(before) || before.endsWith('\n');
    board.shift = caps ? Shift.ONCE : Shift.OFF;
  }

  // MARK: - Bàn phím thật (Bluetooth / USB): cùng đường đi qua lõi

  private onHardwareKey(e: KeyEvent): boolean {
    const code = e.key.code;
    if (e.action === KeyAction.UP) {
      return this.hardwareConsumed.delete(code);
    }
    if (e.action !== KeyAction.DOWN || this.client === undefined || !this.engineOk || this.passthrough) {
      return false;
    }
    if (e.ctrlKey || e.altKey || e.logoKey) {
      this.endComposition();
      return false;
    }
    const chinese = this.last.composingChinese;
    let key: KeyInput | null = null;
    switch (code) {
      case KeyCode.KEYCODE_DEL:
        key = new KeyInput(KeyKind.BACKSPACE);
        break;
      case KeyCode.KEYCODE_ENTER:
      case KeyCode.KEYCODE_NUMPAD_ENTER:
        key = new KeyInput(KeyKind.ENTER);
        break;
      case KeyCode.KEYCODE_SPACE:
        key = new KeyInput(KeyKind.SPACE);
        break;
      case KeyCode.KEYCODE_TAB:
        key = chinese ? new KeyInput(KeyKind.TAB) : null;
        break;
      case KeyCode.KEYCODE_ESCAPE:
        key = chinese ? new KeyInput(KeyKind.ESCAPE) : null;
        break;
      case KeyCode.KEYCODE_DPAD_LEFT:
        key = chinese ? new KeyInput(KeyKind.LEFT) : null;
        break;
      case KeyCode.KEYCODE_DPAD_RIGHT:
        key = chinese ? new KeyInput(KeyKind.RIGHT) : null;
        break;
      case KeyCode.KEYCODE_DPAD_UP:
        key = chinese ? new KeyInput(KeyKind.UP) : null;
        break;
      case KeyCode.KEYCODE_DPAD_DOWN:
        key = chinese ? new KeyInput(KeyKind.DOWN) : null;
        break;
      case KeyCode.KEYCODE_PAGE_UP:
        key = chinese ? new KeyInput(KeyKind.PAGE_UP) : null;
        break;
      case KeyCode.KEYCODE_PAGE_DOWN:
        key = chinese ? new KeyInput(KeyKind.PAGE_DOWN) : null;
        break;
      default: {
        const u = e.unicodeChar;
        if (u >= 32 && u !== 127) {
          let s = String.fromCodePoint(u);
          if (e.shiftKey && s >= 'a' && s <= 'z') {
            s = s.toUpperCase();
          }
          key = KeyInput.char(s);
        }
      }
    }
    if (key === null) {
      this.endComposition();
      return false;
    }
    this.hardwareConsumed.add(code);
    this.onKey(key);
    return true;
  }

  // MARK: - Vẽ lại (gộp các yêu cầu trong cùng một lượt)

  redraw(staticLayer: boolean): void {
    this.redrawDynamic = true;
    if (staticLayer) {
      this.redrawStatic = true;
    }
    if (this.redrawQueued) {
      return;
    }
    this.redrawQueued = true;
    setTimeout(() => {
      this.redrawQueued = false;
      const s = this.redrawStatic;
      const d = this.redrawDynamic;
      this.redrawStatic = false;
      this.redrawDynamic = false;
      if (this.view !== undefined) {
        this.view.draw(s, d);
      }
    }, 0);
  }
}

export const keyboardController = new KeyboardController();
