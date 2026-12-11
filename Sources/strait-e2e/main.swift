import ApplicationServices
import CShims
import CoreGraphics
import Foundation
import StraitCore
import VirtualDisplay

// End-to-end check of a running Strait.app: posts real relative HID moves, reads where the
// pointer ends, and writes build/e2e-report.json. Needs two displays side by side.

let directory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Strait", isDirectory: true)
let configURL = directory.appendingPathComponent("config.json")
let statusURL = directory.appendingPathComponent("status.json")
let reportURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/e2e-report.json")

struct Failure: Error, CustomStringConvertible {
    let description: String
}

struct Result: Codable {
    var name: String
    var catches: [String]
    var passed: Bool
    var skipped: Bool
    var detail: String
    var start: [Double]?
    var end: [Double]?
}

func readStatus() throws -> [String: Any] {
    let data = try Data(contentsOf: statusURL)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw Failure(description: "status.json is not an object")
    }
    return object
}

func pointer() -> CGPoint {
    CGEvent(source: nil)?.location ?? .zero
}

func sleep(_ seconds: Double) {
    Thread.sleep(forTimeInterval: seconds)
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
        if let loaded = try? readStatus()["configModified"] as? Double, loaded > written - 0.001 { return }
        sleep(0.1)
    }
    throw Failure(description: "Strait did not reload the config within 4 s")
}

func place(_ p: CGPoint) {
    CGWarpMouseCursorPosition(p)
    CGAssociateMouseAndMouseCursorPosition(1)
    sleep(0.25)
    _ = strait_hid_post_move(0, 0)
    sleep(0.05)
}

func setControl(_ down: Bool) {
    _ = strait_hid_set_control(down)
    sleep(0.05)
}

/// Posts `count` moves of (dx, dy) counts at 125 Hz, with Control held when asked, and returns
/// where the pointer ends.
func push(dx: Int32, dy: Int32, count: Int, control: Bool = false) -> CGPoint {
    if control { setControl(true) }
    defer { if control { setControl(false) } }
    for _ in 0..<count {
        _ = strait_hid_post_move(dx, dy)
        sleep(0.008)
    }
    sleep(0.15)
    return pointer()
}

// MARK: - Setup

guard strait_hid_open() else {
    print("Cannot open the HID event driver (needs Accessibility for this terminal).")
    exit(2)
}
_ = strait_disable_warp_suppression()

let status = try readStatus()
guard status["trusted"] as? Bool == true, status["tapRunning"] as? Bool == true else {
    print("Strait is not running with Accessibility access: \(status)")
    exit(2)
}
let originalData = try Data(contentsOf: configURL)
let original = try JSONDecoder().decode(StraitConfig.self, from: originalData)
let originalPointer = pointer()

var results: [Result] = []

func restore() {
    _ = strait_hid_set_control(false)
    try? originalData.write(to: configURL, options: .atomic)
    CGWarpMouseCursorPosition(originalPointer)
    CGAssociateMouseAndMouseCursorPosition(1)
    strait_hid_close()
}

func finish() -> Never {
    restore()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? encoder.encode(results).write(to: reportURL)
    let failed = results.filter { !$0.passed && !$0.skipped }
    for r in results {
        let mark = r.skipped ? "SKIP" : (r.passed ? "PASS" : "FAIL")
        print("\(mark)  \(r.name) [\(r.catches.joined(separator: ","))]  \(r.detail)")
    }
    print("\(results.count - failed.count)/\(results.count) passed or skipped; report: \(reportURL.path)")
    exit(failed.isEmpty ? 0 : 1)
}

for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig) { code in
        restore()
        exit(128 + code)
    }
}

// MARK: - Geometry from the running app

struct Pair {
    var left: RuntimeDisplay
    var right: RuntimeDisplay
}

