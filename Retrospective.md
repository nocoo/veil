# Retrospective

Accident narratives for this repo.

## 2026-12-17: Menu-bar-only app had no fallback entry when hidden by a menu bar manager

- **What:** After launching `build/release/Veil.app`, the process ran normally (`LSUIElement = true`) but no icon appeared in the visible menu bar because the local menu bar organizer (`Dimble`) routes new status items to `hidden` by default (`newItemsDestination = "hidden"`), and re-opening `Veil.app` showed no window.
- **Why:** `VeilApp` relied exclusively on the user clicking `NSStatusItem` without implementing `applicationShouldHandleReopen`, and lacked explicit `AppDelegate` retention / `autosaveName` stability.
- **Follow-up:** Retain `AppDelegate` explicitly with `withExtendedLifetime`, assign a stable `autosaveName`, and implement `applicationShouldHandleReopen` to open Settings (or toggle the Popover when the status item frame is visible) whenever the user re-launches `Veil.app`.

## 2026-12-17: Duplex USB output device caused false "System Audio Recording permission required" warning

- **What:** With a duplex USB speaker (`Redmi 电脑音箱`, `inputStreams = 1`) as the default output device, Veil continuously read all-zero samples and reported missing System Audio Recording permission even after TCC was granted.
- **Why:** Combining a duplex output sub-device with a `CATapDescription` in an Aggregate Device places the sub-device's hardware mic input stream at `inInputData.buffers[0]` and the process tap stream at `buffers[1]`. `PCMResampler.process` hardcoded `buffers[0]`, reading the silent/unauthorized mic stream instead of the tap. Ad-hoc rebuilds (`--sign -`) also rotated the bundle CDHash and invalidated prior TCC entries.
- **Follow-up:** Index the tap stream dynamically from the trailing `tapBufferCount` buffers of `inInputData`, disable hardware sub-device input streams via `kAudioDevicePropertyIOProcStreamUsage`, emit `.audioDetected` on any non-zero sample to clear warnings, gate zero-buffer warnings on `kAudioProcessPropertyIsRunningOutput` for non-self PIDs, and cover duplex offset parsing in `AudioTests`.

