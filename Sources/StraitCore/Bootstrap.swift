import CoreGraphics
import Foundation

/// A display as macOS reports it.
public struct ConnectedDisplay: Equatable, Sendable {
    public var id: UInt32
    public var uuid: String
    public var name: String
    public var frame: CGRect
    /// EDID panel size in mm; zero when the display does not report one.
    public var reportedSize: CGSize

    public init(id: UInt32, uuid: String, name: String, frame: CGRect, reportedSize: CGSize) {
        self.id = id
        self.uuid = uuid
        self.name = name
        self.frame = frame
        self.reportedSize = reportedSize
    }

    static let fallbackMillimetresPerPoint = 25.4 / 110

    var size: CGSize {
        guard reportedSize.width > 0, reportedSize.height > 0 else {
            return CGSize(
                width: frame.width * Self.fallbackMillimetresPerPoint,
                height: frame.height * Self.fallbackMillimetresPerPoint)
        }
        return reportedSize
    }
}

public enum Bootstrap {
    /// The config with an entry for every connected display. Unknown displays get their reported
    /// size and sit where the system arrangement puts them relative to a known neighbour.
    public static func complete(_ config: StraitConfig, connected: [ConnectedDisplay]) -> StraitConfig {
        var result = config
        var known: [Int: DisplayLayout] = [:]
        for (i, d) in connected.enumerated() {
            if let layout = config.layout(uuid: d.uuid, name: d.name, nameIsUnique: isUnique(d.name, in: connected)) {
                known[i] = layout
            }
        }
        if known.isEmpty, let first = connected.first {
            let size = first.size
            known[0] = DisplayLayout(name: first.name, uuid: first.uuid, x: 0, y: 0, width: size.width, height: size.height)
            result.displays.append(known[0]!)
        }
        var queue = Array(known.keys)
        while !queue.isEmpty {
            let p = queue.removeFirst()
            for (i, d) in connected.enumerated() where known[i] == nil {
                guard let layout = place(d, besides: connected[p], layout: known[p]!) else { continue }
                known[i] = layout
                result.displays.append(layout)
                queue.append(i)
            }
        }
        for (i, d) in connected.enumerated() where known[i] == nil {
            let right = result.displays.map { $0.x + $0.width }.max() ?? 0
            let size = d.size
            let layout = DisplayLayout(name: d.name, uuid: d.uuid, x: right + 20, y: 0, width: size.width, height: size.height)
            known[i] = layout
            result.displays.append(layout)
        }
        return result
    }

    private static func isUnique(_ name: String, in connected: [ConnectedDisplay]) -> Bool {
        connected.filter { $0.name == name }.count == 1
    }

    private static func place(_ d: ConnectedDisplay, besides p: ConnectedDisplay, layout: DisplayLayout) -> DisplayLayout? {
        let pf = p.frame
        let f = d.frame
        let mmPerPointX = layout.width / pf.width
        let mmPerPointY = layout.height / pf.height
        let overlapY = min(pf.maxY, f.maxY) - max(pf.minY, f.minY)
        let overlapX = min(pf.maxX, f.maxX) - max(pf.minX, f.minX)
        let size = d.size
        let y = layout.y + (f.minY - pf.minY) * mmPerPointY
        let x = layout.x + (f.minX - pf.minX) * mmPerPointX
        var origin: CGPoint?
        if overlapY > 0 && f.minX == pf.maxX { origin = CGPoint(x: layout.x + layout.width, y: y) }
        if overlapY > 0 && f.maxX == pf.minX { origin = CGPoint(x: layout.x - size.width, y: y) }
        if overlapX > 0 && f.minY == pf.maxY { origin = CGPoint(x: x, y: layout.y + layout.height) }
        if overlapX > 0 && f.maxY == pf.minY { origin = CGPoint(x: x, y: layout.y - size.height) }
        guard let o = origin else { return nil }
        return DisplayLayout(name: d.name, uuid: d.uuid, x: o.x, y: o.y, width: size.width, height: size.height)
    }
}