func runtimeDisplays(_ config: StraitConfig) throws -> [RuntimeDisplay] {
    let status = try readStatus()
    guard let displays = status["displays"] as? [[String: Any]] else { throw Failure(description: "no displays in status") }
    return displays.compactMap { d in
        guard let id = d["id"] as? UInt32, let f = d["frame"] as? [Double], let p = d["panel"] as? [Double] else { return nil }
        let panel = CGRect(x: p[0], y: p[1], width: p[2], height: p[3])
        let layout = config.displays.first { abs($0.panel(reference: config.referenceDistance).minX - panel.minX) < 0.01 && abs($0.panel(reference: config.referenceDistance).minY - panel.minY) < 0.01 }
        let outer = layout?.outer(reference: config.referenceDistance) ?? panel
        return RuntimeDisplay(id: id, frame: CGRect(x: f[0], y: f[1], width: f[2], height: f[3]), panel: panel, outer: outer)
    }
}

func pair(_ config: StraitConfig) throws -> Pair {
    let displays = try runtimeDisplays(config).sorted { $0.frame.minX < $1.frame.minX }
    guard displays.count == 2, displays[0].frame.maxX == displays[1].frame.minX,
          displays[0].panel.maxX <= displays[1].panel.minX + 1
    else { throw Failure(description: "needs exactly two displays side by side, left to right in both the system arrangement and the layout") }
    return Pair(left: displays[0], right: displays[1])
}

/// The y on `to` at the same physical height as `y` on `from`.
func mapY(_ y: Double, from: RuntimeDisplay, to: RuntimeDisplay) -> Double {
    let mm = from.toMillimetres(CGPoint(x: from.frame.minX, y: y)).y
    return to.toPoints(CGPoint(x: to.panel.minX, y: mm)).y
}

func pointsY(_ mm: Double, on d: RuntimeDisplay) -> Double {
    d.toPoints(CGPoint(x: d.panel.minX, y: mm)).y
}

// MARK: - Scenarios

let only = ProcessInfo.processInfo.environment["STRAIT_E2E_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }

func run(_ name: String, catches: [String], config: StraitConfig, _ body: (Pair) throws -> (Bool, String, CGPoint?, CGPoint?)) {
    if let only, !only.contains(name) { return }
    do {
        try write(config)
        let p = try pair(config)
        let (passed, detail, start, end) = try body(p)
        results.append(Result(name: name, catches: catches, passed: passed, skipped: false, detail: detail,
                              start: start.map { [$0.x, $0.y] }, end: end.map { [$0.x, $0.y] }))
        print("\(passed ? "pass" : "FAIL")  \(name)")
        fflush(stdout)
    } catch let failure as Failure where failure.description.hasPrefix("skip:") {
        results.append(Result(name: name, catches: catches, passed: true, skipped: true, detail: String(failure.description.dropFirst(5))))
    } catch {
        results.append(Result(name: name, catches: catches, passed: false, skipped: false, detail: "\(error)"))
    }
}

func skip(_ why: String) -> Failure { Failure(description: "skip:" + why) }

func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

var base = original
if (try? pair(base)) == nil {
    let name = "Strait E2E Display"
    let id = vd_create(1920, 1080, 600, 337.5, name)
    if id != 0 {
        let main = CGDisplayBounds(CGMainDisplayID())
        var change: CGDisplayConfigRef?
        CGBeginDisplayConfiguration(&change)
        CGConfigureDisplayOrigin(change, id, Int32(main.maxX), Int32(main.minY - 200))
        CGCompleteDisplayConfiguration(change, .forSession)
        let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(id)"
        base.displays.removeAll { $0.uuid == uuid || $0.name == name }
        base.displays.append(DisplayLayout(name: name, uuid: uuid, x: 0, y: 0, width: 600, height: 337.5, bezel: Bezel(left: 10)))
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, (try? pair(base)) == nil {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            try? write(base)
        }
        print("using a virtual display right of the main display")
    }
}
base.enabled = true
base.cornerCrossing = 0
base.crossingSpeed = 0
base.crossBackDelay = 0
base.loopHorizontal = false
base.loopVertical = false

// Gain: points of travel per HID count, measured inside the right display.
var gain = 1.0
do {
    try write(base)
    let p = try pair(base)
    let start = CGPoint(x: p.right.frame.midX, y: p.right.frame.midY)
    place(start)
    let end = push(dx: -5, dy: 0, count: 20)
    gain = max(abs(end.x - start.x) / 100, 0.05)
    results.append(Result(name: "gain-control", catches: [], passed: true, skipped: false,
                          detail: String(format: "%.3f points per count", gain), start: [start.x, start.y], end: [end.x, end.y]))
} catch {
    results.append(Result(name: "gain-control", catches: [], passed: false, skipped: false, detail: "\(error)"))
    finish()
}

/// Counts needed to travel `points` at the measured gain.
func counts(_ points: Double) -> Int { max(1, Int((points / gain).rounded(.up))) }

func overlapMM(_ p: Pair) -> ClosedRange<Double>? {
    let low = max(p.left.panel.minY, p.right.panel.minY)
    let high = min(p.left.panel.maxY, p.right.panel.maxY)
    return low < high ? low...high : nil
}

func crossLeft(_ p: Pair, startY: Double) -> (CGPoint, CGPoint) {
    let start = CGPoint(x: p.right.frame.minX + 40, y: startY)
    place(start)
    let step: Int32 = 5
    let travel = 140.0
    let end = push(dx: -step, dy: 0, count: counts(travel) / Int(step) + 1)
    return (start, end)
}

run("straight-cross-mid", catches: ["F1", "F4"], config: base) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
    let (start, end) = crossLeft(p, startY: y)
    let expected = mapY(y, from: p.right, to: p.left)
    let onLeft = p.left.containsPoint(end)
    let travelled = end.x < p.left.frame.maxX - 20
    return (onLeft && near(end.y, expected, 3) && travelled,
            String(format: "end y %.1f, expected %.1f; %.0f points past the border", end.y, expected, p.left.frame.maxX - end.x), start, end)
}

