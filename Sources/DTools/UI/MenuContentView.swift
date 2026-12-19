import SwiftUI
import AppKit
import CoreAudio
import FlexDropKit
import UniformTypeIdentifiers

/// Tiny observable flag (avoids the @State macro, which needs Xcode's SwiftUIMacros plugin).
final class Flag: ObservableObject { @Published var on = false }
final class TextBox: ObservableObject { @Published var text = "" }

enum MenuTab: String, CaseIterable, Identifiable {
    case sound = "Sound", shelf = "Shelf", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .sound: return "speaker.wave.2.fill"
        case .shelf: return "tray.full.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct MenuContentView: View {
    @AppStorage("menuTab") private var tab: MenuTab = .sound

    var body: some View {
        VStack(spacing: 12) {
            header
            ScrollView {
                Group {
                    switch tab {
                    case .sound: SoundPane()
                    case .shelf: ShelfPane()
                    case .settings: SettingsPane()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .transition(.opacity)
            }
            .scrollIndicators(.never)
        }
        .padding(14)
        .frame(width: 348, height: 540, alignment: .top)
        .animation(.snappy(duration: 0.22), value: tab)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.55, blue: 1), Color(red: 0.62, green: 0.36, blue: 1)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("D").font(.system(size: 15, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            }
            .frame(width: 26, height: 26)
            Text("D-Tools").font(.system(size: 14, weight: .semibold))
            Spacer()
            TabSwitcher(selection: $tab)
        }
    }
}

/// Compact icon segmented control, Control Center style.
struct TabSwitcher: View {
    @Binding var selection: MenuTab
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MenuTab.allCases) { t in
                Button { selection = t } label: {
                    Image(systemName: t.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 30, height: 22)
                        .foregroundStyle(selection == t ? Color.white : Color.secondary)
                        .background {
                            if selection == t {
                                Capsule().fill(Color.accentColor).matchedGeometryEffect(id: "pill", in: ns)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(t.rawValue)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}

// MARK: - Sound

struct SoundPane: View {
    @ObservedObject private var audio = AudioCenter.shared
    @ObservedObject private var mic = MicMute.shared
    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        VStack(spacing: 10) {
            if audio.permissionProblem { permissionBanner }

            // Output
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Output", trailing: "All apps")
                DeviceMenu(devices: audio.outputDevices, selectedID: audio.defaultOutputID) { audio.setDefaultOutput($0) }
                VolumeRow(symbol: audio.outputMuted || audio.outputVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                          value: Binding(get: { audio.outputMuted ? 0 : audio.outputVolume },
                                         set: { audio.setOutputVolume($0) }),
                          range: 0...1,
                          enabled: audio.outputVolumeSettable,
                          onIconTap: { audio.setOutputMuted(!audio.outputMuted) })
            }
            .dCard()

            // Input
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionTitle("Input", trailing: nil)
                    Spacer()
                    Button { mic.toggle() } label: {
                        Label(mic.isMuted ? "Muted" : "Mute all", systemImage: mic.isMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(mic.isMuted ? Color.white : Color.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(mic.isMuted ? Color.red : Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Mute every microphone (\(Hotkeys.micMute.display))")
                }
                DeviceMenu(devices: audio.inputDevices, selectedID: audio.defaultInputID) { audio.setDefaultInput($0) }
                if audio.inputVolumeSettable {
                    VolumeRow(symbol: "mic.fill",
                              value: Binding(get: { audio.inputVolume }, set: { audio.setInputVolume($0) }),
                              range: 0...1, enabled: true, onIconTap: nil)
                }
            }
            .dCard()

            // Apps
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionTitle("Apps", trailing: nil)
                    Spacer()
                    if !audio.settings.isEmpty {
                        Button("Reset") { withAnimation { audio.resetAll() } }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                if audio.apps.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform").foregroundStyle(.tertiary)
                        Text("Apps playing sound will appear here.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 2) {
                        ForEach(audio.apps) { app in
                            AppVolumeRow(app: app, allowBoost: prefs.allowBoost)
                        }
                    }
                }
                if let err = audio.lastError {
                    Text(err).font(.system(size: 10.5)).foregroundStyle(.orange)
                }
            }
            .dCard()
        }
    }

    private var permissionBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill").foregroundStyle(.orange).font(.system(size: 16))
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow System Audio Recording").font(.system(size: 12, weight: .semibold))
                Text("D-Tools needs it to change an app’s volume. Audio never leaves your Mac.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Button("Open Privacy Settings") { audio.openAudioPrivacySettings() }
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dCard()
    }
}

struct SectionTitle: View {
    let title: String
    let trailing: String?
    init(_ title: String, trailing: String?) { self.title = title; self.trailing = trailing }
    var body: some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
        }
    }
}

struct DeviceMenu: View {
    let devices: [AudioDevice]
    let selectedID: AudioDeviceID
    let onSelect: (AudioDevice) -> Void
    @StateObject private var open = Flag()

