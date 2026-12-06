import CoreGraphics
import Foundation
import StraitCore

/// A session-level event tap on its own thread: here the event's location is already where the
/// pointer is, so a move made from here sticks (at the HID level the window server overrides it).
final class EventTap {
    struct Counters {
        var events = 0
        var crossings = 0
        var holds = 0
    }

    private let lock = NSLock()
    private var pendingEngine: Engine??
    private var engine: Engine?
    private var counters = Counters()
    private var trace: [[Double]] = []
    var tracing = false
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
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

    func install(_ newEngine: Engine?) {
        lock.lock()
        pendingEngine = .some(newEngine)
        lock.unlock()
    }

    /// Starts the tap; false when macOS refuses it (no Accessibility permission).
    func start() -> Bool {
        if isRunning { return true }
        stop()
        let ready = DispatchSemaphore(value: 0)
        var created = false
        let thread = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let mask = [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
                .reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: eventTapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
            else {
                ready.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, source, .commonModes)
            self.lock.lock()
            self.tap = tap
            self.runLoop = loop
            self.lock.unlock()
            created = true
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .commonModes)
        }
        thread.name = "Strait event tap"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        ready.wait()
        return created
    }

    func stop() {
        lock.lock()
        let tap = self.tap
        let loop = runLoop
        self.tap = nil
        runLoop = nil
        lock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop { CFRunLoopStop(loop) }
        thread = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            lock.unlock()
            return Unmanaged.passUnretained(event)
        }
        let mark = event.getIntegerValueField(.eventSourceUserData)
        if mark == Self.ownEvent {
            return Unmanaged.passUnretained(event)
        }
        lock.lock()
        if let pending = pendingEngine {
            engine = pending
            pendingEngine = nil
        }
        counters.events += 1
        lock.unlock()

        guard let engine else { return Unmanaged.passUnretained(event) }
        let location = event.location
        let delta = CGVector(
            dx: event.getDoubleValueField(.mouseEventDeltaX), dy: event.getDoubleValueField(.mouseEventDeltaY))
        var forced = false
        let route = engine.route(
            location: location, delta: delta,
            force: { forced = Self.controlHeld(event); return forced }(),
            now: ProcessInfo.processInfo.systemUptime)
        var kind = 0.0
        var target = location
        switch route {
        case .pass:
            break
        case .hold(let point):
            kind = 1
            target = point
            if hypot(point.x - location.x, point.y - location.y) > 0.5 {
                move(event, type: type, to: point)
                engine.noteMoved()
            }
            count(\.holds)
        case .warp(let point):
            kind = 2
            target = point
            move(event, type: type, to: point)
            engine.noteMoved()
            count(\.crossings)
        }
        if tracing {
            lock.lock()
            trace.append([ProcessInfo.processInfo.systemUptime, location.x, location.y, delta.dx, delta.dy, forced ? 1 : 0, kind, target.x, target.y])
            if trace.count > 300 { trace.removeFirst(trace.count - 300) }
            lock.unlock()
        }
        return Unmanaged.passUnretained(event)
    }

    private var lastMoveTarget: CGPoint?

    /// Posts an absolute move after the current event (a warp inside the callback gets overwritten).
    /// The window server drops a move to the position it last set, so a repeated target alternates by a
    /// quarter point: under a pixel on any display, so a held pointer does not visibly wobble.
    private func move(_ event: CGEvent, type: CGEventType, to requested: CGPoint) {
        var point = requested
        if let last = lastMoveTarget, hypot(last.x - point.x, last.y - point.y) < Self.repeatNudge / 2 {
            point.x += last.x > point.x ? -Self.repeatNudge : Self.repeatNudge
        }
        lastMoveTarget = point
        event.location = point
        let button: CGMouseButton = type == .rightMouseDragged ? .right : (type == .otherMouseDragged ? .center : .left)
        guard let follow = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            CGWarpMouseCursorPosition(point)
            return
        }
        follow.flags = event.flags
        follow.setIntegerValueField(.eventSourceUserData, value: Self.ownEvent)
        follow.post(tap: .cghidEventTap)
    }

    static func controlHeld(_ event: CGEvent) -> Bool {
        event.flags.contains(.maskControl) || CGEventSource.flagsState(.hidSystemState).contains(.maskControl)
    }

    static let ownEvent: Int64 = 0x5354_5241_4954
    static let repeatNudge = 0.25

    private func count(_ key: WritableKeyPath<Counters, Int>) {
        lock.lock()
        counters[keyPath: key] += 1
        lock.unlock()
    }
}

private func eventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type: type, event: event)
}
