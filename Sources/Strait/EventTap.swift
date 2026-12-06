import CoreGraphics
import Foundation
import StraitCore

/// A session-level event tap on its own thread. At the session level the window server has
/// already moved the cursor, so the event's location is where the pointer is now: warping and
/// stamping the event there wins. (At the HID level it does not; that is why the Hammerspoon
/// kit could not hold the pointer.)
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
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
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
        let force = event.flags.contains(.maskControl)
        switch engine.route(location: location, delta: delta, force: force, now: ProcessInfo.processInfo.systemUptime) {
        case .pass:
            break
        case .hold(let point):
            if hypot(point.x - location.x, point.y - location.y) > 0.5 {
                move(event, to: point)
            }
            count(\.holds)
        case .warp(let point):
            move(event, to: point)
            count(\.crossings)
        }
        return Unmanaged.passUnretained(event)
    }

    private func move(_ event: CGEvent, to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
        event.location = point
    }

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
