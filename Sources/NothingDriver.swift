// Nothing / CMF headphones and earbuds (the Nothing X app's protocol).
// References: BudsLink + Bluetooth-Battery-Meter (maniacx), ear-web (radiance-project), earctl (DaanHessen).
// Only the CMF Headphone Pro has been checked on a real device; other models follow the references.

import Foundation

struct NothingModel {
    enum Noise {
        case none
        /// One ANC strength: off / ANC / optional transparency.
        case single(off: UInt8, anc: UInt8, transparency: UInt8?)
        /// Off 0x05, Transparency 0x07, ANC levels, optional Adaptive 0x04.
        case levels(low: Bool, mid: Bool, adaptive: Bool)
    }

    let id: String
    let name: String                 // device name suffix, e.g. "CMF Buds 2"
    var buds = true                  // left/right/case battery vs single
    var noise: Noise = .levels(low: true, mid: true, adaptive: true)
    /// Newer CMF models select EQ through the "listening mode" commands with these presets.
    var listeningEQ = false
    var dirac: UInt8? = 0x00         // listening-mode Dirac Opteo preset value (nil = none)
    var customEQ = true
    var lowLatency = true
    var bassLevels = 0               // 0 = no bass enhance over Bluetooth
    var bassThreeStage = false       // levels sent as 0/5/10 instead of level*2
    var energySlider = false
    var verified = false
}

final class NothingDriver: HeadphoneDriver {
    static let models: [NothingModel] = [
        NothingModel(id: "B175", name: "CMF Headphone Pro", buds: false, listeningEQ: true,
                     energySlider: true, verified: true),
        NothingModel(id: "B170", name: "Nothing Headphone (1)", buds: false, bassLevels: 5),
        NothingModel(id: "B198", name: "Nothing Headphone (a)", buds: false, bassLevels: 3),
        NothingModel(id: "B164", name: "Neckband Pro", buds: false, bassLevels: 5),
        NothingModel(id: "B171", name: "Nothing Ear", bassLevels: 5),
        NothingModel(id: "B173", name: "Nothing Ear (3)", bassLevels: 5),
        NothingModel(id: "B190", name: "Nothing Ear (3a)"),
        NothingModel(id: "B183", name: "Nothing Ear (a)"),
        NothingModel(id: "B155", name: "Ear (2)"),
        NothingModel(id: "B181", name: "Nothing ear (1)", noise: .levels(low: true, mid: false, adaptive: false), customEQ: false),
        NothingModel(id: "B174", name: "Nothing Ear (open)", noise: .none),
        NothingModel(id: "B157", name: "Ear (Stick)", noise: .none),
        NothingModel(id: "B163", name: "Buds Pro", noise: .levels(low: true, mid: true, adaptive: false)),
        NothingModel(id: "B184", name: "CMF Buds 2 Plus", listeningEQ: true, dirac: nil, bassLevels: 5),
        NothingModel(id: "B185", name: "CMF Buds 2a", noise: .single(off: 0x05, anc: 0x04, transparency: 0x07),
                     listeningEQ: true, dirac: 0x07, bassLevels: 5),
        NothingModel(id: "B179", name: "CMF Buds 2", listeningEQ: true, bassLevels: 5),
        NothingModel(id: "B172", name: "CMF Buds Pro 2", listeningEQ: true, bassLevels: 5),
        NothingModel(id: "B193", name: "CMF Buds Neo", noise: .single(off: 0x05, anc: 0x04, transparency: 0x07),
                     listeningEQ: true),
        NothingModel(id: "B168", name: "CMF Buds", noise: .single(off: 0x05, anc: 0x04, transparency: 0x07),
                     listeningEQ: true, bassLevels: 5),
    ]