    var body: some View {
        let current = devices.first { $0.id == selectedID }
        VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { open.on.toggle() }
            } label: {
                HStack(spacing: 10) {
                    DeviceBadge(symbol: current?.symbol ?? "speaker", active: true)
                    Text(current?.name ?? "None")
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open.on ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open.on {
                VStack(spacing: 0) {
                    ForEach(devices) { d in
                        DeviceOptionRow(name: d.name, symbol: d.symbol, selected: d.id == selectedID) {
                            onSelect(d)
                            withAnimation(.snappy(duration: 0.25)) { open.on = false }
                        }
                    }
                }
                .padding(.top, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

struct DeviceBadge: View {
    let symbol: String
    let active: Bool
    var size: CGFloat = 26
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.7))
            .frame(width: size, height: size)
            .background(Circle().fill(active ? Color.accentColor : Color.primary.opacity(0.1)))
    }
}

struct DeviceOptionRow: View {
    let name: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                DeviceBadge(symbol: symbol, active: selected, size: 22)
                Text(name).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
    }
}

struct VolumeRow: View {
    let symbol: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let enabled: Bool
    let onIconTap: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Button { onIconTap?() } label: {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .disabled(onIconTap == nil)
            GlassSlider(value: $value, range: range, marker: nil)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .trailing)
        }
    }
}

struct AppVolumeRow: View {
    let app: AudioApp
    let allowBoost: Bool
    @ObservedObject private var audio = AudioCenter.shared
    @StateObject private var routeOpen = Flag()
    @StateObject private var hoverFlag = Flag()
    private var hover: Bool { hoverFlag.on }

    var body: some View {
        let s = audio.setting(for: app)
        let maxV: Float = allowBoost ? 1.5 : 1
        VStack(spacing: 0) {
        HStack(spacing: 10) {
            Button { audio.toggleMute(app) } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: audio.icon(for: app))
                        .resizable().scaledToFit()
                        .frame(width: 26, height: 26)
                        .saturation(s.muted ? 0 : 1)
                        .opacity(s.muted ? 0.5 : 1)
                    if s.muted {
                        Image(systemName: "speaker.slash.circle.fill")
                            .font(.system(size: 11))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .red)
                            .offset(x: 3, y: 3)
                    } else if app.isPlaying {
                        Circle().fill(Color.green).frame(width: 7, height: 7)
                            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                            .offset(x: 2, y: 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(s.muted ? "Unmute" : "Mute")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(app.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if let eq = s.eq {
                        Image(systemName: eq.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                            .help(eq.title)
                    }
                    if let uid = s.outputUID, let d = audio.outputDevice(uid: uid) {
                        Image(systemName: "arrow.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                        Text(d.name).font(.system(size: 10.5)).foregroundStyle(Color.accentColor).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(s.muted ? "Muted" : "\(Int((s.volume * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(s.volume > 1.001 && !s.muted ? Color.orange : Color.secondary)
                }
                GlassSlider(value: Binding(get: { s.muted ? 0 : s.volume },
                                           set: { audio.setVolume($0, for: app) }),
                            range: 0...maxV,
                            marker: allowBoost ? 1 : nil)
            }

            Button {
                withAnimation(.snappy(duration: 0.25)) { routeOpen.on.toggle() }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(routeOpen.on ? Color.white : ((s.outputUID != nil || s.eq != nil) ? Color.accentColor : Color.secondary))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(routeOpen.on ? Color.accentColor : Color.primary.opacity(hover ? 0.08 : 0)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Sound effects & output device")
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)

            if routeOpen.on {
                HStack(spacing: 5) {
                    EQChip(title: "Normal", symbol: "slider.horizontal.below.rectangle", on: s.eq == nil) { audio.setEQ(nil, for: app) }
                    ForEach(EQPreset.allCases) { p in
                        EQChip(title: p.title, symbol: p.symbol, on: s.eq == p) { audio.setEQ(p, for: app) }
                    }
                }
                .padding(.leading, 40).padding(.trailing, 6).padding(.bottom, 4)
                .transition(.opacity)
                VStack(spacing: 0) {
                    DeviceOptionRow(name: "System Output", symbol: "speaker.wave.2.fill", selected: s.outputUID == nil) {
                        audio.setOutput(nil, for: app)
                        withAnimation(.snappy(duration: 0.25)) { routeOpen.on = false }
                    }
                    ForEach(audio.outputDevices) { d in
                        DeviceOptionRow(name: d.name, symbol: d.symbol, selected: s.outputUID == d.uid) {
                            audio.setOutput(d.uid, for: app)
                            withAnimation(.snappy(duration: 0.25)) { routeOpen.on = false }
                        }
                    }
                }
                .padding(.leading, 40).padding(.trailing, 6).padding(.bottom, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hover || routeOpen.on ? 0.05 : 0)))
        .onHover { hoverFlag.on = $0 }
    }
}

/// Thick, rounded Control-Center-style slider.
struct GlassSlider: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    let marker: Float?
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var dragFlag = Flag()
    private var dragging: Bool { dragFlag.on }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let frac = CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
            let h: CGFloat = dragging ? 8 : 6
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(h, w * min(max(frac, 0), 1)))
                if let marker {
                    let mx = w * CGFloat((marker - range.lowerBound) / (range.upperBound - range.lowerBound))
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 1.5, height: h + 4)
                        .offset(x: mx - 0.75)
                }
            }
            .frame(height: h)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        guard isEnabled else { return }
                        if !dragging { withAnimation(.snappy(duration: 0.15)) { dragFlag.on = true } }
                        let f = Float(min(max(g.location.x / max(w, 1), 0), 1))
                        var v = range.lowerBound + f * (range.upperBound - range.lowerBound)
                        // Gentle snap to 100%
                        if let marker, abs(v - marker) < 0.03 { v = marker }
                        value = v
                    }
                    .onEnded { _ in withAnimation(.snappy(duration: 0.2)) { dragFlag.on = false } }
            )
            .animation(.snappy(duration: 0.15), value: dragging)
        }
        .frame(height: 16)
    }
}

