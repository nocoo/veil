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
    private var screenObserverTask: Task<Void, Never>?

    init(viewModel: VeilViewModel) {
        self.viewModel = viewModel
        self.panel = FloatingSubtitlePanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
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
                self.syncPanel()
            }
        }
    }

    private func startObservationLoop() {
        withObservationTracking {
            _ = viewModel.shouldShowOverlay
            _ = viewModel.isEditingLayout
            _ = viewModel.displayEntries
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

        guard let screen = targetScreen() else { return }
        let visibleFrame = screen.visibleFrame
        let style = viewModel.settings.style
        let maxContentWidth = max(280, visibleFrame.width * style.maxWidthRatio)

        let rootView = SubtitleOverlayView(viewModel: viewModel, maxContentWidth: maxContentWidth)
        if let existing = hostingView {
            existing.rootView = rootView
        } else {
            let hosting = NSHostingView(rootView: rootView)
            hosting.translatesAutoresizingMaskIntoConstraints = true
            panel.contentView = hosting
            hostingView = hosting
        }

        hostingView?.layoutSubtreeIfNeeded()
        let fitted = hostingView?.fittingSize ?? NSSize(width: maxContentWidth, height: 96)
        let panelWidth = min(visibleFrame.width - 16, max(260, ceil(fitted.width)))
        let panelHeight = min(visibleFrame.height - 24, max(48, ceil(fitted.height)))

        let centerX = visibleFrame.midX + visibleFrame.width * style.horizontalOffsetRatio
        let originX = min(
            visibleFrame.maxX - panelWidth - 8,
            max(visibleFrame.minX + 8, centerX - panelWidth / 2)
        )
        let originY = min(
            visibleFrame.maxY - panelHeight - 8,
            max(visibleFrame.minY + 8, visibleFrame.minY + visibleFrame.height * style.bottomOffsetRatio)
        )

        let nextFrame = NSRect(x: originX, y: originY, width: panelWidth, height: panelHeight)
        isProgrammaticFrameUpdate = true
        panel.setFrame(nextFrame, display: true)
        isProgrammaticFrameUpdate = false

        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate, viewModel.isEditingLayout else { return }
        guard let screen = panel.screen ?? targetScreen() else { return }
        let visible = screen.visibleFrame
        guard visible.width > 0, visible.height > 0 else { return }

        let frame = panel.frame
        let hRatio = (frame.midX - visible.midX) / visible.width
        let bRatio = (frame.minY - visible.minY) / visible.height

        viewModel.settings.style.horizontalOffsetRatio = min(0.42, max(-0.42, Double(hRatio)))
        viewModel.settings.style.bottomOffsetRatio = min(0.85, max(0.0, Double(bRatio)))
    }

    private func targetScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        if let screenWithMouse = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screenWithMouse
        }
        return NSScreen.main ?? NSScreen.screens.first
    }
}