    /// Matches by device-name suffix (longest first, so "CMF Buds 2 Plus" beats "CMF Buds 2").
    /// Unknown devices named "Nothing …" / "CMF …" get a generic profile.
    static func model(for name: String) -> NothingModel? {
        if let m = models.sorted(by: { $0.name.count > $1.name.count }).first(where: { name.hasSuffix($0.name) }) {
            return m
        }
        if name.hasPrefix("Nothing") || name.hasPrefix("CMF") {
            return NothingModel(id: "?", name: name, buds: !name.contains("Headphone"))
        }
        return nil
    }

    let serviceUUIDs: [[UInt8]] = [[0xAE, 0xAC, 0x4A, 0x03, 0xDF, 0xF5, 0x49, 0x8F,
                                    0x84, 0x3A, 0x34, 0x48, 0x7C, 0xF1, 0x33, 0xEB]]
    let caps: Capabilities
    private let m: NothingModel
    private var seq: UInt8 = 0
    private var rx: [UInt8] = []
    private var customPayload: [UInt8]?     // last custom EQ read from the device
    private var bandOrder: [Int] = []       // wire band index for bass, mid, treble…

    // Command types
    private enum T {
        static let firmwareGet: UInt16 = 0xC042, firmware: UInt16 = 0x4042
        static let batteryGet: UInt16 = 0xC007, batteryPush: UInt16 = 0xE001, battery: UInt16 = 0x4007
        static let ancGet: UInt16 = 0xC01E, ancSet: UInt16 = 0xF00F, ancPush: UInt16 = 0xE003, anc: UInt16 = 0x401E
        static let eqGet: UInt16 = 0xC01F, eqSet: UInt16 = 0xF010, eq: UInt16 = 0x401F
        static let lmGet: UInt16 = 0xC050, lmSet: UInt16 = 0xF01D, lm: UInt16 = 0x4050
        static let customGet: UInt16 = 0xC044, customSet: UInt16 = 0xF041, custom: UInt16 = 0x4044
        static let latencyGet: UInt16 = 0xC041, latencySet: UInt16 = 0xF040, latency: UInt16 = 0x4041, latencyPush: UInt16 = 0x7040
        static let bassGet: UInt16 = 0xC04E, bassSet: UInt16 = 0xF051, bass: UInt16 = 0x404E, bassPush: UInt16 = 0x7051
        static let gestureGet: UInt16 = 0xC018, gestureSet: UInt16 = 0xF003, gesture: UInt16 = 0x4018
    }
    private static let sliderSlot: [UInt8] = [0x06, 0x05, 0x01]

    init(model: NothingModel) {
        m = model
        var c = Capabilities(modelName: model.name)
        c.budsBattery = model.buds
        switch model.noise {
        case .none: break
        case let .single(off, anc, transparency):
            c.noiseButtons = [Option(id: Int(off), label: "Off", icon: "speaker.wave.2")]
            if let t = transparency { c.noiseButtons.append(Option(id: Int(t), label: "Transparency", icon: "ear")) }
            c.noiseButtons.append(Option(id: Int(anc), label: "Noise Cancel", icon: "person.wave.2.fill"))
            c.ancButtonID = Int(anc)
        case let .levels(low, mid, adaptive):
            c.noiseButtons = [Option(id: 0x05, label: "Off", icon: "speaker.wave.2"),
                              Option(id: 0x07, label: "Transparency", icon: "ear")]
            if adaptive { c.noiseButtons.append(Option(id: 0x04, label: "Adaptive", icon: "wand.and.stars")) }
            c.noiseButtons.append(Option(id: 0x01, label: "Noise Cancel", icon: "person.wave.2.fill"))
            c.ancButtonID = 0x01
            if low { c.ancLevels.append(Option(id: 0x03, label: "Low")) }
            if mid { c.ancLevels.append(Option(id: 0x02, label: "Mid")) }
            c.ancLevels.append(Option(id: 0x01, label: "High"))
        }
        if model.listeningEQ {
            if let d = model.dirac { c.eqPresets.append(Option(id: Int(d), label: "Dirac Opteo")) }
            c.eqPresets += [Option(id: 3, label: "Pop"), Option(id: 1, label: "Rock"), Option(id: 5, label: "Classical"),
                            Option(id: 2, label: "Electronic"), Option(id: 4, label: "Enhance Vocals")]
            if model.customEQ { c.eqPresets.append(Option(id: 6, label: "Custom")); c.customPresetID = 6 }
        } else {
            c.eqPresets = [Option(id: 0, label: "Balanced"), Option(id: 1, label: "Voice"),
                           Option(id: 2, label: "More Treble"), Option(id: 3, label: "More Bass")]
            if model.customEQ { c.eqPresets.append(Option(id: 5, label: "Custom")); c.customPresetID = 5 }
        }
        if model.customEQ { c.customBands = ["Bass", "Mid", "Treble"] }
        c.lowLatency = model.lowLatency
        c.energySlider = model.energySlider
        c.bassBoostLevels = model.bassLevels
        if !model.verified { c.note = "Features for this model come from community docs and haven't been tested yet." }
        caps = c
    }