// MARK: - Shelf pane

struct ShelfPane: View {
    @ObservedObject private var store = ShelfStore.shared
    @ObservedObject private var prefs = Prefs.shared
    @ObservedObject private var flex = FlexDropCenter.shared

    @StateObject private var pin = TextBox()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            receiveCard
            MyDevicesCard()
            PhoneCard()
            if !store.pinnedShelves.isEmpty { pinnedCard }
            if !flex.history.isEmpty { recentDrops }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "hand.draw.fill")
                        .font(.system(size: 18)).foregroundStyle(Color.accentColor)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(prefs.shelfAnyCorner ? "Drag anything to any screen corner" : "Drag anything to the \(prefs.shelfCorner.title.lowercased()) corner")
                            .font(.system(size: 12, weight: .semibold))
                        Text("The shelf appears while you drag. Drag items out into any app.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button {
                        ShelfController.shared.toggle()
                    } label: {
                        Label("Show Shelf", systemImage: "tray.full")
                    }
                    .controlSize(.regular)
                    Spacer()
                    if !store.items.isEmpty {
                        Button("Clear \(store.items.count)") { store.clear() }
                            .buttonStyle(.plain).foregroundStyle(.red).font(.system(size: 11.5, weight: .medium))
                    }
                }
            }
            .dCard()

            if !store.items.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(store.items) { item in
                            VStack(spacing: 4) {
                                Image(nsImage: store.icon(for: item)).resizable().scaledToFit().frame(width: 40, height: 40)
                                Text(item.name).font(.system(size: 9.5)).lineLimit(1).truncationMode(.middle).frame(width: 64)
                            }
                            .overlay {
                                DragSource(urls: { [item.url] },
                                           preview: { store.icon(for: item) },
                                           onClick: { if $0 >= 2 { NSWorkspace.shared.open(item.url) } },
                                           onDragBegan: { ShelfController.shared.dragOutBegan() },
                                           onDragEnded: { ShelfController.shared.dragOutEnded(items: [item], operation: $0) })
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .scrollIndicators(.never)
                .dCard()
            }
        }
    }
}

