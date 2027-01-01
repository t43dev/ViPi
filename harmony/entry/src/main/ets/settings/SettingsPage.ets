import { common, Want } from '@kit.AbilityKit';
import { inputMethod } from '@kit.IMEKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { logError } from '../common/Engine';
import { loadSettings, saveBool, PRIVACY_ACCEPTED } from '../common/Prefs';

const RED = '#C8102E';
const PRIVACY_URL = 'https://vipi.t43.app/privacy';

/** Hướng dẫn bật bàn phím. Cài đặt gõ nằm trong bàn phím (SettingsPanel). Giao diện tiếng Anh. */
@Entry
@Component
struct SettingsPage {
  @State privacyAccepted: boolean = true;
  @State status: string = '';
  @State tryText: string = '';
  private ctx: common.UIAbilityContext = AppStorage.get<common.UIAbilityContext>('abilityContext') as common.UIAbilityContext;

  aboutToAppear(): void {
    this.privacyAccepted = loadSettings(this.ctx).privacyAccepted;
    this.refresh();
  }

  onPageShow(): void {
    this.refresh();
  }

  private refresh(): void {
    this.refreshStatus().catch(() => {
      this.status = 'Open Settings and search for "keyboard" to turn on ViPi.';
    });
  }

  private async refreshStatus(): Promise<void> {
    const current = inputMethod.getCurrentInputMethod();
    if (current !== undefined && current.name === this.ctx.applicationInfo.name) {
      this.status = 'ViPi is your keyboard.';
      return;
    }
    const state = await inputMethod.getSetting().getInputMethodState();
    this.status = state === inputMethod.EnabledState.DISABLED ?
      '1. Open Settings and search for "keyboard". 2. Turn on ViPi. 3. Come back and tap Switch to ViPi.' :
      'ViPi is on. Switch to it to start typing.';
  }

  private switchToViPi(): void {
    try {
      const list = inputMethod.getSetting().getInputMethodsSync(true);
      const ours = list.find((m: inputMethod.InputMethodProperty) => m.name === this.ctx.applicationInfo.name);
      if (ours === undefined) {
        this.status = 'Turn on ViPi first: open Settings and search for "keyboard".';
        return;
      }
      inputMethod.switchInputMethod(ours).then(() => this.refresh()).catch((e: BusinessError) => {
        logError(`switch: ${e.code} ${e.message}`);
        this.status = 'Tap the text box below, then pick ViPi with the keyboard button.';
      });
    } catch (e) {
      this.status = 'Tap the text box below, then pick ViPi with the keyboard button.';
    }
  }

  private openUrl(uri: string): void {
    const want: Want = {
      action: 'ohos.want.action.viewData',
      entities: ['entity.system.browsable'],
      uri: uri
    };
    this.ctx.startAbility(want).catch((e: BusinessError) => logError(`browser: ${e.code} ${e.message}`));
  }

  private acceptPrivacy(): void {
    saveBool(this.ctx, PRIVACY_ACCEPTED, true);
    this.privacyAccepted = true;
  }

  /** Không đồng ý: đóng app, lần mở sau hỏi lại. */
  private declinePrivacy(): void {
    this.ctx.terminateSelf().catch((e: BusinessError) => logError(`exit: ${e.code} ${e.message}`));
  }

