import AppKit
import StraitCore
import SwiftUI

final class EditorModel: ObservableObject {
    @Published var draft: StraitConfig {
        didSet { if draft != oldValue { message = "" } }
    }
    @Published var selection: String?
    @Published var message = ""
    let controller: Controller
    /// The running config the draft was last in step with.
    private var base: StraitConfig
    private var observer: NSObjectProtocol?

    init(controller: Controller) {
        self.controller = controller
        draft = controller.config
        base = controller.config
        selection = controller.config.displays.first?.id
        observer = NotificationCenter.default.addObserver(forName: Controller.configChanged, object: controller, queue: .main) { [weak self] _ in
            self?.follow()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Takes in changes made outside this window (menu, config file) without losing unsaved edits.
    private func follow() {
        let current = controller.config
        guard current != base else { return }
        let message = self.message
        draft = ConfigMerge.rebase(draft: draft, base: base, current: current)
        self.message = message
        base = current
    }

    var isDirty: Bool {
        var compared = draft
        compared.enabled = controller.config.enabled
        return compared != controller.config
    }

    private func connected(_ layout: DisplayLayout) -> ConnectedDisplay? {
        controller.connected.first { $0.uuid == layout.uuid } ?? controller.connected.first { $0.name == layout.name }
    }

    func isConnected(_ layout: DisplayLayout) -> Bool {
        connected(layout) != nil
    }

    func isBuiltIn(_ layout: DisplayLayout) -> Bool {
        connected(layout).map { CGDisplayIsBuiltin($0.id) != 0 } ?? false
    }

    func reported(_ layout: DisplayLayout) -> CGSize? {
        connected(layout)?.reportedSize
    }

    func binding<T>(_ keyPath: WritableKeyPath<DisplayLayout, T>, fallback: T) -> Binding<T> {
        Binding(
            get: { [weak self] in
                guard let self, let i = self.selectedIndex else { return fallback }
                return self.draft.displays[i][keyPath: keyPath]
            },
            set: { [weak self] value in
                guard let self, let i = self.selectedIndex else { return }
                self.draft.displays[i][keyPath: keyPath] = value
            })
    }

    var selectedIndex: Int? {
        draft.displays.firstIndex { $0.id == selection }
    }

    func save() {
        var next = draft
        next.enabled = controller.config.enabled
        controller.update(next)
        draft = controller.config
        base = controller.config
        message = String(localized: "Saved.")
    }

    func revert() {
        draft = controller.config
        base = controller.config
        message = String(localized: "Reverted to the running layout.")
    }

    func saveAndArrange() {
        save()
        message = controller.applyArrangement()
            ? String(localized: "Saved; system arrangement now matches.")
            : String(localized: "Saved, but macOS refused the arrangement.")
    }

    func removeSelected() {
        guard let i = selectedIndex, !isConnected(draft.displays[i]) else { return }
        draft.displays.remove(at: i)
        selection = draft.displays.first?.id
    }

    func move(_ id: String, to origin: CGPoint) {
        guard let i = draft.displays.firstIndex(where: { $0.id == id }) else { return }
        draft.displays[i].x = (origin.x * 10).rounded() / 10
        draft.displays[i].y = (origin.y * 10).rounded() / 10
    }

    /// Snaps a dragged display so its outer edges meet or align with another display's outer edges.
    func snapped(_ id: String, proposed: CGPoint, tolerance: Double) -> CGPoint {
        guard let moving = draft.displays.first(where: { $0.id == id }) else { return proposed }
        var candidate = moving
        candidate.x = proposed.x
        candidate.y = proposed.y
        let reference = draft.referenceDistance
        let outer = candidate.outer(reference: reference)
        var bestX: (distance: CGFloat, shift: CGFloat)?
        var bestY: (distance: CGFloat, shift: CGFloat)?
        for other in draft.displays where other.id != id {
            let o = other.outer(reference: reference)
            for shift in [o.maxX - outer.minX, o.minX - outer.maxX, o.minX - outer.minX, o.maxX - outer.maxX]
            where abs(shift) <= tolerance && (bestX == nil || abs(shift) < bestX!.distance) {
                bestX = (abs(shift), shift)
            }
            for shift in [o.maxY - outer.minY, o.minY - outer.maxY, o.minY - outer.minY, o.maxY - outer.maxY]
            where abs(shift) <= tolerance && (bestY == nil || abs(shift) < bestY!.distance) {
                bestY = (abs(shift), shift)
            }
        }
        return CGPoint(x: proposed.x + (bestX?.shift ?? 0), y: proposed.y + (bestY?.shift ?? 0))
    }

    /// Segments, in mm, where two displays touch and a straight move crosses between them.
    func crossableEdges() -> [(CGPoint, CGPoint)] {
        let reference = draft.referenceDistance
        let displays = draft.displays
        var edges: [(CGPoint, CGPoint)] = []
        for i in displays.indices {
            for j in displays.indices where i < j {
                let a = (outer: displays[i].outer(reference: reference), panel: displays[i].panel(reference: reference))
                let b = (outer: displays[j].outer(reference: reference), panel: displays[j].panel(reference: reference))
                for (first, second) in [(a, b), (b, a)] {
                    if abs(second.outer.minX - first.outer.maxX) <= Engine.adjacency {
                        let low = max(first.panel.minY, second.panel.minY)
                        let high = min(first.panel.maxY, second.panel.maxY)
                        let x = (first.outer.maxX + second.outer.minX) / 2
                        if high > low { edges.append((CGPoint(x: x, y: low), CGPoint(x: x, y: high))) }
                    }
                    if abs(second.outer.minY - first.outer.maxY) <= Engine.adjacency {
                        let low = max(first.panel.minX, second.panel.minX)
                        let high = min(first.panel.maxX, second.panel.maxX)
                        let y = (first.outer.maxY + second.outer.minY) / 2
                        if high > low { edges.append((CGPoint(x: low, y: y), CGPoint(x: high, y: y))) }
                    }
                }
            }
        }
        return edges
    }
}

private enum Metrics {
    static let inspectorWidth = 392.0
    static let gutter = 16.0
    static let titleBarHeight = 28.0
}

struct EditorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        ZStack {
            Backdrop()
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    Header()
                    LayoutCanvas(model: model)
                    Toolbar(model: model)
                }
                Inspector(model: model)
                    .frame(width: Metrics.inspectorWidth)
                    .padding([.top, .trailing, .bottom], Metrics.gutter)
                    .padding(.top, Metrics.titleBarHeight)
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 1000, minHeight: 660)
    }
}

