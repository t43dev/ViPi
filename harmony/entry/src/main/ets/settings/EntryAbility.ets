import { abilityAccessCtrl, AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { logError } from '../common/Engine';

/** App ViPi: hướng dẫn bật bàn phím, và nơi xin quyền micro (bàn phím không tự hiện được hộp hỏi quyền). */
export default class EntryAbility extends UIAbility {
  private microphone: boolean = false;

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    AppStorage.setOrCreate('abilityContext', this.context);
    this.microphone = want.parameters?.microphone === true;
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    if (want.parameters?.microphone === true) {
      this.askForMicrophone(false);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('settings/SettingsPage', (err) => {
      if (err.code) {
        logError(`settings page: ${err.code} ${err.message}`);
      }
      if (this.microphone) {
        this.askForMicrophone(true);
      }
    });
  }

  /** `leave`: app chỉ được mở để hỏi quyền, xong thì trả người dùng về app đang gõ. */
  private askForMicrophone(leave: boolean): void {
    this.microphone = false;
    abilityAccessCtrl.createAtManager().requestPermissionsFromUser(this.context, ['ohos.permission.MICROPHONE'])
      .then(async (result) => {
        if (result.authResults[0] !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
          await abilityAccessCtrl.createAtManager().requestPermissionOnSetting(this.context, ['ohos.permission.MICROPHONE']);
        }
        if (leave) {
          await this.context.terminateSelf();
        }
      })
      .catch((e: BusinessError) => logError(`microphone: ${e.code} ${e.message}`));
  }
}
