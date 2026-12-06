import CoreGraphics
import Foundation

public enum Side: Sendable {
    case left, right, top, bottom

    var isHorizontal: Bool { self == .left || self == .right }

    var opposite: Side {
        switch self {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        }
    }

    /// The component of a motion that points out through this side.
    func outward(_ v: CGVector) -> Double {
        switch self {
        case .left: -v.dx
        case .right: v.dx
        case .top: -v.dy
        case .bottom: v.dy
        }
    }
}

public enum Route: Equatable, Sendable {
    /// Leave the event as the system produced it.
    case pass
    /// Keep the pointer on its display at this point.
    case hold(CGPoint)
    /// Move the pointer to this point on another display (or the far side, when looping).
    case warp(CGPoint)
}

public struct EngineOptions: Equatable, Sendable {
    public var cornerCrossing: Double
    public var loopHorizontal: Bool
    public var loopVertical: Bool
    /// mm/s toward a border needed to cross it; 0 lets any push through.
    public var crossingSpeed: Double
    public var crossBackDelay: TimeInterval

    public init(
        cornerCrossing: Double = 0, loopHorizontal: Bool = false, loopVertical: Bool = false,
        crossingSpeed: Double = 0, crossBackDelay: TimeInterval = 0
    ) {
        self.cornerCrossing = cornerCrossing
        self.loopHorizontal = loopHorizontal
        self.loopVertical = loopVertical
        self.crossingSpeed = crossingSpeed
        self.crossBackDelay = crossBackDelay
    }

    public init(config: StraitConfig) {
        self.init(
            cornerCrossing: config.cornerCrossing, loopHorizontal: config.loopHorizontal,
            loopVertical: config.loopVertical, crossingSpeed: config.crossingSpeed,
            crossBackDelay: config.crossBackDelay)
    }
}

/// Decides, for each pointer report, whether the pointer crosses to another display, stays, or passes.
/// Not thread-safe: one engine per event-tap thread.
public final class Engine {
    public let displays: [RuntimeDisplay]
    public let options: EngineOptions

    /// Outer (bezel) rectangles closer than this, in mm, count as touching.
    public static let adjacency = 12.0
    /// A diagonal crossing never shifts more than this many mm sideways per mm of gap.
    static let maxSlope = 2.0
    /// A location this far from where the last report plus its motion should be came from a warp
    /// by someone else; the engine restarts from it.
    static let teleportPoints = 64.0
    static let exactMatch = 0.5
    /// Pointer speed is the motion of this many seconds, so a lone large report cannot fake a flick.
    static let speedWindow: TimeInterval = 0.05

    private var previous: CGPoint?
    private var movedByUs = false
    private var recent: [(time: TimeInterval, mm: CGVector)] = []
    private var lastCrossing: (time: TimeInterval, into: Int, side: Side)?

    public init(displays: [RuntimeDisplay], options: EngineOptions) {
        self.displays = displays
        self.options = options
    }

    public func reset() {
        previous = nil
        recent = []
        lastCrossing = nil
    }

    /// The tap tells the engine it moved the cursor; the window server folds that jump into the
    /// next report's delta, which then must not be trusted.
    public func noteMoved() {
        movedByUs = true
    }

    public func route(location: CGPoint, delta reported: CGVector, force: @autoclosure () -> Bool, now: TimeInterval) -> Route {
        guard let prev = previous else {
            previous = location
            return .pass
        }
        let delta = movedByUs ? CGVector(dx: location.x - prev.x, dy: location.y - prev.y) : reported
        movedByUs = false
        let moving = delta.dx != 0 || delta.dy != 0
        let expected = CGPoint(x: prev.x + delta.dx, y: prev.y + delta.dy)
        let expectedOnDisplay = index(containing: expected) != nil

        if moving && prev == location && expectedOnDisplay {
            return .pass
        }
        var raw = location
        if moving && !expectedOnDisplay {
            raw = expected
        } else if hypot(location.x - expected.x, location.y - expected.y) > Self.teleportPoints {
            restart(at: location)
            return .pass
        }

        guard let source = index(containing: prev) else {
            restart(at: location)
            return .pass
        }
        let s = displays[source]
        remember(delta, on: s, now: now)
        if s.containsPoint(raw) {
            previous = location
            return .pass
        }

        let (side, exit) = Self.exit(from: prev, to: raw, frame: s.frame)
        let exitMM = s.toMillimetres(exit)
        let motionMM = CGVector(
            dx: (raw.x - prev.x) * s.panel.width / s.frame.width,
            dy: (raw.y - prev.y) * s.panel.height / s.frame.height)
        let hold = Self.holdPoint(raw, in: s.frame)

        if let neighbour = neighbour(of: source, side: side, exitMM: exitMM, motion: motionMM) {
            if mustHold(at: side, from: source, now: now) && !force() {
                previous = hold
                return .hold(hold)
            }
            lastCrossing = (now, neighbour.index, side)
            let entry = Self.entry(on: displays[neighbour.index], side: side, perpendicularMM: neighbour.perpendicular)
            previous = entry
            return .warp(entry)
        }

        if let wrapped = wrap(from: source, side: side, exitMM: exitMM) {
            previous = wrapped
            return .warp(wrapped)
        }

        previous = hold
        return .hold(hold)
    }

