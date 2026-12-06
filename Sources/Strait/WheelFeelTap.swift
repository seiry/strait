import CoreGraphics
import Foundation
import StraitCore

/// Rewrites notched wheel events to whole lines per notch on the Windows wheel curve. Continuous
/// scrolling (trackpads, Magic Mouse) passes through.
final class WheelFeelTap {
    struct Counters {
        var notches = 0
        var skippedContinuous = 0
        var retapped = 0
    }

    /// Points macOS gives a line-based scroll event that carries none.
    private static let systemPointsPerLine = 10.0

    private let lock = NSLock()
    private var curve = WheelCurve(settings: WindowsWheelSettings())
    private var counters = Counters()
    private var tap: CFMachPort?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    func configure(settings: WindowsWheelSettings) {
        lock.lock()
        defer { lock.unlock() }
        if curve.settings != settings { curve.reset() }
        curve.settings = settings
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
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: 1 << CGEventMask(CGEventType.scrollWheel.rawValue), callback: wheelFeelCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
            else {
                ready.signal()
                return
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            self.lock.lock()
            self.tap = tap
            self.lock.unlock()
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Strait Windows Feel wheel tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return isRunning
    }

    fileprivate func reenable() {
        lock.lock()
        counters.retapped += 1
        let tap = self.tap
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate func handle(_ event: CGEvent) {
        lock.lock()
        defer { lock.unlock() }
        guard curve.settings.enabled else { return }
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else {
            counters.skippedContinuous += 1
            return
        }
        let lines = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let points = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let raw = lines != 0 ? Double(lines) : (fixed != 0 ? fixed : Double(points))
        guard raw != 0 else { return }
        let direction = raw > 0 ? 1 : -1
        let pointsPerFixed = fixed != 0 && points != 0 ? abs(Double(points) / fixed) : Self.systemPointsPerLine
        let windowsLines = curve.notch(direction: direction, at: ProcessInfo.processInfo.systemUptime)
        let macLines = Double(direction * windowsLines) * WheelCurve.macLinesPerWindowsLine
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(direction * windowsLines))
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: macLines)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64((macLines * pointsPerFixed).rounded()))
        counters.notches += 1
    }
}

private func wheelFeelCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<WheelFeelTap>.fromOpaque(userInfo).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        tap.reenable()
    } else {
        tap.handle(event)
    }
    return Unmanaged.passUnretained(event)
}
