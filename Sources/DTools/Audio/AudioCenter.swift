import AppKit
import CoreAudio
import AudioToolbox
import Combine

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transport: UInt32

    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeUSB: return "cable.connector"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "waveform"
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        default: return "hifispeaker"
        }
    }
}

struct AppAudioSetting: Codable, Equatable {
    var volume: Float = 1
    var muted: Bool = false
    /// nil = follow the system output device.
    var outputUID: String? = nil
    var eq: EQPreset? = nil

    var isDefault: Bool { abs(volume - 1) < 0.005 && !muted && outputUID == nil && eq == nil }
}

struct AudioApp: Identifiable, Equatable {
    let id: String            // group key (outer app bundle path or bundle id)
    let name: String
    let iconPath: String?
    var processObjects: [AudioObjectID]
    var isPlaying: Bool

    static func == (a: AudioApp, b: AudioApp) -> Bool {
        a.id == b.id && a.isPlaying == b.isPlaying && a.processObjects == b.processObjects
    }
}

final class AudioCenter: ObservableObject {
    static let shared = AudioCenter()

    // Devices
    @Published private(set) var outputDevices: [AudioDevice] = []
    @Published private(set) var inputDevices: [AudioDevice] = []
    @Published private(set) var defaultOutputID: AudioDeviceID = .unknown
    @Published private(set) var defaultInputID: AudioDeviceID = .unknown

    // System volumes
    @Published private(set) var outputVolume: Float = 0
    @Published private(set) var outputMuted = false
    @Published private(set) var outputVolumeSettable = false
    @Published private(set) var inputVolume: Float = 0
    @Published private(set) var inputVolumeSettable = false

    // Apps
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var settings: [String: AppAudioSetting] = [:]
    @Published private(set) var permissionProblem = false
    @Published private(set) var lastError: String?

    private var systemListeners: [AudioListener] = []
    private var deviceListeners: [AudioListener] = []
    private var processListeners: [AudioObjectID: AudioListener] = [:]
    private var processInfo: [AudioObjectID: ProcInfo] = [:]
    private var seenGroups = Set<String>()
    private var taps: [String: AppAudioTap] = [:]
    private var saveWork: DispatchWorkItem?

    private struct ProcInfo {
        let groupKey: String
        let name: String
        let iconPath: String?
        /// A normal Dock app (or Safari's web content). Always listed, even before it plays.
        var isUserApp: Bool = false
    }

    private static let settingsKey = "appAudioSettings"
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode([String: AppAudioSetting].self, from: data) {
            settings = s
        }
        reloadDevices()
        reloadProcesses()

