import AppKit
import CoreGraphics
import StraitCore

enum Displays {
    /// Online, non-mirrored displays, the main display first. Main thread (reads NSScreen names).
    static func connected() -> [ConnectedDisplay] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let names = screenNames()
        let main = CGMainDisplayID()
        return ids
            .filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay }
            .sorted { ($0 == main ? 0 : 1, $0) < ($1 == main ? 0 : 1, $1) }
            .map { id in
                ConnectedDisplay(
                    id: id, uuid: uuid(of: id), name: names[id] ?? String(localized: "Display \(String(id))"),
                    frame: CGDisplayBounds(id), reportedSize: CGDisplayScreenSize(id))
            }
    }

    static func uuid(of id: CGDirectDisplayID) -> String {
        guard let ref = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "\(id)" }
        return CFUUIDCreateString(nil, ref) as String
    }

    private static func screenNames() -> [CGDirectDisplayID: String] {
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[CGDirectDisplayID(number.uint32Value)] = screen.localizedName
            }
        }
        return names
    }

    /// Physical pixels per point on a display, from its native mode.
    static func pixelsPerPoint(_ display: CGDirectDisplayID) -> Double {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
        let nativeFlag: UInt32 = 0x0200_0000
        let native = modes.first { $0.ioFlags & nativeFlag != 0 } ?? modes.max { $0.pixelWidth < $1.pixelWidth }
        let points = CGDisplayBounds(display).width
        guard let native, points > 0 else { return 1 }
        return Double(native.pixelWidth) / points
    }

    static func setOrigins(_ origins: [UInt32: CGPoint]) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for (id, origin) in origins {
            CGConfigureDisplayOrigin(config, id, Int32(origin.x), Int32(origin.y))
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }
}
