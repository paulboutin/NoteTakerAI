import Carbon
import Foundation

enum DictationWindowPreference {
    static let backgroundKey = "dictateInBackground"

    // Internal dictation needs an editor. Only hide it after pinning an external field.
    static func shouldShow(hasExternalTarget: Bool, defaults: UserDefaults = .standard) -> Bool {
        !hasExternalTarget || !defaults.bool(forKey: backgroundKey)
    }
}

enum CaptureShortcut: UInt32, CaseIterable {
    case dictation = 1, recording = 2
    static let signature: UInt32 = 0x4E544149
    var key: UInt32 { UInt32(self == .dictation ? kVK_ANSI_D : kVK_ANSI_R) }
    var name: String { self == .dictation ? "Control–Shift–D" : "Control–Shift–R" }
    static func resolve(signature: UInt32, id: UInt32) -> CaptureShortcut? {
        guard signature == self.signature else { return nil }
        return CaptureShortcut(rawValue: id)
    }
}

/// One handler dispatches by hotkey ID. Separate handlers would both receive
/// every registered hotkey event and could start the wrong capture mode.
@MainActor
final class CaptureShortcuts {
    private var hotKeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var held: Set<CaptureShortcut> = []
    var action: ((CaptureShortcut) -> Void)?

    func register() -> [CaptureShortcut] {
        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let context = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, let choice = CaptureShortcut.resolve(signature: id.signature, id: id.id) else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcut = Unmanaged<CaptureShortcuts>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async { shortcut.handle(choice, pressed: pressed) }
            return noErr
        }, events.count, &events, context, &handler)
        guard status == noErr else { return CaptureShortcut.allCases }
        var unavailable: [CaptureShortcut] = []
        for choice in CaptureShortcut.allCases {
            var reference: EventHotKeyRef?
            let id = EventHotKeyID(signature: CaptureShortcut.signature, id: choice.rawValue)
            if RegisterEventHotKey(choice.key, UInt32(controlKey | shiftKey), id, GetApplicationEventTarget(), 0, &reference) == noErr,
               let reference { hotKeys.append(reference) }
            else { unavailable.append(choice) }
        }
        return unavailable
    }
    func handle(_ choice: CaptureShortcut, pressed: Bool) {
        if pressed {
            guard held.insert(choice).inserted else { return }
            action?(choice)
        } else { held.remove(choice) }
    }
}
