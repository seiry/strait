import CShims
import Foundation

struct PointingService: Identifiable, Hashable {
    let id: UInt64
    let product: String
    let scale: Double

    /// Product without a trailing version, so a driver update keeps matching ("… 1.8.0").
    var matchName: String {
        product.replacingOccurrences(of: #"\s+v?\d+(\.\d+)+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

enum PointingDevices {
    /// The tracking speed from System Settings, which macOS applies to every mouse.
    static var systemScale: Double {
        (CFPreferencesCopyValue("com.apple.mouse.scaling" as CFString, kCFPreferencesAnyApplication,
                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber)?.doubleValue ?? 1
    }

    static var linearPointer: Bool { strait_linear_pointer() }

    static func services() -> [PointingService] {
        var rows = [strait_pointing_service](repeating: strait_pointing_service(), count: 64)
        let count = Int(strait_pointing_services(&rows, Int32(rows.count)))
        return rows.prefix(count).map { row in
            var copy = row
            let product = withUnsafeBytes(of: &copy.product) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return PointingService(id: row.registry_id, product: product, scale: row.scale)
        }
    }

    static func matching(_ devices: [String]) -> [PointingService] {
        services().filter { service in devices.contains { !$0.isEmpty && service.product.hasPrefix($0) } }
    }

    /// Pins every matching service to `scale`; returns the services that ended up at another scale.
    @discardableResult
    static func pin(_ devices: [String], to scale: Double) -> [PointingService] {
        for service in matching(devices) where abs(service.scale - scale) > 1e-3 {
            _ = strait_set_service_scale(service.id, scale)
        }
        return matching(devices).filter { abs($0.scale - scale) > 1e-3 }
    }
}
