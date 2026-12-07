import ApplicationServices
import CShims
import CoreGraphics
import Foundation
import StraitCore

// Drives the running Strait through its config file and checks Windows Feel where macOS applies it:
// the pointer table in each HID service's accelerator, read back with hidutil against an independent
// copy of the Windows curve, and wheel notches posted at the HID level. Keep hands off the wheel.

let directory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Strait", isDirectory: true)
let configURL = directory.appendingPathComponent("config.json")
let statusURL = directory.appendingPathComponent("status.json")
let reportURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/feel-e2e-report.json")
let wheelMark: Int64 = 0x5745_3245
let straitMoveMark: Int64 = 0x5354_5241_4954
let karabinerPointer = "Karabiner DriverKit VirtualHIDPointing"

struct Failure: Error, CustomStringConvertible { let description: String }

struct Result: Codable {
    var name: String
    var passed: Bool
    var detail: String
}

// MARK: Independent reference

enum Reference {
    /// Windows 11 win32kbase knots, written from the audit notes: X scaled by 3.5 into counts, Y by
    /// DPI/120 and speed/10 into pixels, all Q16.
    static let knotsX: [Int64] = [0, 28181, 81920, 252969, 2621440]
    static let knotsY: [Int64] = [0, 70141, 271360, 1244160, 29081600]

    /// (counts, points) per report at each knot, for a display of `ppp` physical pixels per point.
    static func knots(_ s: WindowsPointerSettings, ppp: Double) -> [(Double, Double)] {
        let dpi = Int64(min(480, max(96, (s.windowsDPI ?? 96 * ppp).rounded())))
        let speed = (Int64(s.sensitivity.rounded()) << 16) / 10
        let scale = (dpi << 16) / 120
        return (0..<knotsX.count).map { i in
            let x = (knotsX[i] * 0x38000) >> 16
            let y = (((scale * knotsY[i]) >> 16) * speed) >> 16
            return (Double(x) / 65536, Double(y) / 65536 / ppp)
        }
    }

    /// The segments macOS should report: where each ends, in counts, and its slope in points per count.
    static func segments(_ s: WindowsPointerSettings, ppp: Double) -> [(x: Double, m: Double)] {
        let k = knots(s, ppp: ppp)
        return (1..<k.count).map { i in (k[i].0, (k[i].1 - k[i - 1].1) / (k[i].0 - k[i - 1].0)) }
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
            Thread.sleep(forTimeInterval: 0.3)
            return
        }
        Thread.sleep(forTimeInterval: 0.1)
    }
    throw Failure(description: "Strait did not reload its config within 4 s; is it running?")
}

func preference(_ key: String) -> Any? {
    CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
}

/// Vendor and product IDs of the mice Karabiner's selected profile modifies, read from its config.
func grabbedByKarabiner() -> Set<[Int]> {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/karabiner/karabiner.json")
    guard let data = try? Data(contentsOf: url), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let profile = (root["profiles"] as? [[String: Any]])?.first(where: { $0["selected"] as? Bool == true })
    else { return [] }
    return Set((profile["devices"] as? [[String: Any]] ?? []).compactMap { d -> [Int]? in
        guard let ids = d["identifiers"] as? [String: Any], ids["is_pointing_device"] as? Bool == true, d["ignore"] as? Bool == false,
              let v = ids["vendor_id"] as? Int, let p = ids["product_id"] as? Int else { return nil }
        return [v, p]
    })
}

// MARK: What macOS reports

struct Service {
    let id: UInt64
    let product: String
    let vendor: Int
    let productID: Int
}

func pointingServices() -> [Service] {
    var rows = [strait_pointing_service](repeating: strait_pointing_service(), count: 64)
    let count = Int(strait_pointing_services(&rows, Int32(rows.count)))
    return rows.prefix(count).map { row in
        var copy = row
        let product = withUnsafeBytes(of: &copy.product) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        return Service(id: row.registry_id, product: product, vendor: Int(row.vendor_id), productID: Int(row.product_id))
    }
}

/// Each service's pointer accelerator as `hidutil dump services` shows it, by registry ID.
func accelerators() throws -> [UInt64: [String: Any]] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
    process.arguments = ["dump", "services"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let records = root["ServiceRecords"] as? [[String: Any]]
    else { throw Failure(description: "hidutil dump services gave no ServiceRecords") }
    func filter(_ object: Any) -> [String: Any]? {
        if let d = object as? [String: Any] {
            if d["Class"] as? String == "IOHIDPointerScrollFilter" { return d }
            for v in d.values { if let f = filter(v) { return f } }
        } else if let a = object as? [Any] {
            for v in a { if let f = filter(v) { return f } }
        }
        return nil
    }
    var out: [UInt64: [String: Any]] = [:]
    for record in records {
        guard let id = (record["IORegistryEntryID"] as? NSNumber)?.uint64Value,
              let accelerator = filter(record)?["Pointer Accelerator"] as? [String: Any] else { continue }
        out[id] = accelerator
    }
    return out
}

