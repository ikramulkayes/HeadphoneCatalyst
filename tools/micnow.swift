import CoreAudio
let sys = AudioObjectID(kAudioObjectSystemObject)
func addr(_ s: AudioObjectPropertySelector, _ sc: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: sc, mElement: kAudioObjectPropertyElementMain) }
func name(_ id: AudioDeviceID) -> String { var a = addr(kAudioObjectPropertyName); var cf: Unmanaged<CFString>?; var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size); AudioObjectGetPropertyData(id,&a,0,nil,&sz,&cf); return (cf?.takeRetainedValue() as String?) ?? "?" }
var a = addr(kAudioHardwarePropertyDevices); var sz: UInt32 = 0
AudioObjectGetPropertyDataSize(sys,&a,0,nil,&sz)
var ids = [AudioDeviceID](repeating: 0, count: Int(sz)/4); AudioObjectGetPropertyData(sys,&a,0,nil,&sz,&ids)
for id in ids { var s = addr(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeInput); var n: UInt32 = 0; AudioObjectGetPropertyDataSize(id,&s,0,nil,&n); if n > 0 { print("input device: \(name(id))") } }
var d = addr(kAudioHardwarePropertyDefaultInputDevice); var id = AudioDeviceID(0); var s4 = UInt32(4)
AudioObjectGetPropertyData(sys,&d,0,nil,&s4,&id); print("DEFAULT MIC: \(name(id))")
