import CoreGraphics
import Foundation

/// System arrangement (CoreGraphics origins) that mirrors the physical layout, so macOS's own
/// edge walls fall where no display is physically beside another.
public enum Arrangement {
    /// Origins in global points for every display, keyed by display id. The display at `anchor`
    /// keeps its origin; the rest are placed edge to edge, breadth first, at their physical offset
    /// measured in the already placed neighbour's points.
    public static func origins(for displays: [RuntimeDisplay], anchor: Int) -> [UInt32: CGPoint] {
        guard displays.indices.contains(anchor) else { return [:] }
        var placed: [Int: CGRect] = [anchor: displays[anchor].frame]
        var queue = [anchor]
        while !queue.isEmpty {
            let p = queue.removeFirst()
            let pd = displays[p]
            let pFrame = placed[p]!
            for (i, t) in displays.enumerated() where placed[i] == nil {
                guard let origin = place(t, besides: pd, at: pFrame) else { continue }
                placed[i] = CGRect(origin: origin, size: t.frame.size)
                queue.append(i)
            }
        }
        var result: [UInt32: CGPoint] = [:]
        for (i, rect) in placed { result[displays[i].id] = rect.origin }
        return result
    }

    private static func place(_ t: RuntimeDisplay, besides p: RuntimeDisplay, at frame: CGRect) -> CGPoint? {
        let tolerance = Engine.adjacency
        let pointsPerMMY = frame.height / p.panel.height
        let pointsPerMMX = frame.width / p.panel.width
        let overlapY = min(p.outer.maxY, t.outer.maxY) - max(p.outer.minY, t.outer.minY)
        let overlapX = min(p.outer.maxX, t.outer.maxX) - max(p.outer.minX, t.outer.minX)
        let y = (frame.minY + (t.panel.minY - p.panel.minY) * pointsPerMMY).rounded()
        let x = (frame.minX + (t.panel.minX - p.panel.minX) * pointsPerMMX).rounded()
        if overlapY > 0 && abs(t.outer.minX - p.outer.maxX) <= tolerance {
            return CGPoint(x: frame.maxX, y: y)
        }
        if overlapY > 0 && abs(p.outer.minX - t.outer.maxX) <= tolerance {
            return CGPoint(x: frame.minX - t.frame.width, y: y)
        }
        if overlapX > 0 && abs(t.outer.minY - p.outer.maxY) <= tolerance {
            return CGPoint(x: x, y: frame.maxY)
        }
        if overlapX > 0 && abs(p.outer.minY - t.outer.maxY) <= tolerance {
            return CGPoint(x: x, y: frame.minY - t.frame.height)
        }
        return nil
    }
}
