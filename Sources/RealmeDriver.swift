// realme earbuds (the realme Link app's protocol, shared with OPPO / OnePlus).
// Reference: BudsLink opoBuds (maniacx, GPL-3.0).
//
// Checked on a realme Buds T300: control channel, handshake, battery, firmware, reading the
// noise mode and EQ preset. Setting noise mode / EQ follows BudsLink and is untested on the T300.
//
// Frame: AA [7 + payloadLen] 00 00 [cmd u16 LE] [seq] [payloadLen u16 LE] [payload]  (no checksum)
// Replies use cmd | 0x8000; payload[0] = 0x00 means success.

import Foundation

struct RealmeModel {
    let name: String              // device name suffix, case-insensitive
    var buds = true               // left/right/case battery vs single (neckband)
    var ancLevels = false         // Low/Mid/High + Auto, vs one Noise Cancel mode
    var verified = false
}

final class RealmeDriver: HeadphoneDriver {
    static let models: [RealmeModel] = [
        RealmeModel(name: "Buds T300", verified: true),
        RealmeModel(name: "Buds Air 7 Pro", ancLevels: true),
        RealmeModel(name: "Buds Air 7", ancLevels: true),
        RealmeModel(name: "Buds Air 8", ancLevels: true),
        RealmeModel(name: "Buds Wireless 5 ANC", buds: false, ancLevels: true),
        RealmeModel(name: "Buds Wireless 3", buds: false),
    ]

    static func model(for name: String) -> RealmeModel? {
        let l = name.lowercased()
        guard l.hasPrefix("realme") else { return nil }
        return models.sorted { $0.name.count > $1.name.count }.first { l.hasSuffix($0.name.lowercased()) }
    }

    let serviceUUIDs: [[UInt8]] = [[0x00, 0x00, 0x07, 0x9A, 0xD1, 0x02, 0x11, 0xE1,
                                    0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5]]
    let caps: Capabilities
    private let m: RealmeModel
    private var seq: UInt8 = 0
    private var rx: [UInt8] = []

    private enum C {
        static let handshake: UInt16 = 0x0100, version: UInt16 = 0x0105, battery: UInt16 = 0x0106
        static let anc: UInt16 = 0x010C, eq: UInt16 = 0x010F
        static let registerEvents: UInt16 = 0x0205, event: UInt16 = 0x0204, eqNotify: UInt16 = 0x0504
        static let setANC: UInt16 = 0x0404, setEQ: UInt16 = 0x0406
    }
    // Noise-control mode bytes
    private enum N { static let off = 0x01, transparency = 0x02, low = 0x04, high = 0x08, mid = 0x10, auto = 0x20 }

    init(model: RealmeModel) {
        m = model
        var c = Capabilities(modelName: "realme " + model.name)
        c.budsBattery = model.buds
        c.noiseButtons = [Option(id: N.off, label: "Off", icon: "speaker.wave.2"),
                          Option(id: N.transparency, label: "Transparency", icon: "ear")]
        if model.ancLevels {
            c.noiseButtons.append(Option(id: N.auto, label: "Adaptive", icon: "wand.and.stars"))
            c.ancLevels = [Option(id: N.low, label: "Low"), Option(id: N.mid, label: "Mid"), Option(id: N.high, label: "High")]
        }
        c.noiseButtons.append(Option(id: N.high, label: "Noise Cancel", icon: "person.wave.2.fill"))
        c.ancButtonID = N.high
        c.eqPresets = [Option(id: 0, label: "Balanced"), Option(id: 1, label: "Deep Bass"),
                       Option(id: 2, label: "Vocal"), Option(id: 3, label: "Clear Bass")]
        c.note = model.verified
            ? "Battery and current settings are confirmed on this model; changing noise mode and EQ hasn't been tested yet."
            : "Features for this model come from community docs and haven't been tested yet."
        caps = c
    }

    // MARK: Packets

