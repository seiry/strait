import ApplicationServices
import CoreGraphics
import Foundation
import StraitCore
import VirtualDisplay

// Drives the running Strait with HID-level moves and wheel notches and checks Windows Feel, alone
// and while crossing displays, against an independent copy of the Windows curves. Hands off the mouse.

let directory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Strait", isDirectory: true)
let configURL = directory.appendingPathComponent("config.json")
let statusURL = directory.appendingPathComponent("status.json")
let reportURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/feel-e2e-report.json")
let wheelMark: Int64 = 0x5745_3245
let straitMoveMark: Int64 = 0x5354_5241_4954
let trackpadStandIn: Int64 = 0x5354_5241_4954_50
let ts3400PixelsPerPoint = 3440.0 / 2365.0

struct Failure: Error, CustomStringConvertible { let description: String }

struct Result: Codable {
    var name: String
    var passed: Bool
    var detail: String
    var retries = 0
}

// MARK: Independent reference

enum Reference {
    /// Windows 11 win32kbase arithmetic, written from the audit notes: Q16 knots, a
    /// max+min/2 vector length, one-report averaging on an upward segment change, Q16 remainders.
    static let knotsX: [Int64] = [0, 28181, 81920, 252969, 2621440]
    static let knotsY: [Int64] = [0, 70141, 271360, 1244160, 29081600]

    struct Mover {
        var settings: WindowsPointerSettings
        var displayPixelsPerPoint = 1.0
        var lastSegment = 0
        var carry: [Int64] = [0, 0]
        var pointCarry = [0.0, 0.0]

        var ppp: Double { settings.pixelsPerPoint ?? displayPixelsPerPoint }

        var dpi: Int64 {
            let raw = settings.windowsDPI ?? 96 * ppp
            return Int64(min(480, max(96, raw.rounded())))
        }

        func line(_ k: Int) -> (slope: Int64, offset: Int64, x0: Int64, x1: Int64) {
            let speed = (Int64(settings.sensitivity.rounded()) << 16) / 10
            let scale = (dpi << 16) / 120
            func px(_ i: Int) -> Int64 { (knotsX[i] * 0x38000) >> 16 }
            func py(_ i: Int) -> Int64 { (((scale * knotsY[i]) >> 16) * speed) >> 16 }
            let slope = ((py(k + 1) - py(k)) << 16) / (px(k + 1) - px(k))
            return (slope, py(k) - ((slope * px(k)) >> 16), px(k), px(k + 1))
        }

        mutating func pixels(_ dx: Int, _ dy: Int) -> (Int64, Int64) {
            if dx == 0 && dy == 0 { return (0, 0) }
            let ax = Int64(abs(dx)) << 16, ay = Int64(abs(dy)) << 16
            let length = max(ax, ay) + min(ax, ay) / 2
            let k = (0..<4).first { length <= line($0).x1 || $0 == 3 }!
            func gain(_ k: Int) -> Int64 { line(k).slope + (line(k).offset << 16) / length }
            let g = lastSegment < k ? (gain(k) + gain(lastSegment)) >> 1 : gain(k)
            lastSegment = k
            var out: [Int64] = [0, 0]
            for (axis, counts) in [dx, dy].enumerated() {
                let total = (((Int64(counts) << 16) * g) >> 16) + carry[axis]
                out[axis] = total / 65536
                carry[axis] = total - out[axis] * 65536
            }
            return (out[0], out[1])
        }

        /// Whole points per report on each axis, carrying signed remainders, truncating toward zero.
        mutating func step(_ dx: Int, _ dy: Int) -> (Double, Double) {
            let (px, py) = pixels(dx, dy)
            var out = [0.0, 0.0]
            for (axis, value) in [px, py].enumerated() {
                let total = Double(value) / ppp + pointCarry[axis]
                out[axis] = total.rounded(.towardZero)
                pointCarry[axis] = total - out[axis]
            }
            return (out[0], out[1])
        }
    }

