import CoreBluetooth
import Foundation
import IOKit
import SwiftUI

struct BluetoothBatteryDevice: Identifiable, Equatable {
    let name: String
    let percent: Int
    var id: String { name.lowercased() }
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
        for sep in [" of ", "’s ", "'s "] { if let r = name.range(of: sep) { return String(name[..<r.lowerBound]) } }
        return name
    }
}

/// Reads battery levels in-process: IOKit for Apple HID devices, CoreBluetooth Battery Service (0x180F/0x2A19) for BLE devices.
/// No helper, no Process, no file writes. Uses the host app's Bluetooth permission.
@MainActor
@Observable
final class BluetoothBatteriesModel: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private(set) var devices: [BluetoothBatteryDevice] = []
    private(set) var status: String = "Starting…"
    private(set) var updated: Date?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [CBPeripheral] = []
    @ObservationIgnored private var ble: [String: Int] = [:]
    @ObservationIgnored private var lastRefresh: Date = .distantPast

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
            if let pct, let name { out.append(BluetoothBatteryDevice(name: name, percent: pct)) }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return out
    }

    private func publish() {
        var seen = Set<String>(); var list: [BluetoothBatteryDevice] = []
        for d in appleDevices() + ble.map({ BluetoothBatteryDevice(name: $0.key, percent: $0.value) }) where !seen.contains(d.id) {
            seen.insert(d.id); list.append(d)
        }
        devices = list.sorted { $0.percent < $1.percent }
        updated = Date()
    }

    private func scan() {
        guard let central, central.state == .poweredOn else { return }
        let found = central.retrieveConnectedPeripherals(withServices: [batteryService])
        peripherals = found
        for p in found { p.delegate = self; central.connect(p) }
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
            self.publish()
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([CBUUID(string: "180F")])
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == CBUUID(string: "180F") }) else { return }
        p.discoverCharacteristics([CBUUID(string: "2A19")], for: s)
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard let ch = s.characteristics?.first(where: { $0.uuid == CBUUID(string: "2A19") }) else { return }
        p.readValue(for: ch)
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let v = ch.value?.first, let name = p.name else { return }
        Task { @MainActor in self.ble[name] = Int(v); self.publish() }
    }
}