        let sys = AudioObjectID.system
        systemListeners = [
            AudioListener(sys, kAudioHardwarePropertyDevices) { [weak self] in self?.reloadDevices() },
            AudioListener(sys, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.defaultsChanged() },
            AudioListener(sys, kAudioHardwarePropertyDefaultInputDevice) { [weak self] in self?.defaultsChanged() },
            AudioListener(sys, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.reloadProcesses() }
        ].compactMap { $0 }
    }

    // MARK: - Devices

    private func reloadDevices() {
        let ids = AudioObjectID.system.getArray(kAudioHardwarePropertyDevices, of: AudioDeviceID.self)
        var outs: [AudioDevice] = [], ins: [AudioDevice] = []
        for id in ids {
            guard let uid = id.getString(kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("world.dewey.dtools") else { continue }
            let name = id.getString(kAudioObjectPropertyName) ?? "Unknown Device"
            let transport: UInt32 = id.get(kAudioDevicePropertyTransportType, default: 0)
            let dev = AudioDevice(id: id, uid: uid, name: name, transport: transport)
            let hidden: UInt32 = id.get(kAudioDevicePropertyIsHidden, default: 0)
            if hidden != 0 { continue }
            if id.channelCount(scope: kAudioObjectPropertyScopeOutput) > 0 { outs.append(dev) }
            if id.channelCount(scope: kAudioObjectPropertyScopeInput) > 0 { ins.append(dev) }
        }
        outputDevices = outs
        inputDevices = ins
        defaultsChanged()
    }

    private func defaultsChanged() {
        let newOut: AudioDeviceID = AudioObjectID.system.get(kAudioHardwarePropertyDefaultOutputDevice, default: .unknown)
        let newIn: AudioDeviceID = AudioObjectID.system.get(kAudioHardwarePropertyDefaultInputDevice, default: .unknown)
        let outChanged = newOut != defaultOutputID
        defaultOutputID = newOut
        defaultInputID = newIn
        rebindVolumeListeners()
        refreshVolumes()
        if outChanged { reconcileAll(forceRebuild: true) }
    }

    private func rebindVolumeListeners() {
        let out = defaultOutputID, inp = defaultInputID
        let refresh: () -> Void = { [weak self] in self?.refreshVolumes() }
        deviceListeners = [
            AudioListener(out, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, handler: refresh),
            AudioListener(out, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, handler: refresh),
            AudioListener(inp, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeInput, handler: refresh)
        ].compactMap { $0 }
    }

    private func refreshVolumes() {
        let out = defaultOutputID, inp = defaultInputID
        outputVolume = out.get(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, default: Float32(0))
        outputVolumeSettable = out.isSettable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput)
        let m: UInt32 = out.get(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, default: 0)
        outputMuted = m != 0
        inputVolume = inp.get(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeInput, default: Float32(0))
        inputVolumeSettable = inp.isSettable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeInput)
    }

    func setOutputVolume(_ v: Float) {
        outputVolume = v
        defaultOutputID.set(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, value: Float32(v))
        if outputMuted && v > 0 { setOutputMuted(false) }
    }

    func setOutputMuted(_ m: Bool) {
        outputMuted = m
        defaultOutputID.set(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, value: UInt32(m ? 1 : 0))
    }

    func setInputVolume(_ v: Float) {
        inputVolume = v
        defaultInputID.set(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeInput, value: Float32(v))
    }

    /// Changes the output for every app (system default), including alert sounds.
    func setDefaultOutput(_ device: AudioDevice) {
        AudioObjectID.system.set(kAudioHardwarePropertyDefaultOutputDevice, value: device.id)
        AudioObjectID.system.set(kAudioHardwarePropertyDefaultSystemOutputDevice, value: device.id)
    }

    func setDefaultInput(_ device: AudioDevice) {
        AudioObjectID.system.set(kAudioHardwarePropertyDefaultInputDevice, value: device.id)
    }

    var defaultOutputUID: String? { outputDevices.first { $0.id == defaultOutputID }?.uid }
    func outputDevice(uid: String?) -> AudioDevice? { outputDevices.first { $0.uid == uid } }

    // MARK: - Processes / apps

    private func reloadProcesses() {
        let objects = AudioObjectID.system.getArray(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
        let set = Set(objects)

        // Drop vanished processes
        for gone in processInfo.keys where !set.contains(gone) {
            processInfo[gone] = nil
            processListeners[gone] = nil
        }
        // Add new ones
        for obj in objects where processInfo[obj] == nil {
            let pid: pid_t = obj.get(kAudioProcessPropertyPID, default: -1)
            guard pid > 0, pid != ownPID else { continue }
            let bundleID = obj.getString(kAudioProcessPropertyBundleID)
            guard let info = Self.resolve(pid: pid, bundleID: bundleID) else { continue }
            processInfo[obj] = info
            processListeners[obj] = AudioListener(obj, kAudioProcessPropertyIsRunningOutput) { [weak self] in
                self?.rebuildApps()
            }
        }
        rebuildApps()
    }

    private func rebuildApps() {
        var groups: [String: AudioApp] = [:]
        for (obj, info) in processInfo {
            let playing: UInt32 = obj.get(kAudioProcessPropertyIsRunningOutput, default: 0)
            if playing != 0 { seenGroups.insert(info.groupKey) }
            if var g = groups[info.groupKey] {
                g.processObjects.append(obj)
                g.isPlaying = g.isPlaying || playing != 0
                groups[info.groupKey] = g
            } else {
                groups[info.groupKey] = AudioApp(id: info.groupKey, name: info.name, iconPath: info.iconPath,
                                                 processObjects: [obj], isPlaying: playing != 0)
            }
        }
        // Show apps that are playing, played this session, or have a custom setting.
        let userApps = Set(processInfo.values.filter(\.isUserApp).map(\.groupKey))
        let visible = groups.values.filter { app in
            app.isPlaying || seenGroups.contains(app.id) || userApps.contains(app.id)
                || !(settings[app.id]?.isDefault ?? true)
        }
        .map { app -> AudioApp in var a = app; a.processObjects.sort(); return a }
        .sorted { a, b in
            if a.isPlaying != b.isPlaying { return a.isPlaying }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        if visible != apps { apps = visible }
        reconcileAll(forceRebuild: false)
    }

    /// Maps helper processes (e.g. "Google Chrome Helper", WebKit GPU) to the app the user knows.
    private static func resolve(pid: pid_t, bundleID: String?) -> ProcInfo? {
        let running = NSRunningApplication(processIdentifier: pid)
        var path = running?.bundleURL?.path ?? Self.executablePath(pid: pid)
        guard var p = path, !p.isEmpty else { return nil }

        // WebKit helper processes belong to Safari (or another WebKit app) — group them as Safari.
        if let b = bundleID ?? running?.bundleIdentifier, b.hasPrefix("com.apple.WebKit") {
            let safari = "/Applications/Safari.app"
            let safariPath = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")?.path
                ?? (FileManager.default.fileExists(atPath: safari) ? safari : nil)
            return ProcInfo(groupKey: "com.apple.Safari", name: "Safari", iconPath: safariPath, isUserApp: true)
        }

        // Walk up to the outermost .app bundle.
        if let range = p.range(of: ".app/") { p = String(p[..<range.lowerBound]) + ".app" }
        path = p

        if p.hasSuffix(".app") {
            let bundle = Bundle(path: p)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? running?.localizedName
                ?? (p as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            let key = bundle?.bundleIdentifier ?? p
            if key == Bundle.main.bundleIdentifier { return nil }
            let isUserApp = NSWorkspace.shared.runningApplications.contains {
                $0.activationPolicy == .regular && ($0.bundleIdentifier == key || $0.bundleURL?.path == p)
            }
            return ProcInfo(groupKey: key, name: name, iconPath: p, isUserApp: isUserApp)
        }
        // Command-line process (afplay, say, ...)
        let name = running?.localizedName ?? (p as NSString).lastPathComponent
        if ["coreaudiod", "audiomxd", "systemsoundserverd", "callservicesd"].contains(name) { return nil }
        return ProcInfo(groupKey: "proc:" + name, name: name, iconPath: nil)
    }

    private static func executablePath(pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : nil
    }

    // MARK: - Per-app settings

    func setting(for app: AudioApp) -> AppAudioSetting { settings[app.id] ?? AppAudioSetting() }

    func setVolume(_ v: Float, for app: AudioApp) {
        update(app) { $0.volume = v; if v > 0.001 { $0.muted = false } }
    }

    func toggleMute(_ app: AudioApp) { update(app) { $0.muted.toggle() } }

    func setOutput(_ uid: String?, for app: AudioApp) { update(app) { $0.outputUID = uid } }

    func setEQ(_ preset: EQPreset?, for app: AudioApp) { update(app) { $0.eq = preset } }

    func resetAll() {
        settings.removeAll()
        persist()
        tearDownAllTaps()
        permissionProblem = false
    }

    private func update(_ app: AudioApp, _ change: (inout AppAudioSetting) -> Void) {
        var s = settings[app.id] ?? AppAudioSetting()
        change(&s)
        settings[app.id] = s.isDefault ? nil : s
        reconcile(groupKey: app.id)
        persist()
    }

    private func persist() {
        saveWork?.cancel()
        let snapshot = settings
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: Self.settingsKey)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: - Tap management (only while needed → no battery cost at 100%)

    private func reconcileAll(forceRebuild: Bool) {
        let keys = Set(taps.keys).union(settings.keys)
        for k in keys { reconcile(groupKey: k, forceRebuild: forceRebuild) }
    }

    private func reconcile(groupKey: String, forceRebuild: Bool = false) {
        let s = settings[groupKey] ?? AppAudioSetting()
        let objects = processInfo.filter { $0.value.groupKey == groupKey }.map(\.key).sorted()
        guard !s.isDefault, !objects.isEmpty else {
            taps[groupKey]?.invalidate()
            taps[groupKey] = nil
            return
        }
        let gain: Float = s.muted ? 0 : s.volume
        let targetUID = (s.outputUID.flatMap { outputDevice(uid: $0)?.uid }) ?? defaultOutputUID
        guard let targetUID else { return }

        if let tap = taps[groupKey], !forceRebuild, tap.processObjects == objects, tap.outputUID == targetUID {
            tap.gain = gain
            if tap.eq != s.eq { tap.setEQ(s.eq) }
            return
        }
        taps[groupKey]?.invalidate()
        taps[groupKey] = nil
        do {
            let tap = try AppAudioTap(processObjects: objects, outputUID: targetUID, gain: gain)
            tap.setEQ(s.eq)
            taps[groupKey] = tap
            lastError = nil
            scheduleSilenceCheck(groupKey: groupKey)
        } catch {
            lastError = "Couldn’t attach to app audio (\(error))."
            NSLog("D-Tools tap error: \(error)")
        }
    }

    /// One-shot check (no polling): if an app is playing but the tap hears pure silence,
    /// macOS most likely blocked "System Audio Recording" for D-Tools.
    private func scheduleSilenceCheck(groupKey: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, let tap = self.taps[groupKey] else { return }
            let playing = self.apps.first { $0.id == groupKey }?.isPlaying ?? false
            if playing && tap.peakSinceStart == 0 { self.permissionProblem = true }
            else if tap.peakSinceStart > 0 { self.permissionProblem = false }
        }
    }

    func tearDownAllTaps() {
        for t in taps.values { t.invalidate() }
        taps.removeAll()
    }

    func openAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func icon(for app: AudioApp) -> NSImage {
        if let p = app.iconPath { return NSWorkspace.shared.icon(forFile: p) }
        return NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage()
    }
}
