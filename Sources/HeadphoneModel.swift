// Keeps a live control connection to the CMF headphone and exposes its state to the UI.

import Foundation
import IOBluetooth
import Combine

final class HeadphoneModel: NSObject, ObservableObject, IOBluetoothRFCOMMChannelDelegate {
    static let shared = HeadphoneModel()

    @Published var deviceName = "CMF Headphone Pro"
    @Published var isLinked = false          // control channel open
    @Published var statusText = "Searching…"
    @Published var battery: Int?
    @Published var charging = false
    @Published var noise: NoiseMode?
    @Published var lastANCLevel: NoiseMode = .high
    @Published var lowLatency: Bool?
    @Published var eq: EQPreset?
    @Published var customBass = 0
    @Published var customMid = 0
    @Published var customTreble = 0
    @Published var slider: SliderMode?
    @Published var firmware: String?

    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var connecting = false
    private var sdpPending = false
    private var encoder = PacketEncoder()
    private var decoder = PacketDecoder()
    private var queue: [[UInt8]] = []
    private var writing = false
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
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    private func tick() {
        if channel == nil { connect() } else { send(.batteryGet) }
    }

    private static func isOurs(_ d: IOBluetoothDevice) -> Bool {
        let n = d.name ?? ""
        return n.contains("CMF") || n.hasPrefix("Nothing")
    }

    private func findDevice() -> IOBluetoothDevice? {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return paired.first { Self.isOurs($0) && $0.isConnected() }
    }

    private func controlChannelID(_ dev: IOBluetoothDevice) -> BluetoothRFCOMMChannelID? {
        let target = IOBluetoothSDPUUID(bytes: nothingServiceUUID, length: 16)
        for rec in (dev.services as? [IOBluetoothSDPServiceRecord]) ?? [] where rec.matchesUUIDArray([target as Any]) {
            var ch: BluetoothRFCOMMChannelID = 0
            if rec.getRFCOMMChannelID(&ch) == kIOReturnSuccess { return ch }
        }
        return nil
    }

    func connect() {
        guard channel == nil, !connecting else { return }
        guard let dev = findDevice() else {
            setUnlinked("Headphones not connected")
            return
        }
        device = dev
        deviceName = dev.name ?? deviceName
        guard let chID = controlChannelID(dev) else {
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
        let r = dev.openRFCOMMChannelAsync(&ch, withChannelID: chID, delegate: self)
        if r != kIOReturnSuccess {
            connecting = false
            setUnlinked("Couldn't open control channel")
        } else {
            channel = ch
        }
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        sdpPending = false
        if status == kIOReturnSuccess { connect() } else { setUnlinked("Couldn't read headphone services") }
    }

    @objc func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard Self.isOurs(device) else { return }
        // Give audio profiles a moment to settle before opening the control channel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect() }
    }

    @objc func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        channel = nil
        setUnlinked("Headphones not connected")
    }

    private func setUnlinked(_ text: String) {
        isLinked = false
        statusText = text
        queue.removeAll()
        writing = false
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
        for msg in decoder.feed(bytes) { handle(msg.type, msg.payload) }
    }

    // MARK: Sending (one packet at a time, like the official app)

    private func send(_ cmd: Cmd, _ payload: [UInt8] = []) {
        guard channel != nil else { return }
        queue.append(encoder.encode(cmd, payload))
        drain()
    }

    private func drain() {
        guard !writing, !queue.isEmpty, let ch = channel else { return }
        writing = true
        var bytes = queue.removeFirst()
        _ = ch.writeSync(&bytes, length: UInt16(bytes.count))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            self.writing = false
            self.drain()
        }
    }

    // MARK: Incoming

    private func handle(_ type: UInt16, _ p: [UInt8]) {
        switch type {
        case Notify.batteryPush, Notify.batteryRet:
            if p.count >= 3 {
                battery = Int(p[2] & 0x7F)
                charging = (p[2] & 0x80) != 0
            }
        case Notify.ancPush, Notify.ancRet:
            if p.count >= 2, let m = NoiseMode(rawValue: p[1]) {
                noise = m
                if m.isFixedANC { lastANCLevel = m }
            }
        case Notify.eqRet:
            if let b = p.first, let e = EQPreset(rawValue: b) { eq = e }
        case Notify.latencyRet, Notify.latencyPush:
            if let b = p.first { lowLatency = b == 0x01 }
        case Notify.customEqRet:
            if let (b, m, t) = CustomEQ.decode(p) {
                customBass = b; customMid = m; customTreble = t
            }
        case Notify.gesturesRet:
            // [count] then 4-byte records [device][button][type][action]
            guard let n = p.first else { return }
            for i in 0..<Int(n) {
                let o = 1 + i * 4
                guard o + 3 < p.count else { break }
                if Array(p[o..<(o + 3)]) == SliderMode.slot, let m = SliderMode(rawValue: p[o + 3]) { slider = m }
            }
        case Notify.firmware:
            firmware = String(bytes: p, encoding: .ascii)
        default:
            break
        }
    }

    // MARK: Actions

    func refresh() {
        if channel == nil { connect(); return }
        send(.firmwareGet); send(.batteryGet); send(.ancGet)
        send(.eqGet); send(.customEqGet); send(.latencyGet); send(.gesturesGet)
    }

    func setNoise(_ m: NoiseMode) {
        noise = m
        if m.isFixedANC { lastANCLevel = m }
        send(.ancSet, [0x01, m.rawValue, 0x00])
        // Read back after the headphone has switched, so the UI shows what it actually did.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.send(.ancGet) }
    }

    func setLowLatency(_ on: Bool) {
        lowLatency = on
        send(.latencySet, [on ? 0x01 : 0x02, 0x00])
        send(.latencyGet)
    }

    func setEQ(_ e: EQPreset) {
        eq = e
        send(.eqSet, [e.rawValue, 0x00])
        send(.eqGet)
        if e == .custom { send(.customEqGet) }
    }

    /// Writes the custom EQ and switches the preset to Custom so it is heard.
    func applyCustomEQ() {
        send(.customEqSet, CustomEQ.encode(bass: customBass, mid: customMid, treble: customTreble))
        if eq != .custom { eq = .custom; send(.eqSet, [EQPreset.custom.rawValue, 0x00]) }
        send(.customEqGet)
    }

    func setSlider(_ m: SliderMode) {
        slider = m
        send(.gesturesSet, [0x01] + SliderMode.slot + [m.rawValue])
        send(.gesturesGet)
    }
}
