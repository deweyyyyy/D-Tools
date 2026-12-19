import AppKit
import CoreAudio
import AudioToolbox

/// One shortcut mutes every microphone; a red mic icon sits in the menu bar while muted.
final class MicMute: ObservableObject {
    static let shared = MicMute()

    @Published private(set) var isMuted = false
    private var statusItem: NSStatusItem?
    private var savedVolumes: [AudioDeviceID: Float32] = [:]

    private func inputDevices() -> [AudioDeviceID] {
        AudioObjectID.system.getArray(kAudioHardwarePropertyDevices, of: AudioDeviceID.self)
            .filter { $0.channelCount(scope: kAudioObjectPropertyScopeInput) > 0 }
    }

    func toggle() { setMuted(!isMuted) }

    func setMuted(_ mute: Bool) {
        for dev in inputDevices() {
            let scope = kAudioObjectPropertyScopeInput
            if dev.isSettable(kAudioDevicePropertyMute, scope: scope) {
                dev.set(kAudioDevicePropertyMute, scope: scope, value: UInt32(mute ? 1 : 0))
            } else if dev.isSettable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope) {
                // Devices without a mute switch: drop the gain to zero and restore it later.
                if mute {
                    savedVolumes[dev] = dev.get(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, default: Float32(0.7))
                    dev.set(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, value: Float32(0))
                } else {
                    dev.set(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, value: savedVolumes[dev] ?? Float32(0.7))
                }
            }
        }
        isMuted = mute
        updateIndicator()
        HUD.shared.show(mute ? "Microphone muted" : "Microphone on",
                        symbol: mute ? "mic.slash.fill" : "mic.fill", duration: 1.2)
        NSSound(named: mute ? "Pop" : "Tink")?.play()
    }

    private func updateIndicator() {
        if isMuted {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.button?.target = self
                item.button?.action = #selector(clicked)
                item.button?.toolTip = "Microphone muted (\(Hotkeys.micMute.display) to unmute)"
                statusItem = item
            }
            let cfg = NSImage.SymbolConfiguration(paletteColors: [.white, .systemRed])
                .applying(.init(pointSize: 14, weight: .semibold))
            let img = NSImage(systemSymbolName: "mic.slash.circle.fill", accessibilityDescription: "Mic muted")?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = false
            statusItem?.button?.image = img
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    @objc private func clicked() { setMuted(false) }
}