    private func remember(_ delta: CGVector, on display: RuntimeDisplay, now: TimeInterval) {
        recent.removeAll { now - $0.time > Self.speedWindow }
        recent.append((now, CGVector(dx: delta.dx * display.panel.width / display.frame.width,
                                     dy: delta.dy * display.panel.height / display.frame.height)))
    }

    /// Physical speed out through `side` over the last speed window, in mm/s.
    func speed(toward side: Side, now: TimeInterval) -> Double {
        recent.filter { now - $0.time <= Self.speedWindow }.reduce(0) { $0 + side.outward($1.mm) } / Self.speedWindow
    }

    private func mustHold(at side: Side, from source: Int, now: TimeInterval) -> Bool {
        if let last = lastCrossing, last.into == source, last.side == side.opposite, now - last.time < options.crossBackDelay {
            return true
        }
        return options.crossingSpeed > 0 && speed(toward: side, now: now) < options.crossingSpeed
    }

    /// Where the motion would be, clamped to the display's own edge column: the pointer slides along a
    /// held edge, and where the window server already stopped it there is nothing to pull back.
    static func holdPoint(_ point: CGPoint, in f: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, f.minX), f.maxX - 1), y: min(max(point.y, f.minY), f.maxY - 1))
    }

    private func restart(at location: CGPoint) {
        previous = location
        recent = []
    }

    public func index(containing p: CGPoint) -> Int? {
        displays.firstIndex { $0.containsPoint(p) }
    }

    /// Where the segment prev -> raw first leaves `frame`, and through which side.
    static func exit(from prev: CGPoint, to raw: CGPoint, frame f: CGRect) -> (Side, CGPoint) {
        let dx = raw.x - prev.x
        let dy = raw.y - prev.y
        var best: (side: Side, t: Double)?
        func consider(_ side: Side, _ t: Double) {
            let t = min(max(t, 0), 1)
            if best == nil || t < best!.t { best = (side, t) }
        }
        if raw.x < f.minX && dx < 0 { consider(.left, (f.minX - prev.x) / dx) }
        if raw.x >= f.maxX && dx > 0 { consider(.right, (f.maxX - prev.x) / dx) }
        if raw.y < f.minY && dy < 0 { consider(.top, (f.minY - prev.y) / dy) }
        if raw.y >= f.maxY && dy > 0 { consider(.bottom, (f.maxY - prev.y) / dy) }
        let chosen = best ?? fallbackSide(raw: raw, frame: f)
        let hit = CGPoint(x: prev.x + dx * chosen.t, y: prev.y + dy * chosen.t)
        let onEdge: CGPoint
        switch chosen.side {
        case .left: onEdge = CGPoint(x: f.minX, y: min(max(hit.y, f.minY), f.maxY - 1))
        case .right: onEdge = CGPoint(x: f.maxX, y: min(max(hit.y, f.minY), f.maxY - 1))
        case .top: onEdge = CGPoint(x: min(max(hit.x, f.minX), f.maxX - 1), y: f.minY)
        case .bottom: onEdge = CGPoint(x: min(max(hit.x, f.minX), f.maxX - 1), y: f.maxY)
        }
        return (chosen.side, onEdge)
    }

    private static func fallbackSide(raw: CGPoint, frame f: CGRect) -> (side: Side, t: Double) {
        let overshoots: [(Side, Double)] = [
            (.left, f.minX - raw.x), (.right, raw.x - f.maxX + 1),
            (.top, f.minY - raw.y), (.bottom, raw.y - f.maxY + 1),
        ]
        return (overshoots.max { $0.1 < $1.1 }!.0, 1)
    }

    private struct Neighbour {
        var index: Int
        var perpendicular: Double
        var miss: Double
    }

    /// The display physically beside `side` of the source at the exit, following the motion's slope
    /// across the bezels and gap.
    private func neighbour(of source: Int, side: Side, exitMM: CGPoint, motion: CGVector) -> Neighbour? {
        let s = displays[source]
        var best: Neighbour?
        for (i, t) in displays.enumerated() where i != source {
            guard let gap = Self.panelGap(from: s, to: t, side: side) else { continue }
            let along = side.isHorizontal ? motion.dx : motion.dy
            let across = side.isHorizontal ? motion.dy : motion.dx
            let slope = along == 0 ? 0 : min(max(across / along * (side == .left || side == .top ? -1 : 1), -Self.maxSlope), Self.maxSlope)
            let start = side.isHorizontal ? exitMM.y : exitMM.x
            let perpendicular = start + slope * gap
            let low = side.isHorizontal ? t.panel.minY : t.panel.minX
            let high = side.isHorizontal ? t.panel.maxY : t.panel.maxX
            let miss = perpendicular < low ? low - perpendicular : (perpendicular > high ? perpendicular - high : 0)
            let candidate = Neighbour(index: i, perpendicular: min(max(perpendicular, low), high), miss: miss)
            if best == nil || miss < best!.miss { best = candidate }
        }
        guard let found = best else { return nil }
        let reach = max(Self.exactMatch, options.cornerCrossing)
        return found.miss <= reach ? found : nil
    }

    /// Distance between the two panels along the crossing axis, when their outer rectangles touch
    /// on that side; nil when `t` is not beside `s` there.
    private static func panelGap(from s: RuntimeDisplay, to t: RuntimeDisplay, side: Side) -> Double? {
        let outerGap: Double
        let panelGap: Double
        switch side {
        case .right:
            outerGap = t.outer.minX - s.outer.maxX
            panelGap = t.panel.minX - s.panel.maxX
        case .left:
            outerGap = s.outer.minX - t.outer.maxX
            panelGap = s.panel.minX - t.panel.maxX
        case .bottom:
            outerGap = t.outer.minY - s.outer.maxY
            panelGap = t.panel.minY - s.panel.maxY
        case .top:
            outerGap = s.outer.minY - t.outer.maxY
            panelGap = s.panel.minY - t.panel.maxY
        }
        guard abs(outerGap) <= adjacency else { return nil }
        return max(panelGap, 0)
    }

    private static func entry(on t: RuntimeDisplay, side: Side, perpendicularMM: Double) -> CGPoint {
        let f = t.frame
        if side.isHorizontal {
            let y = t.toPoints(CGPoint(x: t.panel.minX, y: perpendicularMM)).y
            let x = side == .right ? f.minX : f.maxX - 1
            return CGPoint(x: x, y: min(max(y, f.minY), f.maxY - 1))
        }
        let x = t.toPoints(CGPoint(x: perpendicularMM, y: t.panel.minY)).x
        let y = side == .bottom ? f.minY : f.maxY - 1
        return CGPoint(x: min(max(x, f.minX), f.maxX - 1), y: y)
    }

    /// Looping: leaving the outer boundary of the whole layout re-enters on the far side, on the
    /// outermost display at the same physical height (or column).
    private func wrap(from source: Int, side: Side, exitMM: CGPoint) -> CGPoint? {
        guard side.isHorizontal ? options.loopHorizontal : options.loopVertical else { return nil }
        let s = displays[source]
        let beyond = displays.enumerated().contains { i, t in
            guard i != source else { return false }
            switch side {
            case .right: return t.panel.minX >= s.panel.maxX - Self.adjacency
            case .left: return t.panel.maxX <= s.panel.minX + Self.adjacency
            case .bottom: return t.panel.minY >= s.panel.maxY - Self.adjacency
            case .top: return t.panel.maxY <= s.panel.minY + Self.adjacency
            }
        }
        guard !beyond else { return nil }
        let perpendicular = side.isHorizontal ? exitMM.y : exitMM.x
        let covering = displays.filter { t in
            side.isHorizontal
                ? perpendicular >= t.panel.minY && perpendicular <= t.panel.maxY
                : perpendicular >= t.panel.minX && perpendicular <= t.panel.maxX
        }
        let far: RuntimeDisplay?
        switch side {
        case .right: far = covering.min { $0.panel.minX < $1.panel.minX }
        case .left: far = covering.max { $0.panel.maxX < $1.panel.maxX }
        case .bottom: far = covering.min { $0.panel.minY < $1.panel.minY }
        case .top: far = covering.max { $0.panel.maxY < $1.panel.maxY }
        }
        guard let t = far else { return nil }
        return Self.entry(on: t, side: side, perpendicularMM: perpendicular)
    }
}
