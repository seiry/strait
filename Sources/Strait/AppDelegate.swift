import AppKit
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let controller = Controller()
    private var statusItem: NSStatusItem!
    private var editorWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        controller.onChange = { [weak self] in self?.refreshIcon() }
        controller.start()
        refreshIcon()
    }

    private func refreshIcon() {
        let symbol: String
        if !controller.trusted {
            symbol = "exclamationmark.triangle"
        } else if controller.config.enabled && controller.tap.isRunning {
            symbol = "cursorarrow.motionlines"
        } else {
            symbol = "cursorarrow"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Strait")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(.separator())

        let enabled = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        enabled.state = controller.config.enabled ? .on : .off
        menu.addItem(enabled)
        menu.addItem(NSMenuItem(title: "Edit Layout…", action: #selector(openEditor), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Match System Arrangement to Layout", action: #selector(applyArrangement), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Config Folder", action: #selector(openConfigFolder), keyEquivalent: ""))
        if !controller.trusted {
            menu.addItem(NSMenuItem(title: "Grant Accessibility Access…", action: #selector(openAccessibility), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Strait", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
    }

    private func statusLine() -> String {
        if !controller.trusted { return "Needs Accessibility access" }
        if !controller.config.enabled { return "Disabled" }
        if !controller.tap.isRunning { return "Event tap not running" }
        if controller.runtime.count < 2 { return "One display: nothing to cross" }
        let c = controller.tap.snapshot()
        return "Active · \(controller.runtime.count) displays · \(c.crossings) crossings"
    }

    @objc private func toggleEnabled() {
        controller.setEnabled(!controller.config.enabled)
    }

    @objc private func applyArrangement() {
        if !controller.applyArrangement() {
            let alert = NSAlert()
            alert.messageText = "macOS refused the new arrangement."
            alert.runModal()
        }
    }

    @objc private func openConfigFolder() {
        NSWorkspace.shared.open(ConfigStore.directory)
    }

    @objc private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func openEditor() {
        if editorWindow == nil {
            let model = EditorModel(controller: controller)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 620),
                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Strait Layout"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: EditorView(model: model))
            window.center()
            editorWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        editorWindow?.makeKeyAndOrderFront(nil)
    }
}
