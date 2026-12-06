import CoreGraphics
import Foundation

public struct Bezel: Codable, Equatable, Sendable {
    public var top: Double
    public var right: Double
    public var bottom: Double
    public var left: Double

    public init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    public static let zero = Bezel()
}

/// One display in the physical layout. Millimetres, x grows right, y grows down.
/// `x`/`y` place the visible panel's top-left corner on the desk; sizes are the panel's
/// real size before viewing-distance compensation.
public struct DisplayLayout: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var uuid: String?
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var bezel: Bezel
    public var viewingDistance: Double?

    public var id: String { uuid ?? name }

    public init(
        name: String, uuid: String? = nil, x: Double, y: Double, width: Double, height: Double,
        bezel: Bezel = .zero, viewingDistance: Double? = nil
    ) {
        self.name = name
        self.uuid = uuid
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.bezel = bezel
        self.viewingDistance = viewingDistance
    }

    public func scale(reference: Double) -> Double {
        guard let distance = viewingDistance, distance > 0, reference > 0 else { return 1 }
        return reference / distance
    }

    /// The panel as the eye sees it: real size scaled by reference / viewing distance.
    public func panel(reference: Double) -> CGRect {
        let s = scale(reference: reference)
        return CGRect(x: x, y: y, width: width * s, height: height * s)
    }

    public func outer(reference: Double) -> CGRect {
        let s = scale(reference: reference)
        let p = panel(reference: reference)
        return CGRect(
            x: p.minX - bezel.left * s, y: p.minY - bezel.top * s,
            width: p.width + (bezel.left + bezel.right) * s,
            height: p.height + (bezel.top + bezel.bottom) * s)
    }
}

public struct StraitConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    /// Snap to a neighbour's nearest corner when the exit misses it by at most this many mm. 0 is off.
    public var cornerCrossing: Double
    public var loopHorizontal: Bool
    public var loopVertical: Bool
    /// Physical speed, in mm/s toward a border, the pointer needs to cross it. 0 is off.
    public var crossingSpeed: Double
    /// Seconds after a crossing during which the pointer cannot cross straight back. 0 is off.
    public var crossBackDelay: Double
    /// Viewing distance, in mm, at which a display keeps its real size.
    public var referenceDistance: Double
    public var displays: [DisplayLayout]
    public var windowsFeel: WindowsFeelConfig

    public init(
        enabled: Bool = true, cornerCrossing: Double = 0, loopHorizontal: Bool = false,
        loopVertical: Bool = false, crossingSpeed: Double = 0, crossBackDelay: Double = 0.25,
        referenceDistance: Double = 600, displays: [DisplayLayout] = [],
        windowsFeel: WindowsFeelConfig = WindowsFeelConfig()
    ) {
        self.enabled = enabled
        self.cornerCrossing = cornerCrossing
        self.loopHorizontal = loopHorizontal
        self.loopVertical = loopVertical
        self.crossingSpeed = crossingSpeed
        self.crossBackDelay = crossBackDelay
        self.referenceDistance = referenceDistance
        self.displays = displays
        self.windowsFeel = windowsFeel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = StraitConfig()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        cornerCrossing = try c.decodeIfPresent(Double.self, forKey: .cornerCrossing) ?? defaults.cornerCrossing
        loopHorizontal = try c.decodeIfPresent(Bool.self, forKey: .loopHorizontal) ?? defaults.loopHorizontal
        loopVertical = try c.decodeIfPresent(Bool.self, forKey: .loopVertical) ?? defaults.loopVertical
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let pushNeeded = try legacy.decodeIfPresent(Double.self, forKey: .resistance) ?? 0
        crossingSpeed = try c.decodeIfPresent(Double.self, forKey: .crossingSpeed)
            ?? (pushNeeded > 0 ? Self.suggestedCrossingSpeed : defaults.crossingSpeed)
        crossBackDelay = try c.decodeIfPresent(Double.self, forKey: .crossBackDelay) ?? defaults.crossBackDelay
        referenceDistance =
            try c.decodeIfPresent(Double.self, forKey: .referenceDistance) ?? defaults.referenceDistance
        displays = try c.decodeIfPresent([DisplayLayout].self, forKey: .displays) ?? []
        windowsFeel = try c.decodeIfPresent(WindowsFeelConfig.self, forKey: .windowsFeel) ?? defaults.windowsFeel
    }

    /// Where a config that still asks for a push distance (before speed-based resistance) starts.
    public static let suggestedCrossingSpeed = 200.0

    private enum LegacyKeys: String, CodingKey { case resistance }

    /// The layout entry for a connected display: by UUID first, then by a name only one display uses.
    public func layout(uuid: String, name: String, nameIsUnique: Bool) -> DisplayLayout? {
        if let match = displays.first(where: { $0.uuid == uuid }) { return match }
        guard nameIsUnique else { return nil }
        return displays.first(where: { $0.uuid == nil && $0.name == name })
    }
}

/// A connected display paired with its physical layout.
public struct RuntimeDisplay: Equatable, Sendable {
    public var id: UInt32
    /// Global CoreGraphics points, y down.
    public var frame: CGRect
    /// Effective millimetres (viewing distance applied).
    public var panel: CGRect
    public var outer: CGRect

    public init(id: UInt32, frame: CGRect, panel: CGRect, outer: CGRect) {
        self.id = id
        self.frame = frame
        self.panel = panel
        self.outer = outer
    }

    public init(id: UInt32, frame: CGRect, layout: DisplayLayout, reference: Double) {
        self.init(
            id: id, frame: frame, panel: layout.panel(reference: reference),
            outer: layout.outer(reference: reference))
    }

    public func toMillimetres(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: panel.minX + (p.x - frame.minX) / frame.width * panel.width,
            y: panel.minY + (p.y - frame.minY) / frame.height * panel.height)
    }

    public func toPoints(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: frame.minX + (p.x - panel.minX) / panel.width * frame.width,
            y: frame.minY + (p.y - panel.minY) / panel.height * frame.height)
    }

    public func containsPoint(_ p: CGPoint) -> Bool {
        p.x >= frame.minX && p.x < frame.maxX && p.y >= frame.minY && p.y < frame.maxY
    }

    public func clampInside(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(p.x, frame.minX), frame.maxX - 1),
            y: min(max(p.y, frame.minY), frame.maxY - 1))
    }
}
