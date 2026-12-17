import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class VeilViewModel {
    private let store: VeilSettingsStore
    private let engine: SubtitleEngine

    public var settings: VeilSettings {
        didSet {
            guard settings != oldValue else { return }
            store.save(settings)
            resolvedLarkyConfig = engine.resolvedLarkyConfig()
            engine.updateSettings(settings)
        }
    }

    public private(set) var phase: PipelinePhase = .idle
    public private(set) var activeDeviceName: String = ""
    public private(set) var snoozeState: SnoozeState = .active
    public private(set) var snoozeRemainingLabel: String?
    public private(set) var finalEntries: [SubtitleEntry] = []
    public private(set) var activeInterim: SubtitleEntry?
    public private(set) var isFadedOut: Bool = true
    public private(set) var lastError: String?

    public var isEditingLayout: Bool = false
    public private(set) var resolvedLarkyConfig: ResolvedLarkyConfig
    public private(set) var larkyProbeResult: ConnectionProbeResult?
    public private(set) var magpieProbeResult: ConnectionProbeResult?
    public private(set) var isProbingLarky: Bool = false
    public private(set) var isProbingMagpie: Bool = false

    private static let previewEntries: [SubtitleEntry] = [
        SubtitleEntry(
            sourceText: "Welcome to Veil — live subtitles over any macOS window.",
            translatedText: "欢迎使用 Veil —— 覆盖任意 macOS 窗口的实时翻译字幕。",
            isFinal: true
        ),
        SubtitleEntry(
            sourceText: "Drag to reposition or adjust font, color, and shadow in real time.",
            translatedText: "拖动即可调整位置，也可实时微调字体、色彩、背景透明度与阴影。",
            isFinal: true
        ),
    ]

    public init(
        store: VeilSettingsStore = VeilSettingsStore(),
        engine: SubtitleEngine? = nil
    ) {
        self.store = store
        let loaded = store.load()
        self.settings = loaded
        let resolvedEngine = engine ?? SubtitleEngine(settings: loaded)
        self.engine = resolvedEngine
        self.resolvedLarkyConfig = resolvedEngine.resolvedLarkyConfig()
    }

    public func start() {
        engine.start { [weak self] snapshot in
            self?.apply(snapshot: snapshot)
        }
    }

    public func stop() {
        engine.stop()
    }

    public var displayEntries: [SubtitleEntry] {
        let maxLines = settings.style.maxVisibleLines
        var combined = finalEntries
        if let activeInterim {
            combined.append(activeInterim)
        }
        if combined.isEmpty && isEditingLayout {
            return Array(Self.previewEntries.suffix(maxLines))
        }
        return Array(combined.suffix(maxLines))
    }

    /// Stable movie-style caption layout:
    /// - `primaryLines` only shows ready translations (never flashes raw untranslated English in the big slot).
    /// - `liveSourceLine` tracks the current spoken utterance in place without shifting or pushing primary lines off screen.
    public var renderedCaption: RenderedCaptionSlot {
        let maxLines = settings.style.maxVisibleLines
        let mode = settings.style.displayMode

        if finalEntries.isEmpty && activeInterim == nil && isEditingLayout {
            let preview = Array(Self.previewEntries.suffix(maxLines))
            switch mode {
            case .bilingual:
                return RenderedCaptionSlot(
                    primaryLines: preview.compactMap(\.readyTranslationText),
                    liveSourceLine: preview.last?.sourceText,
                    liveSourceIsDraft: false
                )
            case .translationOnly:
                return RenderedCaptionSlot(
                    primaryLines: preview.compactMap(\.readyTranslationText),
                    liveSourceLine: nil,
                    liveSourceIsDraft: false
                )
            case .sourceOnly:
                return RenderedCaptionSlot(
                    primaryLines: preview.map(\.sourceText),
                    liveSourceLine: nil,
                    liveSourceIsDraft: false
                )
            }
        }

        switch mode {
        case .bilingual:
            let readyTranslations = finalEntries.compactMap(\.readyTranslationText)
            let primary = Array(readyTranslations.suffix(maxLines))
            let sourceText: String?
            let isDraft: Bool
            if let interim = activeInterim, !interim.sourceText.isEmpty {
                sourceText = interim.sourceText
                isDraft = true
            } else if let latestFinal = finalEntries.last, !latestFinal.skippedTranslation {
                sourceText = latestFinal.sourceText
                isDraft = false
            } else {
                sourceText = nil
                isDraft = false
            }
            return RenderedCaptionSlot(
                primaryLines: primary,
                liveSourceLine: sourceText,
                liveSourceIsDraft: isDraft
            )

        case .translationOnly:
            let readyTranslations = finalEntries.compactMap(\.readyTranslationText)
            let primary = Array(readyTranslations.suffix(maxLines))
            return RenderedCaptionSlot(
                primaryLines: primary,
                liveSourceLine: nil,
                liveSourceIsDraft: false
            )

        case .sourceOnly:
            var lines = finalEntries.map(\.sourceText)
            let draft = activeInterim?.sourceText
            if let draft, !draft.isEmpty {
                lines.append(draft)
            }
            return RenderedCaptionSlot(
                primaryLines: Array(lines.suffix(maxLines)),
                liveSourceLine: nil,
                liveSourceIsDraft: activeInterim != nil
            )
        }
    }

    public var availableScreenNames: [String] {
        NSScreen.screens.map(\.localizedName)
    }

    public var shouldShowOverlay: Bool {
        if isEditingLayout {
            return true
        }
        guard settings.isEnabled, !snoozeState.isSnoozed else {
            return false
        }
        if isFadedOut {
            return false
        }
        return !renderedCaption.isEmpty
    }

    public var menuBarStatusBadge: String {
        if let snoozeRemainingLabel {
            return snoozeRemainingLabel
        }
        return ""
    }

    public var menuBarSymbolName: String {
        switch phase {
        case .disabled:
            return "captions.bubble"
        case .snoozed:
            return "moon.zzz.fill"
        case .idle:
            return "captions.bubble"
        case .listening:
            return "waveform.badge.magnifyingglass"
        case .connecting:
            return "captions.bubble.fill"
        case .streaming:
            return "captions.bubble.fill"
        case .permissionRequired, .error:
            return "exclamationmark.bubble.fill"
        }
    }

    public func toggleEnabled() {
        settings.isEnabled.toggle()
    }

    public func snooze(for duration: SnoozeDuration) {
        engine.snooze(for: duration)
    }

    public func resumeFromSnooze() {
        engine.resumeFromSnooze()
    }

    public func clearSubtitles() {
        engine.clearSubtitles()
    }

    public func toggleLayoutEditing() {
        isEditingLayout.toggle()
    }

    public func finishLayoutEditing() {
        isEditingLayout = false
    }

    public func resetLayoutPosition() {
        settings.style.bottomOffsetRatio = 0.08
        settings.style.horizontalOffsetRatio = 0.0
        settings.style.maxWidthRatio = 0.68
    }

    public func applyPreset(_ preset: SubtitleStylePreset) {
        settings.style.applyPreset(preset)
    }

    public func updatePositionByDrag(deltaX: Double, deltaY: Double, screenSize: CGSize) {
        guard screenSize.width > 0, screenSize.height > 0 else { return }
        let nextH = settings.style.horizontalOffsetRatio + (deltaX / screenSize.width)
        // AppKit/SwiftUI drag down is positive Y, which decreases bottom offset.
        let nextBottom = settings.style.bottomOffsetRatio - (deltaY / screenSize.height)
        settings.style.horizontalOffsetRatio = min(0.42, max(-0.42, nextH))
        settings.style.bottomOffsetRatio = min(0.85, max(0.0, nextBottom))
    }

    public func adjustWidthRatio(by delta: Double) {
        settings.style.maxWidthRatio = min(0.95, max(0.28, settings.style.maxWidthRatio + delta))
    }

    public func probeLarky() {
        guard !isProbingLarky else { return }
        isProbingLarky = true
        larkyProbeResult = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await self.engine.probeLarky()
            self.larkyProbeResult = result
            self.isProbingLarky = false
        }
    }

    public func probeMagpie() {
        guard !isProbingMagpie else { return }
        isProbingMagpie = true
        magpieProbeResult = nil
        Task { [weak self] in
            guard let self else { return }
            let result = await self.engine.probeMagpie()
            self.magpieProbeResult = result
            self.isProbingMagpie = false
        }
    }

    private var shouldVerifyPermissionOnActivate = false

    public func retryPermissionCheck() {
        engine.retryAfterPermissionChange()
    }

    public func handleApplicationDidBecomeActive() {
        guard shouldVerifyPermissionOnActivate || phase == .permissionRequired else { return }
        shouldVerifyPermissionOnActivate = false
        engine.retryAfterPermissionChange()
    }

    public func openSystemAudioPrivacySettings() {
        shouldVerifyPermissionOnActivate = true
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
            "x-apple.systempreferences:com.apple.preference.security",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private func apply(snapshot: SubtitleEngineSnapshot) {
        phase = snapshot.phase
        activeDeviceName = snapshot.deviceName
        snoozeState = snapshot.snoozeState
        snoozeRemainingLabel = snapshot.snoozeRemainingLabel
        finalEntries = snapshot.finalEntries
        activeInterim = snapshot.activeInterim
        isFadedOut = snapshot.isFadedOut
        lastError = snapshot.lastError
    }
}
