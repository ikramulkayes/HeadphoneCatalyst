// cmfctl — control a CMF Headphone Pro (Nothing protocol) from macOS over Bluetooth RFCOMM.
// Protocol reference: BudsLink (maniacx), ear-web (radiance-project), earctl (DaanHessen).
//
// Usage:
//   cmfctl [--addr XX:XX:..] status
//   cmfctl anc off|transparency|low|mid|high|adaptive
//   cmfctl latency on|off
//   cmfctl eq balanced|voice|treble|bass|custom
//   cmfctl bass off|1..5
//   cmfctl services            (debug: list SDP services)

import Foundation
import IOBluetooth

// MARK: - Protocol

enum Cmd: UInt16 {
    case firmwareGet = 0xC042, batteryGet = 0xC007, ancGet = 0xC01E, ancSet = 0xF00F
    case eqGet = 0xC01F, eqSet = 0xF010, latencyGet = 0xC041, latencySet = 0xF040
    case bassGet = 0xC04E, bassSet = 0xF051, modelGet = 0xC01C
}

let nothingServiceUUID: [UInt8] = [0xAE,0xAC,0x4A,0x03,0xDF,0xF5,0x49,0x8F,0x84,0x3A,0x34,0x48,0x7C,0xF1,0x33,0xEB]

func crc16(_ data: [UInt8]) -> UInt16 {
    var crc: UInt16 = 0xFFFF
    for b in data {
        crc ^= UInt16(b)
        for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
    }
    return crc
}

var seq: UInt8 = 0
func packet(_ cmd: Cmd, _ payload: [UInt8] = []) -> [UInt8] {
    seq = seq >= 250 ? 1 : seq + 1
    var p: [UInt8] = [0x55, 0x60, 0x01, UInt8(cmd.rawValue & 0xFF), UInt8(cmd.rawValue >> 8),
                      UInt8(payload.count), 0x00, seq] + payload
    let c = crc16(p)
    p += [UInt8(c & 0xFF), UInt8(c >> 8)]
    return p
}

let ancNames: [UInt8: String] = [0x05: "Off (normal)", 0x07: "Transparency", 0x03: "ANC low",
                                 0x02: "ANC mid", 0x01: "ANC high", 0x04: "ANC adaptive"]
let ancBytes: [String: UInt8] = ["off": 0x05, "normal": 0x05, "transparency": 0x07, "low": 0x03,
                                 "mid": 0x02, "high": 0x01, "adaptive": 0x04, "anc": 0x01]
let eqNames: [UInt8: String] = [0: "Balanced", 1: "Voice", 2: "More treble", 3: "More bass", 5: "Custom"]
let eqBytes: [String: UInt8] = ["balanced": 0, "voice": 1, "treble": 2, "bass": 3, "custom": 5]

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }

// MARK: - Connection