    static func travel(_ packets: [(Int, Int)], events: Int, _ s: WindowsPointerSettings, displayPixelsPerPoint: Double = 1) -> [Double] {
        var mover = Mover(settings: s, displayPixelsPerPoint: displayPixelsPerPoint)
        var total = [0.0, 0.0]
        for i in 0..<events {
            let p = packets[i % packets.count]
            let (x, y) = mover.step(p.0, p.1)
            total[0] += x
            total[1] += y
        }
        return total
    }

    /// Final x of a leftward stroke that crosses from `right` into `left` at Strait's entry column.
    static func crossLeftX(from x0: Double, dx: Int, events: Int, border: Double, entry: Double, _ s: WindowsPointerSettings) -> Double {
        var mover = Mover(settings: s)
        var x = x0
        for _ in 0..<events {
            let next = x + mover.step(dx, 0).0
            x = x >= border && next < border ? entry : next
        }
        return x
    }

    static func wheelLines(_ notches: [(direction: Int, gapMs: Double)], _ s: WindowsWheelSettings) -> [Int] {
        var streak = 0, last = 0
        return notches.map { n in
            if n.gapMs > s.strokeGapMs || n.direction != last { streak = 0 }
            streak += 1
            last = n.direction
            guard s.speedUp else { return n.direction * s.linesPerNotch }
            return n.direction * min(max(s.maxLines, s.linesPerNotch), s.linesPerNotch + (streak - 1) / max(s.notchesPerStep, 1))
        }
    }
}

// MARK: Config and status

func readStatus() throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: statusURL)) as? [String: Any] else {
        throw Failure(description: "status.json is not an object")
    }
    return object
}

func modification(of url: URL) -> Double {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
}

func write(_ config: StraitConfig) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(config).write(to: configURL, options: .atomic)
    let written = modification(of: configURL)
    let deadline = Date().addingTimeInterval(4)
    while Date() < deadline {
        if let loaded = try? readStatus()["configModified"] as? Double, abs(loaded - written) < 0.001 {
            Thread.sleep(forTimeInterval: 0.1)
            return
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    throw Failure(description: "Strait did not reload its config within 4 s; is it running?")
}

func feelCounter(_ key: String) throws -> Double {
    Thread.sleep(forTimeInterval: 0.7)
    let feel = try readStatus()["windowsFeel"] as? [String: Any]
    return ((feel?["pointer"] as? [String: Any])?[key] as? NSNumber)?.doubleValue ?? -1
}

// MARK: Observer: counts delivered moves (not Strait's own), captures our wheel events

final class Observer {
    private let lock = NSLock()
    private var moves = 0
    private var wheel: [(lines: Int64, fixed: Double, points: Int64)] = []

    var delivered: Int { lock.lock(); defer { lock.unlock() }; return moves }

    func takeWheel() -> [(lines: Int64, fixed: Double, points: Int64)] {
        lock.lock(); defer { lock.unlock() }
        let out = wheel
        wheel = []
        return out
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let mark = event.getIntegerValueField(.eventSourceUserData)
        if type == .mouseMoved {
            if mark != straitMoveMark { moves += 1 }
            return true
        }
        guard type == .scrollWheel, mark == wheelMark else { return true }
        wheel.append((event.getIntegerValueField(.scrollWheelEventDeltaAxis1), event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
                      event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)))
        return false
    }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        var created = false
        let thread = Thread {
            let mask: CGEventMask = (1 << CGEventMask(CGEventType.mouseMoved.rawValue)) | (1 << CGEventMask(CGEventType.scrollWheel.rawValue))
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, info in
                    let observer = Unmanaged<Observer>.fromOpaque(info!).takeUnretainedValue()
                    return observer.handle(type, event) ? Unmanaged.passUnretained(event) : nil
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
            else { ready.signal(); return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            created = true
            ready.signal()
            CFRunLoopRun()
        }
        thread.start()
        ready.wait()
        if !created { throw Failure(description: "cannot create the observer tap; grant this terminal Accessibility access") }
    }
}

let observer = Observer()

// MARK: Posting

func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

func elapsedMs(_ since: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e6 }

