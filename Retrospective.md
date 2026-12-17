# Retrospective

Accident narratives for this repo.

## 2026-12-17: Menu-bar-only app had no fallback entry when hidden by a menu bar manager

- **What:** After launching `build/release/Veil.app`, the process ran normally (`LSUIElement = true`) but no icon appeared in the visible menu bar because the local menu bar organizer (`Dimble`) routes new status items to `hidden` by default (`newItemsDestination = "hidden"`), and re-opening `Veil.app` showed no window.
- **Why:** `VeilApp` relied exclusively on the user clicking `NSStatusItem` without implementing `applicationShouldHandleReopen`, and lacked explicit `AppDelegate` retention / `autosaveName` stability.
- **Follow-up:** Retain `AppDelegate` explicitly with `withExtendedLifetime`, assign a stable `autosaveName`, and implement `applicationShouldHandleReopen` to open Settings (or toggle the Popover when the status item frame is visible) whenever the user re-launches `Veil.app`.
