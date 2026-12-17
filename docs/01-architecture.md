# 01 · Veil Architecture

Veil is a native macOS menu-bar utility (`LSUIElement = true`) that listens to whatever audio plays through the current default macOS output device, streams it to Azure MAI Realtime transcription via Larky Gateway, translates utterances through a configurable Magpie LLM endpoint, and renders a customizable always-on-top subtitle overlay across all windows and full-screen Spaces.

## Pipeline Overview

```mermaid
flowchart LR
    OS["Default Output Device\n(Speaker / AirPods / USB DAC)"] --> Mon["DefaultOutputMonitor\nPlayback Activity + Route"]
    Mon --> SCK["ScreenCaptureAudioCapture\nScreenCaptureKit SCStream (48kHz)"]
    SCK --> Res["PCMResampler\n48kHz -> 16kHz Mono Int16"]
    Res --> Gate["AudioActivityGate\nRMS + Pre-Roll + Idle Disconnect"]
    Gate --> STT["LarkyMaiRealtimeClient\nwss://<larky>/mai/v1/realtime"]
    STT --> Seg["SubtitleSegmenter\nDelta/Hypothesis Dedupe + Short-Clause Cut"]
    Seg --> TrQ["TranslationQueue\nConcurrency=3 + Generation Cancel"]
    TrQ --> Magpie["MagpieTranslationClient\nSSE /chat/completions (group/coding)"]
    Seg --> VM["VeilViewModel (@Observable)"]
    Magpie --> VM
    VM --> Panel["SubtitlePanelController\nNSPanel (.screenSaver + .fullScreenAuxiliary)"]
```

## Key Design Decisions

1. **ScreenCaptureKit (`SCStream`) Global System Audio Capture (Parity with Lyre & Rosō)**:
   - Captures system mixdown audio at native 48 kHz (`capturesAudio = true`, `excludesCurrentProcessAudio = true`, minimal 2×2 1fps display filter) and downsamples in user space to 16 kHz mono Int16.
   - Provides deterministic permission checks (`SCStreamError.userDeclined`) instead of guessing TCC status from silent zero buffers, and transparently survives duplex USB devices and output route hot-swaps.
2. **Zero-Cost Idle Gating**:
   - Subscribes to `kAudioDevicePropertyDeviceIsRunningSomewhere` and checks `kAudioProcessPropertyIsRunningOutput` for non-self processes.
   - When idle, neither `SCStream` nor WebSocket is held open.
   - When active, a 400 ms ring buffer holds pre-roll audio until RMS amplitude crosses threshold, then connects Larky MAI WS and flushes pre-roll so the first syllable is preserved.
   - After continuous silence (`idleDisconnectSeconds`, default 20 s), the WebSocket closes cleanly.
3. **Low-Latency Subtitle Segmentation & Streaming Translation**:
   - Unlike meeting-minutes segmentation (multi-second paragraph settling), `SubtitleSegmenter` emits live interim drafts immediately and graduates short sentences/clauses on sentence punctuation, ~650 ms pauses, or clause boundaries above 60 chars.
   - `MagpieTranslationClient` streams tokens via SSE (`stream: true`, `reasoning_effort: low`) with recent 2-sentence context for pronoun continuity, skipping same-language utterances automatically.
   - Generation tokens drop stale translations immediately on snooze, language switch, or stop.
4. **Always-On-Top Non-Activating Overlay**:
   - Hosted in an `NSPanel` with `[.borderless, .nonactivatingPanel]`, `level = .screenSaver`, and `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`.
   - Click-through (`ignoresMouseEvents = true`) during normal playback; toggles to interactive reposition/resize mode from the menu bar popover.
5. **Credential Chain (Larky Parity with Rosō)**:
   - Explicit app settings -> `LARKY_MAI_BASE_URL` / `LARKY_API_KEY` environment variables -> `~/.config/larky/keys/veil.env` -> `~/.config/larky/keys/roso.env`.
   - Strict gateway URL validation (`https://` or loopback `http://127.0.0.1|localhost|::1`, rejecting userinfo and cloud metadata IPs).