    // MARK: Packets

    private func packet(_ type: UInt16, _ payload: [UInt8] = []) -> Step {
        seq = seq >= 250 ? 1 : seq + 1
        var p: [UInt8] = [0x55, 0x60, 0x01, UInt8(type & 0xFF), UInt8(type >> 8),
                          UInt8(payload.count), 0x00, seq] + payload
        let c = crc16Modbus(p)
        p += [UInt8(c & 0xFF), UInt8(c >> 8)]
        return .send(p)
    }

    func refresh() -> [Step] {
        var s = [packet(T.firmwareGet), packet(T.batteryGet)]
        if case .none = m.noise {} else { s.append(packet(T.ancGet)) }
        s.append(packet(m.listeningEQ ? T.lmGet : T.eqGet))
        if m.customEQ { s.append(packet(T.customGet)) }
        if m.lowLatency { s.append(packet(T.latencyGet)) }
        if m.bassLevels > 0 { s.append(packet(T.bassGet)) }
        if m.energySlider { s.append(packet(T.gestureGet)) }
        return s
    }

    func poll() -> [Step] { [packet(T.batteryGet)] }

    func setNoise(_ id: Int) -> [Step] {
        // Read back after the switch settles so the UI shows what the headphone actually did.
        [packet(T.ancSet, [0x01, UInt8(id), 0x00]), .wait(0.6), packet(T.ancGet)]
    }

    func setEQ(_ id: Int) -> [Step] {
        var s = m.listeningEQ ? [packet(T.lmSet, [UInt8(id), 0x00]), packet(T.lmGet)]
                              : [packet(T.eqSet, [UInt8(id), 0x00]), packet(T.eqGet)]
        if id == caps.customPresetID { s.append(packet(T.customGet)) }
        return s
    }

    func setCustomEQ(_ bands: [Int]) -> [Step] {
        guard var p = customPayload, bandOrder.count == bands.count else { return [packet(T.customGet)] }
        let gains = bands.map { Float(max(-6, min(6, $0))) }
        for (i, wireIndex) in bandOrder.enumerated() {
            p.replaceSubrange((6 + wireIndex * 13)..<(10 + wireIndex * 13), with: leFloat(gains[i]))
        }
        let peak = gains.map(abs).max() ?? 0
        p.replaceSubrange(1..<5, with: peak == 0 ? [0x00, 0x00, 0x00, 0x80] : leFloat(-peak))
        var s = [packet(T.customSet, p)]
        if let c = caps.customPresetID { s += setEQ(c) } else { s.append(packet(T.customGet)) }
        return s
    }

    func setLowLatency(_ on: Bool) -> [Step] {
        [packet(T.latencySet, [on ? 0x01 : 0x02, 0x00]), packet(T.latencyGet)]
    }

    func setSlider(_ mode: SliderMode) -> [Step] {
        [packet(T.gestureSet, [0x01] + Self.sliderSlot + [mode.rawValue]), packet(T.gestureGet)]
    }