run("straight-cross-back", catches: ["F2"], config: base) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let y = pointsY(overlap.lowerBound + (overlap.upperBound - overlap.lowerBound) * 0.3, on: p.left)
    let start = CGPoint(x: p.left.frame.maxX - 40, y: y)
    place(start)
    let forward = push(dx: 5, dy: 0, count: counts(140) / 5 + 1)
    let back = push(dx: -5, dy: 0, count: counts(abs(forward.x - p.right.frame.minX) + 40) / 5)
    let ok = p.right.containsPoint(forward) && p.left.containsPoint(back) && near(back.y, y, 3)
    return (ok, String(format: "out %.1f -> back %.1f (start %.1f)", forward.y, back.y, y), start, back)
}

func unmatchedLeftEdgeY(_ p: Pair, margin: Double = 25) -> Double? {
    if p.right.panel.minY + margin < p.left.panel.minY {
        return pointsY((p.right.panel.minY + p.left.panel.minY) / 2, on: p.right)
    }
    if p.right.panel.maxY - margin > p.left.panel.maxY {
        return pointsY((p.right.panel.maxY + p.left.panel.maxY) / 2, on: p.right)
    }
    return nil
}

run("blocked-unmatched-edge", catches: ["F6", "F9"], config: base) { p in
    guard let y = unmatchedLeftEdgeY(p) else { throw skip("the right display has no edge without a physical neighbour") }
    let start = CGPoint(x: p.right.frame.minX + 30, y: y)
    place(start)
    let end = push(dx: -5, dy: 0, count: 40 + counts(30) / 5)
    let ok = p.right.containsPoint(end) && end.x <= p.right.frame.minX + 3 && near(end.y, y, 1)
    return (ok, String(format: "end (%.1f, %.1f)", end.x, end.y), start, end)
}

run("fast-push-blocked", catches: ["F5"], config: base) { p in
    guard let y = unmatchedLeftEdgeY(p) else { throw skip("the right display has no edge without a physical neighbour") }
    let start = CGPoint(x: p.right.frame.minX + 200, y: y)
    place(start)
    let end = push(dx: -80, dy: 0, count: 8)
    let ok = p.right.containsPoint(end) && end.x <= p.right.frame.minX + 3
    return (ok, String(format: "end (%.1f, %.1f)", end.x, end.y), start, end)
}