private struct Backdrop: View {
    var body: some View {
        gradient
            .overlay {
                Canvas { context, size in
                    let spacing = 24.0
                    var dots = Path()
                    for x in stride(from: spacing / 2, to: size.width, by: spacing) {
                        for y in stride(from: spacing / 2, to: size.height, by: spacing) {
                            dots.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                        }
                    }
                    context.fill(dots, with: .color(.white.opacity(0.10)))
                }
            }
            .ignoresSafeArea()
    }

    @ViewBuilder
    private var gradient: some View {
        if #available(macOS 15, *) {
            MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.45, 0.55], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ],
            colors: [
                Color(red: 0.07, green: 0.09, blue: 0.20), Color(red: 0.12, green: 0.10, blue: 0.30), Color(red: 0.05, green: 0.16, blue: 0.28),
                Color(red: 0.10, green: 0.13, blue: 0.32), Color(red: 0.20, green: 0.16, blue: 0.42), Color(red: 0.06, green: 0.24, blue: 0.36),
                Color(red: 0.05, green: 0.07, blue: 0.16), Color(red: 0.13, green: 0.09, blue: 0.26), Color(red: 0.04, green: 0.14, blue: 0.22),
            ])
        } else {
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.11, blue: 0.28), Color(red: 0.16, green: 0.12, blue: 0.36), Color(red: 0.05, green: 0.12, blue: 0.22)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

private struct Header: View {
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Strait Layout").font(.title2.weight(.semibold))
                Text("Drag displays to where they sit on your desk; edges snap together.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Spacer()
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.top, Metrics.titleBarHeight + 12)
    }
}

private struct LayoutCanvas: View {
    @ObservedObject var model: EditorModel
    @State private var dragging: (id: String, start: CGPoint)?