/// One HID-level move of (dx, dy) counts from the live cursor, posted once the last was delivered.
func move(_ dx: Int, _ dy: Int, mark: Int64 = 0) {
    let before = observer.delivered
    let sent = DispatchTime.now()
    let here = cursor()
    let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: here.x + CGFloat(dx), y: here.y + CGFloat(dy)), mouseButton: .left)!
    e.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx))
    e.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy))
    if mark != 0 { e.setIntegerValueField(.eventSourceUserData, value: mark) }
    e.post(tap: .cghidEventTap)
    while observer.delivered == before && elapsedMs(sent) < 50 { usleep(100) }
}

func place(_ p: CGPoint) {
    CGWarpMouseCursorPosition(p)
    usleep(200_000)
}

/// Posts `events` packets at `rate` Hz from where the cursor is; returns every position after a packet.
func stroke(_ packets: [(Int, Int)], events: Int, rate: Double = 125, mark: Int64 = 0) -> (path: [CGPoint], foreign: Int) {
    let before = observer.delivered
    var path: [CGPoint] = []
    for i in 0..<events {
        let began = DispatchTime.now()
        let p = packets[i % packets.count]
        move(p.0, p.1, mark: mark)
        path.append(cursor())
        let left = 1000 / rate - elapsedMs(began)
        if left > 0 { usleep(useconds_t(left * 1000)) }
    }
    usleep(150_000)
    path.append(cursor())
    return (path, observer.delivered - before - events)
}

/// Runs `body` until no real mouse motion slipped in, up to three times.
func isolated<T>(_ body: () throws -> (T, foreign: Int)) throws -> (T, retries: Int) {
    for attempt in 0..<3 {
        let r = try body()
        if r.foreign <= 0 { return (r.0, attempt) }
    }
    throw Failure(description: "the real mouse kept moving during the test; keep hands off and run again")
}

func scroll(_ notches: [(direction: Int, gapMs: Double)], continuous: Bool = false) -> [(lines: Int64, fixed: Double, points: Int64)] {
    _ = observer.takeWheel()
    for n in notches {
        usleep(useconds_t(n.gapMs * 1000))
        let e = CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line, wheelCount: 1,
                        wheel1: Int32(continuous ? 7 * n.direction : n.direction), wheel2: 0, wheel3: 0)!
        e.setIntegerValueField(.eventSourceUserData, value: wheelMark)
        if continuous { e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) }
        e.post(tap: .cghidEventTap)
    }
    usleep(300_000)
    return observer.takeWheel()
}

// MARK: Geometry

struct Pair {
    var left: RuntimeDisplay
    var right: RuntimeDisplay
}

func pair(_ config: StraitConfig) throws -> Pair {
    guard let rows = try readStatus()["displays"] as? [[String: Any]] else { throw Failure(description: "no displays in status") }
    let displays: [RuntimeDisplay] = rows.compactMap { d in
        guard let id = d["id"] as? UInt32, let f = d["frame"] as? [Double], let p = d["panel"] as? [Double] else { return nil }
        let panel = CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
        return RuntimeDisplay(id: id, frame: CGRect(x: f[0], y: f[1], width: f[2], height: f[3]), panel: panel, outer: panel)
    }.sorted { $0.frame.minX < $1.frame.minX }
    guard displays.count == 2, displays[0].frame.maxX == displays[1].frame.minX else {
        throw Failure(description: "skip: needs two displays side by side")
    }
    return Pair(left: displays[0], right: displays[1])
}

/// A 600 x 337.5 mm virtual panel right of the main display, its top 128 mm above the MacBook's:
/// the upper part of its left edge has no neighbour, the lower part crosses.
func addVirtualDisplay(to config: StraitConfig) throws -> StraitConfig {
    let name = "Strait E2E Display"
    let id = vd_create(1920, 1080, 600, 337.5, name)
    guard id != 0 else { throw Failure(description: "skip: macOS refused a virtual display") }
    let main = CGDisplayBounds(CGMainDisplayID())
    var change: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&change)
    CGConfigureDisplayOrigin(change, id, Int32(main.maxX), Int32(main.minY - 200))
    CGCompleteDisplayConfiguration(change, .forSession)
    let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(id)"
    var next = config
    next.displays.removeAll { $0.uuid == uuid || $0.name == name }
    next.displays.append(DisplayLayout(name: name, uuid: uuid, x: 0, y: 0, width: 600, height: 337.5, bezel: Bezel(left: 10)))
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        try write(next)
        if (try? pair(next)) != nil { return next }
    }
    throw Failure(description: "Strait did not pick up the virtual display within 8 s")
}

