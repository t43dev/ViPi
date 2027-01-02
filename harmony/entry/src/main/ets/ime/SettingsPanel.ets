import { FuzzyOption } from 'libvipi.so';
import { vipi } from '../common/Engine';
import {
  MODERN_TONE, SPELL_CHECK, RESTORE, TRADITIONAL, LEARN, FULL_WIDTH, HAPTICS, AUTO_CAP, DOUBLE_SPACE, KEY_POPUP,
  SUGGESTIONS, AUTO_CORRECT, VOICE, Settings
} from '../common/Prefs';
import { keyboardController } from './KeyboardController';
import { Palette, css, makePalette } from './Palette';

class ToggleRow {
  title: string;
  key: string;
  detail: string;

  constructor(title: string, key: string, detail: string) {
    this.title = title;
    this.key = key;
    this.detail = detail;
  }
}

class Choice {
  label: string;
  value: string;

  constructor(label: string, value: string) {
    this.label = label;
    this.value = value;
  }
}

const VIETNAMESE: ToggleRow[] = [
  new ToggleRow('Check spelling', SPELL_CHECK,
    'Only add marks where they make a real Vietnamese syllable, so words like "class" stay as typed.'),
  new ToggleRow('Restore non-Vietnamese words', RESTORE,
    'When a word ends and is not Vietnamese, put back the keys you typed: user, data, more.'),
  new ToggleRow('Modern tone placement', MODERN_TONE, 'hoà, khoẻ, thuý instead of hòa, khỏe, thúy.'),
  new ToggleRow('Word suggestions', SUGGESTIONS, 'Show ways to finish the word and likely next words on the bar.'),
  new ToggleRow('Auto-correct typos', AUTO_CORRECT,
    'Fix an English word typed with a slip onto a neighbouring key when you press space. Backspace right after puts your word back.'),
];

const CHINESE: ToggleRow[] = [
  new ToggleRow('Traditional characters', TRADITIONAL, '头发 becomes 頭髮.'),
  new ToggleRow('Learn the words I pick', LEARN, 'Words you pick come first next time. Stored only on this device.'),
  new ToggleRow('Full-width punctuation', FULL_WIDTH, '，。？！ while typing Chinese.'),
];

const KEYBOARD: ToggleRow[] = [
  new ToggleRow('Voice typing', VOICE,
    'Tap the microphone and speak Vietnamese, or Chinese while typing Chinese. Your voice becomes text on this device. Needs full experience mode.'),
  new ToggleRow('Vibrate on key press', HAPTICS, 'Needs full experience mode.'),
  new ToggleRow('Show key popup', KEY_POPUP, 'Show a larger letter above the key you press.'),
  new ToggleRow('Auto-capitalize', AUTO_CAP, 'Start sentences with a capital letter.'),
  new ToggleRow('"." shortcut', DOUBLE_SPACE, 'Double-tap the space bar for a period and a space.'),
];

const LARGE: Choice[] = [new Choice('Split', 'SPLIT'), new Choice('Wide', 'WIDE')];
const THEMES: Choice[] = [new Choice('System', 'SYSTEM'), new Choice('Light', 'LIGHT'), new Choice('Dark', 'DARK')];

/** Cài đặt ngay trong bàn phím: bàn phím có sandbox riêng, app không ghi được cài đặt vào đó. */
@Component
export struct SettingsPanel {
  @State settings: Settings = keyboardController.currentSettings;
  @State cleared: boolean = false;
  @State palette: Palette = makePalette(keyboardController.board.isDark);
  private readonly fuzzyOptions: FuzzyOption[] = vipi.fuzzyOptions();

  private changed(): void {
    this.settings = keyboardController.currentSettings;
    this.palette = makePalette(keyboardController.board.isDark);
  }

  private value(key: string): boolean {
    const s = this.settings;
    switch (key) {
      case MODERN_TONE:
        return s.modernTone;
      case SPELL_CHECK:
        return s.spellCheck;
      case RESTORE:
        return s.restore;
      case TRADITIONAL:
        return s.traditional;
      case LEARN:
        return s.learn;
      case FULL_WIDTH:
        return s.fullWidth;
      case HAPTICS:
        return s.haptics;
      case AUTO_CAP:
        return s.autoCap;
      case DOUBLE_SPACE:
        return s.doubleSpace;
      case KEY_POPUP:
        return s.keyPopup;
      case SUGGESTIONS:
        return s.suggestions;
      case AUTO_CORRECT:
        return s.autoCorrect;
      case VOICE:
        return s.voice;
      default:
        return false;
    }
  }

