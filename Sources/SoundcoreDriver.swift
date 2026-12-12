// Soundcore (Anker) headphones. Currently: Space One (A3035).
// Protocol from OpenSCQ30 (Oppzippy, GPL-3.0): lib/src/devices/soundcore/{common,a3035}.
// Tested on a Space One (firmware 05.94): state, noise modes, EQ presets.
//
// Packet: [direction 5][command 2][total length u16 LE][body][checksum = byte sum]
//   to headphone:   08 EE 00 00 00      from headphone: 09 FF 00 00 01

import Foundation

struct SoundcoreModel {
    let id: String
    let name: String
    let matches: (String) -> Bool
}

final class SoundcoreDriver: HeadphoneDriver {
    static let models: [SoundcoreModel] = [
        SoundcoreModel(id: "A3035", name: "Soundcore Space One") { n in
            let l = n.lowercased()
            return l.contains("space one") && !l.contains("pro")   // Space One Pro (A3062) uses a different layout
        },
    ]

    static func model(for name: String) -> SoundcoreModel? { models.first { $0.matches(name) } }

    let serviceUUIDs: [[UInt8]]
    let caps: Capabilities
    private let m: SoundcoreModel
    private var rx: [UInt8] = []

    // Sound-mode state mirrored from the headphone (needed to build full 6-byte mode packets).
    private var ambient: UInt8 = 2        // 0 noise canceling, 1 transparency, 2 normal
    private var manualNC: UInt8 = 5       // 1…5
    private var adaptiveNC: UInt8 = 1     // 1…5 (read-only on the headphone)
    private var ncMode: UInt8 = 0         // 0 manual ("custom"), 1 adaptive
    private var wind: UInt8 = 0
    private var transparency: UInt8 = 5   // 1…5

    // Option ids used by the UI
    private enum N {
        static let off = 100, transparency = 101, adaptive = 102, ancButton = 110
        static func manual(_ level: UInt8) -> Int { 110 + Int(level) }
    }
    private static let customPreset = 0xFEFE
    private static let presets: [(Int, String, [Int])] = [   // id, name, bands 1–8 in tenths of dB
        (0, "Soundcore Signature", [0, 0, 0, 0, 0, 0, 0, 0]),
        (1, "Acoustic", [40, 10, 20, 20, 40, 40, 40, 20]),
        (0x7E7E, "Bass Booster", [40, 30, 10, 0, 0, 0, 0, 0]),
        (3, "Bass Reducer", [-40, -30, -10, 0, 0, 0, 0, 0]),
        (4, "Classical", [30, 30, -20, -20, 0, 20, 30, 40]),
        (5, "Podcast", [-30, 20, 40, 40, 30, 20, 0, -20]),
        (6, "Dance", [20, -30, -10, 10, 20, 20, 10, -30]),
        (7, "Deep", [20, 10, 30, 30, 20, -20, -40, -50]),
        (8, "Electronic", [30, 20, -20, 20, 10, 20, 30, 30]),
        (9, "Flat", [-20, -20, -10, 0, 0, 0, -20, -20]),
        (10, "Hip-Hop", [20, 30, -10, -10, 20, -10, 20, 30]),
        (11, "Jazz", [20, 20, -20, -20, 0, 20, 30, 40]),
        (12, "Latin", [0, 0, -20, -20, -20, 0, 30, 50]),
        (13, "Lounge", [-10, 20, 40, 30, 0, -20, 20, 10]),
        (14, "Piano", [0, 30, 30, 20, 40, 50, 30, 40]),
        (15, "Pop", [-10, 10, 30, 30, 10, -10, -20, -30]),
        (16, "R&B", [60, 20, -20, -20, 20, 30, 30, 40]),
        (17, "Rock", [30, 20, -10, -10, 10, 30, 40, 50]),
        (18, "Small Speakers", [40, 30, 10, 0, -20, -30, -40, -40]),
        (19, "Spoken Word", [-30, -20, 10, 20, 20, 10, 0, -30]),
        (20, "Treble Booster", [-20, -20, -20, -10, 10, 20, 20, 40]),
        (21, "Treble Reducer", [0, 0, 0, -20, -30, -40, -40, -60]),
    ]

