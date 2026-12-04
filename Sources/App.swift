// Headphone Catalyst — AirPods-style menu bar control for CMF / Nothing headphones.

import SwiftUI
import ServiceManagement

@main
struct HeadphoneCatalystApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = HeadphoneModel.shared
    @StateObject private var router = AudioRouter.shared

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(systemName: menuIcon)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuIcon: String {
        guard model.isLinked else { return "headphones" }
        if router.mode == .call && router.headsetName != nil { return "phone.circle.fill" }
        switch model.noise {
        case .transparency: return "ear"
        case .some(let m) where m.isANC: return "headphones.circle.fill"
        default: return "headphones.circle"
        }
    }
}

// MARK: - Panel

struct PanelView: View {
    @EnvironmentObject var model: HeadphoneModel
    @ObservedObject private var router = AudioRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HeaderView()
            if router.headsetName != nil {
                Divider()
                AudioModeView()
            }
            if model.isLinked {
                Divider()
                NoiseControlView()
                Divider()
                SoundView()
            } else {
                DisconnectedView()
            }
            Divider()
            FooterView()
        }
        .padding(14)
        .frame(width: 320)
    }
}

struct HeaderView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(model.isLinked ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12))
                Image(systemName: "headphones")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(model.isLinked ? Color.accentColor : .secondary)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(model.deviceName).font(.headline)
                Text(model.isLinked ? modeSummary : model.statusText)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isLinked, let b = model.battery {
                BatteryBadge(level: b, charging: model.charging)
            }
        }
    }

    private var modeSummary: String {
        guard let n = model.noise else { return "Connected" }
        if n.isFixedANC { return "Noise Cancellation · \(n.label)" }
        if n == .adaptive { return "Adaptive Noise Cancellation" }
        return n == .off ? "Noise Control Off" : "Transparency"
    }
}

struct BatteryBadge: View {
    let level: Int
    let charging: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: charging ? "battery.100percent.bolt" : symbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(level <= 20 && !charging ? .red : .primary)
            Text("\(level)%").font(.subheadline.monospacedDigit())
        }
    }

    private var symbol: String {
        switch level {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

// MARK: Music / Call mode

struct AudioModeView: View {
    @ObservedObject private var router = AudioRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: Binding(get: { router.mode }, set: { router.setMode($0) })) {
                Label("Music", systemImage: "music.note").tag(AudioRouter.Mode.music)
                Label("Call", systemImage: "phone.fill").tag(AudioRouter.Mode.call)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                Image(systemName: router.mode == .music ? "mic.slash.fill" : "mic.fill")
                    .foregroundStyle(router.mode == .music ? Color.secondary : Color.orange)
                    .frame(width: 16)
                Text(router.mode == .music
                     ? "Headphone mic off · best sound. Mic: \(router.currentInputName)"
                     : "Headphone mic on · call-quality sound while the mic is in use")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: Noise control

struct NoiseControlView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Noise Control").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)

            HStack(spacing: 0) {
                ModeButton(title: "Off", icon: "speaker.wave.2",
                           selected: model.noise == .off) { model.setNoise(.off) }
                ModeButton(title: "Transparency", icon: "ear",
                           selected: model.noise == .transparency) { model.setNoise(.transparency) }
                ModeButton(title: "Adaptive", icon: "wand.and.stars",
                           selected: model.noise == .adaptive) { model.setNoise(.adaptive) }
                ModeButton(title: "Noise Cancel", icon: "person.wave.2.fill",
                           selected: model.noise?.isFixedANC == true) { model.setNoise(model.lastANCLevel) }
            }

            if model.noise?.isFixedANC == true {
                Picker("Strength", selection: Binding(
                    get: { model.noise ?? .high },
                    set: { model.setNoise($0) })) {
                    Text("Low").tag(NoiseMode.low)
                    Text("Mid").tag(NoiseMode.mid)
                    Text("High").tag(NoiseMode.high)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.noise)
    }
}

struct ModeButton: View {
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.secondary.opacity(hovering ? 0.25 : 0.15))
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(selected ? .white : .primary)
                }
                .frame(width: 44, height: 44)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

// MARK: Sound

struct SoundView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sound").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)

            Row(icon: "slider.vertical.3", title: "Equalizer") {
                Picker("", selection: Binding(
                    get: { model.eq ?? .diracOpteo },
                    set: { model.setEQ($0) })) {
                    ForEach(EQPreset.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 140)
            }

            if model.eq == .custom {
                VStack(spacing: 4) {
                    EQBandRow(label: "Bass", value: $model.customBass) { model.applyCustomEQ() }
                    EQBandRow(label: "Mid", value: $model.customMid) { model.applyCustomEQ() }
                    EQBandRow(label: "Treble", value: $model.customTreble) { model.applyCustomEQ() }
                }
                .padding(.leading, 30)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Row(icon: "dial.medium", title: "Energy Slider") {
                Picker("", selection: Binding(
                    get: { model.slider ?? .bass },
                    set: { model.setSlider($0) })) {
                    ForEach(SliderMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            }
            .help("Chooses what the slider on the left ear cup adjusts. Slide it to boost bass or treble.")

            Row(icon: "gamecontroller.fill", title: "Low Latency") {
                Toggle("", isOn: Binding(
                    get: { model.lowLatency ?? false },
                    set: { model.setLowLatency($0) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.eq)
    }
}

/// One custom-EQ band: -6…+6 dB, sent to the headphone when the drag ends.
struct EQBandRow: View {
    let label: String
    @Binding var value: Int
    let commit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).frame(width: 42, alignment: .leading)
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
                   in: -6...6, step: 1) { editing in
                if !editing { commit() }
            }
            .controlSize(.small)
            Text(value > 0 ? "+\(value)" : "\(value)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
        }
    }
}

struct Row<Trailing: View>: View {
    let icon: String
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(.secondary)
            Text(title)
            Spacer()
            trailing()
        }
    }
}

// MARK: Disconnected / footer

struct DisconnectedView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        VStack(spacing: 8) {
            Text("Connect your headphones in Bluetooth settings, then they'll show up here automatically.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Try Again") { model.connect() }
                Button("Bluetooth Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct FooterView: View {
    @EnvironmentObject var model: HeadphoneModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack {
            Toggle("Open at Login", isOn: Binding(
                get: { launchAtLogin },
                set: { on in
                    do {
                        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    } catch {}
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }))
            .toggleStyle(.checkbox)
            .font(.caption)
            Spacer()
            if let fw = model.firmware {
                Text("v\(fw)").font(.caption2).foregroundStyle(.tertiary)
            }
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Refresh")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .buttonStyle(.borderless).help("Quit")
        }
    }
}
