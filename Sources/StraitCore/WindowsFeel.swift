import Foundation

/// Windows pointer and wheel feel, the "Windows Feel" tab.
public struct WindowsFeelConfig: Codable, Equatable, Sendable {
    public var pointer = WindowsPointerSettings()
    public var wheel = WindowsWheelSettings()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pointer = try c.decodeIfPresent(WindowsPointerSettings.self, forKey: .pointer) ?? pointer
        wheel = try c.decodeIfPresent(WindowsWheelSettings.self, forKey: .wheel) ?? wheel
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
    /// HID services, by Product prefix, that get the Windows curve.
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

/// Windows 11 "Enhance pointer precision" as audited in win32kbase.sys (junaga/windows-pointer-linux,
/// docs/research/windows-11.md): Q16 fixed point, default SmoothMouse knots.
public struct PointerBallistics: Sendable {
    public static let knotsX: [Int64] = [0, 0x6E15, 0x14000, 0x3DC29, 0x280000]
    public static let knotsY: [Int64] = [0, 0x111FD, 0x42400, 0x12FC00, 0x1BBC000]
    static let one: Int64 = 1 << 16
    static let dpiRange = 96...480

    public var settings: WindowsPointerSettings

    public init(settings: WindowsPointerSettings) {
        self.settings = settings
    }

    /// The integer DPI Windows builds the curve for: the chosen scaling, or the display's own density.
    public func windowsDPI(displayPixelsPerPoint: Double) -> Int {
        let dpi = settings.windowsDPI ?? 96 * pixelsPerPoint(displayPixelsPerPoint)
        guard dpi.isFinite else { return Self.dpiRange.lowerBound }
        return min(max(Int(dpi.rounded()), Self.dpiRange.lowerBound), Self.dpiRange.upperBound)
    }

    func pixelsPerPoint(_ display: Double) -> Double { settings.pixelsPerPoint ?? display }

    var speed: Int64 { Int64(max(1, settings.sensitivity.rounded())) }

    /// Windows pixels for a straight move of `magnitude` counts in one report.
    public func windowsPixels(magnitude: Double, dpi: Int) -> Double {
        guard magnitude > 0, magnitude.isFinite else { return 0 }
        let curve = Curve(speed: speed, dpi: dpi)
        let distance = magnitude * Double(Self.one)
        let segment = curve.segment(Int64(distance))
        return (Double(curve.slopes[segment]) * distance / Double(Self.one) + Double(curve.intercepts[segment])) / Double(Self.one)
    }

    /// macOS points the pointer travels for one straight report of `magnitude` counts.
    public func points(magnitude: Double, displayPixelsPerPoint: Double) -> Double {
        let ppp = pixelsPerPoint(displayPixelsPerPoint)
        guard ppp > 0 else { return 0 }
        return windowsPixels(magnitude: magnitude, dpi: windowsDPI(displayPixelsPerPoint: displayPixelsPerPoint)) / ppp
    }

    /// The curve's knots after the origin: counts per report to macOS points per report.
    public func knots(displayPixelsPerPoint: Double) -> [(counts: Double, points: Double)] {
        let ppp = pixelsPerPoint(displayPixelsPerPoint)
        guard ppp > 0, ppp.isFinite else { return [] }
        let curve = Curve(speed: speed, dpi: windowsDPI(displayPixelsPerPoint: displayPixelsPerPoint))
        return (1..<curve.x.count).map { (Double(curve.x[$0]) / Double(Self.one), Double(curve.y[$0]) / Double(Self.one) / ppp) }
    }

    /// The curve as a macOS HID pointer acceleration table (HIDPointerAccelerationTable) for a mouse
    /// of `resolution` counts per inch, with HIDMouseAcceleration at `acceleration`.
    public func accelerationTable(displayPixelsPerPoint: Double, resolution: Double, acceleration: Double) -> Data {
        AccelerationTable.encode(knots(displayPixelsPerPoint: displayPixelsPerPoint), resolution: resolution, acceleration: acceleration)
    }

    struct Curve: Sendable {
        let speed: Int64
        let dpi: Int
        var x = [Int64](repeating: 0, count: 5)
        var y = [Int64](repeating: 0, count: 5)
        var slopes = [Int64](repeating: 0, count: 4)
        var intercepts = [Int64](repeating: 0, count: 4)

        init(speed: Int64, dpi: Int) {
            self.speed = speed
            self.dpi = dpi
            let dpiFactor = (Int64(dpi) << 16) / 120
            let speedFactor = (speed << 16) / 10
            y = PointerBallistics.knotsY.map { (((dpiFactor * $0) >> 16) * speedFactor) >> 16 }
            x = PointerBallistics.knotsX.map { ($0 * 0x38000) >> 16 }
            for i in 0..<4 {
                let run = x[i + 1] - x[i]
                slopes[i] = run == 0 ? 0 : ((y[i + 1] - y[i]) << 16) / run
                intercepts[i] = y[i] - ((slopes[i] * x[i]) >> 16)
            }
        }

        func segment(_ distance: Int64) -> Int { (0..<3).first { distance <= x[$0 + 1] } ?? 3 }
    }
}

/// The table format IOHIDPointerScrollFilter reads (IOHIDFamily, IOHIDAccelerationTable.hpp), big
/// endian: scale, "@200", entry count, then per entry its acceleration, point count and IOFixed points.
/// macOS scales a point's x by resolution / 67 and its y by 96 / 67, then interpolates linearly from
/// the origin and extends the last segment, as Windows does.
public enum AccelerationTable {
    public static let frameRate = 67.0
    public static let cursorScale = 96.0 / 67.0
    static let signature: [UInt8] = Array("@200".utf8)

    public static func encode(_ knots: [(counts: Double, points: Double)], resolution: Double, acceleration: Double) -> Data {
        var data = Data()
        func fixed(_ value: Double) -> Int32 { Int32(clamping: Int64((value * 65536).rounded())) }
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        append(fixed(0.5))
        data.append(contentsOf: signature)
        append(UInt16(1))
        append(fixed(acceleration))
        append(UInt16(knots.count))
        for knot in knots {
            append(fixed(knot.counts * frameRate / resolution))
            append(fixed(knot.points / cursorScale))
        }
        return data
    }
}

/// Wheel notches to Windows lines. Chrome on Windows scrolls 100/3 px per line; Chrome and Safari
/// on macOS scroll 40 points per line of FixedPtDeltaAxis1, so a Windows line is 5/6 of a Mac line.
public struct WheelCurve: Sendable {
    public static let windowsPixelsPerLine = 100.0 / 3.0
    public static let macPointsPerLine = 40.0
    public static var macLinesPerWindowsLine: Double { windowsPixelsPerLine / macPointsPerLine }
    private static let roundUpMargin = 0.01

    /// Chrome and Safari scroll 40 points a Mac line; Firefox rounds each event's Mac lines up, so
    /// the value also has to round up to the Windows count.
    public static func macLines(windowsLines: Int) -> Double {
        let magnitude = Double(abs(windowsLines))
        let value = max(magnitude * macLinesPerWindowsLine, magnitude - 1 + roundUpMargin)
        return windowsLines < 0 ? -value : value
    }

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
