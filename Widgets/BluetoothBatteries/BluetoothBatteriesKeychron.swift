import Foundation
import IOKit.hid

/// Batteries of Keychron mice on a Keychron 2.4 GHz receiver. Over the receiver the mouse
/// is not a Bluetooth device, so neither CoreBluetooth nor IOKit's battery properties see it.
///
/// Uses the vendor HID protocol that Keychron Launcher uses, on the receiver's vendor
/// interface (usage page 0xFFC1, usage 0x01), 64-byte reports with the report ID included:
/// request `B3 06 00…` as an output report, reply `B4 06 …` as an input report, where
/// byte 20 is the battery (bits 0-6 percent, bit 7 charging). Other input reports (the
/// receiver's own `E2` status reports) are ignored.
///
/// A mouse that doesn't answer within 2 seconds is asleep, switched off or on its cable,
/// and is left out until it answers again. Public IOKit API only, no extra permission:
/// macOS doesn't guard vendor usage pages the way it guards keyboard and pointer input.
@MainActor
final class KeychronReceivers {
    struct Reading { let name: String; let percent: Int }

    /// Battery per receiver, keyed by the receiver's registry entry ID.
    private(set) var readings: [String: Reading] = [:]
    var onChange: (() -> Void)?

    /// Receivers known to answer `B3 06` this way. Ultra-Link 8K (0xD028): M6 8K, M5 8K.
    /// The receiver doesn't say which mouse is paired, so the mouse gets a generic name.
    private static let receiverProductIDs = [0xD028]
    private static let mouseName = "Keychron Mouse"
    private static let vendorID = 0x3434
    private static let reportSize = 64
    private static let replyTimeout: Duration = .seconds(2)

    private var manager: IOHIDManager?
    private var listening: [String: UnsafeMutablePointer<UInt8>] = [:]
    private var waiting: Set<String> = []

    /// Asks every connected receiver for its mouse's battery. Replies arrive on the main run loop.
    func refresh() {
        let manager = self.manager ?? makeManager()
        let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
        var seen: Set<String> = []
        for device in devices {
            let key = Self.key(for: device)
            seen.insert(key)
            if listening[key] == nil { listen(to: device, key: key) }
            request(device, key: key)
        }
        forget(allBut: seen)
    }

    private func makeManager() -> IOHIDManager {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching = Self.receiverProductIDs.map { productID -> [String: Any] in
            [kIOHIDVendorIDKey: Self.vendorID, kIOHIDProductIDKey: productID,
             kIOHIDPrimaryUsagePageKey: 0xFFC1, kIOHIDPrimaryUsageKey: 0x01]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
        return manager
    }

    private func listen(to device: IOHIDDevice, key: String) {
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.reportSize)
        listening[key] = buffer
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, Self.reportSize, { context, _, sender, _, _, report, length in
            guard let context, let sender, length > 20, report[0] == 0xB4, report[1] == 0x06 else { return }
            let value = report[20]
            let key = KeychronReceivers.key(for: Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue())
            let receivers = Unmanaged<KeychronReceivers>.fromOpaque(context).takeUnretainedValue()
            // Scheduled on the main run loop, so this runs on the main thread.
            MainActor.assumeIsolated { receivers.received(value, key: key) }
        }, context)
    }

    private func request(_ device: IOHIDDevice, key: String) {
        var report = [UInt8](repeating: 0, count: Self.reportSize)
        report[0] = 0xB3
        report[1] = 0x06
        waiting.insert(key)
        guard IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0xB3, report, report.count) == kIOReturnSuccess else {
            noAnswer(key)
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.replyTimeout)
            if self?.waiting.contains(key) == true { self?.noAnswer(key) }
        }
    }

    private func received(_ value: UInt8, key: String) {
        waiting.remove(key)
        let percent = Int(value & 0x7F)
        guard percent <= 100 else { return }
        readings[key] = Reading(name: Self.mouseName, percent: percent)
        onChange?()
    }

    private func noAnswer(_ key: String) {
        waiting.remove(key)
        if readings.removeValue(forKey: key) != nil { onChange?() }
    }

    private func forget(allBut keys: Set<String>) {
        var changed = false
        for key in Array(listening.keys) where !keys.contains(key) {
            listening.removeValue(forKey: key)?.deallocate()
            waiting.remove(key)
            if readings.removeValue(forKey: key) != nil { changed = true }
        }
        if changed { onChange?() }
    }

    nonisolated private static func key(for device: IOHIDDevice) -> String {
        var entryID: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &entryID)
        return "keychron-\(entryID)"
    }
}
