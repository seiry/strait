import Foundation

/// Windows pointer and wheel feel, the "Windows Feel" tab.
public struct WindowsFeelConfig: Codable, Equatable, Sendable {
    public var pointer = WindowsPointerSettings()
    public var wheel = WindowsWheelSettings()
    /// Test hook for the E2E harness: also curve pointer motion that no HID service sent.
    public var curveSyntheticPointer = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pointer = try c.decodeIfPresent(WindowsPointerSettings.self, forKey: .pointer) ?? pointer
        wheel = try c.decodeIfPresent(WindowsWheelSettings.self, forKey: .wheel) ?? wheel
        curveSyntheticPointer = try c.decodeIfPresent(Bool.self, forKey: .curveSyntheticPointer) ?? false
    }
}

public struct WindowsPointerSettings: Codable, Equatable, Sendable {
    public var enabled = false
    /// The MouseSensitivity registry value, 1 to 20: slider notch n of 11 is 2(n-1), the default 10.
    public var sensitivity = 10.0
    /// Windows display scaling the feel is copied from: 96 is 100 %, 144 is 150 %. Nil runs Windows
    /// at the same UI size as macOS on every display.
    public var windowsDPI: Double?
    /// Physical pixels per macOS point; nil reads each display's own.
    public var pixelsPerPoint: Double?
    /// HID services, by Product prefix, whose motion gets the Windows curve.
    public var devices: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        sensitivity = try c.decodeIfPresent(Double.self, forKey: .sensitivity) ?? sensitivity
        windowsDPI = try c.decodeIfPresent(Double.self, forKey: .windowsDPI)
        pixelsPerPoint = try c.decodeIfPresent(Double.self, forKey: .pixelsPerPoint)
        devices = try c.decodeIfPresent([String].self, forKey: .devices) ?? devices
    }
}

public struct WindowsWheelSettings: Codable, Equatable, Sendable {
    public var enabled = false
    /// Windows' "lines to scroll at a time", 3 by default. Windows itself has no wheel acceleration.
    public var linesPerNotch = 3
    /// Not in Windows: notches in quick succession add lines, up to `maxLines`.
    public var speedUp = false
    public var maxLines = 6
    public var notchesPerStep = 2
    /// A notch after a longer pause, or in the other direction, starts a new stroke.
    public var strokeGapMs = 80.0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        linesPerNotch = try c.decodeIfPresent(Int.self, forKey: .linesPerNotch) ?? linesPerNotch
        speedUp = try c.decodeIfPresent(Bool.self, forKey: .speedUp) ?? speedUp
        maxLines = try c.decodeIfPresent(Int.self, forKey: .maxLines) ?? maxLines
        notchesPerStep = try c.decodeIfPresent(Int.self, forKey: .notchesPerStep) ?? notchesPerStep
        strokeGapMs = try c.decodeIfPresent(Double.self, forKey: .strokeGapMs) ?? strokeGapMs
    }
}

/// Windows 8 to 11 "Enhance pointer precision": the default SmoothMouseXCurve / SmoothMouseYCurve
/// registry knots (16.16 fixed point), applied per report to the radial magnitude of raw counts.
public struct PointerBallistics: Sendable {
    public static let knotsX: [Double] = [0, 0x6E15, 0x14000, 0x3DC29, 0x280000].map { Double($0) / 65536 }
    public static let knotsY: [Double] = [0, 0x111FD, 0x42400, 0x12FC00, 0x1BBC000].map { Double($0) / 65536 }
    static let countsPerLookup = 3.5
    static let normalizationDPI = 120.0
    static let unscaledDPI = 96.0

    public var settings: WindowsPointerSettings
    private var x = Axis()
    private var y = Axis()

    public init(settings: WindowsPointerSettings) {
        self.settings = settings
    }