    func setBassBoost(on: Bool, level: Int) -> [Step] {
        let wire: UInt8 = m.bassThreeStage ? [0, 5, 10][max(0, min(2, level - 1))] : UInt8(level * 2)
        return [packet(T.bassSet, [on ? 0x01 : 0x00, wire]), packet(T.bassGet)]
    }

    // MARK: Parsing

    func receive(_ bytes: [UInt8], state s: inout DeviceState) {
        rx += bytes
        while let i = rx.firstIndex(of: 0x55) {
            if i > 0 { rx.removeFirst(i) }
            guard rx.count >= 8 else { break }
            let control = UInt16(rx[1]) | UInt16(rx[2]) << 8
            let len = Int(rx[5]) | Int(rx[6]) << 8
            let total = 8 + len + ((control & 0x20) != 0 ? 2 : 0)
            guard rx.count >= total else { break }
            let type = UInt16(rx[3]) | UInt16(rx[4]) << 8
            let p = Array(rx[8..<(8 + len)])
            rx.removeFirst(total)
            handle(type, p, &s)
        }
        if rx.count > 4096 { rx.removeAll() }
    }

    private func handle(_ type: UInt16, _ p: [UInt8], _ s: inout DeviceState) {
        switch type {
        case T.battery, T.batteryPush:
            guard let n = p.first else { return }
            for i in 0..<Int(n) {
                let o = 1 + i * 2
                guard o + 1 < p.count else { break }
                let level = Int(p[o + 1] & 0x7F), charging = (p[o + 1] & 0x80) != 0
                switch p[o] {
                case 0x02: s.batteryLeft = level
                case 0x03: s.batteryRight = level
                case 0x04: s.batteryCase = level
                case 0x06: s.battery = level; s.charging = charging
                default: break
                }
            }
            if m.buds { s.battery = [s.batteryLeft, s.batteryRight].compactMap { $0 }.min() }
        case T.anc, T.ancPush:
            if p.count >= 2 { s.noise = Int(p[1]) }
        case T.eq:
            if !m.listeningEQ, let b = p.first { s.eqPreset = Int(b) }
        case T.lm:
            if m.listeningEQ, let b = p.first { s.eqPreset = Int(b) }
        case T.custom:
            parseCustom(p, &s)
        case T.latency, T.latencyPush:
            if let b = p.first { s.lowLatency = b == 0x01 }
        case T.bass, T.bassPush:
            if p.count >= 2 {
                s.bassOn = p[0] == 0x01
                if m.bassThreeStage { s.bassLevel = ([0, 5, 10].firstIndex(of: p[1]) ?? 0) + 1 }
                else if p[1] > 0 { s.bassLevel = max(1, min(m.bassLevels, Int(p[1]) / 2)) }
            }
        case T.gesture:
            guard let n = p.first else { return }
            for i in 0..<Int(n) {
                let o = 1 + i * 4
                guard o + 3 < p.count else { break }
                if Array(p[o..<(o + 3)]) == Self.sliderSlot, let mode = SliderMode(rawValue: p[o + 3]) { s.slider = mode }
            }
        case T.firmware:
            s.firmware = String(bytes: p, encoding: .ascii)
        default:
            break
        }
    }

    /// [bandCount][total f32] then per band [filter][gain f32][freq f32][Q f32].
    /// Bands are identified by frequency (lowest = Bass), since models store them in different orders.
    private func parseCustom(_ p: [UInt8], _ s: inout DeviceState) {
        guard let n = p.first, n >= 1, p.count >= 5 + Int(n) * 13 else { return }
        let bands = (0..<Int(n)).map { i in (index: i, gain: leFloat(p, at: 6 + i * 13), freq: leFloat(p, at: 10 + i * 13)) }
        let sorted = bands.sorted { $0.freq < $1.freq }
        customPayload = p
        bandOrder = sorted.map(\.index)
        s.customBands = sorted.map { Int($0.gain.rounded()) }
    }
}
