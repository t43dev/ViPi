# ViPi for HarmonyOS

Vietnamese Telex, English and Chinese Pinyin on one keyboard, for HarmonyOS 7.0 (API 26) and later.
Same Rust engine as the Android, iOS and macOS versions; the keyboard is drawn on a Canvas with the same layout and
colours as Android.

Status: 0.2.1 passes the tests below and runs on the HarmonyOS 7.0 emulator with the Mate X8 screens (typing, suggestions,
correction, settings, folding in the middle of a word, microphone permission, in basic and full experience mode).
**Not yet confirmed on a real phone:** speech into the microphone and vibration, which the emulator does not have.

## Settings, suggestions, voice

- The keyboard and the app have separate sandboxes, and sharing files between them needs a data group approved by
  Huawei. So every typing setting is inside the keyboard: hold the globe key → ViPi Settings (`SettingsPanel`). The app only shows
  how to turn ViPi on, a field to try it and the privacy policy.
- Word suggestions, slip correction and sentence-aware key areas come from `core/src/suggest/`, as on Android.
  Needs the models in `build/suggest` (`scripts/suggest-models.sh`).
- Voice typing (`Dictation.ets`, `native/src/voice.rs`) uses the core's recognizer with the models in `build/speech`
  (`scripts/speech-models.sh`). The sound goes from `AudioCapturer` to a Rust thread; the keyboard asks for the text
  every 80 ms.
- HarmonyOS lets a keyboard record, vibrate or open its app only in **full experience mode**, which the user turns on
  for ViPi in the system settings. In basic mode (the default) typing and suggestions work, and tapping the microphone
  says what to turn on. A keyboard cannot ask for a permission: the first tap opens `EntryAbility`, which shows the
  system question and closes.
- The models make the package about 185 MB. A model is copied out of the package the first time it is used, on a
  background thread, into `<folder>-<versionCode>/`.

## Layout

| Path | What |
|---|---|
| `native/` | NAPI bridge from `core/` to ArkTS (`libvipi.so`, Rust + ohos-rs) |
| `entry/libs/<abi>/libvipi.so` | prebuilt bridge, so DevEco Studio needs no Rust toolchain |
| `entry/src/main/ets/ime/` | the keyboard: `InputMethodService` → `KeyboardController` (text field, engine) → `Board` (layout, touch, drawing) → `KeyboardPage` (two Canvas layers); `SettingsPanel`, `Dictation` |
| `entry/src/main/ets/settings/` | the app: set-up steps, try field, privacy, microphone question |
| `entry/src/main/ets/common/` | engine loading (data copied from `rawfile/vipi` to `filesDir/res-<versionCode>/` on first run), preferences |
| `entry/hvigorfile.ts` | copies the engine data and the models into `rawfile/{vipi,suggest,speech}` on every build |
| `test/` | runs `KeyboardController` and `Board` in Node with the real Rust core and a fake text field |

## Run on a phone

1. Run `scripts/suggest-models.sh` and `scripts/speech-models.sh` once, then open `harmony/` in DevEco Studio 26.0.1 or later.
2. File → Project Structure → Signing Configs → sign in and tick **Automatically generate signature**.
3. Connect the phone (developer mode, USB debugging) and press Run.
4. On the phone: Settings → search for "keyboard" → turn on ViPi, then switch to it
   (or `hdc shell ime -e dev.t43.vipi` and `hdc shell ime -s dev.t43.vipi`).

## Foldables (tuned for Huawei Pura X Max)

- Cover screen (~389 × 569 vp): phone layout with compact 42 vp keys, so the app keeps more than half the screen.
- Inner screen unfolded (~795 × 562 vp): split keyboard, 64 vp keys, one half on each side of the hinge;
  the keyboard's settings → "Wide" puts one block in the middle instead.
- Huawei Mate X8: cover ~362 × 782 vp, phone layout; inner ~749 × 776 vp, split with a number row.
- Folding or unfolding resizes the keyboard (display `change` and `foldStatusChange`); the word being typed is kept.

## Install from Linux (no DevEco)

DevEco Studio only exists for Windows and macOS. From Linux, sign with an AppGallery Connect debug certificate:

1. `scripts/harmony-install.sh udid` with the phone plugged in (developer mode, USB debugging): register the UDID
   in AppGallery Connect → Certificates, App IDs and Profiles → Devices.
2. Create a debug certificate from the CSR of the key in `HARMONY_KEYSTORE`, an app ID for `dev.t43.vipi` and a
   debug profile (that certificate + that device). Put the paths in `.env` as `HARMONY_CERT` and `HARMONY_PROFILE`.
3. `scripts/harmony-build.sh` then `scripts/harmony-install.sh`: signs, installs, enables and switches to ViPi.

## Release package on Linux (no DevEco)

`scripts/harmony-release.sh` builds and signs the `.app` for AppGallery with Huawei's Command Line Tools for Linux
(26.0.1 or later, they contain the HarmonyOS SDK; the download needs a Huawei account) and Java 21. In `.env`:

- `HARMONY_TOOLS`: the unpacked `command-line-tools` folder.
- `HARMONY_SIGN_TOOLS`: a folder with `hap-sign-tool.jar` and `app_packing_tool.jar` from the public OpenHarmony SDK.
- `HARMONY_KEYSTORE`, `HARMONY_KEYSTORE_PASSWORD`, `HARMONY_KEY_ALIAS`, `HARMONY_RELEASE_CERT`,
  `HARMONY_RELEASE_PROFILE`, or `HARMONY_SIGNING_ENV` naming a file that sets them.

The build runs in a bubblewrap sandbox that cannot see the signing keys; it has network access only the first time, when
hvigor fetches pnpm. Signing happens outside it. The result is in `/var/tmp/vipi-harmony-release/dist`
(`HARMONY_RELEASE_DIR`). The Mac script `scripts/harmony-release-mac.sh` does the same with DevEco Studio.

The same tools contain the emulator, also without a window: `emulator/Emulator -help`. It installs the unsigned HAP from
the release build with `hdc install`; `hdc shell ime -e dev.t43.vipi [-f]` turns the keyboard on in basic or full
experience mode.

## Build and test on Linux (no DevEco)

```sh
# Rust bridge → entry/libs (needs the OpenHarmony SDK and rustup targets *-unknown-linux-ohos)
OHOS_SDK=<sdk>/linux/<api> scripts/harmony-native.sh
# ArkTS compile check of an unsigned HAP against the public OpenHarmony SDK of the same API level
OHOS_SDK_ROOT=<sdk>/linux HVIGOR_NODE_MODULES=<dir>/node_modules scripts/harmony-build.sh
# keyboard logic with the real engine; `render` also draws the keyboard into test/out/*.png; VIPI_CLIP=<wav> adds voice
scripts/harmony-test.sh render
```

The SDK is `ohos-sdk-windows_linux-public.tar.gz` from the OpenHarmony release mirror, for the
same API version as `harmony/build-profile.json5`; hvigor is `@ohos/hvigor` and `@ohos/hvigor-ohos-plugin` from
`https://repo.harmonyos.com/npm/`. From API 26 hvigor wants the SDK folder named by version (`26.0.0`, not `26`).

## Not in this version

The floating keyboard, clipboard history
(the clipboard button pastes), the immersive keyboard style, and the transparent strip above the keys:
the globe menu is drawn over the keys instead.