run("cross-from-free-edge", catches: ["F7"], config: base) { p in
    let systemLow = max(p.left.frame.minY, p.right.frame.minY)
    let systemHigh = min(p.left.frame.maxY, p.right.frame.maxY)
    let candidates = stride(from: p.left.frame.minY + 5, to: p.left.frame.maxY - 5, by: 5).filter { y in
        let outsideSystem = y < systemLow || y >= systemHigh
        let mm = p.left.toMillimetres(CGPoint(x: p.left.frame.minX, y: y)).y
        return outsideSystem && mm > p.right.panel.minY + 2 && mm < p.right.panel.maxY - 2
    }
    guard let y = candidates.first else { throw skip("no free edge in the system arrangement faces a physical neighbour") }
    let start = CGPoint(x: p.left.frame.maxX - 30, y: y)
    place(start)
    let end = push(dx: 5, dy: 0, count: counts(120) / 5 + 1)
    let expected = mapY(y, from: p.left, to: p.right)
    return (p.right.containsPoint(end) && near(end.y, expected, 3),
            String(format: "end y %.1f, expected %.1f", end.y, expected), start, end)
}

run("diagonal-through-bezel", catches: ["F3"], config: base) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let gapMM = p.right.panel.minX - p.left.panel.maxX
    guard gapMM > 5 else { throw skip("panels closer than 5 mm: a diagonal shows no bezel effect") }
    let startMM = overlap.lowerBound + (overlap.upperBound - overlap.lowerBound) * 0.25
    let start = CGPoint(x: p.right.frame.minX + 40, y: pointsY(startMM, on: p.right))
    place(start)
    let end = push(dx: -6, dy: 3, count: counts(160) / 6 + 1)
    guard p.left.containsPoint(end) else { return (false, String(format: "did not cross: (%.1f, %.1f)", end.x, end.y), start, end) }
    let r = 3.0 / -6.0
    let exitY = start.y + r * (p.right.frame.minX - start.x)
    let exitMM = p.right.toMillimetres(CGPoint(x: p.right.frame.minX, y: exitY)).y
    let slopeMM = (3 * p.right.panel.height / p.right.frame.height) / (6 * p.right.panel.width / p.right.frame.width)
    let entryY = pointsY(exitMM + slopeMM * gapMM, on: p.left)
    let observedEntryY = end.y - r * (end.x - (p.left.frame.maxX - 1))
    let withoutBezel = pointsY(exitMM, on: p.left)
    return (near(observedEntryY, entryY, 3),
            String(format: "entry y %.1f, expected %.1f (%.1f if the bezel were ignored)", observedEntryY, entryY, withoutBezel), start, end)
}

func cornerScenario(_ name: String, crossing: Double, expectCross: Bool) {
    var config = base
    config.cornerCrossing = crossing
    run(name, catches: ["F10"], config: config) { p in
        guard p.right.panel.minY + 30 < p.left.panel.minY else { throw skip("the left display does not start lower than the right one") }
        let missMM = 15.0
        let y = pointsY(p.left.panel.minY - missMM, on: p.right)
        let start = CGPoint(x: p.right.frame.minX + 30, y: y)
        place(start)
        let end = push(dx: -5, dy: 0, count: counts(120) / 5 + 1)
        let crossed = p.left.containsPoint(end)
        let atCorner = near(end.y, p.left.frame.minY, 2)
        let ok = expectCross ? (crossed && atCorner) : (!crossed && p.right.containsPoint(end))
        return (ok, String(format: "miss %.0f mm, corner crossing %.0f mm: end (%.1f, %.1f)", missMM, crossing, end.x, end.y), start, end)
    }
}
cornerScenario("corner-within", crossing: 25, expectCross: true)
cornerScenario("corner-beyond", crossing: 8, expectCross: false)

/// Counts per 125 Hz report that move the pointer at `mmPerSecond` across the right display.
func countsPerReport(_ p: Pair, mmPerSecond: Double) -> Int32 {
    let mmPerPoint = p.right.panel.width / p.right.frame.width
    return Int32(max(1, (mmPerSecond / (gain * mmPerPoint * 125)).rounded()))
}

