import CShims
import CoreGraphics
import Foundation
import StraitCore

struct FeelDisplay: Equatable {
    let bounds: CGRect
    let pixelsPerPoint: Double
}

/// Windows Feel pointer: curves the chosen mice's raw counts and routes them through the crossing
/// engine in one HID tap, so one owner warps the cursor once per report (a warp keeps deltas clean).
final class PointerFeelTap {
    struct Counters {
        var curved = 0
        var crossings = 0
        var holds = 0
        var skippedDevice = 0
        var skippedSynthetic = 0
        var skippedJump = 0
        var retapped = 0
        var busyNanoseconds: UInt64 = 0
        var maxBusyNanoseconds: UInt64 = 0
        var tracePairs = 0
        var traceBreaks = 0
    }

    enum TraceKind: Double { case curved = 0, straitMove, jump, otherDevice, synthetic, held, crossed }

    /// Marks curved events so the session-level crossing tap leaves them alone.
    static let curvedMark: Int64 = 0x5354_5241_4943
    /// E2E hook: synthetic moves with this mark stand in for a trackpad and are never curved.
    static let uncurvedTestMark: Int64 = 0x5354_5241_4954_50
    /// One report above this many counts is a warp by another tool, not a hand movement.
    private static let jumpCounts = 500.0
    private static let traceLength = 600

    private let lock = NSLock()
    private var ballistics = PointerBallistics(settings: WindowsPointerSettings())
    private var engine: Engine?
    private var enabled = false
    private var devices: [String] = []
    private var curveSynthetic = false
    private var displays: [FeelDisplay] = []
    private var senderMatches: [UInt64: Bool] = [:]
    private var lastSender: UInt64 = 0
    private var lastTarget: CGPoint?
    private var straitMovedTo: CGPoint?
    private var counters = Counters()
    private var trace: [[Double]] = []
    private var tracing = false
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var timebase = mach_timebase_info_data_t()