extension ShelfPane {
    var receiveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Receive from FlexDrop", trailing: Hotkeys.flexDrop.display + " sends")
            HStack(spacing: 8) {
                TextField("PIN", text: $pin.text)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .onSubmit { submitPin() }
                Button { submitPin() } label: {
                    Label("Receive", systemImage: "arrow.down.circle.fill").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .disabled(pin.text.filter(\.isNumber).count < 4)
            }
            Text("Saved to Downloads and added to the shelf.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .dCard()
    }

    private func submitPin() {
        let p = pin.text
        pin.text = ""
        flex.receive(pin: p)
    }

    var pinnedCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Pinned Shelves", trailing: nil)
            ForEach(store.pinnedShelves) { s in
                Button {
                    store.switchTo(s.id)
                    ShelfController.shared.reveal()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "pin.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 22, height: 22).background(Circle().fill(Color.orange))
                        Text(s.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer()
                        Text("\(s.items.count)").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .dCard()
    }

    var recentDrops: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Recent FlexDrops", trailing: nil)
            ForEach(flex.history.prefix(4)) { r in
                Button { flex.show(r) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.accentColor))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.fileName).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            if let d = r.downloadedAt {
                                HStack(spacing: 3) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    Text("Downloaded ") + Text(d, style: .relative) + Text(" ago")
                                }
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                            } else {
                                (Text("Waiting · sent ") + Text(r.date, style: .relative) + Text(" ago"))
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 6)
                        Text(r.pin).font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                        Image(systemName: "qrcode").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .dCard()
    }
}

// MARK: - Settings

struct SettingToggle: View {
    let title: String
    @Binding var isOn: Bool
    init(_ title: String, isOn: Binding<Bool>) { self.title = title; self._isOn = isOn }
    var body: some View {
        HStack {
            Text(title).font(.system(size: 12.5))
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct SettingsPane: View {
    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Shelf", trailing: nil)
                SettingToggle("Show shelf while dragging", isOn: $prefs.shelfEnabled)
                SettingToggle("Drop in any corner", isOn: $prefs.shelfAnyCorner)
                HStack {
                    Text(prefs.shelfAnyCorner ? "Home corner" : "Corner").font(.system(size: 12.5))
                    Spacer()
                    CornerPicker(selection: $prefs.shelfCorner)
                }
                SettingToggle("Remove items after dragging out", isOn: $prefs.removeAfterDragOut)
                SettingToggle("Add new screenshots to the shelf", isOn: $prefs.screenshotsToShelf)
                if prefs.screenshotsToShelf {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(Color.accentColor).font(.system(size: 11))
                        Text(ScreenshotWatcher.shared.screenshotFolder().path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Change…") {
                            let p = NSOpenPanel()
                            p.canChooseDirectories = true
                            p.canChooseFiles = false
                            p.directoryURL = ScreenshotWatcher.shared.screenshotFolder()
                            p.prompt = "Use This Folder"
                            NSApp.activate(ignoringOtherApps: true)
                            if p.runModal() == .OK, let u = p.url { prefs.screenshotFolder = u.path }
                        }
                        .controlSize(.small)
                    }
                    if let err = ScreenshotWatcher.shared.lastError {
                        Text(err).font(.system(size: 10.5)).foregroundStyle(.orange)
                    }
                }
            }
            .dCard()

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("Sound", trailing: nil)
                SettingToggle("Allow boosting apps up to 150%", isOn: $prefs.allowBoost)
            }
            .dCard()

            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Keyboard Shortcuts", trailing: nil)
                SettingToggle("Enable shortcuts", isOn: $prefs.hotkeysEnabled)
                ShortcutRow(keys: Hotkeys.flexDrop.display, title: "Send Finder selection to FlexDrop")
                ShortcutRow(keys: Hotkeys.micMute.display, title: "Mute / unmute every microphone")
            }
            .dCard()

            AccountCard()

            UpdatesCard()

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("General", trailing: nil)
                SettingToggle("Open at login", isOn: $prefs.launchAtLogin)
                HStack {
                    Text("D-Tools \(Updater.shared.currentVersion) (\(Updater.shared.currentBuild))").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit D-Tools") { NSApp.terminate(nil) }
                        .controlSize(.small)
                        .keyboardShortcut("q")
                }
            }
            .dCard()
        }
    }
}

