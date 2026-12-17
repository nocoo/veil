import AppKit
import Observation
import SwiftUI
import VeilCore

@main
struct VeilApp {
    @MainActor
    private static var retainedDelegate: AppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        // NSApplication.delegate is weak; retain explicitly so Swift 6 release ARC cannot release it before/during app.run().
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let viewModel = VeilViewModel()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var panelController: SubtitlePanelController?
    private var settingsWindow: NSWindow?

    nonisolated func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            setupStatusItem()
            setupPopover()
            panelController = SubtitlePanelController(viewModel: viewModel)
            startStatusItemObservation()
            viewModel.start()
        }
    }

    nonisolated func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            viewModel.stop()
        }
    }

    nonisolated func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated {
            viewModel.handleApplicationDidBecomeActive()
        }
    }

    nonisolated func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            if let button = statusItem?.button,
               let window = button.window,
               window.frame.height > 0,
               window.isVisible {
                togglePopover()
            } else {
                openSettingsWindow()
            }
        }
        return true
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "ai.hexly.veil.statusitem"
        item.isVisible = true
        statusItem = item
        guard let button = item.button else { return }

        button.imagePosition = .imageLeading
        button.action = #selector(handleStatusItemClick(_:))
        button.target = self
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        updateStatusItemAppearance()
    }

    private func setupPopover() {
        let contentView = PopoverControlView(
            viewModel: viewModel,
            onOpenSettings: { [weak self] in
                self?.popover.performClose(nil)
                self?.openSettingsWindow()
            },
            onStartLayoutEditing: { [weak self] in
                guard let self else { return }
                self.popover.performClose(nil)
                self.viewModel.toggleLayoutEditing()
            },
            onQuit: { [weak self] in
                self?.quitApp()
            }
        )
        let hosting = NSHostingController(rootView: contentView)
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.delegate = self
    }

    private func startStatusItemObservation() {
        withObservationTracking {
            _ = viewModel.menuBarSymbolName
            _ = viewModel.menuBarStatusBadge
            _ = viewModel.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusItemAppearance()
                self.startStatusItemObservation()
            }
        }
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let image = NSImage(
            systemSymbolName: viewModel.menuBarSymbolName,
            accessibilityDescription: "Veil"
        )?.withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image

        let badge = viewModel.menuBarStatusBadge
        if image == nil {
            button.title = badge.isEmpty ? "Veil" : "Veil \(badge)"
        } else {
            button.title = badge.isEmpty ? "" : " \(badge)"
        }
        button.toolTip = "Veil · \(viewModel.phase.statusTitle)"
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let toggleTitle = viewModel.settings.isEnabled ? "停用字幕监听" : "启用字幕监听"
        menu.addItem(NSMenuItem(title: toggleTitle, action: #selector(toggleEnabledAction), keyEquivalent: ""))

        if viewModel.snoozeState.isSnoozed {
            menu.addItem(NSMenuItem(title: "立即恢复 (结束 Snooze)", action: #selector(resumeSnoozeAction), keyEquivalent: ""))
        } else {
            let snoozeMenu = NSMenu()
            snoozeMenu.addItem(NSMenuItem(title: "5 分钟", action: #selector(snooze5m), keyEquivalent: ""))
            snoozeMenu.addItem(NSMenuItem(title: "15 分钟", action: #selector(snooze15m), keyEquivalent: ""))
            snoozeMenu.addItem(NSMenuItem(title: "30 分钟", action: #selector(snooze30m), keyEquivalent: ""))
            snoozeMenu.addItem(NSMenuItem(title: "1 小时", action: #selector(snooze1h), keyEquivalent: ""))
            let snoozeItem = NSMenuItem(title: "Snooze 暂停", action: nil, keyEquivalent: "")
            snoozeItem.submenu = snoozeMenu
            menu.addItem(snoozeItem)
        }

        let layoutTitle = viewModel.isEditingLayout ? "完成位置调整" : "调整字幕位置与大小"
        menu.addItem(NSMenuItem(title: layoutTitle, action: #selector(toggleLayoutAction), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "设置…", action: #selector(openSettingsWindow), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "退出 Veil", action: #selector(quitApp), keyEquivalent: "q"))

        for item in menu.items {
            item.target = self
            item.submenu?.items.forEach { $0.target = self }
        }

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func toggleEnabledAction() {
        viewModel.toggleEnabled()
    }

    @objc private func resumeSnoozeAction() {
        viewModel.resumeFromSnooze()
    }

    @objc private func snooze5m() { viewModel.snooze(for: .fiveMinutes) }
    @objc private func snooze15m() { viewModel.snooze(for: .fifteenMinutes) }
    @objc private func snooze30m() { viewModel.snooze(for: .thirtyMinutes) }
    @objc private func snooze1h() { viewModel.snooze(for: .oneHour) }

    @objc private func toggleLayoutAction() {
        viewModel.toggleLayoutEditing()
    }

    @objc private func openSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 540),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Veil 设置"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(rootView: SettingsView(viewModel: viewModel))
        settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp() {
        viewModel.stop()
        NSApp.terminate(nil)
    }
}