    /// Windows pixels for one report of `magnitude` counts, before conversion to points.
    public static func windowsPixels(magnitude: Double, sensitivity: Double, windowsDPI: Double) -> Double {
        guard magnitude > 0, magnitude.isFinite else { return 0 }
        let lookup = magnitude / countsPerLookup
        let segment = (0..<3).first { lookup <= knotsX[$0 + 1] } ?? 3
        let slope = (knotsY[segment + 1] - knotsY[segment]) / (knotsX[segment + 1] - knotsX[segment])
        let output = knotsY[segment] + slope * (lookup - knotsX[segment])
        return sensitivity / 10 * windowsDPI / normalizationDPI * output
    }

    /// macOS points the pointer travels for one report of `magnitude` counts on a display with
    /// `displayPixelsPerPoint` physical pixels per point.
    public func points(magnitude: Double, displayPixelsPerPoint: Double) -> Double {
        let pixelsPerPoint = settings.pixelsPerPoint ?? displayPixelsPerPoint
        let dpi = settings.windowsDPI ?? Self.unscaledDPI * pixelsPerPoint
        guard pixelsPerPoint > 0 else { return 0 }
        return Self.windowsPixels(magnitude: magnitude, sensitivity: settings.sensitivity, windowsDPI: dpi) / pixelsPerPoint
    }

    /// Whole points to move for one report. Like Windows 7 (MarkC's measurements), each axis adds
    /// its signed sub-point remainder, truncates toward zero and keeps the new remainder.
    public mutating func transform(dx: Double, dy: Double, displayPixelsPerPoint: Double) -> (x: Int64, y: Int64) {
        guard dx.isFinite, dy.isFinite else {
            reset()
            return (0, 0)
        }
        let magnitude = hypot(dx, dy)
        let scale = magnitude > 0 ? points(magnitude: magnitude, displayPixelsPerPoint: displayPixelsPerPoint) / magnitude : 0
        return (x.emit(dx * scale), y.emit(dy * scale))
    }

    public mutating func reset() {
        x = Axis()
        y = Axis()
    }

    private struct Axis {
        var remainder = 0.0

        mutating func emit(_ value: Double) -> Int64 {
            let total = value + remainder
            guard total.isFinite, abs(total) < 1e6 else {
                remainder = 0
                return 0
            }
            let whole = total.rounded(.towardZero)
            remainder = total - whole
            return Int64(whole)
        }
    }
}

/// Wheel notches to Windows lines. Chrome on Windows scrolls 100/3 px per line; Chrome and Safari
/// on macOS scroll 40 points per line of FixedPtDeltaAxis1, so a Windows line is 5/6 of a Mac line.
public struct WheelCurve: Sendable {
    public static let windowsPixelsPerLine = 100.0 / 3.0
    public static let macPointsPerLine = 40.0
    public static var macLinesPerWindowsLine: Double { windowsPixelsPerLine / macPointsPerLine }

    public var settings: WindowsWheelSettings
    private var lastNotch: TimeInterval = -.infinity
    private var lastDirection = 0
    private var streak = 0

    public init(settings: WindowsWheelSettings) {
        self.settings = settings
    }

    /// Windows lines for the `position`-th notch of a stroke, counted from 1.
    public static func lines(position: Int, settings: WindowsWheelSettings) -> Int {
        guard settings.speedUp else { return settings.linesPerNotch }
        let steps = (max(position, 1) - 1) / max(settings.notchesPerStep, 1)
        return min(max(settings.maxLines, settings.linesPerNotch), settings.linesPerNotch + steps)
    }

    /// Windows lines for one notch in `direction` (+1 or -1) at `time` seconds.
    public mutating func notch(direction: Int, at time: TimeInterval) -> Int {
        guard direction != 0 else { return 0 }
        let gapMs = (time - lastNotch) * 1000
        if gapMs > settings.strokeGapMs || direction != lastDirection { streak = 0 }
        streak += 1
        lastNotch = time
        lastDirection = direction
        return Self.lines(position: streak, settings: settings)
    }

    public mutating func reset() {
        lastNotch = -.infinity
        lastDirection = 0
        streak = 0
    }
}
