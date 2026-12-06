import Charts
import StraitCore
import SwiftUI

struct WindowsFeelPage: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let problem = model.controller.feelProblem, model.controller.config.windowsFeel.pointer.enabled {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        PointerFeelCard(model: model)
        WheelFeelCard(model: model)
    }
}

private struct PointerFeelCard: View {
    @ObservedObject var model: EditorModel
    private static let maxCounts = 40.0
    private static let scalingChoices: [(LocalizedStringKey, Double?)] = [
        ("Same size as macOS", nil), ("100 %", 96), ("125 %", 120), ("150 %", 144), ("175 %", 168), ("200 %", 192),
    ]

    private var pointer: Binding<WindowsPointerSettings> { $model.draft.windowsFeel.pointer }

    var body: some View {
        let settings = pointer.wrappedValue
        Card("Pointer", symbol: "cursorarrow.motionlines",
             footer: Text("The Enhance pointer precision curve of Windows 8 to 11, written into the acceleration table macOS applies to the mice you pick: no event tap, no cursor warps.")) {
            SwitchRow("Windows pointer acceleration", isOn: pointer.enabled)
            chart(settings)
            Divider()
            SliderRow("Windows pointer speed", value: pointer.sensitivity, range: 1...40, step: 1, unit: "")
            Text(sensitivityNote(settings.sensitivity)).font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Windows display scaling")
                Spacer()
                Picker("", selection: pointer.windowsDPI) {
                    ForEach(Self.scalingChoices, id: \.1) { Text($0.0).tag($0.1) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Text(scalingNote(settings)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Mice").font(.subheadline.weight(.semibold))
            mice(settings)
        }
    }

    private func sensitivityNote(_ sensitivity: Double) -> String {
        let value = Int(sensitivity)
        if value > 20 { return String(localized: "\(value): faster than the fastest Windows setting (20)") }
        if value % 2 == 1 && value > 1 { return String(localized: "\(value): between two Windows slider notches") }
        return String(localized: "\(value): notch \(value == 1 ? 1 : value / 2 + 1) of 11 on the Windows slider")
    }

    private func scalingNote(_ settings: WindowsPointerSettings) -> String {
        guard settings.windowsDPI != nil else {
            return String(localized: "Windows at the same UI size as macOS: the pointer covers the same points on every display.")
        }
        let densities = model.controller.feelDisplays.map { $0.pixelsPerPoint.formatted(.number.precision(.fractionLength(2))) }
        return String(localized: "Windows moves physical pixels, so each display uses its own pixels per point: \(densities.joined(separator: ", ")).")
    }

    private var densityUnderPointer: Double {
        let location = CGEvent(source: nil)?.location ?? .zero
        let displays = model.controller.feelDisplays
        return (displays.first { $0.bounds.contains(location) } ?? displays.first)?.pixelsPerPoint ?? 1
    }

    private func chart(_ settings: WindowsPointerSettings) -> some View {
        let ballistics = PointerBallistics(settings: settings)
        let density = densityUnderPointer
        let system = PointingDevices.systemScale
        let windows = String(localized: "Windows")
        let mac = String(localized: "macOS now")
        let samples = Array(stride(from: 0.0, through: Self.maxCounts, by: 0.5))
        return VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(samples, id: \.self) { counts in
                    LineMark(x: .value("Counts", counts), y: .value("Points", ballistics.points(magnitude: counts, displayPixelsPerPoint: density)))
                        .foregroundStyle(by: .value("Curve", windows))
                    LineMark(x: .value("Counts", counts), y: .value("Points", counts * system))
                        .foregroundStyle(by: .value("Curve", mac))
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
            .chartXAxisLabel(String(localized: "Mouse counts per report"))
            .chartYAxisLabel(String(localized: "Pointer points per report"))
            .frame(height: 190)
            Text(gainNote(ballistics, density: density, system: system)).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func gainNote(_ ballistics: PointerBallistics, density: Double, system: Double) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
        let slow = ballistics.points(magnitude: 1, displayPixelsPerPoint: density).formatted(format)
        let fast = (ballistics.points(magnitude: 25, displayPixelsPerPoint: density) / 25).formatted(format)
        return String(localized: "Points per count: \(slow) when slow, \(fast) on a fast flick (25 counts per report). macOS now: \(system.formatted(format)) at every speed.")
    }

    private func mice(_ settings: WindowsPointerSettings) -> some View {
        let services = model.controller.pointingServices
        let grabbed = Karabiner.grabbedPointingDevices()
        let chosen: (String) -> Bool = { name in settings.devices.contains { name.hasPrefix($0) } }
        let names = Array(Set(services.filter { !$0.isKarabinerPointer || chosen($0.matchName) }.map(\.matchName))).sorted()
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(names, id: \.self) { name in
                SwitchRow(verbatim: name, isOn: Binding(
                    get: { chosen(name) },
                    set: { on in
                        pointer.wrappedValue.devices.removeAll { name.hasPrefix($0) }
                        if on { pointer.wrappedValue.devices.append(name) }
                    }))
                let viaKarabiner = services.contains {
                    $0.matchName == name && grabbed.contains(Karabiner.DeviceID(vendor: $0.vendorID, product: $0.productID))
                }
                if viaKarabiner {
                    Text("Karabiner replays this mouse through its virtual pointer, so the curve goes there too and moves every mouse Karabiner modifies.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if names.isEmpty { Text("No mouse found").foregroundStyle(.secondary) }
        }
    }
}

private struct WheelFeelCard: View {
    @ObservedObject var model: EditorModel
    private static let notches = 12

    private var wheel: Binding<WindowsWheelSettings> { $model.draft.windowsFeel.wheel }

    var body: some View {
        let settings = wheel.wrappedValue
        Card("Scroll wheel", symbol: "computermouse",
             footer: Text("Windows scrolls a fixed number of lines per notch, with no acceleration. Each line here is as far as a line in Chrome on Windows (3 lines = 100 points in Chrome and Safari). Trackpads and Magic Mouse are left alone.")) {
            SwitchRow("Windows scroll wheel", isOn: wheel.enabled)
            chart(settings)
            Divider()
            Stepper(value: wheel.linesPerNotch, in: 1...20) { Text("Lines per notch: \(settings.linesPerNotch)") }
            Text("Windows default: 3").font(.caption).foregroundStyle(.secondary)
            Divider()
            SwitchRow("Speed up quick strokes (not in Windows)", isOn: wheel.speedUp)
            if settings.speedUp {
                Stepper(value: wheel.maxLines, in: settings.linesPerNotch...40) { Text("Most lines per notch: \(settings.maxLines)") }
                Stepper(value: wheel.notchesPerStep, in: 1...10) { Text("One more line every \(settings.notchesPerStep) notches") }
                SliderRow("Stroke ends after", value: wheel.strokeGapMs, range: 30...300, step: 10, unit: "ms")
            }
        }
    }

    private func chart(_ settings: WindowsWheelSettings) -> some View {
        Chart {
            ForEach(1...Self.notches, id: \.self) { notch in
                BarMark(x: .value("Notch", notch), y: .value("Points", Double(WheelCurve.lines(position: notch, settings: settings)) * WheelCurve.windowsPixelsPerLine))
            }
            RuleMark(y: .value("Windows", 3 * WheelCurve.windowsPixelsPerLine))
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(.secondary)
        }
        .chartXAxisLabel(String(localized: "Notch within one quick stroke"))
        .chartYAxisLabel(String(localized: "Points scrolled in Chrome and Safari"))
        .frame(height: 150)
    }
}
