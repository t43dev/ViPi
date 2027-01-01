# Building ViPi from source

macOS 13+, Xcode and Rust:

```sh
cd core && cargo test --release      # the input engine (also runs on Linux)
VERSION=0.1.0 scripts/build-app.sh   # → build/ViPi.app + build/ViPi-0.1.0.zip (ad-hoc signed)
```

The Mac app is AppKit and SwiftUI in `Sources/ViPi`; the typing engine is the shared Rust core below. `scripts/apple-core.sh mac` (called by `build-app.sh`) builds it as `Sources/ViPiCore.xcframework` and generates its Swift bindings in `Sources/ViPiCore/`; neither is in git, and `swift build` alone needs them first. `InputController` turns key events into `ViPiComposer.handleKey` calls and posts what the core answers.

With `SIGN_IDENTITY="Developer ID Application: …"` the script signs with the hardened runtime and makes `build/ViPi-x.y.z.dmg`; with `NOTARY_KEY`/`NOTARY_KEY_ID`/`NOTARY_ISSUER` (App Store Connect API key) it also notarizes and staples the DMG. `scripts/mac-release.sh <version>` does all of this on a build Mac and attaches the DMG to the GitHub release `v<version>`.

`open -n /Applications/ViPi.app --args --selftest <words.txt> <out.txt> [gapMs] [holdMs]` types every line of `words.txt` (`keys<TAB>expected text`; `@` clicks the mouse, `⌫` is Backspace) through the running ViPi with overlapping key presses and reports any that comes out wrong.

CI (`.github/workflows/build.yml`) runs the tests and uploads an unsigned build as an artifact.