func fixed(_ value: Any?) -> Double { ((value as? NSNumber)?.doubleValue ?? .nan) / 65536 }

func rounded(_ segments: [(x: Double, m: Double)]) -> String {
    "\(segments.map { (($0.x * 1000).rounded() / 1000, ($0.m * 10000).rounded() / 10000) })"
}

/// Whether a service runs macOS's table accelerator with these segments. Intercepts are left out:
/// hidutil prints negative IOFixed values as 0.
func tableMismatch(_ accelerator: [String: Any]?, _ expected: [(x: Double, m: Double)]) -> String? {
    guard let accelerator, accelerator["Class"] as? String == "IOHIDPointerAccelerator",
          let inner = accelerator["Accelerator"] as? [String: Any], inner["Class"] as? String == "IOHIDTableAcceleration",
          let curves = inner["Curves"] as? [[String: Any]]
    else { return "accelerator is \(accelerator.map { "\($0)" } ?? "missing")" }
    let got = curves.map { (x: fixed($0["x"]), m: fixed($0["m"])) }
    let close = got.count == expected.count
        && zip(got, expected).allSatisfy { abs($0.x - $1.x) <= 0.002 && abs($0.m - $1.m) <= 0.001 * $1.m + 0.0005 }
    return close ? nil : "segments \(rounded(got)) expected \(rounded(expected))"
}

func waitFor(_ seconds: Double, _ check: () throws -> String?) throws -> String? {
    let deadline = Date().addingTimeInterval(seconds)
    var problem = try check()
    while problem != nil && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.2)
        problem = try check()
    }
    return problem
}

func straitPID() -> pid_t? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-x", "Strait"]
    let pipe = Pipe()
    process.standardOutput = pipe
    try? process.run()
    process.waitUntilExit()
    let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return text.split(separator: "\n").first.flatMap { pid_t($0) }
}

/// Strait's event taps that see pointer motion before WindowServer moves the cursor.
func straitHIDPointerTaps(_ pid: pid_t) -> Int {
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    let moved = CGEventMask(1) << CGEventMask(CGEventType.mouseMoved.rawValue)
    return taps.prefix(Int(count)).filter {
        $0.tappingProcess == pid && $0.tapPoint == .cghidEventTap && $0.eventsOfInterest & moved != 0
    }.count
}

// MARK: Observer: notices real mouse use, captures our wheel events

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

// MARK: Run