/// Four-corner picker drawn as a tiny screen.
struct CornerPicker: View {
    @Binding var selection: ShelfCorner

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
            VStack {
                HStack { dot(.topLeft); Spacer(); dot(.topRight) }
                Spacer()
                HStack { dot(.bottomLeft); Spacer(); dot(.bottomRight) }
            }
            .padding(4)
        }
        .frame(width: 64, height: 42)
    }

    private func dot(_ c: ShelfCorner) -> some View {
        Button { withAnimation(.snappy) { selection = c } } label: {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(selection == c ? Color.accentColor : Color.primary.opacity(0.18))
                .frame(width: 14, height: 10)
        }
        .buttonStyle(.plain)
        .help(c.title)
    }
}


struct EQChip: View {
    let title: String
    let symbol: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                Text(title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.75))
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Capsule().fill(on ? Color.accentColor : Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}

struct ShortcutRow: View {
    let keys: String
    let title: String
    var body: some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
        }
    }
}

struct UpdatesCard: View {
    @ObservedObject private var updater = Updater.shared
    @ObservedObject private var prefs = Prefs.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Updates", trailing: "build \(updater.currentBuild)")
            if let a = updater.available {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 20)).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Build \(a.build) is ready").font(.system(size: 12.5, weight: .semibold))
                        Text(a.notes ?? "Installs and relaunches in a second.").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(updater.busy ? "Updating…" : "Update") { updater.install() }
                        .buttonStyle(.borderedProminent).controlSize(.small).disabled(updater.busy)
                }
            } else {
                HStack {
                    Text(updater.status ?? "D-Tools updates itself when a new build appears.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { updater.checkNow() }.controlSize(.small)
                }
            }
            SettingToggle("Install updates automatically", isOn: $prefs.autoUpdate)
        }
        .dCard()
    }
}