  @Builder
  section(title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Bold)
      .fontColor(css(this.palette.primary))
      .margin({ top: 14, bottom: 2 })
      .width('100%')
  }

  @Builder
  toggle(row: ToggleRow) {
    Row() {
      Column() {
        Text(row.title).fontSize(15).fontColor(css(this.palette.text)).width('100%')
        Text(row.detail).fontSize(12).fontColor(css(this.palette.hint)).width('100%')
      }
      .layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.value(row.key) })
        .selectedColor(css(this.palette.primary))
        .margin({ left: 12 })
        .onChange((on: boolean) => {
          if (on !== this.value(row.key)) {
            keyboardController.changeBool(row.key, on);
            this.changed();
          }
        })
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  @Builder
  choices(title: string, list: Choice[], current: () => string, pick: (value: string) => void) {
    Row() {
      Text(title).fontSize(15).fontColor(css(this.palette.text)).layoutWeight(1)
      ForEach(list, (c: Choice) => {
        Text(c.label)
          .fontSize(14)
          .fontColor(css(c.value === current() ? this.palette.onContainer : this.palette.text))
          .backgroundColor(css(c.value === current() ? this.palette.container : this.palette.key))
          .borderRadius(14)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .margin({ left: 6 })
          .onClick(() => {
            pick(c.value);
            this.changed();
          })
      }, (c: Choice) => `${c.value}${c.value === current()}`)
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  @Builder
  content() {
    Column() {
      Row() {
        Text('ViPi Settings').fontSize(16).fontWeight(FontWeight.Medium).fontColor(css(this.palette.text)).layoutWeight(1)
        Text('Done')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(css(this.palette.primary))
          .padding({ left: 16, right: 12, top: 10, bottom: 10 })
          .onClick(() => keyboardController.closeSettings())
      }
      .width('100%')
      .height(44)

      Scroll() {
        Column() {
          this.section('Keyboard')
          ForEach(KEYBOARD, (row: ToggleRow) => {
            this.toggle(row)
          }, (row: ToggleRow) => row.key)
          this.choices('Theme', THEMES, () => this.settings.theme, (v: string) => keyboardController.changeTheme(v))
          this.choices('Large screens', LARGE, () => this.settings.largeLayout, (v: string) => keyboardController.changeLargeLayout(v))

          this.section('Vietnamese')
          ForEach(VIETNAMESE, (row: ToggleRow) => {
            this.toggle(row)
          }, (row: ToggleRow) => row.key)

          this.section('Chinese')
          ForEach(CHINESE, (row: ToggleRow) => {
            this.toggle(row)
          }, (row: ToggleRow) => row.key)
          Text(this.cleared ? 'Learned words cleared' : 'Clear learned words')
            .fontSize(15)
            .fontColor(css(this.cleared ? this.palette.hint : this.palette.primary))
            .width('100%')
            .padding({ top: 10, bottom: 10 })
            .onClick(() => {
              keyboardController.clearLearned();
              this.cleared = true;
            })
          Text('Fuzzy pinyin').fontSize(13).fontColor(css(this.palette.hint)).width('100%')
          Flex({ wrap: FlexWrap.Wrap }) {
            ForEach(this.fuzzyOptions, (o: FuzzyOption) => {
              Text(o.label)
                .fontSize(14)
                .fontColor(css(this.settings.fuzzy.includes(o.id) ? this.palette.onContainer : this.palette.text))
                .backgroundColor(css(this.settings.fuzzy.includes(o.id) ? this.palette.container : this.palette.key))
                .borderRadius(14)
                .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                .margin({ right: 6, top: 6 })
                .onClick(() => {
                  keyboardController.changeFuzzy(o.id, !this.settings.fuzzy.includes(o.id));
                  this.changed();
                })
            }, (o: FuzzyOption) => `${o.id}${this.settings.fuzzy.includes(o.id)}`)
          }
          .width('100%')
        }
        .width('100%')
        .padding({ right: 12, bottom: 16 })
      }
      .width('100%')
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: 640 })
    .padding({ left: 16, right: 4 })
  }

  build() {
    Column() {
      this.content()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(css(this.palette.bg))
  }
}
