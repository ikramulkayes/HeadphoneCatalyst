// Finds a connected headphone, picks the driver for its brand/model, keeps a live control
// connection (Bluetooth RFCOMM) and exposes the state to the UI.

import Foundation
import IOBluetooth
import AppKit
import Combine

final class HeadphoneModel: NSObject, ObservableObject, IOBluetoothRFCOMMChannelDelegate {
    static let shared = HeadphoneModel()

    @Published private(set) var deviceName = "Headphones"
    @Published private(set) var isLinked = false          // control channel open
    @Published private(set) var isSupported = false       // a driver exists for this device
    @Published private(set) var statusText = "Searching…"
    @Published private(set) var caps = Capabilities()
    @Published var state = DeviceState()
    @Published var lastANCLevel: Int?
    /// The headphone is connected but its control channel can't be opened (usually because a phone
    /// app — Soundcore, Nothing X — is holding it). Auto-retry stops until the user asks again.
    @Published private(set) var controlsBusy = false
    private var openFailures = 0

    private var driver: HeadphoneDriver?
    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var connecting = false
    private var sdpPending = false
    private var queue: [Step] = []
    private var busy = false
    private var lastReceive = Date.distantPast
    private var wakeObserver: NSObjectProtocol?
    private var timer: Timer?
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNote: IOBluetoothUserNotification?
    /// The headphone the user chose to control (used when several are connected).
    private var preferred: String? = UserDefaults.standard.string(forKey: "preferredDevice")

    /// Address of the headphone currently shown in the panel.
    var currentAddress: String? { device?.addressString }

    override init() {
        super.init()
        DispatchQueue.main.async { self.start() }
    }

    // MARK: Lifecycle