    var body: some View {
        GeometryReader { geometry in
            let reference = model.draft.referenceDistance
            let bounds = model.draft.displays
                .map { $0.outer(reference: reference) }
                .reduce(CGRect.null) { $0.union($1) }
            let margin = 48.0
            let scale = bounds.isNull ? 1 : min(
                (geometry.size.width - margin * 2) / max(bounds.width, 1),
                (geometry.size.height - margin * 2) / max(bounds.height, 1))
            let offset = CGPoint(
                x: (geometry.size.width - bounds.width * scale) / 2 - bounds.minX * scale,
                y: (geometry.size.height - bounds.height * scale) / 2 - bounds.minY * scale)
            let place = { (p: CGPoint) in CGPoint(x: offset.x + p.x * scale, y: offset.y + p.y * scale) }

            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                ForEach(model.draft.displays) { layout in
                    displayView(layout, scale: scale, offset: offset, reference: reference)
                }
                Path { path in
                    for (start, end) in model.crossableEdges() {
                        path.move(to: place(start))
                        path.addLine(to: place(end))
                    }
                }
                .stroke(Color.green, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .shadow(color: .green.opacity(0.9), radius: 8)
                .allowsHitTesting(false)
            }
            .coordinateSpace(name: "canvas")
        }
    }

    @ViewBuilder
    private func displayView(_ layout: DisplayLayout, scale: Double, offset: CGPoint, reference: Double) -> some View {
        let outer = layout.outer(reference: reference)
        let panel = layout.panel(reference: reference)
        let selected = model.selection == layout.id
        let connected = model.isConnected(layout)
        let corner = min(10, max(4, outer.height * scale * 0.04))
        let screen = LinearGradient(
            colors: selected
                ? [Color(red: 0.30, green: 0.55, blue: 1.0), Color(red: 0.55, green: 0.35, blue: 0.95)]
                : [Color(red: 0.22, green: 0.30, blue: 0.48), Color(red: 0.30, green: 0.24, blue: 0.45)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color.black.opacity(0.88))
                .frame(width: outer.width * scale, height: outer.height * scale)
                .shadow(color: selected ? Color.accentColor.opacity(0.75) : .black.opacity(0.45), radius: selected ? 22 : 12, y: selected ? 0 : 8)
            RoundedRectangle(cornerRadius: max(2, corner - 4), style: .continuous)
                .fill(screen)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center)
                        .clipShape(RoundedRectangle(cornerRadius: max(2, corner - 4), style: .continuous))
                }
                .frame(width: panel.width * scale, height: panel.height * scale)
                .offset(x: (panel.midX - outer.midX) * scale, y: (panel.midY - outer.midY) * scale)
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(
                    selected ? Color.white.opacity(0.9) : Color.white.opacity(0.14),
                    style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: connected ? [] : [6, 4]))
                .frame(width: outer.width * scale, height: outer.height * scale)
            VStack(spacing: 4) {
                Image(systemName: model.isBuiltIn(layout) ? "laptopcomputer" : "display")
                    .font(.system(size: 22, weight: .light))
                Text(verbatim: layout.name).font(.headline)
                Text(verbatim: String(format: "%.1f × %.1f mm", layout.width, layout.height))
                    .font(.caption.monospacedDigit())
                    .opacity(0.8)
                if !connected {
                    Text("Not connected")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.18), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 3)
            .padding(6)
        }
        .opacity(connected ? 1 : 0.6)
        .position(x: offset.x + outer.midX * scale, y: offset.y + outer.midY * scale)
        .onTapGesture { model.selection = layout.id }
        .gesture(
            DragGesture(coordinateSpace: .named("canvas"))
                .onChanged { value in
                    if dragging?.id != layout.id {
                        dragging = (layout.id, CGPoint(x: layout.x, y: layout.y))
                        model.selection = layout.id
                    }
                    guard let start = dragging?.start else { return }
                    let proposed = CGPoint(
                        x: start.x + value.translation.width / scale,
                        y: start.y + value.translation.height / scale)
                    model.move(layout.id, to: model.snapped(layout.id, proposed: proposed, tolerance: 12 / scale + 3))
                }
                .onEnded { _ in dragging = nil })
    }
}

private struct Toolbar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        GlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Capsule().fill(Color.green).frame(width: 18, height: 4).shadow(color: .green, radius: 4)
                    Text("Crossable edge")
                }
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassSurface()
                if !model.message.isEmpty {
                    Label(model.message, systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glassSurface(tint: .green.opacity(0.35))
                } else if model.isDirty {
                    Label("Unsaved changes", systemImage: "circle.fill")
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .glassSurface(tint: .orange.opacity(0.35))
                }
                Spacer()
                Button("Revert") { model.revert() }
                    .glassButton()
                    .disabled(!model.isDirty)
                Button("Save") { model.save() }
                    .glassButton()
                    .disabled(!model.isDirty)
                Button("Save & Arrange") { model.saveAndArrange() }
                    .glassButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(Metrics.gutter)
    }
}

private enum InspectorTab: Hashable {
    case display, crossing, windowsFeel
}