    init() {
        mach_timebase_info(&timebase)
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    func configure(settings: WindowsPointerSettings, curveSynthetic: Bool, displays: [FeelDisplay], engine: Engine?) {
        lock.lock()
        defer { lock.unlock() }
        ballistics = PointerBallistics(settings: settings)
        enabled = settings.enabled
        devices = settings.devices
        self.curveSynthetic = curveSynthetic
        self.displays = displays
        self.engine = engine
        senderMatches = [:]
        lastTarget = nil
        straitMovedTo = nil
    }

    func setTracing(_ on: Bool) {
        lock.lock()
        defer { lock.unlock() }
        tracing = on
    }

    func traceSnapshot() -> [[Double]] {
        lock.lock()
        defer { lock.unlock() }
        return trace
    }

    func snapshot() -> Counters {
        lock.lock()
        defer { lock.unlock() }
        return counters
    }

    func start() -> Bool {
        if isRunning { return true }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let mask = [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
                .reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
            guard let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: pointerFeelCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
            else {
                ready.signal()
                return
            }
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            self.lock.lock()
            self.tap = tap
            self.runLoop = loop
            self.lock.unlock()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Strait Windows Feel pointer tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return isRunning
    }

    func stop() {
        lock.lock()
        let tap = self.tap, loop = runLoop
        self.tap = nil
        runLoop = nil
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let loop { CFRunLoopStop(loop) }
    }

    fileprivate func reenable() {
        lock.lock()
        counters.retapped += 1
        let tap = self.tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate func handle(_ event: CGEvent) {
        let began = mach_absolute_time()
        if event.getIntegerValueField(.eventSourceUserData) == EventTap.ownEvent {
            lock.lock()
            straitMovedTo = event.location
            lastTarget = nil
            record(.straitMove, event)
            lock.unlock()
            return
        }
        let sender = strait_event_sender(event)
        let standsInForTrackpad = event.getIntegerValueField(.eventSourceUserData) == Self.uncurvedTestMark
        lock.lock()
        defer { lock.unlock() }
        let movedByStrait = straitMovedTo
        straitMovedTo = nil
        guard enabled else { return }
        if sender == 0 {
            guard curveSynthetic && !standsInForTrackpad else { counters.skippedSynthetic += 1; record(.synthetic, event); return }
        } else if !matches(sender) {
            counters.skippedDevice += 1
            record(.otherDevice, event)
            return
        }
        if sender != lastSender {
            ballistics.reset()
            lastSender = sender
            lastTarget = nil
        }
        let location = event.location
        var dx = event.getDoubleValueField(.mouseEventDeltaX)
        var dy = event.getDoubleValueField(.mouseEventDeltaY)
        if let moved = movedByStrait {
            dx = location.x - moved.x
            dy = location.y - moved.y
        }
        guard hypot(dx, dy) <= Self.jumpCounts else {
            ballistics.reset()
            lastTarget = nil
            counters.skippedJump += 1
            record(.jump, event)
            return
        }
        let base = CGPoint(x: location.x - dx, y: location.y - dy)
        if let lastTarget {
            counters.tracePairs += 1
            if max(abs(base.x - lastTarget.x), abs(base.y - lastTarget.y)) > 1 { counters.traceBreaks += 1 }
        }
        let display = displays.first { $0.bounds.contains(base) } ?? displays.first
        let out = ballistics.transform(dx: dx, dy: dy, displayPixelsPerPoint: display?.pixelsPerPoint ?? 1)
        let intended = CGPoint(x: base.x + CGFloat(out.x), y: base.y + CGFloat(out.y))
        var target = clamp(intended)
        var kind = TraceKind.curved
        if let engine {
            let route = engine.route(
                location: intended, delta: CGVector(dx: Double(out.x), dy: Double(out.y)),
                force: EventTap.controlHeld(event), now: ProcessInfo.processInfo.systemUptime)
            switch route {
            case .pass:
                break
            case .hold(let point):
                target = point
                kind = .held
                counters.holds += 1
            case .warp(let point):
                target = point
                kind = .crossed
                counters.crossings += 1
            }
        }
        event.setIntegerValueField(.mouseEventDeltaX, value: out.x)
        event.setIntegerValueField(.mouseEventDeltaY, value: out.y)
        event.setIntegerValueField(.eventSourceUserData, value: Self.curvedMark)
        event.location = target
        CGWarpMouseCursorPosition(target)
        lastTarget = target
        record(kind, event, base: base, target: target)
        counters.curved += 1
        let busy = (mach_absolute_time() - began) * UInt64(timebase.numer) / UInt64(timebase.denom)
        counters.busyNanoseconds += busy
        counters.maxBusyNanoseconds = max(counters.maxBusyNanoseconds, busy)
    }

    /// Row: uptime, kind, location, delta, base, target (x and y each). Caller holds the lock.
    private func record(_ kind: TraceKind, _ event: CGEvent, base: CGPoint = .zero, target: CGPoint = .zero) {
        guard tracing else { return }
        let location = event.location
        trace.append([
            ProcessInfo.processInfo.systemUptime, kind.rawValue, location.x, location.y,
            event.getDoubleValueField(.mouseEventDeltaX), event.getDoubleValueField(.mouseEventDeltaY),
            base.x, base.y, target.x, target.y,
        ])
        if trace.count > Self.traceLength { trace.removeFirst(trace.count - Self.traceLength) }
    }

    private func matches(_ sender: UInt64) -> Bool {
        if let known = senderMatches[sender] { return known }
        var buffer = [CChar](repeating: 0, count: 128)
        let product = strait_service_product(sender, &buffer, buffer.count) ? String(cString: buffer) : ""
        let matched = !product.isEmpty && devices.contains { !$0.isEmpty && product.hasPrefix($0) }
        senderMatches[sender] = matched
        return matched
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        let bounds = displays.map(\.bounds).filter { !$0.isEmpty }
        guard !bounds.isEmpty, !bounds.contains(where: { $0.contains(point) }) else { return point }
        return bounds.map { r in
            CGPoint(x: min(max(point.x, r.minX), r.maxX - 1), y: min(max(point.y, r.minY), r.maxY - 1))
        }.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) } ?? point
    }
}

private func pointerFeelCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<PointerFeelTap>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        tap.reenable()
    } else {
        tap.handle(event)
    }
    return Unmanaged.passUnretained(event)
}
