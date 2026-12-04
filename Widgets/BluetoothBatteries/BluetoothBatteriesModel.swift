import CoreBluetooth
import Foundation
import IOKit
import SwiftUI

struct BluetoothBatteryDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let percent: Int
    var fraction: Double { min(max(Double(percent) / 100, 0), 1) }
    var label: String { "\(percent)%" }
    var color: Color { percent <= 15 ? .red : (percent <= 30 ? .orange : .green) }
    var symbol: String {
        let n = name.lowercased()
        if n.contains("keyboard") || n.contains("keychron q") || n.contains("keychron k") { return "keyboard" }
        if n.contains("trackpad") { return "hand.point.up.left" }
        if n.contains("mouse") || n.contains("mx master") || n.contains("keychron m") { return "computermouse" }
        if n.contains("iphone") { return "iphone" }
        if n.contains("ipad") { return "ipad" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("watch") { return "applewatch" }
        if n.contains("headphone") || n.contains("sony") || n.contains("wh-") { return "headphones" }
        return "dot.radiowaves.left.and.right"
    }
    var shortName: String {
        // "Ethan's iPhone" -> "iPhone", "Magic Keyboard of Ethan" -> "Magic Keyboard"
        for sep in ["’s ", "'s "] { if let r = name.range(of: sep) { return String(name[r.upperBound...]) } }
        if let r = name.range(of: " of ") { return String(name[..<r.lowerBound]) }
        return name
    }
}

/// Reads battery levels in-process: IOKit for Apple HID devices, CoreBluetooth Battery Service (0x180F/0x2A19) for BLE devices,
/// and the Keychron receiver protocol for Keychron mice on their 2.4 GHz receiver (see BluetoothBatteriesKeychron.swift).
/// No helper, no Process, no file writes. Uses the host app's Bluetooth permission.
@MainActor
@Observable
final class BluetoothBatteriesModel: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private(set) var devices: [BluetoothBatteryDevice] = []
    private(set) var status: String = "Starting…"
    private(set) var updated: Date?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [CBPeripheral] = []
    @ObservationIgnored private var ble: [UUID: (name: String, percent: Int)] = [:]
    @ObservationIgnored private var lastRefresh: Date = .distantPast
    @ObservationIgnored private let keychron = KeychronReceivers()

    private let batteryService = CBUUID(string: "180F")
    private let batteryLevel = CBUUID(string: "2A19")

    var lowest: BluetoothBatteryDevice? { devices.min(by: { $0.percent < $1.percent }) }

    /// Throttled sampling: refreshes at most once per `minimumInterval` seconds.
    /// While nothing has been found yet (right after login, before mice and
    /// keyboards have connected) it retries every 15 seconds instead, so the
    /// tile doesn't sit empty for minutes after a restart.
    func tick(minimumInterval: TimeInterval = 120) {
        let wait = devices.isEmpty ? min(minimumInterval, 15) : minimumInterval
        guard Date().timeIntervalSince(lastRefresh) >= wait else { return }
        lastRefresh = Date()
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)   // first use: macOS may ask for permission
        } else {
            scan()
        }
        keychron.onChange = { [weak self] in self?.publish() }
        keychron.refresh()
        publish()
    }

    private func appleDevices() -> [BluetoothBatteryDevice] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var out: [BluetoothBatteryDevice] = []
        var service = IOIteratorNext(iterator)
        while service != 0 {
            let pct = IORegistryEntryCreateCFProperty(service, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
            let name = IORegistryEntryCreateCFProperty(service, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            var entryID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &entryID)
            if let pct, let name { out.append(BluetoothBatteryDevice(id: "hid-\(entryID)", name: name, percent: pct)) }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return out
    }

    private func publish() {
        // A device can show up in both sources (IOKit and Battery Service): IOKit wins.
        // Within one source, same-named devices stay separate.
        let apple = appleDevices()
        let appleNames = Set(apple.map { $0.name.lowercased() })
        let rest = ble
            .map { BluetoothBatteryDevice(id: $0.key.uuidString, name: $0.value.name, percent: $0.value.percent) }
            .filter { !appleNames.contains($0.name.lowercased()) }
        let receivers = keychron.readings
            .map { BluetoothBatteryDevice(id: $0.key, name: $0.value.name, percent: $0.value.percent) }
        devices = (apple + rest + receivers).sorted { ($0.percent, $0.name, $0.id) < ($1.percent, $1.name, $1.id) }
        updated = Date()
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { ble.removeAll(); return }
        let found = central.retrieveConnectedPeripherals(withServices: [batteryService])
        peripherals = found
        // Drop devices that are no longer connected to the Mac.
        let connected = Set(found.map(\.identifier))
        ble = ble.filter { connected.contains($0.key) }
        for p in found {
            p.delegate = self
            if p.state == .connected {
                p.discoverServices([batteryService])   // still held from an unfinished read: read again
            } else {
                central.connect(p)
            }
        }
    }

    /// Releases our handle once a read is done (or failed). The system keeps its own
    /// connection to the device; this only stops the widget from holding one open.
    private func release(_ id: UUID) {
        guard let central, let p = peripherals.first(where: { $0.identifier == id }) else { return }
        central.cancelPeripheralConnection(p)
    }

    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let state = c.state
        Task { @MainActor in
            switch state {
            case .poweredOn: self.status = "OK"; self.scan()
            case .unauthorized: self.status = "No Bluetooth permission (Apple devices only)"
            case .poweredOff: self.status = "Bluetooth is off"
            default: self.status = "Bluetooth state \(state.rawValue)"
            }
            if state != .poweredOn { self.ble.removeAll() }
            self.publish()
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([CBUUID(string: "180F")])
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        let id = p.identifier
        Task { @MainActor in self.ble[id] = nil; self.publish() }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        let id = p.identifier
        guard let s = p.services?.first(where: { $0.uuid == CBUUID(string: "180F") }) else {
            Task { @MainActor in self.release(id) }
            return
        }
        p.discoverCharacteristics([CBUUID(string: "2A19")], for: s)
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        let id = p.identifier
        guard let ch = s.characteristics?.first(where: { $0.uuid == CBUUID(string: "2A19") }) else {
            Task { @MainActor in self.release(id) }
            return
        }
        p.readValue(for: ch)
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        let id = p.identifier
        let value = ch.value?.first
        let name = p.name
        Task { @MainActor in
            if let value, let name { self.ble[id] = (name, Int(value)); self.publish() }
            self.release(id)
        }
    }
}
