import AppKit
import Observation
import SwiftUI
import VeilCore

private final class FloatingSubtitlePanel: NSPanel {
    var allowsKeyFocus = false

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class SubtitlePanelController: NSObject, NSWindowDelegate {
    private let viewModel: VeilViewModel
    private let panel: FloatingSubtitlePanel
    private var hostingView: NSHostingView<SubtitleOverlayView>?
    private var isProgrammaticFrameUpdate = false
    private var skipNextFrameApply = false
    private var screenObserverTask: Task<Void, Never>?
    private var lastAppliedFrame: NSRect = .zero
    private var lastMaxContentWidth: CGFloat = 0

    init(viewModel: VeilViewModel) {
        self.viewModel = viewModel
        self.panel = FloatingSubtitlePanel(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 320),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()
        configurePanel()
        observeScreenChanges()
        startObservationLoop()
        syncPanel()
    }

    deinit {
        screenObserverTask?.cancel()
    }

    private func configurePanel() {
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        panel.ignoresMouseEvents = true
        panel.isMovableByWindowBackground = false
        panel.delegate = self
    }

    private func observeScreenChanges() {
        screenObserverTask = Task { @MainActor [weak self] in
            let stream = NotificationCenter.default.notifications(
                named: NSApplication.didChangeScreenParametersNotification
            )
            for await _ in stream {
                guard let self else { break }
                self.lastAppliedFrame = .zero
                self.syncPanel()
            }
        }
    }

    private func startObservationLoop() {
        withObservationTracking {
            _ = viewModel.shouldShowOverlay
            _ = viewModel.isEditingLayout
            _ = viewModel.settings.style
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncPanel()
                self.startObservationLoop()
            }
        }
    }

    func syncPanel() {
        let shouldShow = viewModel.shouldShowOverlay
        let isEditing = viewModel.isEditingLayout

        panel.allowsKeyFocus = isEditing
        panel.ignoresMouseEvents = !isEditing
        panel.isMovableByWindowBackground = isEditing

        guard shouldShow else {
            if panel.isVisible {
                panel.orderOut(nil)
            }
            return
        }

        guard let screen = pinnedScreen() else { return }
        let visibleFrame = screen.visibleFrame
        let style = viewModel.settings.style
        let maxContentWidth = min(
            visibleFrame.width - 40,
            max(320, floor(visibleFrame.width * style.maxWidthRatio))
        )
        let panelWidth = maxContentWidth + 24

        let hosting = ensureHostingView(maxContentWidth: maxContentWidth)
        if abs(lastMaxContentWidth - maxContentWidth) > 0.5 {
            hosting.rootView = SubtitleOverlayView(viewModel: viewModel, maxContentWidth: maxContentWidth)
            lastMaxContentWidth = maxContentWidth
        }

        // In normal playback mode, keep a generous bottom-anchored transparent canvas so text
        // never clips vertically and never causes NSPanel frame jitter on every token update.
        let panelHeight: CGFloat
        if isEditing {
            let maxEditHeight = max(180, floor(visibleFrame.height * 0.45))
            hosting.frame = NSRect(x: 0, y: 0, width: panelWidth, height: maxEditHeight)
            hosting.layoutSubtreeIfNeeded()
            panelHeight = min(maxEditHeight, max(120, ceil(hosting.fittingSize.height) + 28))
        } else {
            panelHeight = min(460, max(240, floor(visibleFrame.height * 0.36)))
        }

        let centerX = visibleFrame.midX + visibleFrame.width * style.horizontalOffsetRatio
        let originX = min(
            visibleFrame.maxX - panelWidth - 8,
            max(visibleFrame.minX + 8, floor(centerX - panelWidth / 2))
        )
        let originY = min(
            visibleFrame.maxY - panelHeight - 8,
            max(visibleFrame.minY + 8, floor(visibleFrame.minY + visibleFrame.height * style.bottomOffsetRatio))
        )

        let nextFrame = NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight)
        if skipNextFrameApply {
            skipNextFrameApply = false
            lastAppliedFrame = panel.frame
        } else if nextFrame != lastAppliedFrame {
            panel.contentMinSize = NSSize(width: 260, height: 80)
            panel.contentMaxSize = NSSize(width: visibleFrame.width - 16, height: visibleFrame.height - 24)
            isProgrammaticFrameUpdate = true
            panel.setFrame(nextFrame, display: true)
            hosting.frame = NSRect(origin: .zero, size: nextFrame.size)
            isProgrammaticFrameUpdate = false
            lastAppliedFrame = nextFrame
        }

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate, viewModel.isEditingLayout else { return }
        guard let screen = screenContaining(frame: panel.frame) ?? pinnedScreen() else { return }
        let visible = screen.visibleFrame
        guard visible.width > 0, visible.height > 0 else { return }

        let frame = panel.frame
        let hRatio = (frame.midX - visible.midX) / visible.width
        let bRatio = (frame.minY - visible.minY) / visible.height

        skipNextFrameApply = true
        lastAppliedFrame = frame
        viewModel.settings.style.preferredScreenName = screen.localizedName
        viewModel.settings.style.horizontalOffsetRatio = min(0.42, max(-0.42, Double(hRatio)))
        viewModel.settings.style.bottomOffsetRatio = min(0.85, max(0.0, Double(bRatio)))
    }

    private func ensureHostingView(maxContentWidth: CGFloat) -> NSHostingView<SubtitleOverlayView> {
        if let existing = hostingView {
            return existing
        }
        let created = NSHostingView(
            rootView: SubtitleOverlayView(viewModel: viewModel, maxContentWidth: maxContentWidth)
        )
        created.sizingOptions = []
        created.translatesAutoresizingMaskIntoConstraints = true
        created.autoresizingMask = [.width, .height]
        panel.contentView = created
        hostingView = created
        lastMaxContentWidth = maxContentWidth
        return created
    }

    private func pinnedScreen() -> NSScreen? {
        let preferred = viewModel.settings.style.preferredScreenName
        if !preferred.isEmpty,
           let matched = NSScreen.screens.first(where: { $0.localizedName == preferred }) {
            return matched
        }
        return NSScreen.screens.first ?? NSScreen.main
    }

    private func screenContaining(frame: NSRect) -> NSScreen? {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }
    }
}