    init(model: SoundcoreModel) {
        m = model
        // Vendor UUID 0CF12D31-FAC3-4553-BD80-D6832E7Bxxxx (last digits = model number), then standard serial port.
        let digits = model.id.dropFirst()   // "3035"
        let a = UInt8(digits.prefix(2), radix: 16) ?? 0, b = UInt8(digits.suffix(2), radix: 16) ?? 0
        serviceUUIDs = [
            [0x0C, 0xF1, 0x2D, 0x31, 0xFA, 0xC3, 0x45, 0x53, 0xBD, 0x80, 0xD6, 0x83, 0x2E, 0x7B, a, b],
            [0x00, 0x00, 0x11, 0x01, 0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB],
        ]
        var c = Capabilities(modelName: model.name)
        c.noiseButtons = [Option(id: N.off, label: "Off", icon: "speaker.wave.2"),
                          Option(id: N.transparency, label: "Transparency", icon: "ear"),
                          Option(id: N.adaptive, label: "Adaptive", icon: "wand.and.stars"),
                          Option(id: N.ancButton, label: "Noise Cancel", icon: "person.wave.2.fill")]
        c.ancButtonID = N.ancButton
        c.ancLevels = (1...5).map { Option(id: N.manual(UInt8($0)), label: "\($0)") }
        c.eqPresets = Self.presets.map { Option(id: $0.0, label: $0.1) } + [Option(id: Self.customPreset, label: "Custom")]
        c.customPresetID = Self.customPreset
        c.customBands = ["100", "200", "400", "800", "1.6k", "3.2k", "6.4k", "12.8k"]
        c.note = nil   // state, noise modes and EQ presets confirmed on a real Space One
        caps = c
    }

    // MARK: Packets