  /** Hộp thoại chính sách quyền riêng tư, hiện lần mở đầu tiên cho tới khi người dùng đồng ý. */
  @Builder
  privacyDialog() {
    Column() {
      Column() {
        Text('Welcome to ViPi').fontSize(20).fontWeight(FontWeight.Bold).width('100%')
        Text('Before you start, please read the ViPi Privacy Policy. ViPi turns your keystrokes into text on ' +
          'this device. It does not collect your typing or send it anywhere, and it has no internet access. ' +
          'Words you pick while typing Chinese are learned and stored only on this device. Voice typing uses the ' +
          'microphone only after you tap its key, and turns your voice into text on this device. Key presses can ' +
          'vibrate; you can turn that off in the keyboard.')
          .fontSize(15)
          .margin({ top: 12 })
          .width('100%')
        Text('Read the Privacy Policy')
          .fontSize(15)
          .fontColor(RED)
          .decoration({ type: TextDecorationType.Underline })
          .margin({ top: 12 })
          .width('100%')
          .onClick(() => this.openUrl(PRIVACY_URL))
        Text('Tap Agree to accept the Privacy Policy and continue.')
          .fontSize(13)
          .opacity(0.75)
          .margin({ top: 12 })
          .width('100%')
        Row() {
          Button('Disagree')
            .type(ButtonType.Capsule)
            .backgroundColor(Color.Transparent)
            .fontColor(RED)
            .layoutWeight(1)
            .onClick(() => this.declinePrivacy())
          Button('Agree')
            .type(ButtonType.Capsule)
            .backgroundColor(RED)
            .fontColor(Color.White)
            .layoutWeight(1)
            .margin({ left: 12 })
            .onClick(() => this.acceptPrivacy())
        }
        .width('100%')
        .margin({ top: 20 })
      }
      .padding(24)
      .borderRadius(24)
      .backgroundColor($r('sys.color.ohos_id_color_dialog_bg'))
      .width('88%')
      .constraintSize({ maxWidth: 480 })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#99000000')
    .onClick(() => {
      // chặn chạm xuyên xuống trang cài đặt
    })
  }

  @Builder
  section(title: string) {
    Text(title)
      .fontSize(14)
      .fontWeight(FontWeight.Bold)
      .fontColor(RED)
      .margin({ top: 26, bottom: 4 })
      .width('100%')
  }

  @Builder
  note(s: string) {
    Text(s)
      .fontSize(14)
      .opacity(0.75)
      .width('100%')
  }

  @Builder
  button(label: string, action: () => void) {
    Button(label)
      .type(ButtonType.Capsule)
      .backgroundColor(RED)
      .fontColor(Color.White)
      .margin({ top: 8 })
      .onClick(action)
  }

  build() {
    Stack() {
      Scroll() {
        Column() {
          Text('ViPi').fontSize(30).fontWeight(FontWeight.Bold).width('100%')
          this.note('Vietnamese Telex and Chinese Pinyin on one keyboard.')

          this.section('Set up')
          this.note(this.status)
          this.button('Switch to ViPi', () => this.switchToViPi())
          TextArea({ placeholder: 'Try it here', text: this.tryText })
            .onChange((v: string) => {
              this.tryText = v;
            })
            .height(80)
            .margin({ top: 8 })

          this.section('How it works')
          this.note('Vietnamese and English are one keyboard: ViPi tells them apart as you type, so treen becomes trên and server stays server. Tap the globe key to switch to Chinese and back. Hold a key on the top row for its number. Word lists from Vikey.')

          this.section('Settings')
          this.note('Hold the globe key on the keyboard and choose ViPi Settings.')

          this.section('Voice typing and vibration')
          this.note('HarmonyOS keeps the microphone and vibration from a keyboard in basic mode. To use them, turn on full experience mode for ViPi where you turned it on in Settings, then tap the microphone above the keys and speak. Your voice becomes text on this device; it is not saved or sent anywhere.')

          this.section('About')
          this.note('ViPi is free software under GPL-3.0. Typing stays on this device.')
          this.button('Privacy Policy', () => this.openUrl(PRIVACY_URL))
          this.button('Source code on GitHub', () => this.openUrl('https://github.com/t43dev/ViPi'))
        }
        .padding({ left: 20, right: 20, top: 28, bottom: 28 })
        .width('100%')
      }
      .width('100%')
      .height('100%')
      .align(Alignment.Top)

      if (!this.privacyAccepted) {
        this.privacyDialog()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('sys.color.ohos_id_color_background'))
  }
}
