// Headphone Catalyst — AirPods-style menu bar control for non-Apple headphones.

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
        if router.mode == .call && router.headsetName != nil { return "phone.circle.fill" }
        guard model.isLinked, let n = model.state.noise else { return "headphones" }
        let caps = model.caps
        if caps.noiseButtons.first(where: { $0.id == n })?.icon == "ear" { return "ear" }
        if n == caps.ancButtonID || caps.ancLevels.contains(where: { $0.id == n })
            || caps.noiseButtons.first(where: { $0.id == n })?.label == "Adaptive" {
            return "headphones.circle.fill"
        }
        return "headphones.circle"
    }
}

// MARK: - Panel

struct PanelView: View {
    @EnvironmentObject var model: HeadphoneModel
    @ObservedObject private var router = AudioRouter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HeaderView()
            DevicesView()
            if router.headsetName != nil {
                Divider()
                AudioModeView()
            }
            if model.isLinked {
                if !model.caps.noiseButtons.isEmpty {
                    Divider()
                    NoiseControlView()
                }
                if hasSoundSettings {
                    Divider()
                    SoundView()
                }
                if let note = model.caps.note {
                    Label(note, systemImage: "info.circle")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if model.controlsBusy {
                Divider()
                ControlsBusyView()
            } else if !model.isSupported || router.headsetName == nil {
                DisconnectedView()
            }
            Divider()
            FooterView()
        }
        .padding(14)
        .frame(width: 320)
    }

    private var hasSoundSettings: Bool {
        let c = model.caps
        return !c.eqPresets.isEmpty || c.lowLatency || c.energySlider || c.bassBoostLevels > 0
    }
}

struct HeaderView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(model.isLinked ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12))
                Image(systemName: model.caps.budsBattery ? "earbuds" : "headphones")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(model.isLinked ? Color.accentColor : .secondary)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 3) {
                Text(model.deviceName).font(.headline).lineLimit(1)
                Text(model.isLinked ? modeSummary : model.controlsBusy ? "Controls unavailable" : model.statusText)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            BatteryView(state: model.state, buds: model.caps.budsBattery)
        }
    }

    private var modeSummary: String {
        let c = model.caps
        guard let n = model.state.noise else { return "Connected" }
        if let level = c.ancLevels.first(where: { $0.id == n }) { return "Noise Cancellation · \(level.label)" }
        if n == c.ancButtonID { return "Noise Cancellation" }
        switch c.noiseButtons.first(where: { $0.id == n })?.label {
        case "Off": return "Noise Control Off"
        case "Adaptive": return "Adaptive Noise Cancellation"
        case let label?: return label
        case nil: return "Connected"
        }
    }
}

struct BatteryView: View {
    let state: DeviceState
    let buds: Bool

    var body: some View {
        if buds, state.batteryLeft != nil || state.batteryRight != nil {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    if let l = state.batteryLeft { Text("L \(l)%") }
                    if let r = state.batteryRight { Text("R \(r)%") }
                }
                if let c = state.batteryCase, c > 0 { Text("Case \(c)%").foregroundStyle(.secondary) }
            }
            .font(.caption.monospacedDigit())
        } else if let b = state.battery {
            BatteryBadge(level: b, charging: state.charging, approx: state.batteryApprox)
        }
    }
}

struct BatteryBadge: View {
    let level: Int
    let charging: Bool
    var approx = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: charging ? "battery.100percent.bolt" : symbol)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(level <= 20 && !charging ? .red : .primary)
            Text("\(approx ? "~" : "")\(level)%").font(.subheadline.monospacedDigit())
                .help(approx ? "Approximate: these headphones report battery in 20% steps" : "")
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

// MARK: Headphones list (switch / connect / disconnect)