final class Link: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var channel: IOBluetoothRFCOMMChannel?
    var rx: [UInt8] = []
    var verbose = ProcessInfo.processInfo.environment["CMF_DEBUG"] != nil

    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!, data ptr: UnsafeMutableRawPointer!, length: Int) {
        let bytes = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: UInt8.self), count: length))
        if verbose { print("<- \(hex(bytes))") }
        rx += bytes
        parse()
    }

    func parse() {
        while let i = rx.firstIndex(of: 0x55) {
            if i > 0 { rx.removeFirst(i) }
            guard rx.count >= 8 else { return }
            let control = UInt16(rx[1]) | UInt16(rx[2]) << 8
            let len = Int(rx[5]) | Int(rx[6]) << 8
            let total = 8 + len + ((control & 0x20) != 0 ? 2 : 0)
            guard rx.count >= total else { return }
            let type = UInt16(rx[3]) | UInt16(rx[4]) << 8
            let payload = Array(rx[8..<(8 + len)])
            rx.removeFirst(total)
            handle(type, payload)
        }
    }

    func handle(_ type: UInt16, _ p: [UInt8]) {
        switch type {
        case 0xE001, 0x4007:
            guard let n = p.first else { return }
            for i in 0..<Int(n) where 2 + i * 2 < p.count {
                let lvl = p[2 + i * 2]
                print("Battery: \(lvl & 0x7F)%\((lvl & 0x80) != 0 ? " (charging)" : "")")
            }
        case 0xE003, 0x401E:
            if p.count >= 2 { print("Noise control: \(ancNames[p[1]] ?? String(format: "unknown 0x%02X", p[1]))") }
        case 0x401F, 0x4050:
            if let m = p.first { print("EQ preset: \(eqNames[m] ?? String(format: "0x%02X", m))") }
        case 0x4041, 0x7040:
            if let m = p.first { print("Low-latency mode: \(m == 1 ? "on" : "off")") }
        case 0x404E, 0x7051:
            if p.count >= 2 { print("Bass enhance: \(p[0] == 1 ? "on, level \(p[1] / 2)" : "off")") }
        case 0x4042:
            print("Firmware: \(String(bytes: p, encoding: .ascii) ?? hex(p))")
        default:
            if verbose { print(String(format: "   (type 0x%04X) ", type) + hex(p)) }
        }
    }

    func send(_ bytes: [UInt8]) {
        var b = bytes
        if verbose { print("-> \(hex(b))") }
        _ = channel?.writeSync(&b, length: UInt16(b.count))
    }
}

