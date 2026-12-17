# Veil

Native macOS 14.2+ menu-bar live subtitle & translation overlay (Swift 6, SwiftUI + AppKit, ScreenCaptureKit, zero third-party SwiftPM dependencies).
Docs: [Architecture](docs/01-architecture.md) · [README](README.md)

## Commands & Pitfalls

- Prefix Swift commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` when Command Line Tools lack XCTest/Swift Testing SDKs.
- Test: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
- Build binary: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build`
- Build `.app` bundle: `bash scripts/build.sh` (pass `--sign "<identity>"` to preserve macOS Screen & System Audio Recording TCC grants across rebuilds).
- Lint: `swiftlint lint Sources Tests` (if installed).

## Invariants

- Keep all testable business logic, networking, DSP, state machines, and SwiftUI views in `Sources/VeilCore`; keep `Sources/Veil` a thin AppKit shell (`NSStatusItem`, `NSPopover`, `NSPanel`, `Settings` window).
- Audio capture uses `ScreenCaptureKit` (`SCStream`, 48 kHz mono downsampled in user space to 16 kHz Int16, matching `lyre` and `roso`) with deterministic `SCStreamError.userDeclined` permission detection, gated behind Core Audio playback activity (`kAudioDevicePropertyDeviceIsRunningSomewhere` / `kAudioProcessPropertyIsRunningOutput`) + RMS voice detection so idle playback costs zero API usage.
- STT streams over Larky Gateway WebSocket (`/mai/v1/realtime?intent=transcription`) leaving `model` blank by default so Larky's protocol mapping owns the active MAI streaming deployment (`mai-transcribe-2-streaming`, seamlessly upgradeable).
- Translation calls configurable Magpie OpenAI-compatible `/chat/completions` (default `http://127.0.0.1:3425/v1`, model `group/coding`, `reasoning_effort: low`, `stream: true`) with a generation-guarded concurrent queue.
- Never commit Larky API keys, gateway hostnames, or `.env` files; default credential fallback reads `~/.config/larky/keys/veil.env` then `~/.config/larky/keys/roso.env`.
- Persist user settings and subtitle style in `UserDefaults` (`ai.hexly.veil`).
