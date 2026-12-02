import AppKit
import SwiftUI

@main
struct DisplayYieldApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private let manager = DisplayManager.shared
    private let uiState = PopoverUIState()
    private let hotkeys = HotkeyManager.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupPopover()
        setupBindings()
        updateStatusIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        manager.handleApplicationWillTerminate()
        hotkeys.setEnabled(false)
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(handleStatusBarClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "DisplayYield — Click to manage displays, right-click for quick actions"
        }
    }

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let contentView = MenuBarPopoverView(manager: manager, uiState: uiState) {
            NSApp.terminate(nil)
        }
        let hostingController = NSHostingController(rootView: contentView)
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController
    }

    private func setupBindings() {
        manager.onDisplaysChanged = { [weak self] _ in
            self?.updateStatusIcon()
        }

        manager.onHotkeysSettingChanged = { [weak self] enabled in
            self?.hotkeys.setEnabled(enabled)
        }

        hotkeys.onQuickToggle = { [weak self] in
            Task { @MainActor in
                self?.manager.toggleQuickTarget()
            }
        }

        hotkeys.onRestoreAll = { [weak self] in
            Task { @MainActor in
                self?.manager.restoreAllDisplays()
            }
        }

        hotkeys.setEnabled(manager.globalHotkeysEnabled)
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }
        let symbolName = manager.hasAnyYieldedDisplay ? "display.2" : "display"
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "DisplayYield")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image

        if manager.hasAnyYieldedDisplay {
            button.title = " PC"
            button.font = .systemFont(ofSize: 10.5, weight: .semibold)
            button.toolTip = "DisplayYield — \(manager.yieldedDisplayCount) display yielded to PC"
        } else {
            button.title = ""
            button.toolTip = "DisplayYield — All displays on Mac"
        }
    }

    @objc private func handleStatusBarClick(_ sender: Any?) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }

        if event.type == .rightMouseUp {
            showQuickContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            manager.refreshDisplays()
            guard let button = statusItem.button else { return }
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showQuickContextMenu() {
        if popover.isShown {
            popover.performClose(nil)
        }
        manager.refreshDisplays(probeDDC: false)

        let menu = NSMenu()
        let toggleItem = NSMenuItem(
            title: "Quick Toggle Starred Display (⌃⌥⌘W)",
            action: #selector(quickToggleAction),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        if manager.hasAnyYieldedDisplay {
            let restoreItem = NSMenuItem(
                title: "Restore All Displays (⌃⌥⌘R)",
                action: #selector(restoreAllAction),
                keyEquivalent: ""
            )
            restoreItem.target = self
            menu.addItem(restoreItem)
        }

        menu.addItem(.separator())

        let identifyItem = NSMenuItem(
            title: "Identify Active Displays",
            action: #selector(identifyAction),
            keyEquivalent: ""
        )
        identifyItem.target = self
        menu.addItem(identifyItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit DisplayYield",
            action: #selector(quitAction),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func quickToggleAction() {
        manager.toggleQuickTarget()
    }

    @objc private func restoreAllAction() {
        manager.restoreAllDisplays()
    }

    @objc private func identifyAction() {
        IdentifyOverlayController.shared.showOverlays(for: manager.displays)
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        uiState.resetTransientState()
    }
}
