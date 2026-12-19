import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts via Carbon's RegisterEventHotKey: no Accessibility permission needed.
final class Hotkeys {
    static let shared = Hotkeys()

    struct Combo: Equatable {
        let keyCode: UInt32
        let modifiers: UInt32
        let display: String
    }

    static let flexDrop = Combo(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey | cmdKey), display: "⌥⌘D")
    static let micMute = Combo(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(optionKey | cmdKey), display: "⌥⌘M")

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var handlerInstalled = false

    func register(id: UInt32, _ combo: Combo, action: @escaping () -> Void) {
        installHandler()
        unregister(id: id)
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4454_4F4C), id: id) // 'DTOL'
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
            actions[id] = action
        } else {
            NSLog("D-Tools: hotkey \(combo.display) is taken by another app")
        }
    }

    func unregister(id: UInt32) {
        if let ref = refs[id] { UnregisterEventHotKey(ref) }
        refs[id] = nil
        actions[id] = nil
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { Hotkeys.shared.actions[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// Finder selection → FlexDrop (⌥⌘D).
enum FinderSelection {
    static func current() -> [URL] {
        let source = """
        tell application "Finder"
            set sel to selection
            set out to ""
            repeat with i in sel
                set out to out & POSIX path of (i as alias) & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue else { return [] }
        return result.split(whereSeparator: \.isNewline).map { URL(fileURLWithPath: String($0)) }
    }

    static func sendToFlexDrop() {
        // Prefer what's selected in Finder; otherwise whatever is on the shelf.
        var urls: [URL] = []
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            urls = current()
        }
        if urls.isEmpty { urls = ShelfStore.shared.items.map(\.url) }
        guard !urls.isEmpty else {
            HUD.shared.show("Select files in Finder first", symbol: "cursorarrow.click.2")
            return
        }
        FlexDropCenter.shared.send(urls)
    }
}