    private func start() {
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                 selector: #selector(deviceConnected(_:device:)))
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }
        // After the Mac wakes, check the link straight away (a dead link is caught by the reply check).
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.tick() }
        }
        tick()
    }

    private func tick() {
        if channel == nil { connect() } else if let d = driver { enqueue(d.poll()) }
        applySystemBattery()
    }

    /// Switch the controls to this headphone (if it's connected; otherwise once it connects).
    func prefer(_ address: String) {
        preferred = address
        UserDefaults.standard.set(address, forKey: "preferredDevice")
        guard device?.addressString != address else { return }
        if let ch = channel { ch.close() }
        channel = nil
        connecting = false
        setUnlinked("Switching…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.connect() }
    }

    /// macOS's battery reading is finer than some headphones' own report (e.g. Space One: 0–5 scale).
    private func applySystemBattery() {
        guard let b = systemBattery(), state.battery != b || state.batteryApprox else { return }
        state.battery = b
        state.batteryApprox = false
    }

    /// Reads macOS's battery value through a fresh device lookup (a long-held device object can go stale).
    private func systemBattery() -> Int? {
        guard let addr = device?.addressString, let d = IOBluetoothDevice(addressString: addr) else { return nil }
        return DeviceList.systemBattery(d)
    }

    private func connectedDevices() -> [IOBluetoothDevice] {
        ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []).filter { $0.isConnected() }
    }

    /// The headphone the user picked if it's connected; else a connected one we have a driver for;
    /// else any connected audio device.
    private func pickDevice() -> (IOBluetoothDevice, HeadphoneDriver?)? {
        let devices = connectedDevices()
        if let p = preferred, let d = devices.first(where: { $0.addressString == p && $0.deviceClassMajor == 0x04 }) {
            return (d, DriverRegistry.driver(forDeviceName: d.name ?? ""))
        }
        for d in devices {
            if let drv = DriverRegistry.driver(forDeviceName: d.name ?? "") { return (d, drv) }
        }
        // Major device class 0x04 = Audio/Video (headphones, headsets, speakers).
        if let audio = devices.first(where: { $0.deviceClassMajor == 0x04 }) { return (audio, nil) }
        return nil
    }

    private func channelID(_ dev: IOBluetoothDevice, _ drv: HeadphoneDriver) -> BluetoothRFCOMMChannelID? {
        // Read each RFCOMM service's class UUIDs ourselves: IOBluetooth's matchesUUIDArray misses a
        // UUID listed on its own (Soundcore) and can match unrelated services. Try the driver's UUIDs
        // in priority order.
        var services: [(BluetoothRFCOMMChannelID, [[UInt8]])] = []
        for rec in (dev.services as? [IOBluetoothSDPServiceRecord]) ?? [] {
            var ch: BluetoothRFCOMMChannelID = 0
            guard rec.getRFCOMMChannelID(&ch) == kIOReturnSuccess else { continue }
            services.append((ch, Self.classUUIDs(rec)))
        }
        for wanted in drv.serviceUUIDs {
            if let hit = services.first(where: { $0.1.contains(wanted) }) { return hit.0 }
        }
        return nil
    }

    /// Service class UUIDs (attribute 0x0001) of an SDP record, expanded to 128 bits.
    private static func classUUIDs(_ rec: IOBluetoothSDPServiceRecord) -> [[UInt8]] {
        guard let el = rec.getAttributeDataElement(0x0001) else { return [] }
        let elements = (el.getArrayValue() as? [Any])?.compactMap { $0 as? IOBluetoothSDPDataElement } ?? [el]
        return elements.compactMap { $0.getUUIDValue()?.getWithLength(16) }.map { [UInt8]($0 as Data) }
    }

    func connect() {
        guard channel == nil, !connecting else { return }
        guard let (dev, drv) = pickDevice() else {
            device = nil; driver = nil
            isSupported = false; caps = Capabilities()
            state = DeviceState()
            deviceName = "Headphones"
            setUnlinked("Headphones not connected")
            return
        }
        let name = dev.name ?? "Headphones"
        if device?.addressString != dev.addressString || (driver == nil) != (drv == nil) {
            state = DeviceState()
            lastANCLevel = nil
            openFailures = 0
            controlsBusy = false
        }
        device = dev
        driver = drv
        deviceName = name
        isSupported = drv != nil
        caps = drv?.caps ?? Capabilities(modelName: name)
        applySystemBattery()
        guard let drv else {
            setUnlinked("Connected · settings not supported for this model yet")
            return
        }
        guard let chID = channelID(dev, drv) else {
            if !sdpPending {
                sdpPending = true
                statusText = "Looking up controls…"
                dev.performSDPQuery(self)
            }
            return
        }
        connecting = true
        if !controlsBusy { statusText = "Connecting…" }
        var ch: IOBluetoothRFCOMMChannel?
        if dev.openRFCOMMChannelAsync(&ch, withChannelID: chID, delegate: self) != kIOReturnSuccess {
            connecting = false
            openFailed()
        } else {
            channel = ch
            // If the headphone disappears mid-connect the open never completes; don't wait forever.
            let attempt = ch
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                guard self.connecting, self.channel === attempt else { return }
                attempt?.close()
                self.connecting = false
                self.channel = nil
                self.openFailed()
            }
        }
    }

    /// Retry once quickly; after that assume another device holds the controls and say so,
    /// retrying only on the 30-second timer or when the user clicks Try Again.
    private func openFailed() {
        openFailures += 1
        if openFailures < 2 {
            setUnlinked("Connecting…")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect() }
            return
        }
        controlsBusy = true
        let app = driver is SoundcoreDriver ? "Soundcore" : "Nothing X"
        setUnlinked("Controls are in use by another device — close the \(app) app on your phone, or disconnect your phone from these headphones, then click Try Again.")
    }

    /// The user asked to retry the control connection.
    func tryAgain() {
        openFailures = 0
        controlsBusy = false
        if channel == nil { connecting = false }
        connect()
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        sdpPending = false
        if status == kIOReturnSuccess, let drv = driver, channelID(device, drv) != nil {
            connect()
        } else {
            setUnlinked("This headphone's control service wasn't found")
        }
    }

    @objc func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // Give audio profiles a moment to settle before opening the control channel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.channel == nil { self.connect() } }
    }

    @objc func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        channel = nil
        setUnlinked("Headphones not connected")
        // Another headphone may still be connected.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.connect() }
    }

    private func setUnlinked(_ text: String) {
        isLinked = false
        statusText = text
        queue.removeAll()
        busy = false
    }

    // MARK: RFCOMM delegate

    func rfcommChannelOpenComplete(_ ch: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        connecting = false
        guard error == kIOReturnSuccess else {
            channel = nil
            openFailed()
            return
        }
        channel = ch
        openFailures = 0
        controlsBusy = false
        isLinked = true
        statusText = "Connected"
        disconnectNote?.unregister()
        disconnectNote = device?.register(forDisconnectNotification: self,
                                          selector: #selector(deviceDisconnected(_:device:)))
        refresh()
    }

    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) {
        channel = nil
        setUnlinked("Headphones not connected")
    }

    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data ptr: UnsafeMutableRawPointer!, length: Int) {
        let bytes = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: length))
        lastReceive = Date()
        Self.debug("<-", bytes)
        var s = state
        driver?.receive(bytes, state: &s)
        let fromDevice = s.battery
        let fromMac = systemBattery()
        if let b = fromMac { s.battery = b; s.batteryApprox = false }
        if fromDevice != state.battery || fromMac != nil {
            Self.note("battery: headphone=\(fromDevice.map(String.init) ?? "nil") macOS=\(fromMac.map(String.init) ?? "nil") shown=\(s.battery.map(String.init) ?? "nil")")
        }
        if let n = s.noise, caps.ancLevels.contains(where: { $0.id == n }) { lastANCLevel = n }
        if s != state { state = s }
    }

    /// Packet log to ~/Library/Logs/HeadphoneCatalyst.log, on when the "debugPackets" default is set:
    ///   defaults write local.headphonecatalyst debugPackets -bool YES
    private static let debugPackets = UserDefaults.standard.bool(forKey: "debugPackets")
    private static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HeadphoneCatalyst.log")
    private static func debug(_ dir: String, _ b: [UInt8]) {
        note("\(dir) " + b.map { String(format: "%02X", $0) }.joined(separator: " "))
    }

    static func note(_ text: String) {
        guard debugPackets else { return }
        let line = "\(Date().timeIntervalSince1970) \(text)\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }

    // MARK: Sending (one packet at a time)

    /// The control link stopped working without macOS closing it: drop it and connect again.
    private func linkLost(_ why: String) {
        Self.note("link lost: \(why)")
        channel?.close()
        channel = nil
        connecting = false
        setUnlinked("Reconnecting…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.connect() }
    }

    private func enqueue(_ steps: [Step]) {
        guard channel != nil else { return }
        queue += steps
        drain()
    }

    private func drain() {
        guard !busy, !queue.isEmpty, let ch = channel else { return }
        busy = true
        let delay: Double
        switch queue.removeFirst() {
        case .send(var bytes):
            Self.debug("->", bytes)
            let result = ch.writeSync(&bytes, length: UInt16(bytes.count))
            guard result == kIOReturnSuccess else {
                linkLost(String(format: "write failed (0x%08X)", result))
                return
            }
            // Every command gets a reply or acknowledgement. If nothing at all arrives, the link is
            // dead (often after the Mac sleeps) even though macOS hasn't said so: reconnect.
            let sentAt = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.channel === ch, self.lastReceive < sentAt else { return }
                self.linkLost("no reply from headphone")
            }
            delay = 0.12
        case .wait(let t):
            delay = t
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            self.busy = false
            self.drain()
        }
    }

    // MARK: Actions (optimistic UI update, then send)

    func refresh() {
        if channel == nil { tryAgain(); return }
        if let d = driver { enqueue(d.refresh()) }
    }

    func setNoise(_ id: Int) {
        guard let d = driver else { return }
        state.noise = id
        if caps.ancLevels.contains(where: { $0.id == id }) { lastANCLevel = id }
        enqueue(d.setNoise(id))
    }

    /// The "Noise Cancel" button: the last-used strength, or the model's single ANC mode.
    func selectANC() {
        setNoise(lastANCLevel ?? caps.ancLevels.last?.id ?? caps.ancButtonID ?? 0)
    }

    func setEQ(_ id: Int) {
        guard let d = driver else { return }
        state.eqPreset = id
        let steps = d.setEQ(id)
        if steps.isEmpty, id == caps.customPresetID {
            enqueue(d.setCustomEQ(state.customBands))   // drivers that switch to Custom by sending the bands
        } else {
            enqueue(steps)
        }
    }

    func setCustomBand(_ index: Int, to value: Int) {
        guard index < state.customBands.count else { return }
        state.customBands[index] = value
    }

    func applyCustomEQ() {
        guard let d = driver else { return }
        if let c = caps.customPresetID { state.eqPreset = c }
        enqueue(d.setCustomEQ(state.customBands))
    }

    func setLowLatency(_ on: Bool) {
        guard let d = driver else { return }
        state.lowLatency = on
        enqueue(d.setLowLatency(on))
    }

    func setSlider(_ m: SliderMode) {
        guard let d = driver else { return }
        state.slider = m
        enqueue(d.setSlider(m))
    }

    func setBassBoost(on: Bool, level: Int) {
        guard let d = driver else { return }
        state.bassOn = on
        state.bassLevel = level
        enqueue(d.setBassBoost(on: on, level: level))
    }
}