private struct Inspector: View {
    @ObservedObject var model: EditorModel
    @State private var tab = InspectorTab.display

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Display").tag(InspectorTab.display)
                Text("Crossing").tag(InspectorTab.crossing)
                Text("Windows Feel").tag(InspectorTab.windowsFeel)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch tab {
                    case .display: DisplayPage(model: model)
                    case .crossing: CrossingPage(model: model)
                    case .windowsFeel: WindowsFeelPage(model: model)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 18)
            }
            .id(tab)
            .scrollIndicators(.never)
        }
        .glassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }
}

private struct DisplayPage: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let index = model.selectedIndex {
            let layout = model.draft.displays[index]
            let connected = model.isConnected(layout)
            HStack(spacing: 12) {
                Image(systemName: model.isBuiltIn(layout) ? "laptopcomputer" : "display")
                    .font(.system(size: 30, weight: .light))
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: layout.name).font(.title3.weight(.semibold))
                    Group {
                        if connected {
                            Label("Connected", systemImage: "circle.fill").foregroundStyle(.green)
                        } else {
                            Label("Not connected", systemImage: "circle.dashed").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
            }

            Card("Size", symbol: "ruler", footer: sizeFooter(layout)) {
                ValueRow("Width", value: model.binding(\.width, fallback: 0), unit: "mm")
                ValueRow("Height", value: model.binding(\.height, fallback: 0), unit: "mm")
                if let size = model.reported(layout), size.width > 0 {
                    Button("Use EDID Size") {
                        model.binding(\.width, fallback: 0).wrappedValue = (size.width * 10).rounded() / 10
                        model.binding(\.height, fallback: 0).wrappedValue = (size.height * 10).rounded() / 10
                    }
                    .glassButton()
                }
            }

            Card("Position", symbol: "arrow.up.and.down.and.arrow.left.and.right",
                 footer: Text("Where the panel's top-left corner sits on your desk, in mm. Dragging it on the left is usually easier.")) {
                ValueRow(verbatim: "X", value: model.binding(\.x, fallback: 0), unit: "mm")
                ValueRow(verbatim: "Y", value: model.binding(\.y, fallback: 0), unit: "mm")
            }

            Card("Bezel", symbol: "rectangle.inset.filled",
                 footer: Text("The dark border around the visible area. A diagonal move carries on across both bezels at the same angle, so the pointer lands where your eye expects.")) {
                BezelEditor(bezel: model.binding(\.bezel, fallback: .zero))
            }

            Card("Viewing distance", symbol: "eye",
                 footer: Text("Turn on when this display is further from your eyes than the others. It shrinks in the layout by reference distance ÷ viewing distance, so crossing follows the size you see.")) {
                let distance = model.binding(\.viewingDistance, fallback: nil)
                SwitchRow("Scale by viewing distance", isOn: Binding(
                    get: { distance.wrappedValue != nil },
                    set: { distance.wrappedValue = $0 ? model.draft.referenceDistance : nil }))
                if distance.wrappedValue != nil {
                    SliderRow("Distance", value: Binding(
                        get: { distance.wrappedValue ?? model.draft.referenceDistance },
                        set: { distance.wrappedValue = $0 }),
                        range: 300...1500, step: 10, unit: "mm")
                }
            }

            if !connected {
                Button("Forget This Display", role: .destructive) { model.removeSelected() }
                    .glassButton()
            }
        } else {
            Text("Select a display on the left.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 200)
        }
    }

    private func sizeFooter(_ layout: DisplayLayout) -> Text {
        guard let size = model.reported(layout), size.width > 0 else {
            return Text("Measure the visible area without the bezel; a ruler is the most accurate.")
        }
        return Text(verbatim: String(
            format: String(localized: "Measure the visible area without the bezel; a ruler is the most accurate. EDID reports %.1f × %.1f mm, which is often wrong."),
            size.width, size.height))
    }
}

