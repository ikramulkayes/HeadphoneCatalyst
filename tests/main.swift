// Checks the drivers against known-good packets. Run: ./tests/run.sh
// Soundcore vectors: OpenSCQ30 unit tests (lib/src/devices/soundcore/a3035.rs).
// Nothing vectors: packets recorded from a CMF Headphone Pro.

import Foundation

var failures = 0
func hex(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }
func show(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }
func sent(_ steps: [Step]) -> [[UInt8]] { steps.compactMap { if case .send(let b) = $0 { return b } else { return nil } } }
func check(_ name: String, _ got: [UInt8], _ want: [UInt8]) {
    if got == want { print("PASS \(name)") } else {
        failures += 1
        print("FAIL \(name)\n  got  \(show(got))\n  want \(show(want))")
    }
}
func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    if got == want { print("PASS \(name)") } else { failures += 1; print("FAIL \(name): got \(got), want \(want)") }
}

// MARK: Soundcore Space One

let sc = SoundcoreDriver(model: SoundcoreDriver.model(for: "soundcore Space One")!)
check("soundcore: Space One Pro not claimed", SoundcoreDriver.model(for: "soundcore Space One Pro") == nil, true)
check("soundcore: request state", sent(sc.refresh())[0], hex("08 ee 00 00 00 01 01 0a 00 02"))

var st = DeviceState()
sc.receive(hex("""
09 ff 00 00 01 01 01 69 00 05 ff 30 36 2e 38 37 33 30 33 35 37 30 35 30 32 38 38 41 39 44 46 34 \
00 00 78 78 78 78 78 78 78 78 78 00 1e ff 00 ff ff ff ff ff ff ff ff ff 00 00 00 00 00 00 ff ff \
ff ff ff ff ff ff ff 00 00 00 04 04 07 03 00 50 00 00 01 05 00 01 00 00 00 31 01 00 01 00 01 02 \
00 5a 00 01 01 00 00 00 2a
""".replacingOccurrences(of: "\\\n", with: "").replacingOccurrences(of: "\n", with: " ")), state: &st)
check("soundcore: battery", st.battery, 100)
check("soundcore: firmware", st.firmware, "06.87")
check("soundcore: EQ preset", st.eqPreset, 0)
check("soundcore: noise = manual NC 5", st.noise, 115)

check("soundcore: NC -> transparency packet", sent(sc.setNoise(101))[0],
      hex("08 ee 00 00 00 06 81 10 00 01 51 01 00 01 05 e6"))  // byte sum = 0x1E6
check("soundcore: Acoustic EQ packet", sent(sc.setEQ(1))[0], hex("""
08 ee 00 00 00 03 87 3f 00 01 00 00 00 a0 82 8c 8c a0 a0 a0 8c 78 00 ff ff 00 ff ff ff ff ff ff ff ff ff 00 \
00 00 00 00 00 ff ff ff ff ff ff ff ff ff 00 7d 76 7b 78 7c 7a 7c 79 78 00 00 13
""".replacingOccurrences(of: "\\\n", with: "").replacingOccurrences(of: "\n", with: " ")))
let custom = sent(sc.setCustomEQ([-6, 0, 0, 0, 0, 0, 0, 6]))[0]
check("soundcore: custom EQ bands", Array(custom[9..<23]), hex("fe fe 00 00 3c 78 78 78 78 78 78 b4 78 78"))
check("soundcore: custom EQ DRC", Array(custom[51..<61]), hex("70 7c 77 79 77 79 74 81 78 00"))

// MARK: Nothing / CMF Headphone Pro

let cmfModel = NothingDriver.model(for: "CMF Headphone Pro")!
check("nothing: model id", cmfModel.id, "B175")
check("nothing: 'CMF Buds 2 Plus' beats 'CMF Buds 2'", NothingDriver.model(for: "CMF Buds 2 Plus")!.id, "B184")
let cmf = NothingDriver(model: cmfModel)
let eq = sent(cmf.setEQ(6))[0]
check("nothing: EQ uses listening-mode command", Array(eq[0..<7]) + [eq[8], eq[9]], hex("55 60 01 1d f0 02 00 06 00"))
var ns = DeviceState()
// Custom EQ as read from the headphone (Bass +6, Mid +4, Treble +2).
let customRead = hex("03 00 00 C0 C0 01 00 00 80 40 00 00 75 44 C3 F5 28 3F 02 00 00 00 40 00 C0 5A 45 00 00 80 3F 00 00 00 C0 40 00 00 0C 43 CD CC 4C 3F 00 00 00 00 00 00 00 00 00")
var pkt: [UInt8] = [0x55, 0x60, 0x01, 0x44, 0x40, UInt8(customRead.count), 0x00, 0x01] + customRead
let crc = crc16Modbus(pkt); pkt += [UInt8(crc & 0xFF), UInt8(crc >> 8)]
cmf.receive(pkt, state: &ns)
check("nothing: custom bands bass/mid/treble", ns.customBands, [6, 4, 2])
let set = sent(cmf.setCustomEQ([5, 4, 2]))[0]
check("nothing: custom EQ write (bass 5)", Array(set[8..<(set.count - 2)]),
      hex("03 00 00 A0 C0 01 00 00 80 40 00 00 75 44 C3 F5 28 3F 02 00 00 00 40 00 C0 5A 45 00 00 80 3F 00 00 00 A0 40 00 00 0C 43 CD CC 4C 3F 00 00 00 00 00 00 00 00 00"))
check("nothing: B175 has no bass enhance", cmf.caps.bassBoostLevels, 0)
check("nothing: unknown CMF device gets generic profile", NothingDriver.model(for: "CMF Watch X") != nil, true)

// MARK: realme Buds T300 (replies recorded from a real T300)

func opoFrame(_ cmd: UInt16, _ seq: UInt8, _ payload: [UInt8]) -> [UInt8] {
    [0xAA, UInt8(7 + payload.count), 0x00, 0x00, UInt8(cmd & 0xFF), UInt8(cmd >> 8), seq,
     UInt8(payload.count), 0x00] + payload
}
let rm = RealmeDriver.model(for: "realme Buds T300")
check("realme: T300 recognised", rm != nil, true)
check("realme: Space One not claimed", RealmeDriver.model(for: "soundcore Space One") == nil, true)
let t300 = RealmeDriver(model: rm!)
let steps = sent(t300.refresh())
check("realme: handshake packet", steps[0], hex("aa 07 00 00 00 01 01 00 00"))
check("realme: noise-mode query", steps[4], hex("aa 09 00 00 0c 01 05 02 00 01 01"))
var rs = DeviceState()
let version = Array("1,2,1.1.0.054,2,2,1.1.0.054,3,2,022".utf8)
t300.receive(opoFrame(0x8105, 3, [0x00, 0x03] + version)
           + opoFrame(0x8106, 4, hex("00 03 01 64 02 64 03 00"))
           + opoFrame(0x810C, 5, hex("00 01 01 08"))
           + opoFrame(0x810F, 6, hex("00 00")), state: &rs)
check("realme: firmware", rs.firmware, "1.1.0.054")
check("realme: battery left/right", [rs.batteryLeft, rs.batteryRight], [100, 100])
check("realme: case 0 means not reported", rs.batteryCase, 0)
check("realme: noise = Noise Cancel (08)", rs.noise, 0x08)
check("realme: EQ preset 0", rs.eqPreset, 0)
check("realme: set Transparency packet", sent(t300.setNoise(0x02))[0], hex("aa 0a 00 00 04 04 07 03 00 01 01 02"))  // seq 7: refresh() used 1–6

print(failures == 0 ? "\nAll tests passed" : "\n\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
