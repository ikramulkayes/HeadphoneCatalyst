// The paired headphones list: connect, disconnect, switch, and pick which one to control.
// Remembers when each headphone was last used so the list shows the recent ones first.

import Foundation
import IOBluetooth
import Combine

struct KnownHeadphone: Identifiable, Equatable {
    let id: String          // Bluetooth address
    let name: String
    let connected: Bool
    let supported: Bool     // a driver exists (full controls)
    let battery: Int?
    let isBuds: Bool
}

final class DeviceList: NSObject, ObservableObject {
    static let shared = DeviceList()

    @Published private(set) var devices: [KnownHeadphone] = []
    @Published private(set) var pending: String?        // address being connected / disconnected

    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]
    private var lastUsed: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: "lastUsed") as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "lastUsed") }
    }

    override init() {
        super.init()
        DispatchQueue.main.async {
            self.connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                          selector: #selector(self.changed(_:device:)))
            self.reload()
        }
    }

    // MARK: List

    /// Paired Audio/Video devices (headphones, earbuds, headsets).
    private func pairedAudio() -> [IOBluetoothDevice] {
        ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []).filter { $0.deviceClassMajor == 0x04 }
    }

    func reload() {
        var used = lastUsed
        let now = Date().timeIntervalSince1970
        var list: [KnownHeadphone] = []
        for d in pairedAudio() {
            guard let addr = d.addressString else { continue }
            let name = d.name ?? "Headphones"
            let connected = d.isConnected()
            if connected {
                used[addr] = max(used[addr] ?? 0, now - 1)   // keep connected ones at the top
                if disconnectNotes[addr] == nil {
                    disconnectNotes[addr] = d.register(forDisconnectNotification: self,
                                                       selector: #selector(changed(_:device:)))
                }
            } else {
                disconnectNotes.removeValue(forKey: addr)?.unregister()
            }
            let lower = name.lowercased()
            list.append(KnownHeadphone(
                id: addr, name: name, connected: connected,
                supported: DriverRegistry.driver(forDeviceName: name) != nil,
                battery: connected ? Self.systemBattery(d) : nil,
                isBuds: lower.contains("buds") || lower.contains(" ear") || lower.hasPrefix("ear")))
        }
        lastUsed = used
        list.sort {
            if $0.connected != $1.connected { return $0.connected }
            return (used[$0.id] ?? 0) > (used[$1.id] ?? 0)
        }
        if list != devices { devices = list }
    }

    @objc private func changed(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        if device.addressString == pending { pending = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.reload() }
    }

    // MARK: Actions

    /// Connects this headphone; other connected headphones are disconnected first (like switching).
    func switchTo(_ address: String) {
        guard let target = IOBluetoothDevice(addressString: address) else { return }
        pending = address
        HeadphoneModel.shared.prefer(address)
        var stamp = lastUsed; stamp[address] = Date().timeIntervalSince1970; lastUsed = stamp
        for d in pairedAudio() where d.isConnected() && d.addressString != address {
            d.closeConnection()
        }
        if target.isConnected() {
            pending = nil
            reload()
            return
        }
        // Give the old headphone a moment to let go of the audio route.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if target.openConnection(self) != kIOReturnSuccess { self.pending = nil }
        }
        // Don't leave the spinner up forever if the headphone is off or out of range.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            if self.pending == address { self.pending = nil; self.reload() }
        }
    }

    /// Makes this (already connected) headphone the one the controls apply to.
    func control(_ address: String) {
        var stamp = lastUsed; stamp[address] = Date().timeIntervalSince1970; lastUsed = stamp
        HeadphoneModel.shared.prefer(address)
        reload()
    }

    func disconnect(_ address: String) {
        guard let d = IOBluetoothDevice(addressString: address), d.isConnected() else { return }
        pending = address
        d.closeConnection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if self.pending == address { self.pending = nil; self.reload() }
        }
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        if status != kIOReturnSuccess { pending = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.reload() }
    }

    // MARK: Battery from macOS

    /// macOS's own battery reading (from the standard headset profile, in 10% steps). Not public
    /// API, so it is read defensively; nil when macOS has no value.
    static func systemBattery(_ d: IOBluetoothDevice) -> Int? {
        func read(_ key: String) -> Int? {
            guard d.responds(to: Selector(key)), let v = d.value(forKey: key) as? Int, v > 0 else { return nil }
            return v
        }
        if let single = read("batteryPercentSingle") { return single }
        let buds = [read("batteryPercentLeft"), read("batteryPercentRight")].compactMap { $0 }
        return buds.min()
    }
}
