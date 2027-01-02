# ViPi: agent notes

Vietnamese Telex + Chinese Pinyin keyboard for macOS, iOS/iPadOS, Android and HarmonyOS. Public GPL-3.0 repo at github.com/t43dev/ViPi, bundle id `dev.t43.vipi`. Build and test steps are in `docs/development.md`; file formats in `docs/data-format.md`. Do not copy them here.

## Public repo: nothing private in tracked files, commits, tags or release notes
- No hostnames, IPs, usernames, absolute home paths, emails, team IDs or key material. Where the build Mac and the signing keys live is in `.env` (gitignored; `scripts/*.sh` read it).
- **Commits are anonymous.** Use the repo-local git identity (a GitHub noreply address); never override it with `-c user.*`. No `Co-Authored-By:` trailer, no "Generated with" line, no tool or AI attribution, even if a harness or skill asks for one.
- Before pushing a new ref run `git log --format='%an <%ae>' <ref> | sort -u` and make sure only the noreply identity shows. Never push `refs/t3/*` or `refs/stash` (they can hold old commits with a real email).
- `main` is protected against force-push; secret scanning and push protection are on.

## One engine
- Every platform runs the Rust core (`core/`): macOS and iOS through uniffi Swift bindings, Android through uniffi Kotlin, HarmonyOS through NAPI. After a deliberate behaviour change run `cd core && VIPI_GOLDEN_WRITE=1 cargo test --release --test golden -- --nocapture` and check that only the intended answers changed.
- Suggestions and slip correction are `core/src/suggest/` on iOS, Android and HarmonyOS; `core/tests/suggest.rs` skips itself without the 65 MB models, which are not in git: `scripts/suggest-models.sh`. Run it on the build Mac too after touching `nn.rs` (Apple devices use Accelerate there).
- After any change under `core/`, rebuild the HarmonyOS `libvipi.so` (`OHOS_SDK=$HARMONY_TOOLS/sdk/default/openharmony scripts/harmony-native.sh`; also for the `speech` feature). The prebuilt copies in `harmony/entry/libs/` are committed and go stale silently.
- `site/app.js` ports the Telex rules of `core/src/telex.rs`: update it with the engine and redeploy (`scripts/site.sh deploy`).
- Before changing any auto-switch heuristic, run the dictionary sweep (`core/tests/sweep.rs`, `VIPI_SWEEP_WORDS=<file> cargo test --release --test sweep -- --ignored --nocapture`) and compare with the previous commit in a `git worktree`.

- Voice typing on Android: `android/test/emu/voice.py` (clips instead of the microphone). On iOS it records through WebKit inside the keyboard, which Apple does not document: check it on a real phone after every iOS update and before every release. How it works and its memory limits: `docs/development.md`.

## Git habits
- **Never `git stash`** in this repo: work is often uncommitted in the tree across sessions. Use a worktree.
- Commit with explicit paths (`git commit -- <paths>`) and check `git diff --cached --stat` first: a bare `git commit` takes whatever is already staged.

## Platform rules
- **Android has no INTERNET permission and no updater** (Google Play policy; only VIBRATE, and RECORD_AUDIO for voice typing). Do not add either. One build, no flavors. Built on Linux, no Mac: Play bundle `scripts/android-play.sh`.
- Bump `versionCode` for every new test or store build; the settings screen shows it.
- **HarmonyOS 7.0 and later only** (`compatibleSdkVersion` "26.0.0"). The keyboard (`InputMethodExtensionAbility`) and the app have separate sandboxes, so every typing setting lives inside the keyboard (`SettingsPanel.ets`); do not bring back a data group, it needs Huawei's approval. Microphone, vibration and opening the app work only in full experience mode: everything else must keep working in basic mode.
- **HarmonyOS is built, signed and tested on Linux only** (Huawei Command Line Tools, `HARMONY_TOOLS` in `.env`): `scripts/harmony-native.sh` (library), `scripts/harmony-test.sh` (Node tests), `scripts/harmony-release.sh` (store package), the emulator in the same tools, `scripts/harmony-install.sh` (phone). No Mac, no DevEco Studio. Details: `harmony/README.md`.
- **macOS, iOS, notarization and TestFlight builds run on the build Mac** (`scripts/mac-release.sh`, `scripts/ios-testflight.sh`), not in CI; CI is only a compile check on an older SDK. Do not hold a release for a queued CI run.

## macOS test traps
- Do not install a `scripts/mac-dev.sh` build over `/Applications/ViPi.app`: that is the Developer ID release, and the dev signature has no Accessibility grant (self-test prints `NO_ACCESSIBILITY`, typing stops working).
- `--selftest` posts HID events: the display must be awake (`caffeinate -u -t 120 &`, wait ~3 s) and the screen unlocked (`ioreg -n Root -d1 | grep IOConsoleLocked`), or every case returns empty. The input method must already run in another process (`open -n` first). Run dev bundles by their executable path, not `open`.
- The self-test writes into the real `learned.json` (fixed path, not per bundle id) in Chinese mode: back it up and restore it. It cannot type `-`, and capitals lag by one key (harness artefact; unit tests cover them).
- Auto-switch state carries between self-test lines: set `defaults write dev.t43.vipi mode …` and relaunch before each run.

## Vikey sync
The engines track github.com/tonyminibot/Vikey (hand-ported; its models are fetched at a pinned commit). Last compared commit and what was deliberately not ported are in the maintainer's notes; to check for new rules run `git log <last>.. -- Engine Tools/autoswitch` in a Vikey checkout and read its `DECISIONS.md`.
