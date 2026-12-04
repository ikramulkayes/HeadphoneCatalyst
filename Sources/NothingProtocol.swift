// Nothing / CMF headphone protocol (as used by the Nothing X app).
// Reference: BudsLink (maniacx), ear-web (radiance-project), earctl (DaanHessen).

import Foundation

enum Cmd: UInt16 {
    case firmwareGet = 0xC042
    case batteryGet = 0xC007
    case ancGet = 0xC01E, ancSet = 0xF00F
    // The CMF Headphone Pro takes its EQ preset through the "listening mode" commands,
    // not the older 0xC01F/0xF010 EQ commands (those always read back "Balanced").
    case eqGet = 0xC050, eqSet = 0xF01D
    case customEqGet = 0xC044, customEqSet = 0xF041
    case latencyGet = 0xC041, latencySet = 0xF040
    case gesturesGet = 0xC018, gesturesSet = 0xF003
}

enum Notify {
    static let batteryPush: UInt16 = 0xE001, batteryRet: UInt16 = 0x4007
    static let ancPush: UInt16 = 0xE003, ancRet: UInt16 = 0x401E
    static let eqRet: UInt16 = 0x4050
    static let customEqRet: UInt16 = 0x4044
    static let latencyRet: UInt16 = 0x4041, latencyPush: UInt16 = 0x7040
    static let gesturesRet: UInt16 = 0x4018
    static let firmware: UInt16 = 0x4042
}

/// Noise-control byte values for the CMF Headphone Pro (model B175).
enum NoiseMode: UInt8, CaseIterable {
    case off = 0x05, transparency = 0x07, adaptive = 0x04, high = 0x01, mid = 0x02, low = 0x03

    var isFixedANC: Bool { self == .high || self == .mid || self == .low }
    var isANC: Bool { isFixedANC || self == .adaptive }

    var label: String {
        switch self {
        case .off: "Off"
        case .transparency: "Transparency"
        case .adaptive: "Adaptive"
        case .high: "High"
        case .mid: "Mid"
        case .low: "Low"
        }
    }
}

/// EQ presets of the CMF Headphone Pro (listening-mode values 0–6; the headphone rejects 7).
/// Names and values follow ear-web's page for this model. Listed in the Nothing X order.
enum EQPreset: UInt8, CaseIterable, Identifiable {
    case diracOpteo = 0, pop = 3, rock = 1, classical = 5, electronic = 2, enhanceVocals = 4, custom = 6
    var id: UInt8 { rawValue }
    var label: String {
        switch self {
        case .diracOpteo: "Dirac Opteo"
        case .pop: "Pop"
        case .rock: "Rock"
        case .classical: "Classical"
        case .electronic: "Electronic"
        case .enhanceVocals: "Enhance Vocals"
        case .custom: "Custom"
        }
    }
}

/// What the physical Energy Slider on the left ear cup adjusts.
enum SliderMode: UInt8, CaseIterable, Identifiable {
    case bass = 0x23, treble = 0x24
    var id: UInt8 { rawValue }
    var label: String { self == .bass ? "Bass" : "Treble" }
    // Gesture slot of the slider: device 0x06, button 0x05, gesture type 0x01.
    static let slot: [UInt8] = [0x06, 0x05, 0x01]
}

/// Custom 3-band EQ (Bass 140 Hz, Mid 980 Hz, Treble 3.5 kHz), each -6…+6 dB.
/// Wire format: [bandCount][totalGain f32] then per band [filterType][gain f32][freq f32][Q f32],
/// floats little-endian. The headphone stores bands in the order Mid, Treble, Bass.
enum CustomEQ {
    private static let template: [UInt8] = [
        0x03, 0x00, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x75, 0x44, 0xC3, 0xF5, 0x28, 0x3F,   // mid  980 Hz
        0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0xC0, 0x5A, 0x45, 0x00, 0x00, 0x80, 0x3F,   // treble 3500 Hz
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x43, 0xCD, 0xCC, 0x4C, 0x3F,   // bass 140 Hz
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    ]

    private static func le(_ f: Float) -> [UInt8] {
        let b = f.bitPattern
        return [UInt8(b & 0xFF), UInt8(b >> 8 & 0xFF), UInt8(b >> 16 & 0xFF), UInt8(b >> 24)]
    }

    /// bass, mid, treble in dB.
    static func encode(bass: Int, mid: Int, treble: Int) -> [UInt8] {
        var p = template
        let wire = [mid, treble, bass].map { Float(max(-6, min(6, $0))) }
        let peak = wire.map(abs).max() ?? 0
        p.replaceSubrange(1..<5, with: peak == 0 ? [0x00, 0x00, 0x00, 0x80] : le(-peak))
        for (i, g) in wire.enumerated() { p.replaceSubrange((6 + i * 13)..<(10 + i * 13), with: le(g)) }
        return p
    }

    /// Returns (bass, mid, treble) in dB.
    static func decode(_ p: [UInt8]) -> (Int, Int, Int)? {
        guard p.count >= 6 + 2 * 13 + 4 else { return nil }
        func gain(_ band: Int) -> Int {
            let o = 6 + band * 13
            let bits = UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24
            return Int(Float(bitPattern: bits).rounded())
        }
        return (gain(2), gain(0), gain(1))
    }
}

/// UUID of the Nothing control service in the headphone's SDP records.
let nothingServiceUUID: [UInt8] = [0xAE, 0xAC, 0x4A, 0x03, 0xDF, 0xF5, 0x49, 0x8F,
                                   0x84, 0x3A, 0x34, 0x48, 0x7C, 0xF1, 0x33, 0xEB]

func crc16(_ data: [UInt8]) -> UInt16 {
    var crc: UInt16 = 0xFFFF
    for b in data {
        crc ^= UInt16(b)
        for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
    }
    return crc
}

struct PacketEncoder {
    private var seq: UInt8 = 0
    mutating func encode(_ cmd: Cmd, _ payload: [UInt8] = []) -> [UInt8] {
        seq = seq >= 250 ? 1 : seq + 1
        var p: [UInt8] = [0x55, 0x60, 0x01,
                          UInt8(cmd.rawValue & 0xFF), UInt8(cmd.rawValue >> 8),
                          UInt8(payload.count), 0x00, seq] + payload
        let c = crc16(p)
        p += [UInt8(c & 0xFF), UInt8(c >> 8)]
        return p
    }
}

/// Splits the incoming byte stream into (type, payload) messages.
struct PacketDecoder {
    private var rx: [UInt8] = []
    mutating func feed(_ bytes: [UInt8]) -> [(type: UInt16, payload: [UInt8])] {
        rx += bytes
        var out: [(UInt16, [UInt8])] = []
        while let i = rx.firstIndex(of: 0x55) {
            if i > 0 { rx.removeFirst(i) }
            guard rx.count >= 8 else { break }
            let control = UInt16(rx[1]) | UInt16(rx[2]) << 8
            let len = Int(rx[5]) | Int(rx[6]) << 8
            let total = 8 + len + ((control & 0x20) != 0 ? 2 : 0)
            guard rx.count >= total else { break }
            let type = UInt16(rx[3]) | UInt16(rx[4]) << 8
            out.append((type, Array(rx[8..<(8 + len)])))
            rx.removeFirst(total)
        }
        if rx.count > 2048 { rx.removeAll() }
        return out
    }
}