func mapY(_ y: Double, from: RuntimeDisplay, to: RuntimeDisplay) -> Double {
    let mm = from.toMillimetres(CGPoint(x: from.frame.minX, y: y)).y
    return to.toPoints(CGPoint(x: to.panel.minX, y: mm)).y
}

func pointsY(_ mm: Double, on d: RuntimeDisplay) -> Double {
    d.toPoints(CGPoint(x: d.panel.minX, y: mm)).y
}

func nativePixelsPerPoint(_ display: CGDirectDisplayID) -> Double {
    let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
    let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
    let native = modes.first { $0.ioFlags & 0x0200_0000 != 0 } ?? modes.max { $0.pixelWidth < $1.pixelWidth }
    let width = CGDisplayBounds(display).width
    return native.map { Double($0.pixelWidth) / width } ?? 1
}

func fmt(_ p: CGPoint) -> String { String(format: "(%.0f, %.0f)", p.x, p.y) }

// MARK: Run

let savedConfig = try Data(contentsOf: configURL)
let savedPointer = cursor()
func restore() {
    try? savedConfig.write(to: configURL, options: .atomic)
    CGWarpMouseCursorPosition(savedPointer)
}
signal(SIGINT) { _ in restore(); exit(130) }
signal(SIGTERM) { _ in restore(); exit(143) }

var results: [Result] = []
var appStatus: [String: Any] = [:]

func scenario(_ name: String, _ body: () throws -> Result) {
    do {
        let r = try body()
        results.append(r)
        print("\(r.passed ? "pass" : "FAIL")  \(r.name)")
    } catch let f as Failure where f.description.hasPrefix("skip:") {
        results.append(Result(name: name, passed: true, detail: "skipped:" + f.description.dropFirst(5)))
    } catch {
        results.append(Result(name: name, passed: false, detail: "\(error)"))
        print("FAIL  \(name): \(error)")
    }
    fflush(stdout)
}

