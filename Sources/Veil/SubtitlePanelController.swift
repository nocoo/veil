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
        let maxContentWidth = min(visibleFrame.width - 40, max(280, floor(visibleFrame.width * style.maxWidthRatio)))
        let panelWidth = maxContentWidth + 24
        let maxPanelHeight = max(140, floor(visibleFrame.height * 0.45))

        let rootView = SubtitleOverlayView(viewModel: viewModel, maxContentWidth: maxContentWidth)
        let hosting: NSHostingView<SubtitleOverlayView>
        if let existing = hostingView {
            existing.rootView = rootView
            hosting = existing
        } else {
            let created = NSHostingView(rootView: rootView)
            // Prevent NSHostingView from overriding NSPanel frame with unconstrained vertical constraints.
            created.sizingOptions = []
            created.translatesAutoresizingMaskIntoConstraints = true
            created.autoresizingMask = [.width, .height]
            panel.contentView = created
            hostingView = created
            hosting = created
        }

        // Measure fitted height at the exact target width so multi-line text never wraps into a tall narrow strip.
        hosting.frame = NSRect(x: 0, y: 0, width: panelWidth, height: maxPanelHeight)
        hosting.layoutSubtreeIfNeeded()
        let fittedHeight = hosting.fittingSize.height
        let panelHeight = min(maxPanelHeight, max(56, ceil(fittedHeight)))

        panel.contentMinSize = NSSize(width: 260, height: 48)
        panel.contentMaxSize = NSSize(width: visibleFrame.width - 16, height: maxPanelHeight)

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
        isProgrammaticFrameUpdate = true
        panel.setFrame(nextFrame, display: true)
        hosting.frame = NSRect(origin: .zero, size: nextFrame.size)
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
