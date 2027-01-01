# tinyasr (vendored)

Speech recognition library by Dmytro Karaush, Apache-2.0 (see `LICENSE`): https://github.com/dkaraush/tinyasr

Copy of `src/` at commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84` (2026-12-29). Local changes: the C API (`src/ffi.rs`, `src/lid/ffi.rs` and their `mod` lines) is left out, and `Cargo.toml` is reduced to what ViPi needs.

On top of that commit, with upstream pull requests not yet released there: #162/#170 (live text leaves out frames of an unfinished chunk), #169 (decoder start context), #132 (first word after a cut), #133 (no stream flush at the end), #98 (Mandarin live text after a commit), #83 (phrases spelled in the model's own tokens), #158 (phrases with a beam of 1) and the 1024-phrase limit of #157. ViPi's own change in `src/session.rs`: `finish` decodes the open sentence again only when speech came after the last pass, and always closes it with a full stop (upstream asks the end-of-turn head, a second full pass); the wait after Stop is then close to nothing.

It is vendored because the upstream repository carries every model in git (2.7 GB).

The models are not in git: `scripts/speech-models.sh` downloads them at a pinned revision. They were trained mainly on YODAS (CC BY 3.0); voice activity detection is Silero VAD (MIT).

To update: copy `src/` again at a newer commit, apply what is above and not merged yet, drop the two `ffi.rs` files, run `cargo test --features speech` with the models present.