do {
    try observer.start()
    let quietBefore = observer.delivered
    Thread.sleep(forTimeInterval: 2)
    guard observer.delivered == quietBefore else {
        throw Failure(description: "the real mouse moved in the last 2 s; keep hands off and run again")
    }
    let original = try JSONDecoder().decode(StraitConfig.self, from: savedConfig)
    var base = original
    base.enabled = true
    base.resistance = 0
    base.cornerCrossing = 0
    base.loopHorizontal = false
    base.loopVertical = false
    base.windowsFeel = WindowsFeelConfig()
    base.windowsFeel.pointer.devices = ["strait-feel-e2e-matches-no-device"]
    base.windowsFeel.pointer.windowsDPI = 96
    base.windowsFeel.pointer.pixelsPerPoint = ts3400PixelsPerPoint
    base.windowsFeel.curveSyntheticPointer = true
    var curved = base
    curved.windowsFeel.pointer.enabled = true
    let main = CGDisplayBounds(CGMainDisplayID())

    func straight(_ name: String, _ config: StraitConfig, _ packets: [(Int, Int)], events: Int, rate: Double = 125, expected: [Double]) -> Result {
        do {
            let ((travel), retries) = try isolated { () -> ([Double], foreign: Int) in
                try write(config)
                let sx = packets.map(\.0).reduce(0, +).signum(), sy = packets.map(\.1).reduce(0, +).signum()
                place(CGPoint(x: main.midX - 300 * CGFloat(sx), y: main.midY - 150 * CGFloat(sy)))
                let start = cursor()
                let r = stroke(packets, events: events, rate: rate)
                let end = r.path.last!
                return ([end.x - start.x, end.y - start.y], r.foreign)
            }
            let error = zip(travel, expected).map { abs($0 - $1) }.max() ?? .infinity
            return Result(name: name, passed: error <= 1, detail: "travel \(travel) expected \(expected)", retries: retries)
        } catch {
            return Result(name: name, passed: false, detail: "\(error)")
        }
    }

    let s = curved.windowsFeel.pointer
    scenario("pointer off: travel equals counts") { straight("pointer off: travel equals counts", base, [(6, 0)], events: 40, expected: [240, 0]) }
    let curves: [(String, [(Int, Int)], Int, Double)] = [
        ("slow, 1 count @125 Hz", [(1, 0)], 120, 125),
        ("medium, 6 counts @125 Hz", [(6, 0)], 40, 125),
        ("fast flick, 25 counts @125 Hz", [(25, 0)], 16, 125),
        ("diagonal up-left, (-3,-4) @125 Hz", [(-3, -4)], 60, 125),
        ("back and forth, remainders carry", [(2, 0), (2, 0), (-1, 0), (2, 0), (-1, 0)], 100, 125),
        ("slow drift @1000 Hz with zero reports", [(1, 0), (1, 0), (0, 1), (0, 0), (1, 0), (0, 0)], 300, 1000),
    ]
    for (name, packets, events, rate) in curves {
        scenario(name) { straight("pointer curve: \(name)", curved, packets, events: events, rate: rate, expected: Reference.travel(packets, events: events, s)) }
    }
    var sameSize = curved
    sameSize.windowsFeel.pointer.windowsDPI = nil
    sameSize.windowsFeel.pointer.pixelsPerPoint = nil
    scenario("same size") {
        straight("pointer curve: same UI size as macOS, (4,3)", sameSize, [(4, 3)], events: 50,
                 expected: Reference.travel([(4, 3)], events: 50, sameSize.windowsFeel.pointer, displayPixelsPerPoint: nativePixelsPerPoint(CGMainDisplayID())))
    }
    scenario("throughput") {
        try write(curved)
        let before = try feelCounter("curved")
        let (_, retries) = try isolated { () -> (Int, foreign: Int) in
            place(CGPoint(x: main.midX - 400, y: main.midY))
            return (0, stroke([(1, 0)], events: 500, rate: 1000).foreign)
        }
        let handled = (try feelCounter("curved") - before) / Double(retries + 1)
        let mean = try feelCounter("meanBusyUs")
        return Result(name: "pointer throughput: 500 moves @1000 Hz", passed: handled == 500 && mean < 500,
                      detail: "curved \(Int(handled)) of 500, mean callback \(Int(mean)) us", retries: retries)
    }
    var unmatched = curved
    unmatched.windowsFeel.curveSyntheticPointer = false
    scenario("device filter") { straight("pointer device filter: an unchosen source passes through", unmatched, [(6, 0)], events: 40, expected: [240, 0]) }

    // Crossing with the curve on: one owner moves the cursor.
    var crossing = curved
    var virtualAdded = false
    if (try? pair(curved)) == nil {
        do {
            crossing = try addVirtualDisplay(to: curved)
            virtualAdded = true
            print("using a virtual display for the crossing scenarios")
        } catch {
            print("no second display: \(error)")
        }
    }
    scenario("cross slow") {
        try write(crossing)
        let p = try pair(crossing)
        let overlap = max(p.left.panel.minY, p.right.panel.minY)...min(p.left.panel.maxY, p.right.panel.maxY)
        let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
        let x0 = p.right.frame.minX + 60
        let events = 70
        let (path, retries) = try isolated { () -> ([CGPoint], foreign: Int) in
            try write(crossing)
            place(CGPoint(x: x0, y: y))
            let r = stroke([(-3, 0)], events: events)
            return (r.path, r.foreign)
        }
        let end = path.last!
        let expectedX = Reference.crossLeftX(from: x0, dx: -3, events: events, border: p.right.frame.minX, entry: p.left.frame.maxX - 1, s)
        let expectedY = mapY(y, from: p.right, to: p.left)
        let ok = p.left.containsPoint(end) && abs(end.x - expectedX) <= 1 && abs(end.y - expectedY) <= 3
        return Result(name: "crossing, curve on: slow stroke lands at the physical height and keeps the curve",
                      passed: ok, detail: "end \(fmt(end)), expected (\(Int(expectedX)), \(Int(expectedY)))", retries: retries)
    }
    scenario("cross fast") {
        let p = try pair(crossing)
        let overlap = max(p.left.panel.minY, p.right.panel.minY)...min(p.left.panel.maxY, p.right.panel.maxY)
        let y = pointsY(overlap.lowerBound + (overlap.upperBound - overlap.lowerBound) * 0.3, on: p.right)
        let x0 = p.right.frame.minX + 300
        let (path, retries) = try isolated { () -> ([CGPoint], foreign: Int) in
            try write(crossing)
            place(CGPoint(x: x0, y: y))
            let r = stroke([(-25, 0)], events: 12)
            return (r.path, r.foreign)
        }
        let end = path.last!
        let expectedX = Reference.crossLeftX(from: x0, dx: -25, events: 12, border: p.right.frame.minX, entry: p.left.frame.maxX - 1, s)
        let biggestStep = zip(path, path.dropFirst()).filter { p.left.containsPoint($0.0) && p.left.containsPoint($0.1) }.map { abs($0.1.x - $0.0.x) }.max() ?? 0
        let ok = p.left.containsPoint(end) && abs(end.x - expectedX) <= 1
        return Result(name: "crossing, curve on: a fast flick crosses without being flung",
                      passed: ok, detail: String(format: "end x %.0f, expected %.0f; biggest step after crossing %.0f", end.x, expectedX, biggestStep), retries: retries)
    }
    scenario("hold blocked edge") {
        let p = try pair(crossing)
        guard p.right.panel.minY + 25 < p.left.panel.minY || p.right.panel.maxY - 25 > p.left.panel.maxY else {
            throw Failure(description: "skip: the right display has no left edge without a physical neighbour")
        }
        let mm = p.right.panel.minY + 25 < p.left.panel.minY ? (p.right.panel.minY + p.left.panel.minY) / 2 : (p.right.panel.maxY + p.left.panel.maxY) / 2
        let y = pointsY(mm, on: p.right)
        let (path, retries) = try isolated { () -> ([CGPoint], foreign: Int) in
            try write(crossing)
            place(CGPoint(x: p.right.frame.minX + 60, y: y))
            let r = stroke([(-6, 0)], events: 50)
            return (r.path, r.foreign)
        }
        let tail = path.suffix(25)
        let spread = (tail.map(\.x).max()! - tail.map(\.x).min()!) + (tail.map(\.y).max()! - tail.map(\.y).min()!)
        let end = path.last!
        let ok = path.allSatisfy { p.right.containsPoint($0) } && end.x <= p.right.frame.minX + 3 && abs(end.y - y) <= 1 && spread <= 1
        return Result(name: "crossing, curve on: pushing into a blocked edge holds still",
                      passed: ok, detail: "end \(fmt(end)), jitter over the last 25 reports \(spread) pt", retries: retries)
    }
    scenario("slide bottom edge") {
        let p = try pair(crossing)
        let x0 = p.right.frame.midX - 300
        let y0 = p.right.frame.maxY - 15
        let events = 40
        let (path, retries) = try isolated { () -> ([CGPoint], foreign: Int) in
            try write(crossing)
            place(CGPoint(x: x0, y: y0))
            let r = stroke([(6, 3)], events: events)
            return (r.path, r.foreign)
        }
        let end = path.last!
        let xs = path.map(\.x)
        let backwards = zip(xs, xs.dropFirst()).map { $0.0 - $0.1 }.max() ?? 0
        let expectedX = x0 + Reference.travel([(6, 3)], events: events, s)[0]
        let ok = backwards <= 0 && end.y >= p.right.frame.maxY - 4 && end.y < p.right.frame.maxY && abs(end.x - expectedX) <= 2
        return Result(name: "crossing, curve on: sliding along a blocked bottom edge keeps moving, never back",
                      passed: ok, detail: String(format: "end %@, expected x %.0f; largest backward step %.0f", fmt(end), expectedX, backwards), retries: retries)
    }
    scenario("trackpad then mouse") {
        let p = try pair(crossing)
        let overlap = max(p.left.panel.minY, p.right.panel.minY)...min(p.left.panel.maxY, p.right.panel.maxY)
        let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
        let ((crossed, end), retries) = try isolated { () -> ((CGPoint, CGPoint), foreign: Int) in
            try write(crossing)
            place(CGPoint(x: p.right.frame.minX + 12, y: y))
            let pad = stroke([(-5, 0)], events: 3, mark: trackpadStandIn)
            let crossedAt = cursor()
            let mouse = stroke([(-6, 0)], events: 30)
            return ((crossedAt, mouse.path.last!), pad.foreign + mouse.foreign)
        }
        let expectedX = crossed.x + Reference.travel([(-6, 0)], events: 30, s)[0]
        let ok = p.left.containsPoint(crossed) && abs(end.x - expectedX) <= 1 && abs(end.y - crossed.y) <= 1
        return Result(name: "crossing: the trackpad crosses on its last report, then the mouse carries on curved from the entry",
                      passed: ok, detail: "crossed at \(fmt(crossed)), end \(fmt(end)), expected x \(Int(expectedX))", retries: retries)
    }

    if virtualAdded {
        vd_destroy_all()
        Thread.sleep(forTimeInterval: 1.5)
    }

    // Wheel
    var wheelOn = base
    wheelOn.windowsFeel.wheel.enabled = true
    func checkWheel(_ name: String, _ got: [(lines: Int64, fixed: Double, points: Int64)], expected: [Int], macLinesPerLine: Double?) -> Result {
        let lines = got.map { Int($0.lines) }
        let fixedOK = macLinesPerLine.map { k in got.allSatisfy { abs($0.fixed - Double($0.lines) * k) < 0.01 } } ?? true
        return Result(name: name, passed: lines == expected && fixedOK,
                      detail: "lines \(lines) expected \(expected); fixed \(got.map { ($0.fixed * 100).rounded() / 100 })")
    }
    let k = 100.0 / 3.0 / 40.0
    scenario("wheel constant") {
        try write(wheelOn)
        let quick = (0..<10).map { _ in (direction: -1, gapMs: 30.0) }
        return checkWheel("wheel: every notch is 3 Windows lines (2.5 Mac lines, 100 points in Chrome and Safari), quick or not",
                          scroll(quick), expected: Reference.wheelLines(quick, wheelOn.windowsFeel.wheel), macLinesPerLine: k)
    }
    var speedUp = wheelOn
    speedUp.windowsFeel.wheel.speedUp = true
    scenario("wheel speed up") {
        try write(speedUp)
        let notches = (0..<6).map { _ in (direction: 1, gapMs: 30.0) } + [(direction: 1, gapMs: 250.0)] + (0..<2).map { _ in (direction: 1, gapMs: 30.0) }
            + (0..<3).map { _ in (direction: -1, gapMs: 30.0) }
        return checkWheel("wheel, speed-up option: quick strokes add a line every 2 notches; a pause or reversal restarts",
                          scroll(notches), expected: Reference.wheelLines(notches, speedUp.windowsFeel.wheel), macLinesPerLine: k)
    }
    scenario("wheel continuous") {
        try write(wheelOn)
        let got = scroll((0..<6).map { _ in (direction: 1, gapMs: 15.0) }, continuous: true)
        return Result(name: "wheel: continuous (trackpad) scrolling passes through", passed: got.count == 6 && got.allSatisfy { $0.points == 7 },
                      detail: "point deltas \(got.map(\.points)) expected six 7s")
    }
    scenario("wheel off") {
        try write(base)
        return checkWheel("wheel off: one line per notch passes through", scroll((0..<4).map { _ in (direction: 1, gapMs: 30.0) }), expected: [1, 1, 1, 1], macLinesPerLine: nil)
    }
    appStatus = (try? readStatus()) ?? [:]
} catch {
    results.append(Result(name: "harness", passed: false, detail: "\(error)"))
}
restore()

let passed = results.allSatisfy(\.passed)
let report: [String: Any] = [
    "time": ISO8601DateFormatter().string(from: Date()),
    "passed": passed,
    "results": results.map { ["name": $0.name, "passed": $0.passed, "detail": $0.detail, "retriesAfterForeignInput": $0.retries] },
    "appStatus": appStatus,
]
try? FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: reportURL)
for r in results {
    print("\(r.passed ? "PASS" : "FAIL") \(r.name): \(r.detail)\(r.retries > 0 ? " (re-run \(r.retries)x after real mouse input)" : "")")
}
print("report: \(reportURL.path)")
exit(passed ? 0 : 1)
