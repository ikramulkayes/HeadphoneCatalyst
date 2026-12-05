// Finds a connected headphone, picks the driver for its brand/model, keeps a live control
// connection (Bluetooth RFCOMM) and exposes the state to the UI.

import Foundation
import IOBluetooth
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

    private var driver: HeadphoneDriver?
    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var connecting = false
    private var sdpPending = false
    private var queue: [Step] = []
    private var busy = false
    private var timer: Timer?
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNote: IOBluetoothUserNotification?

    override init() {
        super.init()
        DispatchQueue.main.async { self.start() }
    }

    // MARK: Lifecycle

    private func start() {
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                 selector: #selector(deviceConnected(_:device:)))
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    private func tick() {
        if channel == nil { connect() } else if let d = driver { enqueue(d.poll()) }
    }

    private func connectedDevices() -> [IOBluetoothDevice] {
        ((IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []).filter { $0.isConnected() }
    }

    /// Prefer a connected device we have a driver for; otherwise show any connected audio device.
    private func pickDevice() -> (IOBluetoothDevice, HeadphoneDriver?)? {
        let devices = connectedDevices()
        for d in devices {
            if let drv = DriverRegistry.driver(forDeviceName: d.name ?? "") { return (d, drv) }
        }
        // Major device class 0x04 = Audio/Video (headphones, headsets, speakers).
        if let audio = devices.first(where: { $0.deviceClassMajor == 0x04 }) { return (audio, nil) }
        return nil
    }

    private func channelID(_ dev: IOBluetoothDevice, _ drv: HeadphoneDriver) -> BluetoothRFCOMMChannelID? {
        // Try the driver's UUIDs in priority order (matchesUUIDArray needs *all* listed UUIDs).
        let records = (dev.services as? [IOBluetoothSDPServiceRecord]) ?? []
        for bytes in drv.serviceUUIDs {
            let uuid = IOBluetoothSDPUUID(bytes: bytes, length: 16) as Any
            for rec in records where rec.matchesUUIDArray([uuid]) {
                var ch: BluetoothRFCOMMChannelID = 0
                if rec.getRFCOMMChannelID(&ch) == kIOReturnSuccess { return ch }
            }
        }
        return nil
    }

    func connect() {
        guard channel == nil, !connecting else { return }
        guard let (dev, drv) = pickDevice() else {
            device = nil; driver = nil
            isSupported = false; caps = Capabilities()
            setUnlinked("Headphones not connected")
            return
        }
        let name = dev.name ?? "Headphones"
        if device?.addressString != dev.addressString || (driver == nil) != (drv == nil) {
            state = DeviceState()
            lastANCLevel = nil
        }
        device = dev
        driver = drv
        deviceName = name
        isSupported = drv != nil
        caps = drv?.caps ?? Capabilities(modelName: name)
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
        statusText = "Connecting…"
        var ch: IOBluetoothRFCOMMChannel?
        if dev.openRFCOMMChannelAsync(&ch, withChannelID: chID, delegate: self) != kIOReturnSuccess {
            connecting = false
            setUnlinked("Couldn't open control channel")
        } else {
            channel = ch
        }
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
            setUnlinked("Connection failed — retrying")
            return
        }
        channel = ch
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
        var s = state
        driver?.receive(bytes, state: &s)
        if let n = s.noise, caps.ancLevels.contains(where: { $0.id == n }) { lastANCLevel = n }
        if s != state { state = s }
    }

    // MARK: Sending (one packet at a time)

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
            _ = ch.writeSync(&bytes, length: UInt16(bytes.count))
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
        if channel == nil { connect(); return }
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