struct DevicesView: View {
    @EnvironmentObject var model: HeadphoneModel
    @ObservedObject private var list = DeviceList.shared
    @AppStorage("devicesExpanded") private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
                if expanded { list.reload() }
            } label: {
                HStack {
                    Text("Headphones").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if !expanded {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                if list.devices.isEmpty {
                    Text("No paired headphones. Pair them in Bluetooth settings first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(list.devices) { d in
                    DeviceRow(device: d,
                              controlled: d.id == model.currentAddress,
                              pending: list.pending == d.id)
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: expanded)
        .onAppear { list.reload() }
    }

    private var summary: String {
        let n = list.devices.filter(\.connected).count
        return n == 0 ? "None connected" : n == 1 ? "1 connected" : "\(n) connected"
    }
}

struct DeviceRow: View {
    let device: KnownHeadphone
    let controlled: Bool
    let pending: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(device.connected ? Color.accentColor : Color.secondary.opacity(0.15))
                Image(systemName: device.isBuds ? "earbuds" : "headphones")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(device.connected ? .white : .primary)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).font(.callout).lineLimit(1)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)

            if pending {
                ProgressView().controlSize(.small)
            } else if device.connected {
                if !controlled && device.supported {
                    Button("Control") { DeviceList.shared.control(device.id) }
                        .controlSize(.small)
                        .help("Show this headphone's settings")
                }
                Button("Disconnect") { DeviceList.shared.disconnect(device.id) }
                    .controlSize(.small)
            } else {
                Button("Connect") { DeviceList.shared.switchTo(device.id) }
                    .controlSize(.small)
                    .help("Disconnects the current headphones and connects these")
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(hovering ? 0.1 : 0)))
        .onHover { hovering = $0 }
    }

    private var subtitle: String {
        var parts: [String] = []
        if device.connected {
            parts.append(controlled ? "Connected · in use" : "Connected")
            if let b = device.battery { parts.append("\(b)%") }
        } else {
            parts.append("Not connected")
        }
        if !device.supported { parts.append("Music/Call only") }
        return parts.joined(separator: " · ")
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
        let caps = model.caps
        let current = model.state.noise
        let inLevels = caps.ancLevels.contains { $0.id == current }

        VStack(alignment: .leading, spacing: 10) {
            Text("Noise Control").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)

            HStack(spacing: 0) {
                ForEach(caps.noiseButtons) { b in
                    let isANC = b.id == caps.ancButtonID
                    ModeButton(title: b.label, icon: b.icon,
                               selected: isANC ? (current == b.id || inLevels) : current == b.id) {
                        if isANC { model.selectANC() } else { model.setNoise(b.id) }
                    }
                }
            }

            if inLevels || (current == caps.ancButtonID && !caps.ancLevels.isEmpty) {
                Picker("Strength", selection: Binding(
                    get: { current ?? caps.ancLevels.last?.id ?? 0 },
                    set: { model.setNoise($0) })) {
                    ForEach(caps.ancLevels) { Text($0.label).tag($0.id) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: current)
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
        let caps = model.caps
        VStack(alignment: .leading, spacing: 10) {
            Text("Sound").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)

            if !caps.eqPresets.isEmpty {
                Row(icon: "slider.vertical.3", title: "Equalizer") {
                    Picker("", selection: Binding(
                        get: { model.state.eqPreset ?? caps.eqPresets[0].id },
                        set: { model.setEQ($0) })) {
                        ForEach(caps.eqPresets) { Text($0.label).tag($0.id) }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
            }

            if let c = caps.customPresetID, model.state.eqPreset == c,
               !model.state.customBands.isEmpty {
                VStack(spacing: 4) {
                    ForEach(Array(model.state.customBands.enumerated()), id: \.offset) { i, v in
                        EQBandRow(label: i < caps.customBands.count ? caps.customBands[i] : "Band \(i + 1)",
                                  value: v, range: caps.customRange,
                                  onChange: { model.setCustomBand(i, to: $0) },
                                  commit: { model.applyCustomEQ() })
                    }
                }
                .padding(.leading, 30)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if caps.energySlider {
                Row(icon: "dial.medium", title: "Energy Slider") {
                    Picker("", selection: Binding(
                        get: { model.state.slider ?? .bass },
                        set: { model.setSlider($0) })) {
                        ForEach(SliderMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                }
                .help("Chooses what the slider on the left ear cup adjusts. Slide it to boost bass or treble.")
            }

            if caps.bassBoostLevels > 0 {
                Row(icon: "speaker.wave.3.fill", title: "Bass Enhance") {
                    Toggle("", isOn: Binding(
                        get: { model.state.bassOn },
                        set: { model.setBassBoost(on: $0, level: model.state.bassLevel) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
                if model.state.bassOn {
                    EQBandRow(label: "Level", value: model.state.bassLevel, range: 1...caps.bassBoostLevels,
                              onChange: { model.state.bassLevel = $0 },
                              commit: { model.setBassBoost(on: true, level: model.state.bassLevel) })
                        .padding(.leading, 30)
                }
            }

            if caps.lowLatency {
                Row(icon: "gamecontroller.fill", title: "Low Latency") {
                    Toggle("", isOn: Binding(
                        get: { model.state.lowLatency ?? false },
                        set: { model.setLowLatency($0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.state.eqPreset)
        .animation(.easeOut(duration: 0.18), value: model.state.bassOn)
    }
}

/// A stepped slider; sends to the headphone when the drag ends.
struct EQBandRow: View {
    let label: String
    let value: Int
    let range: ClosedRange<Int>
    let onChange: (Int) -> Void
    let commit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).frame(width: 46, alignment: .leading)
            Slider(value: Binding(get: { Double(value) }, set: { onChange(Int($0.rounded())) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1) { editing in
                if !editing { commit() }
            }
            .controlSize(.small)
            Text(range.lowerBound < 0 && value > 0 ? "+\(value)" : "\(value)")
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

// MARK: Disconnected / busy / footer

/// Shown when the headphone is connected but another device (a phone app) holds its controls.
struct ControlsBusyView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(model.statusText)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right").foregroundStyle(.orange)
            }
            Text("These headphones accept settings from one device at a time. Sound and Music/Call mode still work.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { model.tryAgain() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DisconnectedView: View {
    @EnvironmentObject var model: HeadphoneModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.isSupported || model.statusText == "Headphones not connected"
                 ? "Connect your headphones in Bluetooth settings, then they'll show up here automatically."
                 : "Music / Call mode works with these headphones, but their other settings aren't supported yet.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Try Again") { model.tryAgain() }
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
            if let fw = model.state.firmware {
                Text("v\(fw)").font(.caption2).foregroundStyle(.tertiary)
            }
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Refresh")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .buttonStyle(.borderless).help("Quit")
        }
    }
}
