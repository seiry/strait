import AppKit
import ApplicationServices
import CShims
import StraitCore

/// Owns the config, the connected displays and the tap. Main thread only.
final class Controller {
    let store = ConfigStore()
    let tap = EventTap()
    private(set) var config = StraitConfig()
    private(set) var connected: [ConnectedDisplay] = []
    private(set) var runtime: [RuntimeDisplay] = []
    private(set) var trusted = false
    private var timer: Timer?
    private var rebuildPending = false
    var onChange: (() -> Void)?

    func start() {
        _ = strait_disable_warp_suppression()
        config = store.load()
        rebuild()
        CGDisplayRegisterReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        promptForAccessibilityIfNeeded()
        tick()
    }

    func update(_ newConfig: StraitConfig) {
        config = newConfig
        store.save(config)
        rebuild()
    }

    func setEnabled(_ enabled: Bool) {
        var next = config
        next.enabled = enabled
        update(next)
    }

    /// Moves the displays in the system arrangement to mirror the physical layout. The main
    /// display stays where it is.
    @discardableResult
    func applyArrangement() -> Bool {
        let main = runtime.firstIndex { $0.id == CGMainDisplayID() } ?? 0
        let origins = Arrangement.origins(for: runtime, anchor: main)
        let changed = origins.filter { id, origin in runtime.first { $0.id == id }?.frame.origin != origin }
        guard !changed.isEmpty else { return true }
        return Displays.setOrigins(changed)
    }

    func scheduleRebuild() {
        guard !rebuildPending else { return }
        rebuildPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.rebuildPending = false
            self?.rebuild()
        }
    }

    private func rebuild() {
        connected = Displays.connected()
        let completed = Bootstrap.complete(config, connected: connected)
        if completed != config {
            config = completed
            store.save(config)
        }
        runtime = connected.compactMap { d in
            let unique = connected.filter { $0.name == d.name }.count == 1
            guard let layout = config.layout(uuid: d.uuid, name: d.name, nameIsUnique: unique) else { return nil }
            return RuntimeDisplay(id: d.id, frame: d.frame, layout: layout, reference: config.referenceDistance)
        }
        let usable = config.enabled && runtime.count == connected.count && runtime.count > 1
        tap.install(usable ? Engine(displays: runtime, options: EngineOptions(config: config)) : nil)
        writeStatus()
        onChange?()
    }

    private func tick() {
        if store.changedOnDisk() {
            config = store.load()
            rebuild()
        }
        let nowTrusted = AXIsProcessTrusted()
        if nowTrusted != trusted {
            trusted = nowTrusted
            onChange?()
        }
        if trusted && !tap.isRunning {
            _ = tap.start()
            onChange?()
        }
        writeStatus()
    }

    private func promptForAccessibilityIfNeeded() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        trusted = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private func writeStatus() {
        let traceFlag = ConfigStore.directory.appendingPathComponent("trace")
        tap.tracing = FileManager.default.fileExists(atPath: traceFlag.path)
        if tap.tracing {
            let rows = tap.traceSnapshot()
            if let data = try? JSONSerialization.data(withJSONObject: rows) {
                try? data.write(to: ConfigStore.directory.appendingPathComponent("trace.json"), options: .atomic)
            }
        }
        let counters = tap.snapshot()
        store.writeStatus([
            "configModified": store.loadedModification?.timeIntervalSince1970 ?? 0,
            "enabled": config.enabled,
            "trusted": trusted,
            "tapRunning": tap.isRunning,
            "events": counters.events,
            "crossings": counters.crossings,
            "holds": counters.holds,
            "displays": runtime.map { d in
                [
                    "id": d.id,
                    "frame": [d.frame.minX, d.frame.minY, d.frame.width, d.frame.height],
                    "panel": [d.panel.minX, d.panel.minY, d.panel.width, d.panel.height],
                ] as [String: Any]
            },
        ])
    }
}

private func displayReconfigured(
    display: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags, userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
    let controller = Unmanaged<Controller>.fromOpaque(userInfo).takeUnretainedValue()
    DispatchQueue.main.async { controller.scheduleRebuild() }
}