/// Phone → Mac card: same Wi-Fi (direct) or anywhere (through FlexDrop).
struct PhoneCard: View {
    @ObservedObject private var phone = PhoneDrop.shared
    @ObservedObject private var anywhere = PhoneAnywhere.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle("Phone → Mac", trailing: nil)
                Spacer()
                Picker("", selection: $phone.mode) {
                    Text("Same Wi-Fi").tag("lan")
                    Text("Anywhere").tag("anywhere")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                .controlSize(.small)
            }
            if phone.mode == "lan" { lan } else { remote }
        }
        .dCard()
    }

    private func qr(_ s: String) -> some View {
        Group {
            if let img = QR.image(for: s) {
                Image(nsImage: img).interpolation(.none).resizable()
                    .frame(width: 116, height: 116).padding(8)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
            }
        }
    }

    @ViewBuilder private var lan: some View {
        if phone.running, let url = phone.address {
            HStack(alignment: .top, spacing: 12) {
                qr(url.absoluteString)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Scan with your phone’s camera").font(.system(size: 12, weight: .semibold))
                    Text(phone.keepAlive ? "Direct and fast. Phone must be on this Wi-Fi." : "Direct and fast. Phone must be on this Wi-Fi. Stops after 15 idle minutes.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(url.absoluteString.replacingOccurrences(of: "http://", with: ""))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).textSelection(.enabled)
                    if phone.received > 0 {
                        Label("\(phone.received) received", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.green)
                    }
                    if phone.keepAlive {
                        Label("Stays on while you’re signed in", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    } else {
                        Button("Stop") { phone.stop() }.controlSize(.small)
                    }
                }
            }
        } else {
            HStack {
                Text(phone.problem ?? "Direct over Wi-Fi: nothing goes through the internet.")
                    .font(.system(size: 11)).foregroundStyle(phone.problem == nil ? Color.secondary : Color.orange)
                Spacer()
                Button("Show QR") { phone.start() }.buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    @ViewBuilder private var remote: some View {
        HStack {
            HStack(spacing: 5) {
                Circle().fill(anywhere.enabled ? (anywhere.connected ? Color.green : Color.orange) : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(anywhere.enabled ? (anywhere.connected ? "Listening via FlexDrop" : "Connecting…") : "Off")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { anywhere.enabled }, set: { anywhere.setEnabled($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        if anywhere.enabled {
            HStack(alignment: .top, spacing: 12) {
                qr(anywhere.link.absoluteString)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Scan once, then bookmark it").font(.system(size: 12, weight: .semibold))
                    Text("Works from anywhere, even overseas. Your phone sends with FlexDrop; this Mac downloads it instantly.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    if anywhere.received > 0 {
                        Label("\(anywhere.received) received", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.green)
                    }
                    HStack(spacing: 6) {
                        Button("Copy Link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(anywhere.link.absoluteString, forType: .string)
                            HUD.shared.show("Link copied", symbol: "link")
                        }
                        Button("New Address") { anywhere.newAddress() }
                            .help("Old QR codes and bookmarks stop working")
                    }
                    .controlSize(.small)
                }
            }
        } else {
            Text("Turn on to receive from your phone over the internet. D-Tools keeps one quiet connection open.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}


/// FlexDrop account: Google sign-in unlocks 500 MB uploads.
struct AccountCard: View {
    @ObservedObject private var account = FlexAccount.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("FlexDrop Account", trailing: account.signedIn ? "500 MB uploads" : "Guest · 200 MB")
            if account.signedIn {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 26)).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.name ?? "Signed in").font(.system(size: 12.5, weight: .semibold))
                        Text(account.email ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Sign Out") { account.signOut() }.controlSize(.small)
                }
            } else {
                Text("Sign in with Google to send FlexDrop files up to 500 MB.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Button {
                    account.signIn()
                } label: {
                    Label(account.waiting ? "Waiting for your browser…" : "Sign in with Google", systemImage: "person.crop.circle.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(account.waiting)
            }
            if let p = account.problem {
                Text(p).font(.system(size: 10.5)).foregroundStyle(.orange)
            }
        }
        .dCard()
    }
}


/// "My devices": the FlexDrop account's phones, browsers and Macs. Drop files on one to send.
struct MyDevicesCard: View {
    @ObservedObject private var account = FlexAccount.shared
    @ObservedObject private var anywhere = PhoneAnywhere.shared
    @ObservedObject private var devices = AccountDevices.shared

    var body: some View {
        if account.signedIn {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("My Devices", trailing: devices.active ? devices.myName.map { "This Mac: \($0)" } : nil)
                if !anywhere.enabled {
                    HStack(alignment: .top) {
                        Text("Show this Mac in My devices, so your phone and other computers signed in as \(account.email ?? "you") can send to it in one tap.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Turn On") { anywhere.setEnabled(true) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                } else if !devices.active {
                    HStack(spacing: 6) {
                        if devices.problem == nil { ProgressView().controlSize(.small) }
                        Text(devices.problem ?? "Adding this Mac to your account…")
                            .font(.system(size: 11)).foregroundStyle(devices.problem == nil ? Color.secondary : Color.orange)
                    }
                } else if devices.devices.isEmpty {
                    Text("Sign in at drop.deweysworld.app with the same Google account on your phone or laptop. It shows up here.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    ForEach(devices.devices) { d in DeviceRow(device: d) }
                    if let s = devices.sendStatus {
                        Text(s).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("Drop files on a device to send. Same Wi-Fi Macs get them directly.")
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
            }
            .dCard()
            .task { if devices.active { await devices.loadList() } }
        }
    }
}

struct DeviceRow: View {
    let device: AccountDevices.Device
    @ObservedObject private var devices = AccountDevices.shared
    @StateObject private var targeted = Flag()

    private var subtitle: String {
        var parts: [String] = []
        if device.online { parts.append("Online") }
        else if let t = device.lastSeen {
            let f = RelativeDateTimeFormatter()
            f.unitsStyle = .short
            parts.append("Seen \(f.localizedString(for: t, relativeTo: Date()))")
        } else { parts.append("Offline") }
        if devices.sameWiFi(device) { parts.append("Same Wi-Fi") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: device.symbol)
                    .font(.system(size: 15)).frame(width: 26, height: 26)
                    .foregroundStyle(Color.accentColor)
                Circle().fill(device.online ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    if devices.sameWiFi(device) { Image(systemName: "wifi").font(.system(size: 9, weight: .bold)) }
                    Text(subtitle)
                }
                .font(.system(size: 10.5)).foregroundStyle(devices.sameWiFi(device) ? Color.green : Color.secondary)
            }
            Spacer()
            Button("Send…") { devices.pickAndSend(to: device) }
                .controlSize(.small)
        }
        .padding(.vertical, 4).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(targeted.on ? Color.accentColor.opacity(0.18) : Color.clear))
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted.on) { providers in
            var urls: [URL] = []
            let group = DispatchGroup()
            for p in providers {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { u, _ in
                    DispatchQueue.main.async {
                        if let u { urls.append(u) }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) { MainActor.assumeIsolated { devices.send(urls, to: device) } }
            return true
        }
    }
}