func pump(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

func findDevice(_ addr: String?) -> IOBluetoothDevice? {
    if let addr { return IOBluetoothDevice(addressString: addr) }
    let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
    return paired.first { $0.isConnected() && ($0.name ?? "").contains("CMF") }
        ?? paired.first { ($0.name ?? "").contains("CMF") }
}

func rfcommChannelID(_ dev: IOBluetoothDevice, listAll: Bool) -> BluetoothRFCOMMChannelID? {
    dev.performSDPQuery(nil)
    pump(2.0)
    let target = IOBluetoothSDPUUID(bytes: nothingServiceUUID, length: 16)
    var found: BluetoothRFCOMMChannelID?
    for rec in (dev.services as? [IOBluetoothSDPServiceRecord]) ?? [] {
        var ch: BluetoothRFCOMMChannelID = 0
        let hasCh = rec.getRFCOMMChannelID(&ch) == kIOReturnSuccess
        let isNothing = rec.matchesUUIDArray([target])
        if listAll {
            // Attribute 0x0001 = ServiceClassIDList (the service's UUIDs)
            let elems = (rec.getAttributeDataElement(0x0001)?.getArrayValue() as? [Any] ?? [])
                .compactMap { $0 as? IOBluetoothSDPDataElement }
            var ids = elems.compactMap { e -> String? in
                guard let u = e.getUUIDValue() else { return nil }
                return (u as Data).map { String(format: "%02x", $0) }.joined()
            }
            // Known control UUIDs to test against (matchesUUIDArray works even when the list above is empty).
            let known: [(String, IOBluetoothSDPUUID)] = [
                ("soundcore-3035", IOBluetoothSDPUUID(bytes: [0x0C,0xF1,0x2D,0x31,0xFA,0xC3,0x45,0x53,0xBD,0x80,0xD6,0x83,0x2E,0x7B,0x30,0x35], length: 16)),
                ("spp", IOBluetoothSDPUUID(uuid16: 0x1101)),
                ("nothing", IOBluetoothSDPUUID(bytes: nothingServiceUUID, length: 16)),
            ]
            ids += known.filter { rec.matchesUUIDArray([$0.1]) }.map { "matches:" + $0.0 }
            print("service: \(rec.getServiceName() ?? "?")  rfcomm=\(hasCh ? String(ch) : "-")  uuids=\(ids)\(isNothing ? "  <- Nothing control" : "")")
        }
        if isNothing && hasCh { found = ch }
    }
    return found
}

// MARK: - Main

var args = Array(CommandLine.arguments.dropFirst())
var addr: String?
if let i = args.firstIndex(of: "--addr"), i + 1 < args.count { addr = args[i + 1]; args.removeSubrange(i...i+1) }
// --channel N: use this RFCOMM channel instead of looking up the Nothing service (for other brands).
var forcedChannel: BluetoothRFCOMMChannelID?
if let i = args.firstIndex(of: "--channel"), i + 1 < args.count {
    forcedChannel = BluetoothRFCOMMChannelID(args[i + 1]); args.removeSubrange(i...i+1)
}
let command = args.first ?? "status"
let arg = args.count > 1 ? args[1].lowercased() : ""

guard let dev = findDevice(addr) else { print("No CMF headphone found among paired devices."); exit(1) }
print("Device: \(dev.name ?? "?") [\(dev.addressString ?? "?")] connected=\(dev.isConnected())")

if command == "services" { _ = rfcommChannelID(dev, listAll: true); exit(0) }

guard let chID = forcedChannel ?? rfcommChannelID(dev, listAll: false) else {
    print("Could not find the Nothing control service (run `cmfctl services`)."); exit(2)
}

let link = Link()
var ch: IOBluetoothRFCOMMChannel?
let r = dev.openRFCOMMChannelSync(&ch, withChannelID: chID, delegate: link)
guard r == kIOReturnSuccess, let ch else { print(String(format: "Failed to open RFCOMM channel %d (0x%08X)", chID, r)); exit(3) }
link.channel = ch
pump(0.3)

func ask(_ c: Cmd, _ payload: [UInt8] = []) { link.send(packet(c, payload)); pump(0.35) }

/// Sends any command type with any payload (for exploring the protocol).
func askRaw(_ type: UInt16, _ payload: [UInt8]) {
    seq = seq >= 250 ? 1 : seq + 1
    var p: [UInt8] = [0x55, 0x60, 0x01, UInt8(type & 0xFF), UInt8(type >> 8), UInt8(payload.count), 0x00, seq] + payload
    let c = crc16(p)
    p += [UInt8(c & 0xFF), UInt8(c >> 8)]
    link.send(p)
    pump(0.5)
}

switch command {
case "status":
    ask(.firmwareGet); ask(.batteryGet); ask(.ancGet); ask(.eqGet); ask(.latencyGet); ask(.bassGet)
case "anc":
    guard let b = ancBytes[arg] else { print("anc: off|transparency|low|mid|high|adaptive"); break }
    ask(.ancSet, [0x01, b, 0x00]); ask(.ancGet)
case "latency":
    ask(.latencySet, [arg == "on" ? 0x01 : 0x02, 0x00]); ask(.latencyGet)
case "eq":
    guard let b = eqBytes[arg] else { print("eq: balanced|voice|treble|bass|custom"); break }
    ask(.eqSet, [b, 0x00]); ask(.eqGet)
case "bass":
    let lvl = UInt8(arg) ?? 0
    ask(.bassSet, [arg == "off" || lvl == 0 ? 0 : 1, min(lvl, 5) * 2]); ask(.bassGet)
case "send":
    // cmfctl --channel N send 08 EE 00 …   -> send these exact bytes, print every reply (any brand)
    link.verbose = true
    var bytes = args.dropFirst().compactMap { UInt8($0, radix: 16) }
    link.send(bytes)
    bytes.removeAll()
    pump(1.5)
case "raw":
    // cmfctl raw C050            -> send command 0xC050, print every reply
    // cmfctl raw F01D 03 00      -> with payload bytes; separate several commands with ","
    link.verbose = true
    let groups = args.dropFirst().joined(separator: " ").split(separator: ",")
    for g in groups {
        let parts = g.split(separator: " ").map(String.init)
        guard let first = parts.first, let t = UInt16(first, radix: 16) else { continue }
        print(String(format: "== 0x%04X", t))
        askRaw(t, parts.dropFirst().compactMap { UInt8($0, radix: 16) })
    }
default:
    print("Unknown command \(command)")
}

ch.close()
pump(0.2)
