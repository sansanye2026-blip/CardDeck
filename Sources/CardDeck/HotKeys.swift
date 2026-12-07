import Carbon.HIToolbox
import AppKit

@MainActor
final class HotKeys {
    private var refs = [EventHotKeyRef]()
    private var handler: EventHandlerRef?
    private let signature: OSType = 0x4344454B
    var action: ((Int) -> Void)?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard result == noErr, key.signature == 0x4344454B else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { manager.action?(Int(key.id)) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(modifiers: UInt32) -> [String] {
        clear()
        let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                     kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_Space, kVK_ANSI_H, kVK_LeftArrow, kVK_ANSI_P]
        var failed = [String]()
        for (index, code) in codes.enumerated() {
            var ref: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(code), modifiers, EventHotKeyID(signature: signature, id: UInt32(index + 1)),
                                             GetApplicationEventTarget(), 0, &ref)
            if result == noErr, let ref { refs.append(ref) }
            else { failed.append(index == 9 ? "Space" : index == 10 ? "H" : index == 11 ? "←" : index == 12 ? "P" : String(index + 1)) }
        }
        return failed
    }
    func clear() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }
    func shutdown() {
        clear()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}
