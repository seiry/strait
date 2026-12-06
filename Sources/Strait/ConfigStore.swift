import Foundation
import StraitCore

/// Config and status files in ~/Library/Application Support/Strait. The status file lets the
/// E2E harness see what the running app loaded.
final class ConfigStore {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Strait", isDirectory: true)
    let configURL = directory.appendingPathComponent("config.json")
    let statusURL = directory.appendingPathComponent("status.json")
    private(set) var loadedModification: Date?

    init() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
    }

    func load() -> StraitConfig {
        loadedModification = modification()
        guard let data = try? Data(contentsOf: configURL) else { return StraitConfig() }
        do {
            return try JSONDecoder().decode(StraitConfig.self, from: data)
        } catch {
            NSLog("Strait: config unreadable, keeping defaults: \(error)")
            return StraitConfig()
        }
    }

    func save(_ config: StraitConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: configURL, options: .atomic)
        loadedModification = modification()
    }

    func changedOnDisk() -> Bool {
        let current = modification()
        return current != nil && current != loadedModification
    }

    func writeStatus(_ status: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: status, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: statusURL, options: .atomic)
    }

    private func modification() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: configURL.path))?[.modificationDate] as? Date
    }
}
