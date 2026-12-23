<p align="center"><img src="../logo.png" width="128" alt="Veil logo" /></p>
<h1 align="center">Veil</h1>
<p align="center">A global real-time translation subtitle overlay in the macOS menu bar.</p>
<p align="center"><a href="../README.md">简体中文</a></p>

## Features

- **Unobtrusive menu-bar app**: `LSUIElement` hides the Dock icon and shows listening and Snooze countdown state.
- **Current default output device**: `ScreenCaptureKit` (`SCStream`) captures global system playback from built-in speakers, USB audio, headphones and AirPods, with Core Audio playback gating. When silent it does not connect or incur API usage.
- **MAI Streaming + Magpie translation**: Larky Gateway connects to Azure `MAI-Transcribe-2-Streaming` (leave model empty for gateway mapping), with configurable local Magpie SSE translation (default `group/coding`).
- **Always-on-top subtitles**: an `NSPanel` (`.screenSaver` + `.canJoinAllSpaces` + `.fullScreenAuxiliary`) overlays full-screen video and other applications. It is click-through by default; switch to drag mode to reposition or resize it.
- **Snooze and styling**: 5m / 15m / 30m / 1h / manual pause, position, width, line count, font, size, color, background, opacity, corner radius, shadow, stroke, auto-fade and presets.

## Usage

### Build and test

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
bash scripts/build.sh
open build/release/Veil.app
```

To preserve macOS Screen & System Audio Recording permission across local rebuilds, pass a developer signing identity:

```sh
bash scripts/build.sh --sign "Apple Development"
```

### Credentials

- **Larky MAI**: settings → environment (`LARKY_MAI_BASE_URL` / `LARKY_API_KEY`) → `~/.config/larky/keys/veil.env` → `~/.config/larky/keys/roso.env`.
- **Magpie translation**: default `http://127.0.0.1:3425/v1`, model `group/coding`, key `magpie`; each is configurable and testable in Settings.

## Documentation

- [Architecture](01-architecture.md)

## License

[MIT](../LICENSE)
