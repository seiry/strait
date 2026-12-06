import StraitCore
import SwiftUI

final class EditorModel: ObservableObject {
    @Published var draft: StraitConfig
    @Published var selection: String?
    @Published var message = ""
    let controller: Controller

    init(controller: Controller) {
        self.controller = controller
        draft = controller.config
        selection = controller.config.displays.first?.id
    }

    var connectedIDs: Set<String> {
        Set(controller.connected.map(\.uuid))
    }

    func isConnected(_ layout: DisplayLayout) -> Bool {
        if let uuid = layout.uuid { return connectedIDs.contains(uuid) }
        return controller.connected.contains { $0.name == layout.name }
    }

    func reported(_ layout: DisplayLayout) -> CGSize? {
        controller.connected.first { $0.uuid == layout.uuid || $0.name == layout.name }?.reportedSize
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
        controller.update(draft)
        draft = controller.config
        message = String(localized: "Saved.")
    }

    func revert() {
        draft = controller.config
        message = String(localized: "Reverted to the running layout.")
    }

    func saveAndArrange() {
        save()
        message = controller.applyArrangement() ? String(localized: "Saved; system arrangement now matches.")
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
        var bestX: (distance: Double, shift: Double)?
        var bestY: (distance: Double, shift: Double)?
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
}

struct EditorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 0) {
            LayoutCanvas(model: model)
                .frame(minWidth: 520, minHeight: 420)
            Divider()
            Inspector(model: model)
                .frame(width: 360)
        }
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
            let margin = 40.0
            let scale = bounds.isNull ? 1 : min(
                (geometry.size.width - margin * 2) / max(bounds.width, 1),
                (geometry.size.height - margin * 2) / max(bounds.height, 1))
            let offset = CGPoint(
                x: (geometry.size.width - bounds.width * scale) / 2 - bounds.minX * scale,
                y: (geometry.size.height - bounds.height * scale) / 2 - bounds.minY * scale)

            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)
                ForEach(model.draft.displays) { layout in
                    displayView(layout, scale: scale, offset: offset, reference: reference)
                }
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
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.primary.opacity(connected ? 0.75 : 0.25))
                .frame(width: outer.width * scale, height: outer.height * scale)
            Rectangle()
                .fill(selected ? Color.accentColor.opacity(0.85) : Color.blue.opacity(connected ? 0.45 : 0.15))
                .frame(width: panel.width * scale, height: panel.height * scale)
                .offset(
                    x: (panel.midX - outer.midX) * scale,
                    y: (panel.midY - outer.midY) * scale)
            VStack(spacing: 2) {
                Text(layout.name).font(.headline)
                Text(String(format: "%.1f × %.1f mm", layout.width, layout.height)).font(.caption)
                if !connected { Text("not connected").font(.caption2) }
            }
            .foregroundStyle(.white)
            .padding(4)
        }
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

private struct Inspector: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if let index = model.selectedIndex {
                    let layout = model.draft.displays[index]
                    Section(layout.name) {
                        number("Width (mm)", model.binding(\.width, fallback: 0))
                        number("Height (mm)", model.binding(\.height, fallback: 0))
                        if let size = model.reported(layout), size.width > 0 {
                            Text(String(format: String(localized: "EDID reports %.1f × %.1f mm"), size.width, size.height))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        number("X (mm)", model.binding(\.x, fallback: 0))
                        number("Y (mm)", model.binding(\.y, fallback: 0))
                    }
                    Section("Bezel (mm)") {
                        number("Top", model.binding(\.bezel.top, fallback: 0))
                        number("Right", model.binding(\.bezel.right, fallback: 0))
                        number("Bottom", model.binding(\.bezel.bottom, fallback: 0))
                        number("Left", model.binding(\.bezel.left, fallback: 0))
                    }
                    Section("Viewing distance") {
                        number("Distance (mm, 0 = real size)", Binding(
                            get: { model.binding(\.viewingDistance, fallback: nil).wrappedValue ?? 0 },
                            set: { model.binding(\.viewingDistance, fallback: nil).wrappedValue = $0 > 0 ? $0 : nil }))
                    }
                    if !model.isConnected(layout) {
                        Button("Forget This Display", role: .destructive) { model.removeSelected() }
                    }
                }
                Section("Behaviour") {
                    number("Corner crossing (mm, 0 = off)", $model.draft.cornerCrossing)
                    number("Border resistance (points, 0 = off)", $model.draft.resistance)
                    Toggle("Loop left and right", isOn: $model.draft.loopHorizontal)
                    Toggle("Loop top and bottom", isOn: $model.draft.loopVertical)
                    number("Reference distance (mm)", $model.draft.referenceDistance)
                    Text("Hold Control to pass a resisting border. Edges with no display physically beside them always block.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Revert") { model.revert() }
                Spacer()
                Button("Save") { model.save() }
                Button("Save & Arrange") { model.saveAndArrange() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
            if !model.message.isEmpty {
                Text(model.message).font(.caption).foregroundStyle(.secondary).padding([.horizontal, .bottom], 12)
            }
        }
    }

    private func number(_ label: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        TextField(label, value: value, format: .number.precision(.fractionLength(0...1)))
    }
}