let savedConfig = try Data(contentsOf: configURL)
func restore() {
    try? savedConfig.write(to: configURL, options: .atomic)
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
        print("skip  \(name):\(f.description.dropFirst(5))")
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
    base.windowsFeel = WindowsFeelConfig()

    let services = pointingServices()
    let grabbed = grabbedByKarabiner()
    func isGrabbed(_ s: Service) -> Bool { grabbed.contains([s.vendor, s.productID]) }
    let candidates = services.filter { !$0.product.hasPrefix(karabinerPointer) && !$0.product.hasPrefix("Apple Internal") }
    guard let mouse = candidates.first(where: isGrabbed) ?? candidates.first else {
        throw Failure(description: "no external mouse to put a table on")
    }
    let mouseName = mouse.product
    let virtual = services.filter { $0.product.hasPrefix(karabinerPointer) }
    let own = services.filter { $0.product.hasPrefix(mouseName) }
    let targets = own + (isGrabbed(mouse) ? virtual : [])
    let others = services.filter { s in !targets.contains { $0.id == s.id } }
    print("mouse: \(mouseName)\(isGrabbed(mouse) ? " (grabbed by Karabiner)" : ""); targets \(targets.map(\.id)); others \(others.map(\.product))")

    try write(base)
    let othersBefore = try accelerators().filter { id, _ in others.contains { $0.id == id } }

    var curve = base
    curve.windowsFeel.pointer.enabled = true
    curve.windowsFeel.pointer.devices = [mouseName]
    curve.windowsFeel.pointer.sensitivity = 10
    curve.windowsFeel.pointer.windowsDPI = 96
    curve.windowsFeel.pointer.pixelsPerPoint = 3440.0 / 2365.0

    func expectTables(on services: [Service], _ settings: WindowsPointerSettings, within seconds: Double = 3) throws -> String? {
        let expected = Reference.segments(settings, ppp: settings.pixelsPerPoint ?? 1)
        return try waitFor(seconds) {
            let all = try accelerators()
            for s in services {
                if let problem = tableMismatch(all[s.id], expected) { return "\(s.product) [\(s.id)]: \(problem)" }
            }
            return nil
        }
    }

    scenario("table on the chosen mouse") {
        try write(curve)
        let problem = try expectTables(on: own, curve.windowsFeel.pointer)
        return Result(name: "pointer: the chosen mouse runs macOS's table accelerator with the Windows segments (speed 10, 100 %)",
                      passed: problem == nil, detail: problem ?? "segments match")
    }
    scenario("Karabiner virtual pointer") {
        guard isGrabbed(mouse), !virtual.isEmpty else { throw Failure(description: "skip: Karabiner does not grab \(mouseName)") }
        let problem = try expectTables(on: virtual, curve.windowsFeel.pointer)
        return Result(name: "pointer: a mouse Karabiner grabs also puts the table on Karabiner's virtual pointer, which moves the cursor",
                      passed: problem == nil, detail: problem ?? "segments match")
    }
    scenario("no HID pointer tap") {
        guard let pid = straitPID() else { return Result(name: "pointer: no HID pointer tap", passed: false, detail: "Strait is not running") }
        let taps = straitHIDPointerTaps(pid)
        return Result(name: "pointer: with the curve on, Strait has no HID-level tap on pointer motion (nothing to warp)",
                      passed: taps == 0, detail: "\(taps) HID pointer taps")
    }
    var faster = curve
    faster.windowsFeel.pointer.sensitivity = 20
    faster.windowsFeel.pointer.windowsDPI = 144
    faster.windowsFeel.pointer.pixelsPerPoint = 2
    scenario("settings rewrite the table") {
        try write(faster)
        let problem = try expectTables(on: targets, faster.windowsFeel.pointer)
        return Result(name: "pointer: speed 20 at 150 % on a 2x display rewrites every target's table",
                      passed: problem == nil, detail: problem ?? "segments match")
    }
    scenario("repair after macOS resets the mouse") {
        for s in targets {
            _ = strait_service_set_property(s.id, "HIDUseLinearScalingMouseAcceleration" as CFString, 1 as NSNumber)
            _ = strait_service_set_property(s.id, "HIDMouseAcceleration" as CFString, 98304 as NSNumber)
        }
        let reset = targets.allSatisfy {
            (strait_service_copy_property($0.id, "HIDUseLinearScalingMouseAcceleration" as CFString) as? NSNumber)?.intValue == 1
        }
        let problem = try expectTables(on: targets, faster.windowsFeel.pointer)
        return Result(name: "pointer: when linear scaling and the speed are set back (System Settings, wake), the table returns within 3 s",
                      passed: reset && problem == nil, detail: !reset ? "the reset did not take, so nothing was tested" : problem ?? "table back")
    }
    scenario("other devices untouched") {
        let after = try accelerators()
        let changed = othersBefore.filter { id, before in after[id].map { NSDictionary(dictionary: $0) } != NSDictionary(dictionary: before) }
        let names = changed.keys.map { id in services.first { $0.id == id }?.product ?? "\(id)" }
        return Result(name: "pointer: services that do not move the chosen mouse keep their accelerator",
                      passed: changed.isEmpty, detail: changed.isEmpty ? "\(othersBefore.count) unchanged" : "changed: \(names)")
    }
    scenario("off restores System Settings") {
        try write(base)
        let linear = (preference("com.apple.mouse.linear") as? NSNumber)?.boolValue ?? false
        guard linear else { throw Failure(description: "skip: pointer acceleration is on in System Settings") }
        let multiplier = (((preference("com.apple.mouse.scaling") as? NSNumber)?.doubleValue ?? 1) * 65536).rounded()
        let problem = try waitFor(3) {
            let all = try accelerators()
            for s in targets {
                guard let a = all[s.id], a["Class"] as? String == "IOHIDSimpleAccelerator", fixed(a["Multiplier"]) * 65536 == multiplier else {
                    return "\(s.product): \(all[s.id].map { "\($0)" } ?? "missing"), expected IOHIDSimpleAccelerator at \(multiplier)"
                }
            }
            return nil
        }
        return Result(name: "pointer off: every target is back to linear scaling at the System Settings speed",
                      passed: problem == nil, detail: problem ?? "restored")
    }

    var wheelOn = base
    wheelOn.windowsFeel.wheel.enabled = true
    func checkWheel(_ name: String, _ got: [(lines: Int64, fixed: Double, points: Int64)], expected: [Int], macLinesPerLine: Double?) -> Result {
        let lines = got.map { Int($0.lines) }
        let fixedOK = macLinesPerLine.map { k in
            got.allSatisfy { abs($0.fixed) > Double(abs($0.lines)) - 1 && abs(abs($0.fixed) - Double(abs($0.lines)) * k) * 40 <= 1 }
        } ?? true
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
        let notches = (0..<8).map { _ in (direction: 1, gapMs: 30.0) } + [(direction: 1, gapMs: 250.0)] + (0..<2).map { _ in (direction: 1, gapMs: 30.0) }
            + (0..<3).map { _ in (direction: -1, gapMs: 30.0) }
        return checkWheel("wheel, speed-up option: quick strokes add a line every 2 notches up to 6, which Firefox rounds to 6; a pause or reversal restarts",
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
    "results": results.map { ["name": $0.name, "passed": $0.passed, "detail": $0.detail] },
    "appStatus": appStatus,
]
try? FileManager.default.createDirectory(at: reportURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: reportURL)
for r in results {
    print("\(r.passed ? "PASS" : "FAIL") \(r.name): \(r.detail)")
}
print("report: \(reportURL.path)")
exit(passed ? 0 : 1)