let crossingSpeed = 200.0

func speedScenario(_ name: String, catches: [String], mmPerSecond: Double, control: Bool, expectCross: Bool) {
    var config = base
    config.crossingSpeed = crossingSpeed
    run(name, catches: catches, config: config) { p in
        guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
        let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
        let start = CGPoint(x: p.right.frame.minX + 60, y: y)
        place(start)
        let step = countsPerReport(p, mmPerSecond: mmPerSecond)
        let end = push(dx: -step, dy: 0, count: counts(60 + 250) / Int(step) + 1, control: control)
        let crossed = p.left.containsPoint(end)
        let ok = expectCross ? crossed : (!crossed && end.x <= p.right.frame.minX + 3)
        return (ok, String(format: "%d counts per report (~%.0f mm/s, needs %.0f)%@: end (%.1f, %.1f)",
                           step, mmPerSecond, crossingSpeed, control ? " with Control" : "", end.x, end.y), start, end)
    }
}
speedScenario("speed-slow-holds", catches: ["F11"], mmPerSecond: 60, control: false, expectCross: false)
speedScenario("speed-fast-crosses", catches: ["F11"], mmPerSecond: 700, control: false, expectCross: true)
speedScenario("speed-ctrl-forces", catches: ["F12"], mmPerSecond: 60, control: true, expectCross: true)

var speedConfig = base
speedConfig.crossingSpeed = crossingSpeed
run("speed-stale-flick-holds", catches: ["F20"], config: speedConfig) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
    let start = CGPoint(x: p.right.frame.minX + 320, y: y)
    place(start)
    let fast = countsPerReport(p, mmPerSecond: 700)
    let flicked = push(dx: -fast, dy: 0, count: counts(150) / Int(fast))
    guard flicked.x > p.right.frame.minX + 60 else { return (false, "the flick reached the edge; nothing tested", start, flicked) }
    sleep(0.2)
    let slow = countsPerReport(p, mmPerSecond: 60)
    let end = push(dx: -slow, dy: 0, count: counts(flicked.x - p.right.frame.minX + 150) / Int(slow) + 1)
    let ok = !p.left.containsPoint(end) && end.x <= p.right.frame.minX + 3
    return (ok, String(format: "flick to x %.0f, pause 0.2 s, slow push: end (%.1f, %.1f)", flicked.x, end.x, end.y), start, end)
}

/// Crosses left by a few points, waits, then nudges back right by a few points.
func crossBackScenario(_ name: String, wait: Double, expectBack: Bool) {
    var config = base
    config.crossBackDelay = 0.5
    run(name, catches: ["F21"], config: config) { p in
        guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
        let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
        let start = CGPoint(x: p.right.frame.minX + 8, y: y)
        place(start)
        let over = push(dx: -2, dy: 0, count: counts(14) / 2 + 1)
        guard p.left.containsPoint(over) else { return (false, String(format: "did not cross: (%.1f, %.1f)", over.x, over.y), start, over) }
        sleep(wait)
        let end = push(dx: 2, dy: 0, count: counts(p.left.frame.maxX - over.x + 12) / 2 + 1)
        let back = p.right.containsPoint(end)
        return (back == expectBack, String(format: "crossed to x %.1f, waited %.2f s + 0.15 s settle, nudged back: end (%.1f, %.1f), delay 0.5 s",
                                           over.x, wait, end.x, end.y), start, end)
    }
}
crossBackScenario("cross-back-debounced", wait: 0, expectBack: false)
crossBackScenario("cross-back-after-delay", wait: 0.6, expectBack: true)

