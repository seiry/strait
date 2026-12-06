import AppKit
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let controller = Controller()
    private var statusItem: NSStatusItem!
    private var editorWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        controller.onChange = { [weak self] in self?.refreshIcon() }
        controller.start()
        refreshIcon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openEditor()
        return false
    }

    private func refreshIcon() {
        let state: StatusIcon.State
        if !controller.trusted {
            state = .needsAccess
        } else if controller.config.enabled && controller.tap.isRunning {
            state = .active
        } else {
            state = .disabled
        }
        statusItem.button?.image = StatusIcon.image(state)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        state.isEnabled = false
        menu.addItem(state)
        menu.addItem(.separator())

        let enabled = NSMenuItem(title: String(localized: "Enabled"), action: #selector(toggleEnabled), keyEquivalent: "")
        enabled.state = controller.config.enabled ? .on : .off
        menu.addItem(enabled)
        let pointer = NSMenuItem(title: String(localized: "Windows Pointer Acceleration"), action: #selector(toggleWindowsPointer), keyEquivalent: "")
        pointer.state = controller.config.windowsFeel.pointer.enabled ? .on : .off
        menu.addItem(pointer)
        let wheel = NSMenuItem(title: String(localized: "Windows Scroll Wheel"), action: #selector(toggleWindowsWheel), keyEquivalent: "")
        wheel.state = controller.config.windowsFeel.wheel.enabled ? .on : .off
        menu.addItem(wheel)
        menu.addItem(NSMenuItem(title: String(localized: "Edit Layout…"), action: #selector(openEditor), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: String(localized: "Match System Arrangement to Layout"), action: #selector(applyArrangement), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: String(localized: "Open Config Folder"), action: #selector(openConfigFolder), keyEquivalent: ""))
        if !controller.trusted {
            menu.addItem(NSMenuItem(title: String(localized: "Grant Accessibility Access…"), action: #selector(openAccessibility), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        let login = NSMenuItem(title: String(localized: "Launch at Login"), action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: String(localized: "Quit Strait"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
    }

    private func statusLine() -> String {
        if !controller.trusted { return String(localized: "Needs Accessibility access") }
        if !controller.config.enabled { return String(localized: "Disabled") }
        if !controller.tap.isRunning { return String(localized: "Event tap not running") }
        if controller.runtime.count < 2 { return String(localized: "One display: nothing to cross") }
        let c = controller.tap.snapshot()
        return String(localized: "Active · \(controller.runtime.count) displays · \(c.crossings) crossings")
    }

    @objc private func toggleEnabled() {
        controller.setEnabled(!controller.config.enabled)
    }

    @objc private func toggleWindowsPointer() {
        controller.setWindowsPointer(!controller.config.windowsFeel.pointer.enabled)
    }

    @objc private func toggleWindowsWheel() {
        controller.setWindowsWheel(!controller.config.windowsFeel.wheel.enabled)
    }

    @objc private func applyArrangement() {
        if !controller.applyArrangement() {
            let alert = NSAlert()
            alert.messageText = String(localized: "macOS refused the new arrangement.")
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
                contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = String(localized: "Strait Layout")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: EditorView(model: model))
            window.center()
            editorWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        editorWindow?.makeKeyAndOrderFront(nil)
    }
}