private struct CrossingPage: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        Card("Border resistance", symbol: "hand.raised",
             footer: Text("At a border shared with another display the pointer stops unless it is moving at least this fast toward it, measured on the panel itself. Approach slowly to stay on this display and reach things at its edge; flick or speed up to cross. Hold Control to cross at once. 150 to 300 mm/s suits most people.")) {
            SliderRow("Speed to cross", value: $model.draft.crossingSpeed, range: 0...600, step: 10,
                      unit: String(localized: "mm/s"), zeroIsOff: true)
        }

        Card("Crossing back", symbol: "arrow.left.arrow.right",
             footer: Text("After a crossing the pointer cannot cross straight back for this long, so small moves at the border do not flip it between displays.")) {
            SliderRow("Wait before crossing back", value: $model.draft.crossBackDelay, range: 0...1, step: 0.05,
                      unit: String(localized: "s"), zeroIsOff: true)
        }

        Card("Corner crossing", symbol: "arrow.turn.down.right",
             footer: Text("When the pointer leaves just past a neighbour's corner, it still crosses if it misses by no more than this, landing on the nearest point. 0 means it must line up exactly.")) {
            SliderRow("Tolerance", value: $model.draft.cornerCrossing, range: 0...50, step: 1, unit: "mm", zeroIsOff: true)
        }

        Card("Looping", symbol: "arrow.trianglehead.2.clockwise",
             footer: Text("Leaving the outermost edge of the layout brings the pointer back on the far side. Applies only where no display lies beyond that edge.")) {
            SwitchRow("Left and right", isOn: $model.draft.loopHorizontal)
            SwitchRow("Top and bottom", isOn: $model.draft.loopVertical)
        }

        Card("Reference distance", symbol: "eye",
             footer: Text("Used only by displays with a viewing distance: at this distance a display keeps its real size.")) {
            SliderRow("Reference distance", value: $model.draft.referenceDistance, range: 300...1200, step: 10, unit: "mm")
        }

        Card("Blocked edges", symbol: "nosign",
             footer: Text("Edges with no display physically beside them always stop the pointer. The green lines on the left mark where it can cross.")) {
            EmptyView()
        }
    }
}

struct Card<Content: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let footer: Text?
    let content: Content

    init(_ title: LocalizedStringKey, symbol: String, footer: Text? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .symbolRenderingMode(.hierarchical)
            if Content.self != EmptyView.self {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if let footer {
                footer
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct NumberBox: View {
    @Binding var value: Double
    let unit: String

    var body: some View {
        HStack(spacing: 4) {
            TextField("", value: $value, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 58)
            Text(verbatim: unit).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }
}

private struct ValueRow: View {
    let title: Text
    @Binding var value: Double
    let unit: String

    init(_ title: LocalizedStringKey, value: Binding<Double>, unit: String) {
        self.title = Text(title)
        _value = value
        self.unit = unit
    }

    init(verbatim title: String, value: Binding<Double>, unit: String) {
        self.title = Text(verbatim: title)
        _value = value
        self.unit = unit
    }

    var body: some View {
        HStack {
            title
            Spacer()
            NumberBox(value: $value, unit: unit)
        }
    }
}

struct SwitchRow: View {
    let title: Text
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, isOn: Binding<Bool>) {
        self.title = Text(title)
        _isOn = isOn
    }

    init(verbatim title: String, isOn: Binding<Bool>) {
        self.title = Text(verbatim: title)
        _isOn = isOn
    }

    var body: some View {
        HStack {
            title
            Spacer()
            Toggle(isOn: $isOn) { title }
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}

struct SliderRow: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let unit: String
    var zeroIsOff = false

    init(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>, step: Double, unit: String, zeroIsOff: Bool = false) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.zeroIsOff = zeroIsOff
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                Spacer()
                if zeroIsOff && value == 0 {
                    Text("Off")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.10), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                NumberBox(value: $value, unit: unit)
            }
            Slider(
                value: Binding(
                    get: { min(max(value, range.lowerBound), range.upperBound) },
                    set: { value = ($0 / step).rounded() * step }),
                in: range)
            HStack {
                Text(verbatim: format(range.lowerBound))
                Spacer()
                Text(verbatim: format(range.upperBound))
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
    }

    private func format(_ v: Double) -> String {
        v.formatted(.number.precision(.fractionLength(step < 1 ? 1 : 0)))
    }
}

private struct BezelEditor: View {
    @Binding var bezel: Bezel

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                field("Top", $bezel.top)
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            GridRow {
                field("Left", $bezel.left)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.black.opacity(0.8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(LinearGradient(
                                colors: [Color(red: 0.30, green: 0.55, blue: 1.0), Color(red: 0.55, green: 0.35, blue: 0.95)],
                                startPoint: .topLeading, endPoint: .bottomTrailing))
                            .padding(6)
                    }
                    .frame(width: 96, height: 58)
                field("Right", $bezel.right)
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                field("Bottom", $bezel.bottom)
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func field(_ title: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("", value: value, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .frame(width: 52)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.08), in: Capsule())
        }
    }
}