    private func packet(_ cmd: [UInt8], _ body: [UInt8] = []) -> Step {
        let total = 5 + 2 + 2 + body.count + 1
        var p: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00] + cmd + [UInt8(total & 0xFF), UInt8(total >> 8)] + body
        p.append(UInt8(truncatingIfNeeded: p.reduce(0) { $0 + Int($1) }))
        return .send(p)
    }

    func refresh() -> [Step] { [packet([0x01, 0x01])] }
    func poll() -> [Step] { [packet([0x01, 0x01])] }

    private func modePacket() -> Step {
        packet([0x06, 0x81], [ambient, manualNC << 4 | adaptiveNC, ambient, ncMode, wind, transparency])
    }

    /// The headphone rejects jumps the official app never makes, so walk through valid states:
    /// change NC mode only while in NC, change manual level only while in manual mode.
    func setNoise(_ id: Int) -> [Step] {
        var s: [Step] = []
        switch id {
        case N.off:
            ambient = 2; s.append(modePacket())
        case N.transparency:
            ambient = 1; s.append(modePacket())
        case N.adaptive:
            if ambient != 0 { ambient = 0; s.append(modePacket()) }
            ncMode = 1; s.append(modePacket())
        default:
            let level = UInt8(max(1, min(5, id - 110)))
            if ambient != 0 { ambient = 0; s.append(modePacket()) }
            if ncMode != 0 { ncMode = 0; s.append(modePacket()) }
            if manualNC != level || s.isEmpty { manualNC = level; s.append(modePacket()) }   // skip if already sent
        }
        return s + [.wait(0.5), packet([0x01, 0x01])]
    }

    func setEQ(_ id: Int) -> [Step] {
        // Custom is applied by the model with the current band values (setCustomEQ).
        guard let preset = Self.presets.first(where: { $0.0 == id }) else { return [] }
        return [eqPacket(id: id, bands: preset.2, custom: false), .wait(0.3), packet([0x01, 0x01])]
    }

    func setCustomEQ(_ bands: [Int]) -> [Step] {
        let tenths = bands.prefix(8).map { max(-60, min(60, $0 * 10)) }
        return [eqPacket(id: Self.customPreset, bands: Array(tenths), custom: true), .wait(0.3), packet([0x01, 0x01])]
    }

    /// 03 87: [preset u16 LE][genre u16][10 bands][HearID (disabled)…][10 DRC bands][00]
    private func eqPacket(id: Int, bands: [Int], custom: Bool) -> Step {
        let ten = bands + (custom ? [0, 0] : [0, -120])
        var body: [UInt8] = [UInt8(id & 0xFF), UInt8(id >> 8 & 0xFF), 0x00, 0x00]
        body += ten.map { UInt8(clamping: $0 + 120) }
        body += [0xFF, 0xFF, 0x00]
        body += [UInt8](repeating: 0xFF, count: 9) + [0x00]
        body += [0x00, 0x00, 0x00, 0x00, 0x00]
        body += [UInt8](repeating: 0xFF, count: 9) + [0x00]
        body += Self.drc(bands).map { UInt8(clamping: $0 + 120) }
        body.append(0x00)
        return packet([0x03, 0x87], body)
    }

    /// Soundcore's "DRC" pre-processing of the first 8 bands (ported from OpenSCQ30 apply_drc).
    /// Input and output in tenths of dB; returns 10 bands.
    static func drc(_ tenths: [Int]) -> [Int] {
        let a = tenths.prefix(8).map { Double($0) / 10 }
        let s = 0.85, l = 0.95
        let lowsSub = a[2] * 0.81 * s, highsSub = a[5] * 0.81 * s
        let k: [[Double]] = [
            [1.26, -0.71 * s, 0.177, -0.0494, 0.0345, -0.0197, 0.0075, -0.00217],
            [-0.71 * s, 1.73 * l, 0, 0.204, -0.068, 0.045, -0.0235, 0.0075],
            [0.177, -0.81 * s, 1.73 * l, -0.81 * s, 0.208, -0.07, 0.045, -0.0197],
            [-0.0494, 0.204, 0, 1.73 * l, -0.82 * s, 0.208, -0.068, 0.0345],
            [0.0345, -0.068, 0.208, -0.82 * s, 1.73 * l, 0, 0.204, -0.0494],
            [-0.0197, 0.045, -0.07, 0.208, -0.81 * s, 1.73 * l, -0.81 * s, 0.177],
            [0.0075, -0.0235, 0.045, -0.068, 0.204, 0, 1.83 * l, -0.71 * s],
            [-0.00217, 0.0075, -0.0197, 0.0345, -0.0494, 0.177, -0.71 * s, 1.5],
        ]
        var out: [Int] = (0..<8).map { row in
            var acc = 0.0
            for (i, adj) in a.enumerated() {
                if (row == 1 || row == 3) && i == 2 { acc -= lowsSub }
                else if (row == 4 || row == 6) && i == 5 { acc -= highsSub }
                else { acc += adj * k[row][i] }
            }
            return Int(((acc / 10) * 10).rounded())
        }
        out += [0, -120]
        return out
    }

    // MARK: Parsing

    func receive(_ bytes: [UInt8], state s: inout DeviceState) {
        rx += bytes
        while rx.count >= 10 {
            guard let start = findHeader() else { rx.removeAll(); return }
            if start > 0 { rx.removeFirst(start) }
            guard rx.count >= 10 else { return }
            let total = Int(rx[7]) | Int(rx[8]) << 8
            guard total >= 10, total < 2048 else { rx.removeFirst(); continue }
            guard rx.count >= total else { return }
            let pkt = Array(rx[0..<total])
            rx.removeFirst(total)
            let sum = UInt8(truncatingIfNeeded: pkt.dropLast().reduce(0) { $0 + Int($1) })
            guard sum == pkt.last else { continue }
            handle(cmd: [pkt[5], pkt[6]], body: Array(pkt[9..<(total - 1)]), &s)
        }
    }

    private func findHeader() -> Int? {
        let h: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01]
        guard rx.count >= 5 else { return nil }
        return (0...(rx.count - 5)).first { Array(rx[$0..<($0 + 5)]) == h }
    }

    private func handle(cmd: [UInt8], body b: [UInt8], _ s: inout DeviceState) {
        switch cmd {
        case [0x01, 0x01] where b.count >= 75:
            s.battery = min(100, Int(b[0]) * 20); s.batteryApprox = true
            s.firmware = String(bytes: b[2..<7], encoding: .ascii)
            let preset = Int(b[23]) | Int(b[24]) << 8
            s.eqPreset = preset
            s.customBands = (25..<33).map { Int((Double(Int(b[$0]) - 120) / 10).rounded()) }
            applyModes(Array(b[69..<75]), &s)
        case [0x01, 0x03] where !b.isEmpty:
            s.battery = min(100, Int(b[0]) * 20); s.batteryApprox = true
        case [0x06, 0x01] where b.count >= 6:
            applyModes(Array(b[0..<6]), &s)
        default:
            break   // acks and other notifications
        }
    }

    /// [ambient][manual<<4 | adaptive][ambient][ncMode][wind][transparency]
    private func applyModes(_ b: [UInt8], _ s: inout DeviceState) {
        ambient = b[0]
        manualNC = max(1, min(5, b[1] >> 4))
        adaptiveNC = max(1, min(5, b[1] & 0x0F))
        ncMode = b[3]
        wind = b[4]
        transparency = max(1, min(5, b[5]))
        switch ambient {
        case 1: s.noise = N.transparency
        case 2: s.noise = N.off
        default: s.noise = ncMode == 1 ? N.adaptive : N.manual(manualNC)
        }
    }
}