var holding = base
holding.crossingSpeed = 600
run("hold-steady", catches: ["F22"], config: holding) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
    let start = CGPoint(x: p.right.frame.minX + 10, y: y)
    place(start)
    let step = countsPerReport(p, mmPerSecond: 60)
    _ = push(dx: -step, dy: 0, count: counts(30) / Int(step) + 1)
    var xs: [Double] = []
    for _ in 0..<60 {
        _ = strait_hid_post_move(-step, 0)
        sleep(0.008)
        xs.append(pointer().x)
    }
    sleep(0.15)
    let end = pointer()
    let held = xs.sorted()[xs.count / 2]
    let steady = xs.filter { abs($0 - held) <= 0.5 }.count
    let ok = p.right.containsPoint(end) && Double(steady) >= 0.9 * Double(xs.count)
    return (ok, String(format: "%d of %d samples within 0.5 pt of x %.2f; spread %.2f to %.2f", steady, xs.count, held, xs.min() ?? 0, xs.max() ?? 0),
            start, end)
}

var looping = base
looping.loopHorizontal = true
run("loop-outer-edge", catches: ["F13"], config: looping) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
    let start = CGPoint(x: p.right.frame.maxX - 30, y: y)
    place(start)
    let end = push(dx: 5, dy: 0, count: counts(100) / 5 + 1)
    let expected = mapY(y, from: p.right, to: p.left)
    let ok = p.left.containsPoint(end) && end.x < p.left.frame.minX + 120 && near(end.y, expected, 3)
    return (ok, String(format: "end (%.1f, %.1f), expected near the left edge at y %.1f", end.x, end.y, expected), start, end)
}
run("loop-keeps-inner-crossing", catches: ["F13"], config: looping) { p in
    guard let overlap = overlapMM(p) else { throw skip("no physical overlap") }
    let y = pointsY((overlap.lowerBound + overlap.upperBound) / 2, on: p.right)
    let (start, end) = crossLeft(p, startY: y)
    let expected = mapY(y, from: p.right, to: p.left)
    return (p.left.containsPoint(end) && near(end.y, expected, 3) && end.x > p.left.frame.maxX - 400,
            String(format: "end (%.1f, %.1f)", end.x, end.y), start, end)
}

func displayUUID(_ id: UInt32) -> String {
    CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(id)"
}

func savedConfig(after written: StraitConfig) throws -> StraitConfig {
    try write(written)
    return try JSONDecoder().decode(StraitConfig.self, from: Data(contentsOf: configURL))
}

run("display-new-port", catches: ["F31", "F32", "F33"], config: base) { p in
    let uuid = displayUUID(p.right.id)
    guard let entry = base.displays.first(where: { $0.uuid == uuid }) else { throw skip("the right display has no entry") }
    let connectedUUIDs = [p.left.id, p.right.id].map(displayUUID)
    var onOldPort = entry
    onOldPort.uuid = "E2E-OLD-PORT"
    onOldPort.bezel = Bezel(top: 3, right: 4, bottom: 5, left: 6)
    var twin = onOldPort
    twin.uuid = "E2E-TWIN"
    twin.x += 2000
    let stranger = DisplayLayout(name: "Strait E2E Unplugged", uuid: "E2E-UNPLUGGED", x: 5000, y: 5000, width: 300, height: 200)
    var moved = base
    moved.displays.removeAll { $0.name == entry.name || !connectedUUIDs.contains($0.uuid ?? "") }
    moved.displays += [onOldPort, stranger]

    var ambiguous = moved
    ambiguous.displays.append(twin)
    let leftAlone = try savedConfig(after: ambiguous)
    let ambiguousOK = leftAlone.displays.contains(onOldPort) && leftAlone.displays.contains(twin)
        && leftAlone.displays.filter { $0.uuid == uuid }.count == 1

    let adopted = try savedConfig(after: moved)
    let named = adopted.displays.filter { $0.name == entry.name }
    var expected = onOldPort
    expected.uuid = uuid
    let adoptedOK = named == [expected] && adopted.displays.contains(stranger) && adopted.displays.count == moved.displays.count
    let running = try runtimeDisplays(adopted).count == 2
    return (ambiguousOK && adoptedOK && running,
            "two same-named orphans left alone \(ambiguousOK); one adopted with its place and bezel \(adoptedOK) (\(named.count) entries named \(entry.name)); unplugged stranger kept \(adopted.displays.contains(stranger)); runtime has both displays \(running)",
            nil, nil)
}

finish()
