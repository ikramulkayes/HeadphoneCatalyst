// Nothing / CMF headphone protocol (as used by the Nothing X app).
// Reference: BudsLink (maniacx), ear-web (radiance-project), earctl (DaanHessen).

import Foundation

enum Cmd: UInt16 {
    case firmwareGet = 0xC042
    case batteryGet = 0xC007
    case ancGet = 0xC01E, ancSet = 0xF00F
    case eqGet = 0xC01F, eqSet = 0xF010
    case latencyGet = 0xC041, latencySet = 0xF040
    case bassGet = 0xC04E, bassSet = 0xF051
}

enum Notify {
    static let batteryPush: UInt16 = 0xE001, batteryRet: UInt16 = 0x4007
    static let ancPush: UInt16 = 0xE003, ancRet: UInt16 = 0x401E
    static let eqRet: UInt16 = 0x401F
    static let latencyRet: UInt16 = 0x4041, latencyPush: UInt16 = 0x7040
    static let bassRet: UInt16 = 0x404E, bassPush: UInt16 = 0x7051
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

enum EQPreset: UInt8, CaseIterable, Identifiable {
    case balanced = 0, voice = 1, moreTreble = 2, moreBass = 3, custom = 5
    var id: UInt8 { rawValue }
    var label: String {
        switch self {
        case .balanced: "Balanced"
        case .voice: "Voice"
        case .moreTreble: "More Treble"
        case .moreBass: "More Bass"
        case .custom: "Custom"
        }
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
