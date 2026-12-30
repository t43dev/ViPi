# tinyasr (vendored)

Speech recognition library by Dmytro Karaush, Apache-2.0 (see `LICENSE`): https://github.com/dkaraush/tinyasr

Copy of `src/` at commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84` (2026-12-29). Local changes: the C API (`src/ffi.rs`, `src/lid/ffi.rs` and their `mod` lines) is left out, and `Cargo.toml` is reduced to what ViPi needs. It is vendored because the upstream repository carries every model in git (2.7 GB).

The models are not in git: `scripts/speech-models.sh` downloads them at a pinned revision. They were trained mainly on YODAS (CC BY 3.0); voice activity detection is Silero VAD (MIT).

To update: copy `src/` again at a newer commit, drop the two `ffi.rs` files, run `cargo test --features speech` with the models present.
