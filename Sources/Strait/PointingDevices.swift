import CShims
import Foundation

struct PointingService: Identifiable, Hashable {
    let id: UInt64
    let product: String
    let scale: Double
    let vendorID: Int
    let productID: Int
    let resolution: Double?

    /// Product without a trailing version, so a driver update keeps matching ("… 1.8.0").
    var matchName: String {
        product.replacingOccurrences(of: #"\s+v?\d+(\.\d+)+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    var isKarabinerPointer: Bool { product.hasPrefix(Karabiner.virtualPointer) }
}

enum PointingDevices {
    /// The tracking speed from System Settings, which macOS applies to every mouse.
    static var systemScale: Double {
        (CFPreferencesCopyValue("com.apple.mouse.scaling" as CFString, kCFPreferencesAnyApplication,
                                kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber)?.doubleValue ?? 1
    }

    static var linearPointer: Bool { strait_linear_pointer() }

    static func services() -> [PointingService] {
        strait_hid_refresh()
        var rows = [strait_pointing_service](repeating: strait_pointing_service(), count: 64)
        let count = Int(strait_pointing_services(&rows, Int32(rows.count)))
        return rows.prefix(count).map { row in
            var copy = row
            let product = withUnsafeBytes(of: &copy.product) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return PointingService(id: row.registry_id, product: product, scale: row.scale, vendorID: Int(row.vendor_id),
                                   productID: Int(row.product_id), resolution: row.resolution.isFinite && row.resolution > 0 ? row.resolution : nil)
        }
    }

    static func matching(_ devices: [String], in services: [PointingService]) -> [PointingService] {
        services.filter { service in devices.contains { !$0.isEmpty && service.product.hasPrefix($0) } }
    }

    /// The services whose acceleration decides how the chosen mice move: the mice themselves, and
    /// Karabiner's virtual pointer when Karabiner grabs one of them and posts its motion there.
    static func targets(for devices: [String], in services: [PointingService]) -> [PointingService] {
        let chosen = matching(devices, in: services)
        let grabbed = Karabiner.grabbedPointingDevices()
        guard chosen.contains(where: { grabbed.contains(Karabiner.DeviceID(vendor: $0.vendorID, product: $0.productID)) }) else {
            return chosen
        }
        return chosen + services.filter { $0.isKarabinerPointer && !chosen.contains($0) }
    }
}

/// Installs a pointer acceleration table on one HID service, where macOS's own HID filter applies it
/// to every report: no event tap, no cursor warp.
enum PointerTable {
    static let pinnedAcceleration = 1.0
    private static let tableAlgorithm = 0
    private static let defaultAlgorithm = 2

    private enum Key {
        static let acceleration = "HIDMouseAcceleration" as CFString
        static let linear = "HIDUseLinearScalingMouseAcceleration" as CFString
        static let table = "HIDPointerAccelerationTable" as CFString
        static let algorithm = "HIDPointerAccelerationAlgorithm" as CFString
    }

    static func copyTable(_ service: PointingService) -> Data? {
        strait_service_copy_property(service.id, Key.table) as? Data
    }

    static func isInstalled(_ table: Data, on service: PointingService) -> Bool {
        abs(service.scale - pinnedAcceleration) < 1e-3
            && integer(service, Key.linear) == 0
            && integer(service, Key.algorithm) == tableAlgorithm
            && copyTable(service) == table
    }

    /// The table must land before the algorithm switch, which rebuilds the accelerator.
    @discardableResult
    static func install(_ table: Data, on service: PointingService) -> Bool {
        set(service, Key.acceleration, fixed(pinnedAcceleration))
            && set(service, Key.linear, 0 as NSNumber)
            && set(service, Key.table, table as NSData)
            && set(service, Key.algorithm, tableAlgorithm as NSNumber)
    }

    /// Back to what System Settings asks for. A table property cannot be removed, so the service
    /// gets the one it had before, if any; with acceleration on and none before, ours stays until
    /// the device reconnects.
    static func restore(_ service: PointingService, originalTable: Data?) {
        if let originalTable { set(service, Key.table, originalTable as NSData) }
        set(service, Key.algorithm, defaultAlgorithm as NSNumber)
        set(service, Key.linear, (PointingDevices.linearPointer ? 1 : 0) as NSNumber)
        set(service, Key.acceleration, fixed(PointingDevices.systemScale))
    }

    private static func fixed(_ value: Double) -> NSNumber { NSNumber(value: Int32((value * 65536).rounded())) }

    private static func integer(_ service: PointingService, _ key: CFString) -> Int? {
        (strait_service_copy_property(service.id, key) as? NSNumber)?.intValue
    }

    @discardableResult
    private static func set(_ service: PointingService, _ key: CFString, _ value: AnyObject) -> Bool {
        strait_service_set_property(service.id, key, value)
    }
}

/// Karabiner-Elements grabs the devices its selected profile modifies and replays their motion
/// through its own virtual pointer; mice are left alone unless "ignore" is set to false.
enum Karabiner {
    static let virtualPointer = "Karabiner DriverKit VirtualHIDPointing"

    struct DeviceID: Hashable {
        let vendor: Int
        let product: Int
    }

    static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/karabiner/karabiner.json")
    }

    static func grabbedPointingDevices() -> Set<DeviceID> {
        guard let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profiles = root["profiles"] as? [[String: Any]],
              let profile = profiles.first(where: { $0["selected"] as? Bool == true })
        else { return [] }
        let devices = profile["devices"] as? [[String: Any]] ?? []
        return Set(devices.compactMap { device in
            guard let ids = device["identifiers"] as? [String: Any], ids["is_pointing_device"] as? Bool == true,
                  device["ignore"] as? Bool == false,
                  let vendor = ids["vendor_id"] as? Int, let product = ids["product_id"] as? Int
            else { return nil }
            return DeviceID(vendor: vendor, product: product)
        })
    }
}