    private func packet(_ cmd: UInt16, _ payload: [UInt8] = []) -> Step {
        seq = seq >= 250 ? 1 : seq + 1
        let n = payload.count
        return .send([0xAA, UInt8(7 + n), 0x00, 0x00, UInt8(cmd & 0xFF), UInt8(cmd >> 8), seq,
                      UInt8(n & 0xFF), UInt8(n >> 8)] + payload)
    }

    func refresh() -> [Step] {
        [packet(C.handshake),
         // Ask for pushes: battery, in-ear, noise mode, fit test, game mode, multi-connect.
         packet(C.registerEvents, [0x06, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06]),
         packet(C.version), packet(C.battery), packet(C.anc, [0x01, 0x01]), packet(C.eq)]
    }

    func poll() -> [Step] { [packet(C.battery)] }

    func setNoise(_ id: Int) -> [Step] {
        [packet(C.setANC, [0x01, 0x01, UInt8(id)]), .wait(0.6), packet(C.anc, [0x01, 0x01])]
    }

    func setEQ(_ id: Int) -> [Step] {
        [packet(C.setEQ, [UInt8(id)]), packet(C.eq)]
    }

    // MARK: Parsing

    func receive(_ bytes: [UInt8], state s: inout DeviceState) {
        rx += bytes
        while let i = rx.firstIndex(of: 0xAA) {
            if i > 0 { rx.removeFirst(i) }
            guard rx.count >= 9 else { break }
            let total = Int(rx[1]) + 2
            guard total >= 9 else { rx.removeFirst(); continue }
            guard rx.count >= total else { break }
            let frame = Array(rx[0..<total])
            rx.removeFirst(total)
            let cmd = UInt16(frame[4]) | UInt16(frame[5]) << 8
            let len = min(Int(frame[7]) | Int(frame[8]) << 8, total - 9)
            handle(cmd, Array(frame[9..<(9 + len)]), &s)
        }
        if rx.count > 4096 { rx.removeAll() }
    }

    private func handle(_ cmd: UInt16, _ p: [UInt8], _ s: inout DeviceState) {
        switch cmd {
        case C.version | 0x8000:
            // "1,2,1.1.0.054,2,2,1.1.0.054,…" → first dotted version
            guard p.first == 0x00, p.count > 2, let text = String(bytes: p[2...], encoding: .utf8) else { return }
            s.firmware = text.split(separator: ",").map(String.init)
                .first { $0.split(separator: ".").count >= 2 && $0.allSatisfy { $0.isNumber || $0 == "." } }
        case C.battery | 0x8000:
            if p.first == 0x00 { parseBattery(Array(p.dropFirst()), &s) }
        case C.anc | 0x8000:
            // 00 [action] [type] [mode]
            if p.count >= 4, p[0] == 0x00, p[1] == 0x01 { s.noise = Int(p[3]) }
        case C.eq | 0x8000:
            if p.count >= 2, p[0] == 0x00 { s.eqPreset = Int(p[1]) }
        case C.eqNotify:
            if let b = (p.count >= 2 && p[0] == 0x00) ? p[1] : p.first { s.eqPreset = Int(b) }
        case C.event:
            guard let code = p.first else { return }
            let data = Array(p.dropFirst())
            if code == 0x01 { parseBattery(data, &s) }                                   // battery
            if code == 0x03, data.count >= 3, data[0] == 0x01 { s.noise = Int(data[2]) } // noise mode
        default:
            break
        }
    }

    /// [count] then [component][level | 0x80 charging]; component 1 = left, 2 = right, 3 = case.
    private func parseBattery(_ b: [UInt8], _ s: inout DeviceState) {
        guard let n = b.first else { return }
        for i in 0..<Int(n) {
            let o = 1 + i * 2
            guard o + 1 < b.count else { break }
            let level = Int(b[o + 1] & 0x7F), charging = (b[o + 1] & 0x80) != 0
            switch b[o] {
            case 1: s.batteryLeft = level; if !m.buds { s.battery = level; s.charging = charging }
            case 2: s.batteryRight = level
            case 3: s.batteryCase = level   // 0 = case not reported
            default: break
            }
        }
        if m.buds { s.battery = [s.batteryLeft, s.batteryRight].compactMap { $0 }.filter { $0 > 0 }.min() }
    }
}
