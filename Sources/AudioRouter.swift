// Music / Call mode.
//
// When macOS uses a Bluetooth headphone's microphone, the headphone drops from the
// high-quality music profile (A2DP) to the low-quality call profile (HFP), and music
// sounds muffled. Music mode keeps the Mac's input on another mic (normally the built-in
// one) so the headphone stays in high quality; Call mode makes the headphone mic the input.
// Every time a headphone connects, we start in Music mode.

import Foundation
import CoreAudio

final class AudioRouter: ObservableObject {
    static let shared = AudioRouter()

    enum Mode { case music, call }

    @Published private(set) var mode: Mode = .music
    @Published private(set) var headsetName: String?      // Bluetooth headphone with a mic, if connected
    @Published private(set) var currentInputName = ""

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var headsetWasPresent = false

    private init() {
        listen(kAudioHardwarePropertyDefaultInputDevice)
        listen(kAudioHardwarePropertyDevices)
        update()
    }

    func setMode(_ m: Mode) {
        mode = m
        enforce()
    }

    // MARK: Core logic

    private func update() {
        let headset = headsetInput()
        let present = headset != nil
        if present && !headsetWasPresent {
            mode = .music               // default every time headphones connect
        }
        headsetWasPresent = present
        headsetName = headset.map(name)
        enforce()
    }

    private func enforce() {
        let current = defaultInput()
        switch mode {
        case .call:
            if let h = headsetInput(), h != current { setDefaultInput(h) }
        case .music:
            // Only move away from the Bluetooth headset mic; leave USB/other mics the user chose alone.
            if let c = current, isBluetooth(c), let alt = fallbackInput() { setDefaultInput(alt) }
        }
        currentInputName = defaultInput().map(name) ?? ""
    }

    // MARK: Device queries

    private func headsetInput() -> AudioDeviceID? {
        inputDevices().first { isBluetooth($0) }
    }

    private func fallbackInput() -> AudioDeviceID? {
        let inputs = inputDevices()
        return inputs.first { transport($0) == kAudioDeviceTransportTypeBuiltIn }
            ?? inputs.first { !isBluetooth($0) }
    }

    private func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let t = transport(id)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    private func inputDevices() -> [AudioDeviceID] {
        allDevices().filter(hasInput)
    }

    private func allDevices() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private func hasInput(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private func transport(_ id: AudioDeviceID) -> UInt32 {
        var addr = address(kAudioDevicePropertyTransportType)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
        return value
    }

    private func name(_ id: AudioDeviceID) -> String {
        var addr = address(kAudioObjectPropertyName)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf) == noErr, let s = cf else { return "" }
        return s.takeRetainedValue() as String
    }

    private func defaultInput() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private func setDefaultInput(_ id: AudioDeviceID) {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var dev = id
        AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &dev)
    }

    // MARK: Helpers

    private func address(_ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func listen(_ selector: AudioObjectPropertySelector) {
        var addr = address(selector)
        AudioObjectAddPropertyListenerBlock(system, &addr, DispatchQueue.main) { [weak self] _, _ in
            // Small delay: devices appear in stages when a headphone connects.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.update() }
        }
    }
}