The Pinyin dictionary `Resources/pinyin.tsv` is generated from [rime-ice](https://github.com/iDvel/rime-ice) by `scripts/build_pinyin_dict.py`.
The word bigram model `Resources/bigram.bin` is built from [libpinyin](https://github.com/libpinyin/libpinyin)'s `interpolation2.text` by `scripts/make-bigram.py` (see the script header for the download).
The Simplified→Traditional table `Resources/s2t.tsv` is `STCharacters.txt` + `STPhrases.txt` from [OpenCC](https://github.com/BYVoid/OpenCC), first variant of each entry, one `simplified<TAB>traditional` line each.

The app does not read the `.tsv` files. `python3 -I scripts/build-tables.py` turns `pinyin.tsv` and `s2t.tsv` into `pinyin-words.bin`, `pinyin-abbrev.bin` and `s2t.bin`, which ViPi maps into memory and searches in place (format: [data-format.md](data-format.md)). Run it after changing either `.tsv` and commit the `.bin` files with it.

## Shared Rust core

`core/` is the input engine in Rust (crate `vipi-core`) for every ViPi platform: Telex, Pinyin, the Vietnamese/English auto switch, text shortcuts, and `Composer`, which handles each key per mode and tells the platform what to delete, insert or let through. It reads the same `Resources/` files.

```sh
cd core && cargo test --release      # engine, Composer and golden tests
```

`core/tests/golden/` holds the engine's answers for about 200,000 inputs (every syllable, English words, random keys, Pinyin sentences, selections, learning, Traditional output). They were first written by the Swift engines the Mac app used until 0.5.9. After a deliberate rule change, `VIPI_GOLDEN_WRITE=1 cargo test --release --test golden -- --nocapture` prints how many answers changed, with examples, and rewrites the files; check that only the intended ones did.

`core/src/suggest/` is the word suggestion bar, slip correction and sentence-aware key picking of the iOS, Android and HarmonyOS keyboards, from Vikey: the model readers (`lm.rs`, `nn.rs`; matrix products use Accelerate on Apple devices and plain loops elsewhere), the tap model (`tap.rs`), the keep lists (`keep.rs`, `Resources/keep-words*.txt`) and ViPi's rules (`suggester.rs`). Through uniffi it is `ViPiSuggest`, a second object next to `ViPiComposer` with its own lock. Its four model files (65 MB) are not in git: `scripts/suggest-models.sh [dir]` downloads them from Vikey at a pinned commit into `build/suggest` (default) and checks their SHA-256. `core/tests/suggest.rs` checks the recorded answers in `core/tests/golden/suggest.txt.gz` (first written by the Swift code the iOS keyboard used until 0.1.3) when the files are in `VIPI_SUGGEST_MODELS` or `build/suggest`, and skips those tests otherwise; `VIPI_GOLDEN_WRITE=1` rewrites the lines a deliberate change moved. Timings and a simulation of scattered touches that measures the slip correction: `cargo test --release --test suggest -- --ignored --nocapture`.

Swift and Kotlin bindings come from [uniffi](https://mozilla.github.io/uniffi-rs/) (feature `uniffi`). Generate them from an unstripped build:

```sh
cargo build --features uniffi
cargo run --features bindgen --bin uniffi-bindgen -- generate --library target/debug/libvipi_core.so --language kotlin --out-dir <dir>
ANDROID_NDK_HOME=<ndk> cargo ndk -t arm64-v8a -t x86_64 -o <jniLibs> build --release --features uniffi
```

## Android

`android/` is the Android keyboard (`InputMethodService`) on top of the Rust core. Gradle builds the core for arm64-v8a, armeabi-v7a and x86_64 with `cargo ndk`, generates the Kotlin bindings with uniffi and copies the data files from `Resources/` into the APK, so it needs Rust with those Android targets, `cargo-ndk` and the NDK named in `app/build.gradle.kts`. Set `sdk.dir` in `android/local.properties`.

```sh
cd android && ./gradlew assembleDebug    # → app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell ime enable dev.t43.vipi/.ViPiInputMethod && adb shell ime set dev.t43.vipi/.ViPiInputMethod
```

On first launch the data files are copied from the APK to the app's files directory, where the core maps them into memory. The word suggestion models (`SuggestEN.bin`, `SuggestNN.bin`, `SuggestVI.bin`, `SuggestVINN.bin`, 65 MB) are packaged too, from `build/suggest` (or `VIPI_SUGGEST_MODELS`) with the keep lists from `Resources/`: run `scripts/suggest-models.sh` once, the build stops with that hint when they are missing. They add 53 MB to the APK. `ViPiSuggest` maps real files, so `SuggestData.kt` copies them to `files/suggest-<versionCode>/` on a background thread the first time the keyboard window shows (temporary files renamed into place, a `.complete` marker last, older `suggest-*` copies removed; 65 MB on the device, about 0.3 s on the emulator) and only then creates `ViPiSuggest`; until then, or if the copy fails, the keyboard works without suggestions. The same thread warms the models after each show (`warm_one`, the keyboard's language first) and the keyboard cools them down when it hides. `ViPiInputMethod` drives it like the iOS keyboard: each typed letter goes to `letter` with its touch point (NaN from a hardware keyboard), `update` runs from a message posted to the main looper after the key's text is in the field (fast keys coalesce) with one `getTextBeforeCursor` (whole field up to 600 characters; in a longer field it starts at the first sentence start in the last 400 characters, so the core's network keeps reading on from where it was and re-reads only once per sentence), the slip correction is decided before the core handles a space or punctuation key, and `KeyboardView` asks `touch_pick` at touch-down on the phone's letter keys. A hardware keyboard goes through the same path as the on-screen keys, so `adb shell input text "tieengs%sVieetj%s"` types into the focused field; debug builds log every key's screen position under the logcat tag `ViPiKeys` for `adb shell input tap`.

`KeyboardView.kt` draws the whole keyboard on a canvas, following the Material 3 design (colours and sizes in dp from the design spec). The unpressed keys are recorded once into a `RenderNode`; each frame only adds the pressed keys, the key popup and the suggestion bar. The view is 124 dp taller than the keyboard (96 dp on short screens such as a phone in landscape, where the keys are smaller too): that transparent strip on top is where the globe key menu opens. `ViPiInputMethod.onComputeInsets` keeps apps laid out against the real keyboard top and passes touches on the strip through to the app unless the menu is open. On screens at least 600 dp wide the keyboard is split around the fold (or one wide block, or a floating card, per the setting); the floating card fills the IME window with a transparent view, so apps keep their full size and only the card takes touches. Emulator tests are in `android/test/emu/`; besides typing they check the suggestion bar, the slip correction and its undo, the touch areas in English and Vietnamese (with off-centre taps placed from the key rectangles the debug dump reports) and both switches.

## iPhone and iPad

`ios/` is the iOS/iPadOS app (iOS 26+, Liquid Glass): a SwiftUI settings app and a keyboard extension in UIKit that draws its keys with Core Graphics, like the Android `KeyboardView`. Both use the Rust core through uniffi; the dictionaries are bundled in the keyboard and read with mmap, so they stay out of the keyboard's memory limit.

```
scripts/ios-dev.sh            # from the dev machine: copy the tree to a Mac (MAC in .env) and build there
scripts/ios-build.sh [--core] # on the Mac: Rust core if needed, xcodegen, simulator build
scripts/apple-core.sh ios     # on the Mac: ios/Core/ViPiCore.xcframework + ViPiCoreFFI.swift
scripts/ios-type.sh "<taps>" [simulator] [name]  # on the Mac: type with ViPi in the simulator, print the text, take a screenshot
```

TestFlight builds come from the committed `HEAD`, signed on the Mac with the team's Apple Distribution certificate:

```
scripts/ios-profiles.sh    # App Store profiles for dev.t43.vipi and dev.t43.vipi.keyboard (again after any App ID change)
scripts/ios-testflight.sh  # archive, sign, upload, wait for App Store Connect to process the build
```

Both read the signing files through `APPLE_ENV` in `.env`; the team ID is passed in at build time and is not in the repo. The App Group `group.dev.t43.vipi` and the App Store Connect app record cannot be made through the API: create them on developer.apple.com and appstoreconnect.apple.com first.

`ios-type.sh` runs `ios/ViPiUITests`: the first run on a simulator turns ViPi on in Settings, then each run taps the given screen points (in points; `w` waits a second, `p:x,y,s` holds, `2:x,y` double-taps, `d:x1,y1,x2,y2` drags) in the app's "Try it here" field. `SET="<switch label>=1"` sets a switch in the app first, which checks that settings reach the keyboard through the App Group. The keys are drawn, not views, so the taps are coordinates; on an iPhone 18 Pro in portrait with the suggestion bar the key centres are at y 615, 669 and 723 (letter rows) and 777 (bottom row), the bar at 570, and letter key i of a row at x = 3.7 + 39.46 × (i + 0.5) (row 2 starts half a key in, row 3 one and a half). `FIELD=search` gives the trial field a Search key (one line; Enter closes the keyboard).

The iOS keyboard gets its word suggestions, slip correction and sentence-aware key areas from the core's `ViPiSuggest`. Its four model files (65 MB) are not in git: `scripts/ios-models.sh` (`scripts/suggest-models.sh ios/Suggest`) downloads them from Vikey at a pinned commit into `ios/Suggest/` and checks their SHA-256; `ios-build.sh`, `ios-type.sh`, `ios-demo.sh` and `ios-testflight.sh` call it. They and the keep lists sit in the keyboard's bundle; the core maps them into memory after the keyboard has appeared, never while opening.

Voice typing (iOS, off by default) runs entirely inside the keyboard. iOS refuses `AVAudioEngine` in a keyboard, so `MicCapture` records with `getUserMedia` in a hidden `WKWebView`; WebKit captures in its own process, which needs Full Access and the microphone permission asked for in the app. The page is an inline string on a `.invalid` origin and loads nothing. `Dictation` sends the samples to `ViPiSpeech` (`core/src/speech.rs`, crate feature `speech`, engine in `core/vendor/tinyasr`) on its own queue, and the controller types the text as it comes. Vietnamese · English mode uses `vi.tzf`, Chinese mode `zh.tzf` (`scripts/speech-models.sh`, pinned revision, SHA-256 checked, 93 MB unpacked). The page asks for the raw microphone: on an iPhone Air (iOS 27.3.1), 16 pairs of sentences played from a loudspeaker, some over noise, gave 2 takes with extra mistakes raw and 6 with Apple's echo cancellation and noise suppression, which also took about 0.3 s longer to start. The raw microphone is very quiet (peaks of -40 to -55 dBFS with a voice about a metre away) and the recognizer hears quiet speech badly, so `speech.rs` first brings the loudest sound of the last few seconds up to full level; on clips made as quiet as the phone's that took wrong words from 33-45% to 24-27%. Vietnamese sessions are biased towards the English loan words in `core/src/speech-words.txt` (one per line, built in): 24 office sentences mixed with English, read by a synthetic voice, went from 14.0% to 7.9% wrong words while 120 plain Vietnamese FLEURS sentences stayed at 5.3-5.5%. Leave out words that are also Vietnamese syllables (`tab`, `AI`). Local changes to the engine are listed in `core/vendor/tinyasr/README.md`. Apple does not promise that WebKit can record in a keyboard: test it on a phone with every new iOS (`DEVICE=<udid> scripts/ios-demo.sh build`, then `scripts/ios-demo.sh Voice <wav>:<seconds> ...`; the Mac plays the files next to the phone; `VoiceCases` covers a key press while speaking, continuing mid-sentence, silence, leaving the app, another app, landscape and no Full Access).

A keyboard may use about 177 MB (iPhone 16, iOS 27). The recognizer needs about 60-80 MB while listening and 110-120 MB at its peak, but only because `core/src/pages.rs` maps buffers of 64 KB and more directly: the system allocator kept freed buffers and grew past 300 MB. `Dictation` refuses to start with less than 130 MB free, stops by itself below 24 MB, and logs both numbers (on the iPhone Air: 157-160 MB free before, never under 82 MB while listening; subsystem `dev.t43.vipi.keyboard`, category `voice`).

`VIPI_SPEECH_MODELS=<dir> cargo test --release --features speech --test speech` tests it (skipped without the models); the ignored `accuracy` test scores a folder of clips. A debug build of the keyboard plays the audio file named by the App Group setting `voiceTestClip` in place of the microphone.

Android has the same voice typing (`Dictation.kt`): `AudioRecord` with the `VOICE_RECOGNITION` source on one thread, `ViPiSpeech` on another, the open words as composing text. `SpeechData.kt` copies a language's model (`scripts/speech-models.sh`, packaged from `build/speech`) to `files/speech-<versionCode>/` the first time it is used. A keyboard cannot ask for a permission, so the first tap opens `MicrophoneActivity`, which only shows Android's question and closes. 64-bit phones only; the 32-bit ARM library needs `+neon` to build. Four threads instead of two: on a Snapdragon 888 the recognizer works for 60-75% of the time someone speaks and keeps up, and on its four small cores alone it falls at most 1.4 s behind.

HarmonyOS has it too: see `harmony/README.md`.

`ios/project.yml` is the XcodeGen spec; the `.xcodeproj`, Info.plists, entitlements and `ios/Core/` are generated and not in git. The keyboard works fully without Full Access; Full Access only enables vibration and voice typing. Settings go from the app to the keyboard through the App Group `group.dev.t43.vipi`, which the keyboard can only read.

## Website

`site/` is the static page served at [vipi.t43.app](https://vipi.t43.app) (Cloudflare Pages project `vipi`). `scripts/site.sh` assembles `build/site` from it, the README screenshots, the syllable list and a cut-down Pinyin dictionary (`scripts/site-pinyin.py`); `scripts/site.sh deploy` also uploads it, using `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` from `.env`. The typing demo in `site/app.js` ports the Telex rules of `core/src/telex.rs`; keep them in step when the engine changes.
