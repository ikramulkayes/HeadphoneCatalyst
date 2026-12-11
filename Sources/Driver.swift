// The brand-neutral layer between the app and a headphone's control protocol.
//
// HeadphoneModel owns the Bluetooth connection and the UI state. A HeadphoneDriver knows one
// brand's protocol: which devices it handles, what features a model has, how to build command
// packets, and how to read the headphone's replies into DeviceState.

import Foundation

/// One step the connection should perform: send a packet, or pause before the next one.
enum Step {
    case send([UInt8])
    case wait(Double)
}

/// A selectable option shown in the UI (a noise mode, an EQ preset, …).
struct Option: Identifiable, Hashable {
    let id: Int
    let label: String
    var icon: String = ""
}

/// What a particular headphone model can do. The UI shows only what is listed here.
struct Capabilities {
    var modelName: String = ""
    /// Top-row noise buttons (Off / Transparency / Adaptive / Noise Cancel …).
    var noiseButtons: [Option] = []
    /// Strength levels shown under the Noise Cancel button (empty if fixed strength).
    var ancLevels: [Option] = []
    /// id of the Noise Cancel button; tapping it picks the last-used level.
    var ancButtonID: Int? = nil
    var eqPresets: [Option] = []
    /// id of the preset that uses the custom bands (if any).
    var customPresetID: Int? = nil
    /// Labels of the custom EQ bands (e.g. Bass/Mid/Treble or 100 Hz … 8 kHz).
    var customBands: [String] = []
    var customRange: ClosedRange<Int> = -6...6
    var lowLatency = false
    var energySlider = false
    /// 0 = no bass boost; otherwise the number of levels.
    var bassBoostLevels = 0
    /// Earbuds report left/right/case; headphones a single level.
    var budsBattery = false
    /// Shown as a note when the model's features come from community docs we haven't confirmed.
    var note: String? = nil
}

/// Live state read from the headphone.
struct DeviceState: Equatable {
    var battery: Int?
    /// true when the level is a coarse headphone report (e.g. 20% steps), not macOS's finer reading
    var batteryApprox = false
    var charging = false
    var batteryLeft: Int?
    var batteryRight: Int?
    var batteryCase: Int?
    var noise: Int?
    var eqPreset: Int?
    var customBands: [Int] = []
    var lowLatency: Bool?
    var slider: SliderMode?
    var bassOn = false
    var bassLevel = 1
    var firmware: String?
}

/// What the physical Energy Slider on the CMF Headphone Pro adjusts.
enum SliderMode: UInt8, CaseIterable, Identifiable {
    case bass = 0x23, treble = 0x24
    var id: UInt8 { rawValue }
    var label: String { self == .bass ? "Bass" : "Treble" }
}

protocol HeadphoneDriver: AnyObject {
    /// 128-bit SDP service UUIDs to look for when finding the control channel.
    var serviceUUIDs: [[UInt8]] { get }
    var caps: Capabilities { get }

    /// Packets to send right after connecting (read everything).
    func refresh() -> [Step]
    /// Packets to send periodically (e.g. battery).
    func poll() -> [Step]
    /// Feed raw bytes from the headphone; update state.
    func receive(_ bytes: [UInt8], state: inout DeviceState)

    func setNoise(_ id: Int) -> [Step]
    func setEQ(_ id: Int) -> [Step]
    func setCustomEQ(_ bands: [Int]) -> [Step]
    func setLowLatency(_ on: Bool) -> [Step]
    func setSlider(_ mode: SliderMode) -> [Step]
    func setBassBoost(on: Bool, level: Int) -> [Step]
}

extension HeadphoneDriver {
    func poll() -> [Step] { refresh() }
    func setCustomEQ(_ bands: [Int]) -> [Step] { [] }
    func setLowLatency(_ on: Bool) -> [Step] { [] }
    func setSlider(_ mode: SliderMode) -> [Step] { [] }
    func setBassBoost(on: Bool, level: Int) -> [Step] { [] }
}

/// All known drivers. The first one that claims a device name wins.
enum DriverRegistry {
    static func driver(forDeviceName name: String) -> HeadphoneDriver? {
        if let m = NothingDriver.model(for: name) { return NothingDriver(model: m) }
        if let m = SoundcoreDriver.model(for: name) { return SoundcoreDriver(model: m) }
        if let m = RealmeDriver.model(for: name) { return RealmeDriver(model: m) }
        return nil
    }
}

// MARK: - Small helpers shared by drivers

func crc16Modbus(_ data: [UInt8]) -> UInt16 {
    var crc: UInt16 = 0xFFFF
    for b in data {
        crc ^= UInt16(b)
        for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
    }
    return crc
}

func leFloat(_ f: Float) -> [UInt8] {
    let b = f.bitPattern
    return [UInt8(b & 0xFF), UInt8(b >> 8 & 0xFF), UInt8(b >> 16 & 0xFF), UInt8(b >> 24)]
}

func leFloat(_ p: [UInt8], at o: Int) -> Float {
    guard o + 3 < p.count else { return 0 }
    return Float(bitPattern: UInt32(p[o]) | UInt32(p[o + 1]) << 8 | UInt32(p[o + 2]) << 16 | UInt32(p[o + 3]) << 24)
}
